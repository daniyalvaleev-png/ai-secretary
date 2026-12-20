package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode/utf8"

	_ "modernc.org/sqlite"
)

const (
	maxTitleRunes       = 500
	maxDescriptionRunes = 4000
	maxEventDuration    = 31 * 24 * time.Hour
)

// SQLiteCalendar — локальный календарь в файле с полной изоляцией по owner_id.
type SQLiteCalendar struct {
	db  *sql.DB
	loc *time.Location
}

func NewSQLiteCalendar(path string, loc *time.Location) (*SQLiteCalendar, error) {
	db, err := openCalendarDatabase(context.Background(), path, false)
	if err != nil {
		return nil, err
	}

	return &SQLiteCalendar{db: db, loc: loc}, nil
}

func (c *SQLiteCalendar) Close() error { return c.db.Close() }

func (c *SQLiteCalendar) NonceStore() NonceStore {
	return &SQLiteNonceStore{db: c.db}
}

// --- Legacy unassigned methods (only for unit/migration tests, never exposed over scoped MCP) ---

func (c *SQLiteCalendar) ListEvents(ctx context.Context, from, to time.Time) ([]Event, error) {
	rows, err := c.db.QueryContext(ctx, `SELECT id, title, start_unix, end_unix, description, free
		FROM events WHERE owner_id IS NULL AND start_unix < ? AND end_unix > ? ORDER BY start_unix`,
		to.Unix(), from.Unix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	events := []Event{}
	for rows.Next() {
		var e Event
		var start, end int64
		var freeInt int
		if err := rows.Scan(&e.ID, &e.Title, &start, &end, &e.Description, &freeInt); err != nil {
			return nil, err
		}
		e.Start = time.Unix(start, 0).In(c.loc)
		e.End = time.Unix(end, 0).In(c.loc)
		e.Free = freeInt != 0
		events = append(events, e)
	}

	return events, rows.Err()
}

func (c *SQLiteCalendar) CreateEvent(ctx context.Context, e Event) (Event, error) {
	if !e.End.After(e.Start) {
		return Event{}, fmt.Errorf("конец события должен быть позже начала")
	}

	id := make([]byte, 8)
	if _, err := rand.Read(id); err != nil {
		return Event{}, err
	}
	e.ID = hex.EncodeToString(id)

	if _, err := c.db.ExecContext(ctx, `INSERT INTO events (id, title, start_unix, end_unix, description)
		VALUES (?, ?, ?, ?, ?)`, e.ID, e.Title, e.Start.Unix(), e.End.Unix(), e.Description); err != nil {
		return Event{}, err
	}

	e.Start = e.Start.In(c.loc)
	e.End = e.End.In(c.loc)
	return e, nil
}

func (c *SQLiteCalendar) DeleteEvent(ctx context.Context, id string) error {
	res, err := c.db.ExecContext(ctx, `DELETE FROM events WHERE id = ? AND owner_id IS NULL`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrEventNotFound
	}
	return nil
}

// --- Owner-scoped operations (strict owner_id isolation, never touch owner_id IS NULL) ---

const scopedEventColumns = `id, owner_id, title, start_unix, end_unix, description, free, external_id, source, source_ref, timezone, revision`

func (c *SQLiteCalendar) effectiveLoc(loc *time.Location) *time.Location {
	if loc != nil {
		return loc
	}
	if c.loc != nil {
		return c.loc
	}
	return time.UTC
}

func scanScopedEvent(row interface{ Scan(...any) error }, loc *time.Location) (Event, error) {
	var e Event
	var start, end int64
	var freeInt int
	err := row.Scan(
		&e.ID, &e.OwnerID, &e.Title, &start, &end, &e.Description,
		&freeInt, &e.ExternalID, &e.Source, &e.SourceRef, &e.Timezone, &e.Revision,
	)
	if err != nil {
		return Event{}, err
	}
	e.Free = freeInt != 0
	e.Start = time.Unix(start, 0).In(loc)
	e.End = time.Unix(end, 0).In(loc)
	if e.Timezone == "" {
		e.Timezone = loc.String()
	}
	return e, nil
}

func validateEventFields(title, description string, start, end time.Time) error {
	title = strings.TrimSpace(title)
	if title == "" {
		return fmt.Errorf("%w: title is required", ErrInvalidEvent)
	}
	if utf8.RuneCountInString(title) > maxTitleRunes {
		return fmt.Errorf("%w: title exceeds %d characters", ErrInvalidEvent, maxTitleRunes)
	}
	if utf8.RuneCountInString(description) > maxDescriptionRunes {
		return fmt.Errorf("%w: description exceeds %d characters", ErrInvalidEvent, maxDescriptionRunes)
	}
	if !end.After(start) {
		return fmt.Errorf("%w: end must be after start", ErrInvalidEvent)
	}
	if end.Sub(start) > maxEventDuration {
		return fmt.Errorf("%w: event duration exceeds 31 days", ErrInvalidEvent)
	}
	return nil
}

func (c *SQLiteCalendar) ListOwnerEvents(ctx context.Context, ownerID int64, from, to time.Time, loc *time.Location) ([]Event, error) {
	if ownerID <= 0 {
		return nil, ErrInvalidOwner
	}
	if !to.After(from) {
		return nil, fmt.Errorf("%w: to must be after from", ErrInvalidEvent)
	}
	viewLoc := c.effectiveLoc(loc)
	rows, err := c.db.QueryContext(ctx, `SELECT `+scopedEventColumns+`
		FROM events
		WHERE owner_id = ? AND start_unix < ? AND end_unix > ?
		ORDER BY start_unix ASC, id ASC`, ownerID, to.Unix(), from.Unix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	events := []Event{}
	for rows.Next() {
		ev, err := scanScopedEvent(rows, viewLoc)
		if err != nil {
			return nil, err
		}
		events = append(events, ev)
	}
	return events, rows.Err()
}

func (c *SQLiteCalendar) GetOwnerEvent(ctx context.Context, ownerID int64, id string, loc *time.Location) (Event, error) {
	if ownerID <= 0 {
		return Event{}, ErrInvalidOwner
	}
	id = strings.TrimSpace(id)
	if id == "" {
		return Event{}, ErrEventNotFound
	}
	viewLoc := c.effectiveLoc(loc)
	ev, err := scanScopedEvent(c.db.QueryRowContext(ctx, `SELECT `+scopedEventColumns+`
		FROM events WHERE owner_id = ? AND id = ?`, ownerID, id), viewLoc)
	if errors.Is(err, sql.ErrNoRows) {
		return Event{}, ErrEventNotFound
	}
	return ev, err
}

func (c *SQLiteCalendar) SearchOwnerEvents(ctx context.Context, ownerID int64, query string, from, to *time.Time, loc *time.Location) ([]Event, error) {
	if ownerID <= 0 {
		return nil, ErrInvalidOwner
	}
	q := strings.TrimSpace(query)
	if utf8.RuneCountInString(q) > 256 {
		return nil, fmt.Errorf("%w: query too long", ErrInvalidEvent)
	}
	viewLoc := c.effectiveLoc(loc)
	var args []any
	sb := strings.Builder{}
	sb.WriteString(`SELECT ` + scopedEventColumns + ` FROM events WHERE owner_id = ?`)
	args = append(args, ownerID)
	if from != nil {
		sb.WriteString(` AND end_unix > ?`)
		args = append(args, from.Unix())
	}
	if to != nil {
		sb.WriteString(` AND start_unix < ?`)
		args = append(args, to.Unix())
	}
	sb.WriteString(` ORDER BY start_unix ASC, id ASC`)

	rows, err := c.db.QueryContext(ctx, sb.String(), args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	qLower := strings.ToLower(q)
	events := []Event{}
	for rows.Next() {
		ev, err := scanScopedEvent(rows, viewLoc)
		if err != nil {
			return nil, err
		}
		// SQLite's built-in lower() is ASCII-only; perform Unicode case-insensitive match in Go.
		if qLower != "" &&
			!strings.Contains(strings.ToLower(ev.Title), qLower) &&
			!strings.Contains(strings.ToLower(ev.Description), qLower) {
			continue
		}
		events = append(events, ev)
		if len(events) >= 200 {
			break
		}
	}
	return events, rows.Err()
}

func (c *SQLiteCalendar) CheckOwnerConflicts(ctx context.Context, ownerID int64, start, end time.Time, excludeID string, loc *time.Location) ([]Event, error) {
	if ownerID <= 0 {
		return nil, ErrInvalidOwner
	}
	if !end.After(start) {
		return nil, fmt.Errorf("%w: end must be after start", ErrInvalidEvent)
	}
	viewLoc := c.effectiveLoc(loc)
	return queryTxConflicts(ctx, c.db, ownerID, start, end, excludeID, viewLoc)
}

type queryable interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

func queryTxConflicts(ctx context.Context, q queryable, ownerID int64, start, end time.Time, excludeID string, loc *time.Location) ([]Event, error) {
	rows, err := q.QueryContext(ctx, `SELECT `+scopedEventColumns+`
		FROM events
		WHERE owner_id = ? AND free = 0 AND start_unix < ? AND end_unix > ? AND (? = '' OR id <> ?)
		ORDER BY start_unix ASC, id ASC`, ownerID, end.Unix(), start.Unix(), excludeID, excludeID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	conflicts := []Event{}
	for rows.Next() {
		ev, err := scanScopedEvent(rows, loc)
		if err != nil {
			return nil, err
		}
		conflicts = append(conflicts, ev)
	}
	return conflicts, rows.Err()
}

type storedIdempotencyPayload struct {
	Event     Event   `json:"event"`
	Conflicts []Event `json:"conflicts"`
}

func createRequestDigest(e Event) string {
	canon, _ := json.Marshal(struct {
		Title       string `json:"title"`
		StartUnix   int64  `json:"start_unix"`
		EndUnix     int64  `json:"end_unix"`
		Description string `json:"description"`
		Free        bool   `json:"free"`
		ExternalID  string `json:"external_id"`
		Source      string `json:"source"`
		SourceRef   string `json:"source_ref"`
	}{
		Title:       strings.TrimSpace(e.Title),
		StartUnix:   e.Start.Unix(),
		EndUnix:     e.End.Unix(),
		Description: e.Description,
		Free:        e.Free,
		ExternalID:  strings.TrimSpace(e.ExternalID),
		Source:      strings.TrimSpace(e.Source),
		SourceRef:   strings.TrimSpace(e.SourceRef),
	})
	sum := sha256.Sum256(canon)
	return hex.EncodeToString(sum[:])
}

func (c *SQLiteCalendar) CreateOwnerEvent(ctx context.Context, ownerID int64, e Event, idempotencyKey string, rejectOnConflict bool, loc *time.Location) (Event, []Event, error) {
	if ownerID <= 0 {
		return Event{}, nil, ErrInvalidOwner
	}
	e.Title = strings.TrimSpace(e.Title)
	e.ExternalID = strings.TrimSpace(e.ExternalID)
	e.Source = strings.TrimSpace(e.Source)
	if e.Source == "" {
		e.Source = "local"
	}
	e.SourceRef = strings.TrimSpace(e.SourceRef)
	idempotencyKey = strings.TrimSpace(idempotencyKey)
	if err := validateEventFields(e.Title, e.Description, e.Start, e.End); err != nil {
		return Event{}, nil, err
	}
	viewLoc := c.effectiveLoc(loc)
	if e.Timezone == "" {
		e.Timezone = viewLoc.String()
	}

	tx, err := c.db.BeginTx(ctx, nil)
	if err != nil {
		return Event{}, nil, err
	}
	defer tx.Rollback()

	digest := createRequestDigest(e)
	if idempotencyKey != "" {
		var savedHash, savedEventID, savedJSON string
		err = tx.QueryRowContext(ctx, `SELECT request_hash, event_id, response_json
			FROM calendar_idempotency WHERE owner_id = ? AND idempotency_key = ?`,
			ownerID, idempotencyKey).Scan(&savedHash, &savedEventID, &savedJSON)
		if err == nil {
			if savedHash != digest {
				return Event{}, nil, ErrIdempotencyConflict
			}
			// Always return the live owner-scoped event so retries after updates never
			// return stale metadata and deleted events never resurrect as ghosts.
			live, liveErr := scanScopedEvent(tx.QueryRowContext(ctx, `SELECT `+scopedEventColumns+`
				FROM events WHERE owner_id = ? AND id = ?`, ownerID, savedEventID), viewLoc)
			if liveErr == nil {
				var saved storedIdempotencyPayload
				if json.Unmarshal([]byte(savedJSON), &saved) == nil {
					for i := range saved.Conflicts {
						saved.Conflicts[i].Start = saved.Conflicts[i].Start.In(viewLoc)
						saved.Conflicts[i].End = saved.Conflicts[i].End.In(viewLoc)
					}
					return live, saved.Conflicts, nil
				}
				return live, []Event{}, nil
			}
			if !errors.Is(liveErr, sql.ErrNoRows) {
				return Event{}, nil, liveErr
			}
			// Referenced event was deleted; purge stale idempotency record before proceeding.
			if _, delErr := tx.ExecContext(ctx, `DELETE FROM calendar_idempotency
				WHERE owner_id = ? AND idempotency_key = ?`, ownerID, idempotencyKey); delErr != nil {
				return Event{}, nil, delErr
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			return Event{}, nil, err
		}
	}

	conflicts, err := queryTxConflicts(ctx, tx, ownerID, e.Start, e.End, "", viewLoc)
	if err != nil {
		return Event{}, nil, err
	}
	if rejectOnConflict && !e.Free && len(conflicts) > 0 {
		return Event{}, conflicts, ErrCalendarConflict{Conflicts: conflicts}
	}

	raw := make([]byte, 12)
	if _, err := rand.Read(raw); err != nil {
		return Event{}, nil, err
	}
	e.ID = hex.EncodeToString(raw)
	e.OwnerID = ownerID
	e.Revision = 1
	freeInt := 0
	if e.Free {
		freeInt = 1
	}

	if _, err := tx.ExecContext(ctx, `INSERT INTO events(
		id, owner_id, title, start_unix, end_unix, description, external_id, source, source_ref, free, timezone, revision, created_at, updated_at)
		VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, unixepoch(), unixepoch())`,
		e.ID, ownerID, e.Title, e.Start.Unix(), e.End.Unix(), e.Description, e.ExternalID, e.Source, e.SourceRef, freeInt, e.Timezone); err != nil {
		if strings.Contains(err.Error(), "UNIQUE") && e.ExternalID != "" {
			return Event{}, nil, ErrDuplicateExternalID
		}
		return Event{}, nil, err
	}

	e.Start = e.Start.In(viewLoc)
	e.End = e.End.In(viewLoc)

	if idempotencyKey != "" {
		encoded, err := json.Marshal(storedIdempotencyPayload{Event: e, Conflicts: conflicts})
		if err != nil {
			return Event{}, nil, err
		}
		if _, err := tx.ExecContext(ctx, `INSERT INTO calendar_idempotency(owner_id, idempotency_key, request_hash, event_id, response_json)
			VALUES(?, ?, ?, ?, ?)`, ownerID, idempotencyKey, digest, e.ID, string(encoded)); err != nil {
			return Event{}, nil, err
		}
	}

	if err := tx.Commit(); err != nil {
		return Event{}, nil, err
	}
	return e, conflicts, nil
}

func (c *SQLiteCalendar) UpdateOwnerEvent(ctx context.Context, ownerID int64, id string, patch EventPatch, loc *time.Location) (Event, []Event, error) {
	if ownerID <= 0 {
		return Event{}, nil, ErrInvalidOwner
	}
	id = strings.TrimSpace(id)
	if id == "" {
		return Event{}, nil, ErrEventNotFound
	}
	viewLoc := c.effectiveLoc(loc)

	tx, err := c.db.BeginTx(ctx, nil)
	if err != nil {
		return Event{}, nil, err
	}
	defer tx.Rollback()

	cur, err := scanScopedEvent(tx.QueryRowContext(ctx, `SELECT `+scopedEventColumns+`
		FROM events WHERE owner_id = ? AND id = ?`, ownerID, id), viewLoc)
	if errors.Is(err, sql.ErrNoRows) {
		return Event{}, nil, ErrEventNotFound
	}
	if err != nil {
		return Event{}, nil, err
	}
	if patch.ExpectedRevision != nil && *patch.ExpectedRevision != cur.Revision {
		return Event{}, nil, ErrStaleRevision
	}

	if patch.Title != nil {
		cur.Title = strings.TrimSpace(*patch.Title)
	}
	if patch.Description != nil {
		cur.Description = *patch.Description
	}
	if patch.Start != nil {
		cur.Start = *patch.Start
	}
	if patch.End != nil {
		cur.End = *patch.End
	}
	if patch.Free != nil {
		cur.Free = *patch.Free
	}
	if patch.Timezone != nil && strings.TrimSpace(*patch.Timezone) != "" {
		cur.Timezone = strings.TrimSpace(*patch.Timezone)
	}
	if err := validateEventFields(cur.Title, cur.Description, cur.Start, cur.End); err != nil {
		return Event{}, nil, err
	}

	conflicts, err := queryTxConflicts(ctx, tx, ownerID, cur.Start, cur.End, cur.ID, viewLoc)
	if err != nil {
		return Event{}, nil, err
	}
	if patch.RejectOnConflict && !cur.Free && len(conflicts) > 0 {
		return Event{}, conflicts, ErrCalendarConflict{Conflicts: conflicts}
	}

	freeInt := 0
	if cur.Free {
		freeInt = 1
	}
	res, err := tx.ExecContext(ctx, `UPDATE events
		SET title = ?, start_unix = ?, end_unix = ?, description = ?, free = ?, timezone = ?,
		    revision = revision + 1, updated_at = unixepoch()
		WHERE owner_id = ? AND id = ? AND revision = ?`,
		cur.Title, cur.Start.Unix(), cur.End.Unix(), cur.Description, freeInt, cur.Timezone,
		ownerID, cur.ID, cur.Revision)
	if err != nil {
		return Event{}, nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return Event{}, nil, ErrStaleRevision
	}

	updated, err := scanScopedEvent(tx.QueryRowContext(ctx, `SELECT `+scopedEventColumns+`
		FROM events WHERE owner_id = ? AND id = ?`, ownerID, cur.ID), viewLoc)
	if err != nil {
		return Event{}, nil, err
	}
	if err := tx.Commit(); err != nil {
		return Event{}, nil, err
	}
	return updated, conflicts, nil
}

func (c *SQLiteCalendar) DeleteOwnerEvent(ctx context.Context, ownerID int64, id string) error {
	if ownerID <= 0 {
		return ErrInvalidOwner
	}
	id = strings.TrimSpace(id)
	if id == "" {
		return ErrEventNotFound
	}
	tx, err := c.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(ctx, `DELETE FROM events WHERE owner_id = ? AND id = ?`, ownerID, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return ErrEventNotFound
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM calendar_idempotency WHERE owner_id = ? AND event_id = ?`, ownerID, id); err != nil {
		return err
	}
	return tx.Commit()
}
