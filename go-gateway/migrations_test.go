package main

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func migrationExec(t *testing.T, database *sql.DB, statement string, args ...any) {
	t.Helper()
	if _, err := database.Exec(statement, args...); err != nil {
		t.Fatal(err)
	}
}

func migrationScalar[T comparable](t *testing.T, database *sql.DB, want T, statement string, args ...any) {
	t.Helper()
	var got T
	if err := database.QueryRow(statement, args...).Scan(&got); err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Fatalf("got %v, want %v for %s", got, want, statement)
	}
}

func oldGatewayFixture(t *testing.T, path string) {
	t.Helper()
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	migrationExec(t, db, `CREATE TABLE emails(uid INTEGER PRIMARY KEY, from_addr TEXT NOT NULL,
  subject TEXT NOT NULL, body TEXT NOT NULL, received_at DATETIME NOT NULL, urgency TEXT NOT NULL,
  requires_confirmation INTEGER NOT NULL, suggested_action TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending',
  draft TEXT NOT NULL DEFAULT '')`)
	migrationExec(t, db, `INSERT INTO emails VALUES (11,'fixture@example.invalid','sqlite subject','fixture',
  '2026-01-01T00:00:00Z','normal',0,'none','draft_ready','sqlite draft')`)
	migrationExec(t, db, `CREATE TABLE processed_uids(uid INTEGER PRIMARY KEY)`)
	migrationExec(t, db, `INSERT INTO processed_uids VALUES(11)`)
	for _, q := range authSchema {
		migrationExec(t, db, q)
	}
	migrationExec(t, db, `INSERT INTO users VALUES(17,'fixture-owner','fixture-hash',100)`)
	migrationExec(t, db, `INSERT INTO sessions VALUES('fixture-session',17,100,200)`)
}

func writeMigrationInput(t *testing.T, directory, name, data string) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(directory, name), []byte(data), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestGatewayMigrationPreservesLegacyAndCanRerun(t *testing.T) {
	ctx := context.Background()
	directory := t.TempDir()
	path := filepath.Join(directory, "restored copy #1.db")
	oldGatewayFixture(t, path)
	source := `{"11":{"uid":11,"subject":"alternative","draft":"json draft"},"13":{"uid":13,"subject":"JSON only"}}`
	writeMigrationInput(t, directory, "emails.json", source)
	writeMigrationInput(t, directory, "processed_uids.json", `{"11":true,"13":false}`)

	d, err := openGatewayDatabase(ctx, path, true)
	if err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, d, len(gatewayMigrations), `PRAGMA user_version`)
	migrationScalar(t, d, gatewayApplicationID, `PRAGMA application_id`)
	migrationScalar(t, d, 1, `PRAGMA foreign_keys`)
	migrationScalar(t, d, "ok", `PRAGMA integrity_check`)
	migrationScalar(t, d, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
	migrationScalar(t, d, 2, `SELECT count(*) FROM emails`)
	migrationScalar(t, d, 2, `SELECT count(*) FROM processed_uids`)
	migrationScalar(t, d, "sqlite draft", `SELECT draft FROM emails WHERE uid=11`)
	migrationScalar(t, d, "draft_ready", `SELECT status FROM emails WHERE uid=11`)
	migrationScalar(t, d, "JSON only", `SELECT subject FROM emails WHERE uid=13`)
	migrationScalar(t, d, "pending", `SELECT status FROM emails WHERE uid=13`)
	migrationScalar(t, d, "fixture-hash", `SELECT password_hash FROM users WHERE id=17`)
	migrationScalar(t, d, 17, `SELECT user_id FROM sessions WHERE token_hash='fixture-session'`)
	migrationScalar(t, d, 0, `SELECT count(*) FROM mail_accounts`)
	migrationScalar(t, d, 0, `SELECT count(*) FROM messages`)
	migrationScalar(t, d, 4, `SELECT count(*) FROM legacy_json_records`)
	migrationScalar(t, d, 2, `SELECT count(*) FROM legacy_json_records WHERE inserted=0`)
	migrationScalar(t, d, "json draft", `SELECT json_extract(record, '$.draft') FROM legacy_json_records
  WHERE source='emails.json' AND uid=11`)
	migrationExec(t, d, `UPDATE emails SET draft='edited later' WHERE uid=13`)
	if err = d.Close(); err != nil {
		t.Fatal(err)
	}

	data, err := os.ReadFile(filepath.Join(directory, "emails.json"))
	if err != nil || string(data) != source {
		t.Fatal("source JSON was altered", err)
	}
	// Once committed, altered legacy sources must not overwrite edits or be replayed.
	writeMigrationInput(t, directory, "emails.json", `{"55":{"uid":55}}`)
	d, err = openGatewayDatabase(ctx, path, true)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	migrationScalar(t, d, 2, `SELECT count(*) FROM emails`)
	migrationScalar(t, d, "edited later", `SELECT draft FROM emails WHERE uid=13`)
	migrationScalar(t, d, 4, `SELECT count(*) FROM legacy_json_records`)
}

