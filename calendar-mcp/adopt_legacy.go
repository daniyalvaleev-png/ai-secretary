package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

// calendarAdoptionManifest describes an operator-confirmed assignment of historical
// unassigned calendar events (owner_id IS NULL) to a confirmed owner.
// Original historical rows are preserved untouched; scoped copies are linked via
// calendar_legacy_adoptions.
type calendarAdoptionManifest struct {
	OwnerID  int64    `json:"owner_id"`
	Evidence string   `json:"evidence"`
	Confirm  bool     `json:"confirm"`
	EventIDs []string `json:"event_ids"`
}

func runCalendarLegacyAdoption(args []string) error {
	if len(args) != 2 {
		return errors.New("usage: adopt-legacy <existing Calendar SQLite file> <manifest.json>")
	}
	file, err := os.Open(args[1])
	if err != nil {
		return err
	}
	defer file.Close()
	var manifest calendarAdoptionManifest
	decoder := json.NewDecoder(io.LimitReader(file, 1<<20))
	decoder.DisallowUnknownFields()
	if err = decoder.Decode(&manifest); err != nil {
		return errors.New("invalid calendar adoption manifest")
	}
	var extra json.RawMessage
	if err = decoder.Decode(&extra); err != io.EOF {
		return errors.New("expected one calendar adoption manifest")
	}
	if err = validateCalendarAdoption(manifest); err != nil {
		return err
	}

	ctx := context.Background()
	database, err := openCalendarDatabase(ctx, args[0], true)
	if err != nil {
		return err
	}
	defer database.Close()
	added, err := adoptLegacyCalendarEvents(ctx, database, manifest)
	if err != nil {
		return err
	}
	fmt.Printf("historical calendar events imported=%d already_confirmed=%d\n", added, len(manifest.EventIDs)-added)
	return nil
}

func validateCalendarAdoption(m calendarAdoptionManifest) error {
	if !m.Confirm || m.OwnerID <= 0 || strings.TrimSpace(m.Evidence) == "" || len(m.EventIDs) == 0 {
		return errors.New("explicit confirmation, positive owner_id, provenance evidence and event_ids are required")
	}
	seen := make(map[string]bool, len(m.EventIDs))
	for _, id := range m.EventIDs {
		id = strings.TrimSpace(id)
		if id == "" || seen[id] {
			return errors.New("each event_id must be non-empty and distinct")
		}
		seen[id] = true
	}
	return nil
}

func adoptLegacyCalendarEvents(ctx context.Context, database *sql.DB, m calendarAdoptionManifest) (int, error) {
	if err := validateCalendarAdoption(m); err != nil {
		return 0, err
	}
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()

	added := 0
	for _, rawID := range m.EventIDs {
		legacyID := strings.TrimSpace(rawID)
		imported, err := adoptLegacyCalendarEvent(ctx, tx, m.OwnerID, strings.TrimSpace(m.Evidence), legacyID)
		if err != nil {
			return 0, fmt.Errorf("legacy event %q: %w", legacyID, err)
		}
		if imported {
			added++
		}
	}
	return added, tx.Commit()
}

func adoptLegacyCalendarEvent(ctx context.Context, tx *sql.Tx, ownerID int64, evidence, legacyID string) (bool, error) {
	var priorOwner int64
	err := tx.QueryRowContext(ctx, `SELECT owner_id FROM calendar_legacy_adoptions WHERE legacy_event_id=?`, legacyID).Scan(&priorOwner)
	if err == nil {
		if priorOwner != ownerID {
			return false, errors.New("historical event was already confirmed for a different owner")
		}
		return false, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}

	var title, description, timezone string
	var startUnix, endUnix int64
	var freeInt int
	var existingOwner sql.NullInt64
	err = tx.QueryRowContext(ctx, `SELECT owner_id, title, start_unix, end_unix, description, free, timezone
		FROM events WHERE id=?`, legacyID).Scan(&existingOwner, &title, &startUnix, &endUnix, &description, &freeInt, &timezone)
	if errors.Is(err, sql.ErrNoRows) {
		return false, errors.New("historical event not found")
	}
	if err != nil {
		return false, err
	}
	if existingOwner.Valid {
		return false, errors.New("event already has an assigned owner and is not an unassigned historical record")
	}

	raw := make([]byte, 12)
	if _, err = rand.Read(raw); err != nil {
		return false, err
	}
	adoptedID := hex.EncodeToString(raw)

	if _, err = tx.ExecContext(ctx, `INSERT INTO events(
		id, owner_id, title, start_unix, end_unix, description, external_id, source, source_ref, free, timezone, revision, created_at, updated_at)
		VALUES(?, ?, ?, ?, ?, ?, '', 'historical_adopted', ?, ?, ?, 1, unixepoch(), unixepoch())`,
		adoptedID, ownerID, title, startUnix, endUnix, description, "legacy:"+legacyID, freeInt, timezone); err != nil {
		return false, err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO calendar_legacy_adoptions(legacy_event_id, adopted_event_id, owner_id, evidence)
		VALUES(?, ?, ?, ?)`, legacyID, adoptedID, ownerID, evidence); err != nil {
		return false, err
	}
	return true, nil
}
