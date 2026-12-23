package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"modernc.org/sqlite"
	sqlite3 "modernc.org/sqlite/lib"
)

type gatewayMigration struct {
	name  string
	apply func(context.Context, *sql.Tx, string) error
}

var gatewayMigrations = []gatewayMigration{
	{"legacy SQLite schema", migrateLegacyGatewaySchema},
	{"owner and IMAP identity", migrateMailIdentity},
	{"one-time legacy JSON import", importLegacyJSON},
	{"scoped mail actions and historical adoption", migrateScopedMail},
	{"multi-account mail, credentials, sync state and user settings", migrateMultiAccountAndSettings},
	{"account configuration revisions", migrateAccountRevision},
	{"scoped calendar links and session auth versions", migrateCalendarAndSessions},
	{"durable jobs and transactional outbox", migrateDurableWork},
	{"user experience settings and session device labels", migrateUserExperience},
	{"stable instance and session identifiers", migrateSecurityReliability},
}

const gatewayApplicationID = 0x41495347 // AISG

func openGatewayDatabase(ctx context.Context, path string, existingOnly bool) (*sql.DB, error) {
	absolute, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	uriPath := filepath.ToSlash(absolute)
	if !strings.HasPrefix(uriPath, "/") {
		uriPath = "/" + uriPath
	}
	uri := url.URL{Scheme: "file", Path: uriPath}
	query := url.Values{
		"_pragma": {"busy_timeout(5000)", "foreign_keys(1)"},
		"_txlock": {"immediate"},
	}
	if existingOnly {
		query.Set("mode", "rw")
	} else {
		query.Add("_pragma", "journal_mode(WAL)")
	}
	uri.RawQuery = query.Encode()

	database, err := sql.Open("sqlite", uri.String())
	if err != nil {
		return nil, err
	}
	database.SetMaxOpenConns(1)
	if err = retrySQLiteOpen(ctx, func() error { return migrateGateway(ctx, database, filepath.Dir(absolute), gatewayMigrations) }); err != nil {
		database.Close()
		return nil, err
	}
	return database, nil
}

