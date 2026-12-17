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

const (
	calendarSchemaVersion = 1
	calendarApplicationID = 0x41495343 // AISC
)

func openCalendarDatabase(ctx context.Context, path string, existingOnly bool) (*sql.DB, error) {
	absolute, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	uriPath := filepath.ToSlash(absolute)
	if !strings.HasPrefix(uriPath, "/") {
		uriPath = "/" + uriPath
	}
	uri := url.URL{Scheme: "file", Path: uriPath}
	query := url.Values{"_pragma": {"busy_timeout(5000)"}, "_txlock": {"immediate"}}
	if existingOnly {
		query.Set("mode", "rw")
	} else {
		query.Add("_pragma", "journal_mode(WAL)")
	}
	uri.RawQuery = query.Encode()
	db, err := sql.Open("sqlite", uri.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if err = retrySQLiteOpen(ctx, func() error { return migrateCalendar(ctx, db) }); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}

func migrateCalendar(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	if version < 0 || version > calendarSchemaVersion {
		return fmt.Errorf("unsupported calendar schema version %d (maximum %d)", version, calendarSchemaVersion)
	}
	if err = claimCalendarSchema(ctx, tx, version); err != nil {
		return err
	}
	switch version {
	case 0:
		for _, statement := range []string{
			`CREATE TABLE IF NOT EXISTS events (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    start_unix INTEGER NOT NULL,
    end_unix INTEGER NOT NULL,
    description TEXT NOT NULL DEFAULT ''
   )`,
			// Calendar is a separate SQLite file. Core must validate any future owner assignment.
			`ALTER TABLE events ADD COLUMN owner_id INTEGER CHECK
     (owner_id IS NULL OR (typeof(owner_id) = 'integer' AND owner_id > 0))`,
			`CREATE INDEX events_owner_interval ON events(owner_id,start_unix,end_unix)`,
			`PRAGMA user_version=1`,
		} {
			if _, err = tx.ExecContext(ctx, statement); err != nil {
				return fmt.Errorf("calendar migration 1: %w", err)
			}
		}
	}
	return tx.Commit()
}

func claimCalendarSchema(ctx context.Context, tx *sql.Tx, version int) error {
	var marker int
	if err := tx.QueryRowContext(ctx, "PRAGMA application_id").Scan(&marker); err != nil {
		return err
	}
	if marker == calendarApplicationID {
		return nil
	}
	if marker != 0 || version != 0 {
		return errors.New("SQLite file is not a calendar database")
	}
	var otherTables int
	if err := tx.QueryRowContext(ctx, `SELECT count(*) FROM sqlite_schema
		WHERE type='table' AND name NOT GLOB 'sqlite_*' AND name <> 'events'`).Scan(&otherTables); err != nil {
		return err
	}
	if otherTables != 0 {
		return errors.New("unrecognised tables in legacy calendar database")
	}
	_, err := tx.ExecContext(ctx, "PRAGMA application_id = "+strconv.Itoa(calendarApplicationID))
	return err
}

func migrateCalendarCopy(path string) error {
	ctx := context.Background()
	database, err := openCalendarDatabase(ctx, path, true)
	if err != nil {
		return err
	}
	defer database.Close()
	var version, unassigned int
	err = database.QueryRowContext(ctx, `SELECT user_version,
  (SELECT count(*) FROM events WHERE owner_id IS NULL) FROM pragma_user_version`).Scan(&version, &unassigned)
	if err != nil {
		return err
	}
	fmt.Printf("calendar schema=%d unassigned_events=%d\n", version, unassigned)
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
