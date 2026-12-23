package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

const (
	secretKindIMAPPassword = "imap_password"
	secretKindSMTPPassword = "smtp_password"
	secretKindOAuthToken   = "oauth_token"
	secretKeyVersion       = 1
)

var errSecretNotFound = errors.New("учётные данные аккаунта не найдены")

// secretBox encrypts per-account credentials using AES-256-GCM with AAD bound to
// (owner_id, account_id, kind, key_version) so ciphertexts cannot be replayed across owners or accounts.
type secretBox struct {
	aead       cipher.AEAD
	keyVersion int
	versions   map[int]cipher.AEAD
}

func newSecretBoxFromHex(hexKey string) (*secretBox, error) {
	trimmed := strings.TrimSpace(hexKey)
	if trimmed == "" {
		return nil, nil
	}
	raw, err := hex.DecodeString(trimmed)
	if err != nil || len(raw) != 32 {
		return nil, errors.New("MAIL_CREDENTIALS_KEY must be a 64-character hex-encoded 32-byte key")
	}
	return newSecretBox(raw)
}

func newSecretBoxFromEnv() (*secretBox, error) {
	if path := os.Getenv("MAIL_KEYRING_FILE"); path != "" {
		return loadKeyring(path)
	}
	return newSecretBoxFromHex(os.Getenv("MAIL_CREDENTIALS_KEY"))
}

func newSecretBox(key []byte) (*secretBox, error) {
	if len(key) != 32 {
		return nil, errors.New("secret encryption key must be 32 bytes")
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	return &secretBox{aead: aead, keyVersion: secretKeyVersion}, nil
}

func secretAAD(ownerID, accountID int64, kind string, keyVersion int) []byte {
	return []byte(fmt.Sprintf("ai-secretary:secret:v%d:owner:%d:account:%d:kind:%s", keyVersion, ownerID, accountID, kind))
}

func (b *secretBox) seal(ownerID, accountID int64, kind, plaintext string) (nonce, ciphertext []byte, version int, err error) {
	if b == nil || b.aead == nil {
		return nil, nil, 0, ErrNotConfigured{"ключ шифрования учётных данных (MAIL_CREDENTIALS_KEY)"}
	}
	if plaintext == "" {
		return nil, nil, 0, errors.New("секрет не может быть пустым")
	}
	nonce = make([]byte, b.aead.NonceSize())
	if _, err = io.ReadFull(rand.Reader, nonce); err != nil {
		return nil, nil, 0, err
	}
	aad := secretAAD(ownerID, accountID, kind, b.keyVersion)
	ciphertext = b.aead.Seal(nil, nonce, []byte(plaintext), aad)
	return nonce, ciphertext, b.keyVersion, nil
}

func (b *secretBox) open(ownerID, accountID int64, kind string, keyVersion int, nonce, ciphertext []byte) (string, error) {
	if b == nil || b.aead == nil {
		return "", ErrNotConfigured{"ключ шифрования учётных данных (MAIL_CREDENTIALS_KEY)"}
	}
	aead := b.aead
	if keyVersion != b.keyVersion {
		aead = b.versions[keyVersion]
	}
	if aead == nil || len(nonce) != aead.NonceSize() {
		return "", errors.New("повреждённый зашифрованный секрет")
	}
	aad := secretAAD(ownerID, accountID, kind, keyVersion)
	plain, err := aead.Open(nil, nonce, ciphertext, aad)
	if err != nil {
		return "", errors.New("не удалось расшифровать учётные данные аккаунта")
	}
	return string(plain), nil
}

type accountSecretStore struct {
	db  *sql.DB
	box *secretBox
}

func (s accountSecretStore) putTx(ctx context.Context, tx *sql.Tx, ownerID, accountID int64, kind, secret string) error {
	nonce, ciphertext, version, err := s.box.seal(ownerID, accountID, kind, secret)
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO account_secrets(owner_id,account_id,kind,key_version,nonce,ciphertext,updated_at)
		VALUES(?,?,?,?,?,?,unixepoch())
		ON CONFLICT(owner_id,account_id,kind) DO UPDATE SET
			key_version=excluded.key_version,
			nonce=excluded.nonce,
			ciphertext=excluded.ciphertext,
			updated_at=unixepoch()`,
		ownerID, accountID, kind, version, nonce, ciphertext)
	return err
}

func (s accountSecretStore) deleteTx(ctx context.Context, tx *sql.Tx, ownerID, accountID int64, kind string) error {
	_, err := tx.ExecContext(ctx, `DELETE FROM account_secrets WHERE owner_id=? AND account_id=? AND kind=?`,
		ownerID, accountID, kind)
	return err
}

func (s accountSecretStore) deleteAllTx(ctx context.Context, tx *sql.Tx, ownerID, accountID int64) error {
	_, err := tx.ExecContext(ctx, `DELETE FROM account_secrets WHERE owner_id=? AND account_id=?`,
		ownerID, accountID)
	return err
}

func (s accountSecretStore) get(ctx context.Context, ownerID, accountID int64, kind string) (string, error) {
	var keyVersion int
	var nonce, ciphertext []byte
	err := s.db.QueryRowContext(ctx, `SELECT key_version,nonce,ciphertext FROM account_secrets
		WHERE owner_id=? AND account_id=? AND kind=?`, ownerID, accountID, kind).Scan(&keyVersion, &nonce, &ciphertext)
	if errors.Is(err, sql.ErrNoRows) {
		return "", errSecretNotFound
	}
	if err != nil {
		return "", err
	}
	return s.box.open(ownerID, accountID, kind, keyVersion, nonce, ciphertext)
}

func (s accountSecretStore) kinds(ctx context.Context, ownerID, accountID int64) (map[string]bool, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT kind FROM account_secrets WHERE owner_id=? AND account_id=?`,
		ownerID, accountID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := map[string]bool{}
	for rows.Next() {
		var kind string
		if err = rows.Scan(&kind); err != nil {
			return nil, err
		}
		result[kind] = true
	}
	return result, rows.Err()
}