func TestGatewayMigrationRollsBackInvalidImport(t *testing.T) {
	ctx := context.Background()
	directory := t.TempDir()
	path := filepath.Join(directory, "core.db")
	oldGatewayFixture(t, path)
	writeMigrationInput(t, directory, "emails.json", `{"13":{"uid":13}}`)
	for _, invalid := range []string{`{"13":true,"13":true}`, `{"13":true,"18":null}`, `{"13":true} {}`, `{"13":true,`} {
		writeMigrationInput(t, directory, "processed_uids.json", invalid)
		if db, err := openGatewayDatabase(ctx, path, true); err == nil {
			db.Close()
			t.Fatal("invalid legacy file was accepted")
		}
		legacy, err := sql.Open("sqlite", path)
		if err != nil {
			t.Fatal(err)
		}
		migrationScalar(t, legacy, 0, `PRAGMA user_version`)
		migrationScalar(t, legacy, 0, `PRAGMA application_id`)
		migrationScalar(t, legacy, 1, `SELECT count(*) FROM emails`)
		migrationScalar(t, legacy, 1, `SELECT count(*) FROM processed_uids`)
		migrationScalar(t, legacy, 0, `SELECT count(*) FROM sqlite_schema WHERE name IN ('messages','legacy_json_sources')`)
		if err = legacy.Close(); err != nil {
			t.Fatal(err)
		}
	}

	writeMigrationInput(t, directory, "processed_uids.json", `{"13":true}`)
	recovered, err := openGatewayDatabase(ctx, path, true)
	if err != nil {
		t.Fatal(err)
	}
	defer recovered.Close()
	migrationScalar(t, recovered, len(gatewayMigrations), `PRAGMA user_version`)
	migrationScalar(t, recovered, 2, `SELECT count(*) FROM emails`)
	migrationScalar(t, recovered, 2, `SELECT count(*) FROM processed_uids`)
}

func TestGatewayMigrationConcurrentOpenAndFutureVersion(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "core.db")
	oldGatewayFixture(t, path)
	var workers sync.WaitGroup
	results := make(chan error, 2)
	for range 2 {
		workers.Go(func() {
			db, err := openGatewayDatabase(ctx, path, false)
			if err == nil {
				err = db.Close()
			}
			results <- err
		})
	}
	workers.Wait()
	close(results)
	for err := range results {
		if err != nil {
			t.Fatal(err)
		}
	}
	db, err := openGatewayDatabase(ctx, path, true)
	if err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, len(gatewayMigrations), `PRAGMA user_version`)
	migrationExec(t, db, `PRAGMA user_version=99`)
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	if db, err = openGatewayDatabase(ctx, path, true); err == nil {
		db.Close()
		t.Fatal("accepted a newer schema")
	} else if !strings.Contains(err.Error(), "unsupported gateway schema version 99") {
		t.Fatal(err)
	}
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	migrationScalar(t, raw, 99, `PRAGMA user_version`)
	migrationScalar(t, raw, 1, `SELECT count(*) FROM emails`)
}

