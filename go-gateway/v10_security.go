package main

import (
	"context"
	"database/sql"
)

func migrateSecurityReliability(ctx context.Context, tx *sql.Tx, _ string) error {
	for _, stmt := range []string{
		`CREATE TABLE server_identity (id INTEGER PRIMARY KEY CHECK(id=1), instance_id TEXT NOT NULL UNIQUE) STRICT`,
		`INSERT INTO server_identity VALUES(1,lower(hex(randomblob(32))))`,
		`CREATE TABLE owner_client_keys (owner_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE, draft_key BLOB NOT NULL CHECK(length(draft_key)=32)) STRICT`,
		`ALTER TABLE sessions ADD COLUMN session_id INTEGER NOT NULL DEFAULT 0`,
		`UPDATE sessions SET session_id=rowid`,
		`CREATE UNIQUE INDEX session_stable_id ON sessions(session_id)`,
		`ALTER TABLE sessions ADD COLUMN device_id TEXT NOT NULL DEFAULT ''`,
		`UPDATE sessions SET device_id=lower(hex(randomblob(16)))`,
	} {
		if _, err := tx.ExecContext(ctx, stmt); err != nil {
			return err
		}
	}
	return nil
}