// BEGIN IMMEDIATE serialises version detection with other migrators. Every pending
// migration and its version update commit together, including the one-time import.
func migrateGateway(ctx context.Context, db *sql.DB, directory string, migrations []gatewayMigration) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version < 0 || version > len(migrations) {
		return fmt.Errorf("unsupported gateway schema version %d (maximum %d)", version, len(migrations))
	}
	if err = claimGatewaySchema(ctx, tx, version); err != nil {
		return err
	}
	for version < len(migrations) {
		migration := migrations[version]
		if err = migration.apply(ctx, tx, directory); err != nil {
			return fmt.Errorf("gateway migration %d (%s): %w", version+1, migration.name, err)
		}
		version++
		if _, err = tx.ExecContext(ctx, "PRAGMA user_version = "+strconv.Itoa(version)); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func claimGatewaySchema(ctx context.Context, tx *sql.Tx, version int) error {
	var marker int
	if err := tx.QueryRowContext(ctx, "PRAGMA application_id").Scan(&marker); err != nil {
		return err
	}
	if marker == gatewayApplicationID {
		return nil
	}
	if marker != 0 || version != 0 {
		return errors.New("SQLite file is not a gateway database")
	}
	var otherTables int
	if err := tx.QueryRowContext(ctx, `SELECT count(*) FROM sqlite_schema
		WHERE type='table' AND name NOT GLOB 'sqlite_*'
		AND name NOT IN ('emails','processed_uids','users','sessions')`).Scan(&otherTables); err != nil {
		return err
	}
	if otherTables != 0 {
		return errors.New("unrecognised tables in legacy gateway database")
	}
	_, err := tx.ExecContext(ctx, "PRAGMA application_id = "+strconv.Itoa(gatewayApplicationID))
	return err
}

func migrateLegacyGatewaySchema(ctx context.Context, tx *sql.Tx, _ string) error {
	statements := []string{
		`CREATE TABLE IF NOT EXISTS emails (
   uid INTEGER PRIMARY KEY,
   from_addr TEXT NOT NULL,
   subject TEXT NOT NULL,
   body TEXT NOT NULL,
   received_at DATETIME NOT NULL,
   urgency TEXT NOT NULL,
   requires_confirmation INTEGER NOT NULL,
   suggested_action TEXT NOT NULL,
   status TEXT NOT NULL DEFAULT 'pending'
  )`,
		`CREATE TABLE IF NOT EXISTS processed_uids (uid INTEGER PRIMARY KEY)`,
	}
	for _, q := range append(statements, authSchema...) {
		if _, err := tx.ExecContext(ctx, q); err != nil {
			return err
		}
	}
	columns, err := legacyEmailColumns(ctx, tx)
	if err != nil {
		return err
	}
	for _, name := range []string{"uid", "from_addr", "subject", "body", "received_at", "urgency",
		"requires_confirmation", "suggested_action", "status"} {
		if !columns[name] {
			return fmt.Errorf("legacy emails table lacks the %s column", name)
		}
	}
	optional := []struct{ name, definition string }{
		{"draft", "TEXT NOT NULL DEFAULT ''"},
		{"suspicious", "INTEGER NOT NULL DEFAULT 0"},
		{"suspicion_reason", "TEXT NOT NULL DEFAULT ''"},
		{"meeting_title", "TEXT NOT NULL DEFAULT ''"},
		{"meeting_start", "TEXT NOT NULL DEFAULT ''"},
		{"meeting_end", "TEXT NOT NULL DEFAULT ''"},
		{"calendar_note", "TEXT NOT NULL DEFAULT ''"},
		{"calendar_event_id", "TEXT NOT NULL DEFAULT ''"},
	}
	for _, col := range optional {
		if !columns[col.name] {
			if _, err = tx.ExecContext(ctx, "ALTER TABLE emails ADD COLUMN "+col.name+" "+col.definition); err != nil {
				return err
			}
		}
	}
	return nil
}

func legacyEmailColumns(ctx context.Context, tx *sql.Tx) (map[string]bool, error) {
	rows, err := tx.QueryContext(ctx, `SELECT name FROM pragma_table_info('emails')`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	columns := make(map[string]bool)
	for rows.Next() {
		var name string
		if err = rows.Scan(&name); err != nil {
			return nil, err
		}
		columns[strings.ToLower(name)] = true
	}
	return columns, rows.Err()
}

func migrateMailIdentity(ctx context.Context, tx *sql.Tx, _ string) error {
	// Keep the old UID tables intact. Neither the configured login nor the
	// presence of a single user establishes historical ownership or UIDVALIDITY.
	statements := []string{
		`CREATE TABLE mail_accounts (
   id INTEGER PRIMARY KEY AUTOINCREMENT,
   owner_id INTEGER NOT NULL REFERENCES users(id),
   provider TEXT NOT NULL CHECK (length(trim(provider)) > 0),
   account_key TEXT NOT NULL CHECK (length(trim(account_key)) > 0),
   created_at INTEGER NOT NULL DEFAULT (unixepoch()),
   UNIQUE(owner_id, id),
   UNIQUE(owner_id, provider, account_key)
  ) STRICT`,
		`CREATE TABLE mailbox_epochs (
   owner_id INTEGER NOT NULL,
   account_id INTEGER NOT NULL,
   folder TEXT NOT NULL CHECK (length(folder) > 0 AND (upper(folder) <> 'INBOX' OR folder = 'INBOX')),
   uidvalidity INTEGER NOT NULL CHECK (uidvalidity BETWEEN 1 AND 4294967295),
   PRIMARY KEY (owner_id, account_id, folder, uidvalidity),
   FOREIGN KEY (owner_id, account_id) REFERENCES mail_accounts(owner_id, id)
  ) STRICT, WITHOUT ROWID`,
		`CREATE TABLE messages (
   id INTEGER PRIMARY KEY AUTOINCREMENT,
   owner_id INTEGER NOT NULL,
   account_id INTEGER NOT NULL,
   folder TEXT NOT NULL,
   uidvalidity INTEGER NOT NULL,
   uid INTEGER NOT NULL CHECK (uid BETWEEN 1 AND 4294967295),
   from_addr TEXT NOT NULL,
   subject TEXT NOT NULL,
   body TEXT NOT NULL,
   received_at INTEGER NOT NULL,
   UNIQUE(owner_id, account_id, folder, uidvalidity, uid),
   FOREIGN KEY (owner_id, account_id, folder, uidvalidity)
     REFERENCES mailbox_epochs(owner_id, account_id, folder, uidvalidity)
  ) STRICT`,
		`CREATE INDEX messages_timeline ON messages(owner_id, account_id, received_at DESC, id DESC)`,
		`CREATE TABLE mail_receipts (
   owner_id INTEGER NOT NULL,
   account_id INTEGER NOT NULL,
   folder TEXT NOT NULL,
   uidvalidity INTEGER NOT NULL,
   uid INTEGER NOT NULL CHECK (uid BETWEEN 1 AND 4294967295),
   PRIMARY KEY (owner_id, account_id, folder, uidvalidity, uid),
   FOREIGN KEY (owner_id, account_id, folder, uidvalidity)
     REFERENCES mailbox_epochs(owner_id, account_id, folder, uidvalidity)
  ) STRICT, WITHOUT ROWID`,
	}
	for _, q := range statements {
		if _, err := tx.ExecContext(ctx, q); err != nil {
			return err
		}
	}
	return nil
}

func migrateGatewayCopy(path string) error {
	ctx := context.Background()
	database, err := openGatewayDatabase(ctx, path, true)
	if err != nil {
		return err
	}
	defer database.Close()
	var version, emails, receipts, conflicts int
	err = database.QueryRowContext(ctx, `SELECT user_version,
  (SELECT count(*) FROM emails), (SELECT count(*) FROM processed_uids),
  (SELECT count(*) FROM legacy_json_records WHERE inserted = 0)
  FROM pragma_user_version`).Scan(&version, &emails, &receipts, &conflicts)
	if err != nil {
		return err
	}
	fmt.Printf("gateway schema=%d legacy_emails=%d legacy_receipts=%d json_collisions=%d\n", version, emails, receipts, conflicts)
	return nil
}

// Opening two connections can race while the driver switches journal mode to WAL.
// SQLite can report BUSY during that transition before busy_timeout takes effect.
func retrySQLiteOpen(ctx context.Context, operation func() error) error {
	deadline := time.Now().Add(5 * time.Second)
	for {
		err := operation()
		var sqliteErr *sqlite.Error
		if !errors.As(err, &sqliteErr) || sqliteErr.Code()&0xff != sqlite3.SQLITE_BUSY || time.Now().After(deadline) {
			return err
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(50 * time.Millisecond):
		}
	}
}