func TestIMAPSourceIdentityAtSQLiteBoundary(t *testing.T) {
	db, err := openGatewayDatabase(context.Background(), filepath.Join(t.TempDir(), "fresh.db"), false)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	migrationExec(t, db, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'first','fixture',0),(2,'second','fixture',0)`)
	migrationExec(t, db, `INSERT INTO mail_accounts(id,owner_id,provider,account_key) VALUES
  (1,1,'imap','first'),(2,1,'imap','alternative'),(3,2,'imap','first')`)

	type identity struct {
		owner, account int
		folder         string
		epoch          int
	}
	identities := []identity{
		{1, 1, "INBOX", 100}, {1, 1, "INBOX", 101}, {1, 1, "Archive", 100},
		{1, 2, "INBOX", 100}, {2, 3, "INBOX", 100},
	}
	insert := `INSERT INTO messages(owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at)
  VALUES(?,?,?,?,?,'fixture@example.invalid','fixture','fixture',0)`
	for _, key := range identities {
		migrationExec(t, db, `INSERT INTO mailbox_epochs VALUES(?,?,?,?)`, key.owner, key.account, key.folder, key.epoch)
		migrationExec(t, db, insert, key.owner, key.account, key.folder, key.epoch, 7)
		migrationExec(t, db, `INSERT INTO mail_receipts VALUES(?,?,?,?,7)`, key.owner, key.account, key.folder, key.epoch)
	}
	migrationScalar(t, db, 5, `SELECT count(DISTINCT id) FROM messages`)
	migrationScalar(t, db, 5, `SELECT count(*) FROM mail_receipts`)
	migrationScalar(t, db, 1, `SELECT id FROM messages WHERE owner_id=1 AND account_id=1 AND folder='INBOX' AND uidvalidity=100 AND uid=7`)
	migrationScalar(t, db, 4, `SELECT count(*) FROM messages WHERE owner_id=1`)
	migrationExec(t, db, insert+` ON CONFLICT(owner_id,account_id,folder,uidvalidity,uid) DO NOTHING`, 1, 1, "INBOX", 100, 7)
	migrationScalar(t, db, 5, `SELECT count(*) FROM messages`)

	for _, query := range []struct {
		sql  string
		args []any
	}{
		{`INSERT INTO mail_accounts(owner_id,provider,account_key) VALUES(5,'imap','unknown')`, nil},
		{`INSERT INTO mailbox_epochs VALUES(2,1,'INBOX',100)`, nil},
		{`INSERT INTO mailbox_epochs VALUES(1,1,'inbox',100)`, nil},
		{`INSERT INTO mailbox_epochs VALUES(1,1,'Archive',0)`, nil},
		{`INSERT INTO mailbox_epochs VALUES(1,1,'Archive',4294967296)`, nil},
		{insert, []any{2, 1, "INBOX", 100, 8}},
		{insert, []any{1, 1, "INBOX", 100, 0}},
		{insert, []any{1, 1, "INBOX", 100, 4294967296}},
		{insert, []any{1, 1, "INBOX", 100, 7}},
		{`INSERT INTO mail_receipts VALUES(1,1,'INBOX',123,7)`, nil},
		{`INSERT INTO mail_receipts VALUES(1,1,'INBOX',100,7)`, nil},
	} {
		if _, err := db.Exec(query.sql, query.args...); err == nil {
			t.Fatal("invalid identity was accepted", query.sql, query.args)
		}
	}
	migrationScalar(t, db, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
	var id int
	err = db.QueryRow(`SELECT id FROM messages WHERE owner_id=2 AND account_id=1 AND folder='INBOX' AND uidvalidity=100 AND uid=7`).Scan(&id)
	if !errors.Is(err, sql.ErrNoRows) {
		t.Fatal("wrong owner can resolve source identity", err)
	}
}

func TestGatewayOfflineMigrationRequiresExistingFile(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "wrong.db")
	if db, err := openGatewayDatabase(context.Background(), missing, true); err == nil {
		db.Close()
		t.Fatal("offline migration silently created a database")
	}
	if _, err := os.Stat(missing); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("unexpected file after migration", err)
	}
}

func TestGatewayMigrationRejectsUnversionedCalendarFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "calendar.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	migrationExec(t, raw, "CREATE TABLE events(id TEXT PRIMARY KEY)")
	if db, err := openGatewayDatabase(context.Background(), path, true); err == nil {
		db.Close()
		t.Fatal("gateway migrated a calendar file")
	}
	migrationScalar(t, raw, 0, "PRAGMA user_version")
	migrationScalar(t, raw, 0, "PRAGMA application_id")
	migrationScalar(t, raw, 0, "SELECT count(*) FROM sqlite_schema WHERE name = 'emails'")
}

func TestGatewayMigrationV4ToV5PreservesScopedData(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "v4-copy.db")
	// Build a clean v4 database using the first 4 migrations only.
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	raw.SetMaxOpenConns(1)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:4]); err != nil {
		raw.Close()
		t.Fatal(err)
	}
	migrationExec(t, raw, `INSERT INTO users VALUES(1,'v4-owner','hash',100)`)
	migrationExec(t, raw, `INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address) VALUES(10,1,'imap','primary','v4@example.invalid')`)
	migrationExec(t, raw, `INSERT INTO mailbox_epochs VALUES(1,10,'INBOX',42)`)
	migrationExec(t, raw, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
		VALUES(77,1,10,'INBOX',42,5,'sender@example.invalid','Old subject','Old body',500,'draft_ready','saved draft')`)
	migrationExec(t, raw, `INSERT INTO mail_receipts VALUES(1,10,'INBOX',42,5)`)
	migrationScalar(t, raw, 4, `PRAGMA user_version`)
	if err = raw.Close(); err != nil {
		t.Fatal(err)
	}

	// Verify the original v5 step independently before applying the review migration.
	v5, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if err = migrateGateway(ctx, v5, dir, gatewayMigrations[:5]); err != nil {
		v5.Close()
		t.Fatal(err)
	}
	migrationScalar(t, v5, 5, `PRAGMA user_version`)
	if err = v5.Close(); err != nil {
		t.Fatal(err)
	}

	// Upgrade to the current version and rerun migration to verify idempotency and integrity.
	for range 2 {
		upgraded, err := openGatewayDatabase(ctx, path, true)
		if err != nil {
			t.Fatal(err)
		}
		migrationScalar(t, upgraded, len(gatewayMigrations), `PRAGMA user_version`)
		migrationScalar(t, upgraded, 1, `SELECT config_revision FROM mail_accounts WHERE id=10`)
		migrationScalar(t, upgraded, "ok", `PRAGMA integrity_check`)
		migrationScalar(t, upgraded, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
		migrationScalar(t, upgraded, 1, `SELECT enabled FROM mail_accounts WHERE id=10`)
		migrationScalar(t, upgraded, "INBOX", `SELECT folder FROM mail_accounts WHERE id=10`)
		migrationScalar(t, upgraded, "saved draft", `SELECT draft FROM messages WHERE id=77`)
		migrationScalar(t, upgraded, "done", `SELECT analysis_status FROM messages WHERE id=77`)
		if err = upgraded.Close(); err != nil {
			t.Fatal(err)
		}
	}
}

func TestReviewAccountRevisionMigrationRollback(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "v5.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:5]); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, raw, `CREATE TRIGGER mail_account_revision AFTER INSERT ON mail_accounts BEGIN SELECT 1; END`)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:6]); err == nil {
		t.Fatal("migration unexpectedly passed")
	}
	migrationScalar(t, raw, 5, `PRAGMA user_version`)
	migrationScalar(t, raw, 0, `SELECT count(*) FROM pragma_table_info('mail_accounts') WHERE name='config_revision'`)
	migrationExec(t, raw, `DROP TRIGGER mail_account_revision`)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:6]); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, raw, 6, `PRAGMA user_version`)
}
