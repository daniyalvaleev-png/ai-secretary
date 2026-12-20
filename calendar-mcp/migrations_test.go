package main

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func oldCalendarFixture(t *testing.T, path string, collidingIndex bool) {
	t.Helper()
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	for _, q := range []string{
		`CREATE TABLE events(id TEXT PRIMARY KEY, title TEXT NOT NULL, start_unix INTEGER NOT NULL,
    end_unix INTEGER NOT NULL, description TEXT NOT NULL DEFAULT '')`,
		`INSERT INTO events VALUES('historic','old event',100,200,'fixture')`,
	} {
		if _, err = db.Exec(q); err != nil {
			t.Fatal(err)
		}
	}
	if collidingIndex {
		if _, err = db.Exec(`CREATE INDEX events_owner_interval ON events(start_unix)`); err != nil {
			t.Fatal(err)
		}
	}
}

func TestCalendarMigrationKeepsHistoryUnassignedAndIsRepeatable(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "restored copy #1.db")
	oldCalendarFixture(t, path, false)
	for range 2 {
		cal, err := NewSQLiteCalendar(path, time.UTC)
		if err != nil {
			t.Fatal(err)
		}
		events, err := cal.ListEvents(ctx, time.Unix(0, 0), time.Unix(300, 0))
		if err != nil || len(events) != 1 || events[0].Title != "old event" {
			t.Fatal("legacy event was changed", events, err)
		}
		var owner sql.NullInt64
		var version int
		if err = cal.db.QueryRow(`SELECT owner_id FROM events WHERE id='historic'`).Scan(&owner); err != nil || owner.Valid {
			t.Fatal("historical event was assigned", owner, err)
		}
		if err = cal.db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != calendarSchemaVersion {
			t.Fatal("schema version", version, err)
		}
		var marker int
		if err = cal.db.QueryRow("PRAGMA application_id").Scan(&marker); err != nil || marker != calendarApplicationID {
			t.Fatal("application id", marker, err)
		}
		if err = cal.Close(); err != nil {
			t.Fatal(err)
		}
	}
	cal, err := NewSQLiteCalendar(path, time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	defer cal.Close()
	if _, err = cal.db.Exec(`INSERT INTO events(id,title,start_unix,end_unix,description,owner_id) VALUES('scoped','private to owner',110,160,'fixture',17)`); err != nil {
		t.Fatal(err)
	}
	if _, err = cal.db.Exec(`INSERT INTO events(id,title,start_unix,end_unix,description,owner_id) VALUES('invalid','invalid owner',110,160,'fixture',0)`); err == nil {
		t.Fatal("accepted invalid owner")
	}
	events, err := cal.ListEvents(ctx, time.Unix(0, 0), time.Unix(300, 0))
	if err != nil || len(events) != 1 || events[0].ID != "historic" {
		t.Fatal("legacy endpoint leaked a scoped event", events, err)
	}
	if err = cal.DeleteEvent(ctx, "scoped"); !errors.Is(err, ErrEventNotFound) {
		t.Fatal("legacy endpoint changed scoped row", err)
	}
	var check string
	if err = cal.db.QueryRow("PRAGMA integrity_check").Scan(&check); err != nil || check != "ok" {
		t.Fatal(check, err)
	}
}

func TestCalendarMigrationRollbackAndUnsupportedVersion(t *testing.T) {
	ctx := context.Background()
	path := filepath.Join(t.TempDir(), "calendar.db")
	oldCalendarFixture(t, path, true)
	if db, err := openCalendarDatabase(ctx, path, true); err == nil {
		db.Close()
		t.Fatal("expected index collision")
	}
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	var version, columns int
	if err = raw.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 0 {
		t.Fatal(version, err)
	}
	if err = raw.QueryRow("PRAGMA application_id").Scan(&version); err != nil || version != 0 {
		t.Fatal(version, err)
	}
	if err = raw.QueryRow(`SELECT count(*) FROM pragma_table_info('events') WHERE name='owner_id'`).Scan(&columns); err != nil || columns != 0 {
		t.Fatal(columns, err)
	}
	if _, err = raw.Exec("DROP INDEX events_owner_interval"); err != nil {
		t.Fatal(err)
	}
	upgraded, err := openCalendarDatabase(ctx, path, true)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = upgraded.Exec("PRAGMA user_version=99"); err != nil {
		t.Fatal(err)
	}
	if err = upgraded.Close(); err != nil {
		t.Fatal(err)
	}
	if db, err := openCalendarDatabase(ctx, path, true); err == nil {
		db.Close()
		t.Fatal("accepted newer calendar schema")
	} else if !strings.Contains(err.Error(), "unsupported calendar schema version 99") {
		t.Fatal(err)
	}
}

func TestCalendarMigrationRejectsGatewayFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "secretary.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	if _, err = raw.Exec("CREATE TABLE emails(uid INTEGER PRIMARY KEY)"); err != nil {
		t.Fatal(err)
	}
	if db, err := openCalendarDatabase(context.Background(), path, true); err == nil {
		db.Close()
		t.Fatal("calendar migrated a gateway file")
	}
	var tables int
	if err = raw.QueryRow("SELECT count(*) FROM sqlite_schema WHERE name='events'").Scan(&tables); err != nil || tables != 0 {
		t.Fatal(tables, err)
	}
}
