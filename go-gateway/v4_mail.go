package main

import (
	"context"
	"database/sql"
)

func migrateScopedMail(ctx context.Context, tx *sql.Tx, _ string) error {
	for _, query := range []string{
		`ALTER TABLE mail_accounts ADD COLUMN sender_address TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN status TEXT NOT NULL DEFAULT 'pending'
    CHECK(status IN ('pending','confirmed','rejected','done','drafting','draft_ready','draft_failed',
    'approved','skipped','sent','sending','send_unknown','spam'))`,
		`ALTER TABLE messages ADD COLUMN draft TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN revision INTEGER NOT NULL DEFAULT 1 CHECK(revision>0)`,
		`ALTER TABLE messages ADD COLUMN deleted_at INTEGER`,
		`ALTER TABLE messages ADD COLUMN urgency TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN requires_confirmation INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE messages ADD COLUMN suggested_action TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE messages ADD COLUMN suspicious INTEGER NOT NULL DEFAULT 0`,
		`ALTER TABLE messages ADD COLUMN suspicion_reason TEXT NOT NULL DEFAULT ''`,
		`CREATE TABLE legacy_mail_adoptions (
   legacy_uid INTEGER PRIMARY KEY REFERENCES emails(uid),
   message_id INTEGER NOT NULL UNIQUE REFERENCES messages(id),
   evidence TEXT NOT NULL,
   confirmed_at INTEGER NOT NULL DEFAULT (unixepoch())
  ) STRICT`,
	} {
		if _, err := tx.ExecContext(ctx, query); err != nil {
			return err
		}
	}
	return nil
}

func recoverScopedMail(ctx context.Context, db *sql.DB, ownerLogin string) error {
	if _, err := db.ExecContext(ctx, `UPDATE messages SET status=CASE status WHEN 'drafting' THEN 'draft_failed'
   ELSE 'send_unknown' END, revision=revision+1
   WHERE owner_id=(SELECT id FROM users WHERE login=?)
     AND deleted_at IS NULL AND status IN ('drafting','sending')`, ownerLogin); err != nil {
		return err
	}
	if _, err := db.ExecContext(ctx, `UPDATE messages SET calendar_status='unknown', revision=revision+1
   WHERE owner_id=(SELECT id FROM users WHERE login=?)
     AND deleted_at IS NULL AND calendar_status='adding'`, ownerLogin); err != nil {
		return err
	}
	_, err := db.ExecContext(ctx, `UPDATE message_calendar_links SET status='unknown', updated_at=unixepoch()
   WHERE owner_id=(SELECT id FROM users WHERE login=?) AND status='adding'`, ownerLogin)
	return err
}
