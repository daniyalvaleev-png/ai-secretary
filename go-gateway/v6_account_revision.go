package main

import (
	"context"
	"database/sql"
)

// Existing v5 installations also need to invalidate previews whenever the
// account settings or encrypted credentials change.
func migrateAccountRevision(ctx context.Context, tx *sql.Tx, _ string) error {
	statements := []string{
		"ALTER TABLE mail_accounts ADD COLUMN config_revision INTEGER NOT NULL DEFAULT 1",
		`CREATE TRIGGER mail_account_revision AFTER UPDATE OF sender_address, enabled, archived_at,
			imap_host, imap_port, imap_username, smtp_host, smtp_port, smtp_username,
			folder, sync_interval_seconds, max_per_sync ON mail_accounts
			BEGIN UPDATE mail_accounts SET config_revision=config_revision+1 WHERE id=NEW.id; END`,
		`CREATE TRIGGER account_secret_insert_revision AFTER INSERT ON account_secrets
			BEGIN UPDATE mail_accounts SET config_revision=config_revision+1 WHERE owner_id=NEW.owner_id AND id=NEW.account_id; END`,
		`CREATE TRIGGER account_secret_update_revision AFTER UPDATE ON account_secrets
			BEGIN UPDATE mail_accounts SET config_revision=config_revision+1 WHERE owner_id=NEW.owner_id AND id=NEW.account_id; END`,
		`CREATE TRIGGER account_secret_delete_revision AFTER DELETE ON account_secrets
			BEGIN UPDATE mail_accounts SET config_revision=config_revision+1 WHERE owner_id=OLD.owner_id AND id=OLD.account_id; END`,
	}
	for _, statement := range statements {
		if _, err := tx.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	return nil
}
