package main

import (
	"context"
	"database/sql"
)

func migrateMultiAccountAndSettings(ctx context.Context, tx *sql.Tx, _ string) error {
	for _, query := range []string{
		`ALTER TABLE mail_accounts ADD COLUMN display_name TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0, 1))`,
		`ALTER TABLE mail_accounts ADD COLUMN is_default INTEGER NOT NULL DEFAULT 0 CHECK(is_default IN (0, 1))`,
		`ALTER TABLE mail_accounts ADD COLUMN archived_at INTEGER`,
		`ALTER TABLE mail_accounts ADD COLUMN imap_host TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN imap_port INTEGER NOT NULL DEFAULT 993 CHECK(imap_port BETWEEN 1 AND 65535)`,
		`ALTER TABLE mail_accounts ADD COLUMN imap_username TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN smtp_host TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN smtp_port INTEGER NOT NULL DEFAULT 587 CHECK(smtp_port BETWEEN 1 AND 65535)`,
		`ALTER TABLE mail_accounts ADD COLUMN smtp_username TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN folder TEXT NOT NULL DEFAULT 'INBOX'
			CHECK(length(folder) > 0 AND (upper(folder) <> 'INBOX' OR folder = 'INBOX'))`,
		`ALTER TABLE mail_accounts ADD COLUMN sync_interval_seconds INTEGER NOT NULL DEFAULT 120
			CHECK(sync_interval_seconds BETWEEN 30 AND 86400)`,
		`ALTER TABLE mail_accounts ADD COLUMN max_per_sync INTEGER NOT NULL DEFAULT 20
			CHECK(max_per_sync BETWEEN 1 AND 200)`,
		`ALTER TABLE mail_accounts ADD COLUMN secret_ref TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE mail_accounts ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0`,
		`UPDATE mail_accounts SET updated_at = created_at WHERE updated_at = 0`,
		`CREATE UNIQUE INDEX mail_accounts_default_per_owner
			ON mail_accounts(owner_id) WHERE is_default = 1 AND archived_at IS NULL`,
		`CREATE TABLE account_secrets (
			owner_id INTEGER NOT NULL,
			account_id INTEGER NOT NULL,
			kind TEXT NOT NULL CHECK(kind IN ('imap_password', 'smtp_password', 'oauth_token')),
			key_version INTEGER NOT NULL DEFAULT 1 CHECK(key_version > 0),
			nonce BLOB NOT NULL,
			ciphertext BLOB NOT NULL,
			updated_at INTEGER NOT NULL DEFAULT (unixepoch()),
			PRIMARY KEY (owner_id, account_id, kind),
			FOREIGN KEY (owner_id, account_id) REFERENCES mail_accounts(owner_id, id)
		) STRICT, WITHOUT ROWID`,
		`CREATE TABLE mail_account_sync_state (
			owner_id INTEGER NOT NULL,
			account_id INTEGER NOT NULL,
			folder TEXT NOT NULL CHECK(length(folder) > 0 AND (upper(folder) <> 'INBOX' OR folder = 'INBOX')),
			last_uidvalidity INTEGER NOT NULL DEFAULT 0 CHECK(last_uidvalidity BETWEEN 0 AND 4294967295),
			last_uid INTEGER NOT NULL DEFAULT 0 CHECK(last_uid BETWEEN 0 AND 4294967295),
			status TEXT NOT NULL DEFAULT 'idle' CHECK(status IN ('idle', 'syncing', 'ok', 'error', 'disabled')),
			last_attempt_at INTEGER NOT NULL DEFAULT 0,
			last_success_at INTEGER NOT NULL DEFAULT 0,
			last_error_code TEXT NOT NULL DEFAULT '',
			last_error TEXT NOT NULL DEFAULT '',
			consecutive_errors INTEGER NOT NULL DEFAULT 0 CHECK(consecutive_errors >= 0),
			synced_messages INTEGER NOT NULL DEFAULT 0 CHECK(synced_messages >= 0),
			pending_ai INTEGER NOT NULL DEFAULT 0 CHECK(pending_ai >= 0),
			PRIMARY KEY (owner_id, account_id, folder),
			FOREIGN KEY (owner_id, account_id) REFERENCES mail_accounts(owner_id, id)
		) STRICT, WITHOUT ROWID`,
		`ALTER TABLE messages ADD COLUMN analysis_status TEXT NOT NULL DEFAULT 'done'
			CHECK(analysis_status IN ('pending', 'done', 'failed', 'skipped'))`,
		`ALTER TABLE messages ADD COLUMN analysis_error TEXT NOT NULL DEFAULT ''`,
		`CREATE INDEX messages_pending_analysis ON messages(owner_id, account_id, analysis_status, id)
			WHERE deleted_at IS NULL AND analysis_status IN ('pending', 'failed')`,
		`CREATE TABLE user_settings (
			owner_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
			version INTEGER NOT NULL DEFAULT 1 CHECK(version > 0),
			language TEXT NOT NULL DEFAULT 'ru',
			timezone TEXT NOT NULL DEFAULT 'Europe/Moscow',
			default_sync_interval_seconds INTEGER NOT NULL DEFAULT 120
				CHECK(default_sync_interval_seconds BETWEEN 30 AND 86400),
			notifications_json TEXT NOT NULL DEFAULT '{}',
			ai_json TEXT NOT NULL DEFAULT '{}',
			channels_json TEXT NOT NULL DEFAULT '{}',
			updated_at INTEGER NOT NULL DEFAULT (unixepoch())
		) STRICT`,
	} {
		if _, err := tx.ExecContext(ctx, query); err != nil {
			return err
		}
	}
	return nil
}
