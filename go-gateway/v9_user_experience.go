package main

import (
	"context"
	"database/sql"
)

// Migration v9 adds owner-scoped UX preferences (profile display name, theme mode,
// onboarding progress, automation controls) and session device labels while keeping
// all existing v8 data intact.
func migrateUserExperience(ctx context.Context, tx *sql.Tx, _ string) error {
	statements := []string{
		`ALTER TABLE user_settings ADD COLUMN display_name TEXT NOT NULL DEFAULT ''`,
		`ALTER TABLE user_settings ADD COLUMN theme_mode TEXT NOT NULL DEFAULT 'system' CHECK(theme_mode IN ('system','light','dark'))`,
		`ALTER TABLE user_settings ADD COLUMN onboarding_completed INTEGER NOT NULL DEFAULT 0 CHECK(onboarding_completed IN (0,1))`,
		`ALTER TABLE user_settings ADD COLUMN automation_json TEXT NOT NULL DEFAULT '{}'`,
		`ALTER TABLE sessions ADD COLUMN device_label TEXT NOT NULL DEFAULT ''`,
	}
	for _, stmt := range statements {
		if _, err := tx.ExecContext(ctx, stmt); err != nil {
			return err
		}
	}
	return nil
}
