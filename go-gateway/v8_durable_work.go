package main

import (
	"context"
	"database/sql"
)

// Migration v8 adds durable work and an owner-local event sequence. Database
// triggers keep message/account events in the same transaction as the write,
// including legacy repository callers and crash recovery.
func migrateDurableWork(ctx context.Context, tx *sql.Tx, _ string) error {
	statements := []string{
		`CREATE TABLE durable_jobs (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			owner_id INTEGER NOT NULL REFERENCES users(id),
			account_id INTEGER, message_id INTEGER,
			kind TEXT NOT NULL CHECK(kind IN ('sync','analysis','draft','send','calendar_message','calendar_create','calendar_update','calendar_delete')),
			dedupe_key TEXT NOT NULL, priority INTEGER NOT NULL DEFAULT 0,
			status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','running','retrying','completed','failed','dead')),
			attempts INTEGER NOT NULL DEFAULT 0 CHECK(attempts>=0),
			max_attempts INTEGER NOT NULL CHECK(max_attempts BETWEEN 1 AND 10),
			run_at INTEGER NOT NULL, lease_until INTEGER NOT NULL DEFAULT 0,
			lease_token TEXT NOT NULL DEFAULT '', worker_id TEXT NOT NULL DEFAULT '',
			cancel_requested INTEGER NOT NULL DEFAULT 0 CHECK(cancel_requested IN (0,1)),
			session_hash TEXT NOT NULL DEFAULT '', revision INTEGER NOT NULL DEFAULT 0,
			config_revision INTEGER NOT NULL DEFAULT 0, payload TEXT NOT NULL DEFAULT '',
			result TEXT NOT NULL DEFAULT '', error_code TEXT NOT NULL DEFAULT '',
			created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
			UNIQUE(owner_id,kind,dedupe_key), UNIQUE(owner_id,id),
			FOREIGN KEY(owner_id,account_id) REFERENCES mail_accounts(owner_id,id),
			FOREIGN KEY(owner_id,message_id) REFERENCES messages(owner_id,id)
		) STRICT`,
		`CREATE INDEX durable_jobs_ready ON durable_jobs(status,run_at,priority,id)`,
		`CREATE INDEX durable_jobs_owner ON durable_jobs(owner_id,status,id)`,
		`CREATE UNIQUE INDEX durable_account_running ON durable_jobs(owner_id,account_id)
			WHERE status='running' AND account_id IS NOT NULL`,
		`CREATE UNIQUE INDEX durable_sync_active ON durable_jobs(owner_id,account_id)
			WHERE kind='sync' AND status IN ('pending','retrying','running')`,
		`CREATE TABLE job_attempts (
			owner_id INTEGER NOT NULL, job_id INTEGER NOT NULL, attempt INTEGER NOT NULL,
			worker_id TEXT NOT NULL, started_at INTEGER NOT NULL, finished_at INTEGER,
			outcome TEXT NOT NULL DEFAULT 'running', error_code TEXT NOT NULL DEFAULT '',
			PRIMARY KEY(owner_id,job_id,attempt),
			FOREIGN KEY(owner_id,job_id) REFERENCES durable_jobs(owner_id,id) ON DELETE CASCADE
		) STRICT`,
		`CREATE TABLE outbox_state (
			owner_id INTEGER PRIMARY KEY REFERENCES users(id),
			last_id INTEGER NOT NULL DEFAULT 0, retained_after INTEGER NOT NULL DEFAULT 0
		) STRICT`,
		`CREATE TABLE outbox_events (
			owner_id INTEGER NOT NULL REFERENCES users(id), id INTEGER NOT NULL,
			event_id TEXT NOT NULL UNIQUE, type TEXT NOT NULL,
			account_id INTEGER, aggregate_type TEXT NOT NULL, aggregate_id TEXT NOT NULL,
			revision INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT '',
			important INTEGER NOT NULL DEFAULT 0, occurred_at INTEGER NOT NULL,
			PRIMARY KEY(owner_id,id)
		) STRICT`,
		`CREATE TABLE outbox_deliveries (
			owner_id INTEGER NOT NULL, event_id INTEGER NOT NULL, consumer TEXT NOT NULL,
			status TEXT NOT NULL CHECK(status IN ('pending','delivered','dead')),
			attempts INTEGER NOT NULL DEFAULT 0, last_attempt_at INTEGER NOT NULL DEFAULT 0,
			acked_at INTEGER NOT NULL DEFAULT 0,
			PRIMARY KEY(owner_id,event_id,consumer),
			FOREIGN KEY(owner_id,event_id) REFERENCES outbox_events(owner_id,id) ON DELETE CASCADE
		) STRICT`,
		`CREATE INDEX outbox_deliveries_owner ON outbox_deliveries(owner_id,consumer,status,event_id)`,
		`CREATE TRIGGER durable_cancel_deleted_message AFTER UPDATE OF deleted_at ON messages WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL BEGIN
			UPDATE durable_jobs SET cancel_requested=1 WHERE owner_id=NEW.owner_id AND message_id=NEW.id AND status IN ('pending','running','retrying'); END`,
		`CREATE TRIGGER durable_cancel_changed_account AFTER UPDATE OF config_revision ON mail_accounts WHEN OLD.config_revision<>NEW.config_revision BEGIN
			UPDATE durable_jobs SET cancel_requested=1 WHERE owner_id=NEW.owner_id AND account_id=NEW.id AND kind IN ('sync','analysis','send') AND status IN ('pending','running','retrying'); END`,
	}
	for _, statement := range statements {
		if _, err := tx.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	// All values come from NEW/OLD, not from an HTTP-supplied owner.
	for _, trigger := range []struct{ name, action, condition, typ, account, aggregate, id, revision, status, important string }{
		{"outbox_message_received", "AFTER INSERT ON messages", "", "'message.received'", "NEW.account_id", "'message'", "NEW.id", "NEW.revision", "NEW.status", "NEW.status='pending'"},
		{"outbox_message_changed", "AFTER UPDATE ON messages", "WHEN OLD.revision<>NEW.revision OR OLD.status<>NEW.status OR OLD.analysis_status<>NEW.analysis_status OR OLD.calendar_status<>NEW.calendar_status OR OLD.deleted_at IS NOT NEW.deleted_at",
			`CASE WHEN NEW.deleted_at IS NOT NULL AND OLD.deleted_at IS NULL THEN 'message.deleted'
			WHEN NEW.calendar_status<>OLD.calendar_status AND NEW.calendar_status='created' THEN 'calendar.event_created'
			WHEN NEW.status<>OLD.status THEN 'message.'||NEW.status
			WHEN NEW.analysis_status<>OLD.analysis_status THEN 'message.analysis_'||NEW.analysis_status ELSE 'message.updated' END`,
			"NEW.account_id", "'message'", "NEW.id", "NEW.revision", "NEW.status", "NEW.status IN ('draft_ready','draft_failed','send_unknown')"},
		{"outbox_account_created", "AFTER INSERT ON mail_accounts", "", "'account.created'", "NEW.id", "'account'", "NEW.id", "NEW.config_revision", "CASE WHEN NEW.enabled=1 THEN 'enabled' ELSE 'disabled' END", "0"},
		{"outbox_account_changed", "AFTER UPDATE OF config_revision, is_default, display_name ON mail_accounts", "WHEN OLD.config_revision<>NEW.config_revision OR OLD.is_default<>NEW.is_default OR OLD.display_name<>NEW.display_name", "'account.updated'", "NEW.id", "'account'", "NEW.id", "NEW.config_revision", "CASE WHEN NEW.archived_at IS NOT NULL THEN 'archived' WHEN NEW.enabled=1 THEN 'enabled' ELSE 'disabled' END", "0"},
	} {
		query := "CREATE TRIGGER " + trigger.name + " " + trigger.action + " " + trigger.condition + " BEGIN " +
			"INSERT INTO outbox_state(owner_id,last_id) VALUES(NEW.owner_id,1) ON CONFLICT(owner_id) DO UPDATE SET last_id=last_id+1; " +
			"INSERT INTO outbox_events(owner_id,id,event_id,type,account_id,aggregate_type,aggregate_id,revision,status,important,occurred_at) " +
			"SELECT NEW.owner_id,last_id,'evt_'||lower(hex(randomblob(16)))," + trigger.typ + "," + trigger.account + "," + trigger.aggregate + ",CAST(" + trigger.id + " AS TEXT)," + trigger.revision + "," + trigger.status + "," + trigger.important + ",unixepoch() FROM outbox_state WHERE owner_id=NEW.owner_id; END"
		if _, err := tx.ExecContext(ctx, query); err != nil {
			return err
		}
	}
	return nil
}
