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

// recoverScopedMail atomically reconciles any in-flight drafting, sending, calendar write,
// or account sync states left behind by an abrupt Core crash/restart.
// When ownerLogin is non-empty, recovery is strictly scoped to that owner; when empty
// (multi-owner mode), all owners' crashed in-flight operations are reconciled atomically.
func recoverScopedMail(ctx context.Context, db *sql.DB, ownerLogin string) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if ownerLogin != "" {
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET status=CASE status WHEN 'drafting' THEN 'draft_failed'
			ELSE 'send_unknown' END, revision=revision+1
			WHERE owner_id=(SELECT id FROM users WHERE login=?)
			  AND deleted_at IS NULL AND status IN ('drafting','sending')
			  AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=messages.owner_id AND j.message_id=messages.id AND j.kind IN ('draft','send') AND j.status IN ('pending','retrying','running'))`, ownerLogin); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET calendar_status='unknown', revision=revision+1
			WHERE owner_id=(SELECT id FROM users WHERE login=?)
			  AND deleted_at IS NULL AND calendar_status='adding' AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=messages.owner_id AND j.message_id=messages.id AND j.kind='calendar_message' AND j.status IN ('pending','retrying','running'))`, ownerLogin); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE message_calendar_links SET status='unknown', updated_at=unixepoch()
			WHERE owner_id=(SELECT id FROM users WHERE login=?) AND status='adding' AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=message_calendar_links.owner_id AND j.message_id=message_calendar_links.message_id AND j.kind='calendar_message' AND j.status IN ('pending','retrying','running'))`, ownerLogin); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE mail_account_sync_state SET status='idle'
			WHERE owner_id=(SELECT id FROM users WHERE login=?) AND status='syncing'`, ownerLogin); err != nil {
			return err
		}
	} else {
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET status=CASE status WHEN 'drafting' THEN 'draft_failed'
			ELSE 'send_unknown' END, revision=revision+1
			WHERE deleted_at IS NULL AND status IN ('drafting','sending')
			  AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=messages.owner_id AND j.message_id=messages.id AND j.kind IN ('draft','send') AND j.status IN ('pending','retrying','running'))`); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE messages SET calendar_status='unknown', revision=revision+1
			WHERE deleted_at IS NULL AND calendar_status='adding' AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=messages.owner_id AND j.message_id=messages.id AND j.kind='calendar_message' AND j.status IN ('pending','retrying','running'))`); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE message_calendar_links SET status='unknown', updated_at=unixepoch()
			WHERE status='adding' AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=message_calendar_links.owner_id AND j.message_id=message_calendar_links.message_id AND j.kind='calendar_message' AND j.status IN ('pending','retrying','running'))`); err != nil {
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE mail_account_sync_state SET status='idle'
			WHERE status='syncing'`); err != nil {
			return err
		}
	}
	return tx.Commit()
}
