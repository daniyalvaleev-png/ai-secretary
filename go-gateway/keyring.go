package main

import (
	"bytes"
	"context"
	"crypto/cipher"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

type keyringFile struct {
	Active int            `json:"active"`
	Keys   map[int]string `json:"keys"`
}

func loadKeyring(path string) (*secretBox, error) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() > 1<<20 || (runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0) {
		return nil, errors.New("keyring missing, invalid or insecure permissions")
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, errors.New("cannot read keyring")
	}
	var config keyringFile
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&config); err != nil || config.Active < 1 || config.Keys[config.Active] == "" {
		return nil, errors.New("invalid keyring configuration")
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return nil, errors.New("invalid keyring configuration")
	}
	ring := &secretBox{keyVersion: config.Active, versions: map[int]cipher.AEAD{}}
	seenKeys := map[string]bool{}
	for version, key := range config.Keys {
		if version < 1 || version > config.Active {
			return nil, errors.New("invalid key version")
		}
		normalized := strings.ToLower(strings.TrimSpace(key))
		if seenKeys[normalized] {
			return nil, errors.New("duplicate key material across keyring versions")
		}
		seenKeys[normalized] = true
		box, err := newSecretBoxFromHex(key)
		if err != nil || box == nil {
			return nil, errors.New("invalid keyring entry")
		}
		ring.versions[version] = box.aead
	}
	ring.aead = ring.versions[config.Active]
	return ring, nil
}

type secretRow struct {
	owner, account    int64
	kind              string
	version           int
	nonce, ciphertext []byte
}

func readSecretRows(ctx context.Context, tx *sql.Tx) ([]secretRow, error) {
	rows, err := tx.QueryContext(ctx, `SELECT owner_id,account_id,kind,key_version,nonce,ciphertext FROM account_secrets`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var records []secretRow
	for rows.Next() {
		var s secretRow
		if err = rows.Scan(&s.owner, &s.account, &s.kind, &s.version, &s.nonce, &s.ciphertext); err != nil {
			return nil, err
		}
		records = append(records, s)
	}
	return records, rows.Err()
}
func checkOrRotateSecrets(ctx context.Context, database *sql.DB, ring *secretBox, rotate bool) error {
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	records, err := readSecretRows(ctx, tx)
	if err != nil {
		return err
	}
	for _, s := range records {
		plain, err := ring.open(s.owner, s.account, s.kind, s.version, s.nonce, s.ciphertext)
		if err != nil {
			return fmt.Errorf("credential key version %d unavailable or ciphertext invalid", s.version)
		}
		if !rotate || s.version == ring.keyVersion {
			continue
		}
		if s.version > ring.keyVersion {
			return errors.New("refusing key version downgrade")
		}
		nonce, encrypted, v, err := ring.seal(s.owner, s.account, s.kind, plain)
		if err != nil {
			return err
		}
		verified, err := ring.open(s.owner, s.account, s.kind, v, nonce, encrypted)
		if err != nil || verified != plain {
			return errors.New("rotation integrity verification failed")
		}
		if _, err = tx.ExecContext(ctx, `UPDATE account_secrets SET key_version=?,nonce=?,ciphertext=?,updated_at=unixepoch() WHERE owner_id=? AND account_id=? AND kind=?`, v, nonce, encrypted, s.owner, s.account, s.kind); err != nil {
			return err
		}
	}
	if rotate {
		if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET secret_ref='db-aesgcm-v'||?||':'||id WHERE EXISTS(SELECT 1 FROM account_secrets WHERE owner_id=mail_accounts.owner_id AND account_id=mail_accounts.id)`, ring.keyVersion); err != nil {
			return err
		}
		var check string
		if err = tx.QueryRowContext(ctx, `PRAGMA integrity_check`).Scan(&check); err != nil || check != "ok" {
			return errors.New("database integrity check failed")
		}
	}
	return tx.Commit()
}
func rotateCredentials(args []string) error {
	if len(args) != 1 || os.Getenv("MAIL_KEYRING_FILE") == "" {
		return errors.New("usage: rotate-credentials <existing-db>, MAIL_KEYRING_FILE required; stop Core first")
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(filepath.Dir(args[0])), "supervisor.pid")); err == nil {
		return errors.New("stop managed instance before rotating credentials")
	}
	lock, err := acquireDBProcessLock(args[0])
	if err != nil {
		return err
	}
	defer lock.Release()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	ring, err := newSecretBoxFromEnv()
	if err != nil {
		return err
	}
	database, err := openGatewayDatabase(ctx, args[0], true)
	if err != nil {
		return err
	}
	defer database.Close()
	if _, err = database.ExecContext(ctx, `PRAGMA locking_mode = EXCLUSIVE`); err != nil {
		return err
	}
	if err = checkOrRotateSecrets(ctx, database, ring, true); err != nil {
		return err
	}
	fmt.Println("credential rotation verified and committed; retain previous keyring versions")
	return nil
}
