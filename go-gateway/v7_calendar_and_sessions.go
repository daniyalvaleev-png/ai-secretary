package main

import (
	"context"
	"database/sql"
)

// Migration v7 adds:
//   - scoped meeting proposal & calendar link fields on messages;
//   - owner-scoped message_calendar_links table for atomic deduplication and email<->calendar linkage;
//   - user/session auth_version for transactional password reset and session invalidation (D25).
func migrateCalendarAndSessions(ctx context.Context, tx *sql.Tx, _ string) error {
	statements := []string{
		`ALTER TABLE messages ADD COLUMN meeting_title TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN meeting_start TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN meeting_end TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN calendar_note TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN calendar_event_id TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN calendar_status TEXT NOT NULL DEFAULT ''
			CHECK(calendar_status IN ('', 'adding', 'created', 'unknown', 'failed'))`,
		`CREATE UNIQUE INDEX messages_owner_id_unique ON messages(owner_id, id)`,
		`CREATE TABLE message_calendar_links (
			owner_id INTEGER NOT NULL,
			message_id INTEGER NOT NULL,
			calendar_event_id TEXT NOT NULL DEFAULT '',
			idempotency_key TEXT NOT NULL CHECK(length(trim(idempotency_key)) > 0),
			status TEXT NOT NULL CHECK(status IN ('adding', 'created', 'unknown', 'failed')),
			title TEXT NOT NULL DEFAULT '',
			start_rfc3339 TEXT NOT NULL DEFAULT '',
			end_rfc3339 TEXT NOT NULL DEFAULT '',
			timezone TEXT NOT NULL DEFAULT '',
			conflicts_json TEXT NOT NULL DEFAULT '[]',
			last_error_code TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL DEFAULT (unixepoch()),
			updated_at INTEGER NOT NULL DEFAULT (unixepoch()),
			PRIMARY KEY (owner_id, message_id),
			FOREIGN KEY (owner_id, message_id) REFERENCES messages(owner_id, id) ON DELETE CASCADE
		) STRICT, WITHOUT ROWID`,
		`ALTER TABLE users ADD COLUMN auth_version INTEGER NOT NULL DEFAULT 1 CHECK(auth_version > 0)`,
		`ALTER TABLE sessions ADD COLUMN auth_version INTEGER NOT NULL DEFAULT 1 CHECK(auth_version > 0)`,
	}
	for _, statement := range statements {
		if _, err := tx.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	return nil
}
