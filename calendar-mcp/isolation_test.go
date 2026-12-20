package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func startScopedTestServer(t *testing.T, cal *SQLiteCalendar, auth *ServiceAuthenticator) *httptest.Server {
	t.Helper()
	server := newMCPServer(cal, time.UTC)
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless:    true,
		JSONResponse: true,
	})
	srv := httptest.NewServer(auth.Middleware(handler))
	t.Cleanup(srv.Close)
	return srv
}

func connectMCP(t *testing.T, endpoint string, tr signedTransport) *mcp.ClientSession {
	t.Helper()
	client := mcp.NewClient(&mcp.Implementation{Name: "test-client", Version: "v0.3.4"}, nil)
	session, err := client.Connect(context.Background(), &mcp.StreamableClientTransport{
		Endpoint:   endpoint,
		HTTPClient: &http.Client{Transport: tr},
		MaxRetries: -1,
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = session.Close() })
	return session
}

func callMCPTool(t *testing.T, session *mcp.ClientSession, name string, args map[string]any) (map[string]any, bool) {
	t.Helper()
	res, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		t.Fatalf("%s: %v", name, err)
	}
	text := res.Content[0].(*mcp.TextContent).Text
	var out map[string]any
	_ = json.Unmarshal([]byte(text), &out)
	return out, res.IsError
}

func TestCalendarTwoOwnersIsolationAndMatchingExternalIDs(t *testing.T) {
	cal, _ := newTestCalendar(t)
	auth := &ServiceAuthenticator{CoreKey: "cal-test-key", DefaultLoc: time.UTC, Nonces: cal.NonceStore()}
	srv := startScopedTestServer(t, cal, auth)

	ownerA := connectMCP(t, srv.URL, signedTransport{
		key: "cal-test-key", ownerID: 1, scopes: []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
		timezone: "Asia/Tokyo", language: "en",
	})
	ownerB := connectMCP(t, srv.URL, signedTransport{
		key: "cal-test-key", ownerID: 2, scopes: []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
		timezone: "America/New_York", language: "ru",
	})

	// Both owners create events with the SAME external_id — allowed across owners.
	resA, isErr := callMCPTool(t, ownerA, "create_event", map[string]any{
		"title":       "Owner A Private Strategy",
		"start":       "2026-10-28 15:00",
		"end":         "2026-10-28 16:00",
		"external_id": "shared-ext-42",
		"description": "secret-alpha",
	})
	if isErr {
		t.Fatalf("owner A create failed: %v", resA)
	}
	evA := resA["event"].(map[string]any)
	idA := evA["id"].(string)
	if evA["weekday"] != "Wednesday" || evA["timezone"] != "Asia/Tokyo" {
		t.Fatalf("owner A localization/tz wrong: %v", evA)
	}

	resB, isErr := callMCPTool(t, ownerB, "create_event", map[string]any{
		"title":       "Owner B Private Sync",
		"start":       "2026-10-28 15:00",
		"end":         "2026-10-28 16:00",
		"external_id": "shared-ext-42",
		"description": "secret-beta",
	})
	if isErr {
		t.Fatalf("owner B create with matching external_id failed: %v", resB)
	}
	evB := resB["event"].(map[string]any)
	idB := evB["id"].(string)
	if idA == idB || evB["weekday"] != "среда" || evB["timezone"] != "America/New_York" {
		t.Fatalf("owner B event invalid: %v", evB)
	}

	// Same owner reusing the same external_id must be rejected.
	dup, isErr := callMCPTool(t, ownerA, "create_event", map[string]any{
		"title":       "Duplicate external",
		"start":       "2026-10-28 17:00",
		"end":         "2026-10-28 18:00",
		"external_id": "shared-ext-42",
	})
	if !isErr || dup["code"] != "duplicate_external_id" {
		t.Fatalf("expected duplicate_external_id, got isErr=%v %v", isErr, dup)
	}

	// Cross-owner read, search, get, update, delete must all fail or return zero foreign rows.
	listA, isErr := callMCPTool(t, ownerA, "list_events", map[string]any{"from": "2026-10-27", "to": "2026-10-30"})
	if isErr || len(listA["events"].([]any)) != 1 || listA["events"].([]any)[0].(map[string]any)["id"] != idA {
		t.Fatalf("owner A list leaked foreign events: %v", listA)
	}
	searchA, isErr := callMCPTool(t, ownerA, "search_events", map[string]any{"q": "secret-beta"})
	if isErr || len(searchA["events"].([]any)) != 0 {
		t.Fatalf("owner A search leaked foreign event: %v", searchA)
	}
	getForeign, isErr := callMCPTool(t, ownerA, "get_event", map[string]any{"id": idB})
	if !isErr || getForeign["code"] != "not_found" {
		t.Fatalf("owner A read foreign event: %v", getForeign)
	}
	updForeign, isErr := callMCPTool(t, ownerA, "update_event", map[string]any{"id": idB, "title": "Hacked"})
	if !isErr || updForeign["code"] != "not_found" {
		t.Fatalf("owner A updated foreign event: %v", updForeign)
	}
	delForeign, isErr := callMCPTool(t, ownerA, "delete_event", map[string]any{"id": idB})
	if !isErr || delForeign["code"] != "not_found" {
		t.Fatalf("owner A deleted foreign event: %v", delForeign)
	}

	// Owner B's event remains intact and updatable by Owner B.
	updB, isErr := callMCPTool(t, ownerB, "update_event", map[string]any{"id": idB, "title": "Owner B Updated", "expected_revision": 1})
	if isErr || updB["event"].(map[string]any)["title"] != "Owner B Updated" {
		t.Fatalf("owner B own update failed: %v", updB)
	}
	// Stale revision rejected.
	stale, isErr := callMCPTool(t, ownerB, "update_event", map[string]any{"id": idB, "title": "Stale", "expected_revision": 1})
	if !isErr || stale["code"] != "stale_revision" {
		t.Fatalf("expected stale_revision, got %v", stale)
	}
}

func TestCalendarInterServiceAuthScopesReplayAndOwnerSpoofing(t *testing.T) {
	cal, _ := newTestCalendar(t)
	now := time.Unix(1766230000, 0)
	revoked := map[string]bool{}
	auth := &ServiceAuthenticator{
		CoreKey:      "core-secret-key",
		AgentROKey:   "agent-ro-key",
		DefaultLoc:   time.UTC,
		Nonces:       cal.NonceStore(),
		Now:          func() time.Time { return now },
		RevokedToken: func(sid string) bool { return revoked[sid] },
	}
	srv := startScopedTestServer(t, cal, auth)

	signRaw := func(key, issuer string, ownerID int64, scopes []string, iat, exp int64, nonce, sid, path string, body []byte) *http.Response {
		sum := sha256.Sum256(body)
		hdr, err := signServiceClaims(key, ServiceClaims{
			Version:    1,
			Issuer:     issuer,
			OwnerID:    ownerID,
			Scopes:     scopes,
			IssuedAt:   iat,
			ExpiresAt:  exp,
			Nonce:      nonce,
			SessionRef: sid,
			Timezone:   "UTC",
			Language:   "en",
			Method:     http.MethodPost,
			Path:       canonicalRequestPath(path),
			BodySHA256: hex.EncodeToString(sum[:]),
		})
		if err != nil {
			t.Fatal(err)
		}
		req, _ := http.NewRequest(http.MethodPost, srv.URL+path, bytes.NewReader(body))
		req.Header.Set("Authorization", hdr)
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		return resp
	}

	nonce := func() string {
		b := make([]byte, 16)
		_, _ = rand.Read(b)
		return hex.EncodeToString(b)
	}

	// 1. Wrong key -> 401
	if r := signRaw("wrong-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, nonce(), "", "/", []byte(`{}`)); r.StatusCode != 401 {
		t.Fatalf("wrong key got %d", r.StatusCode)
	}
	// 2. Expired token -> 401
	if r := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix()-60, now.Unix()-1, nonce(), "", "/", []byte(`{}`)); r.StatusCode != 401 {
		t.Fatalf("expired token got %d", r.StatusCode)
	}
	// 3. Agent attempting write scope privilege escalation -> 403
	if r := signRaw("agent-ro-key", "agent", 1, []string{ScopeCalendarWrite}, now.Unix(), now.Unix()+30, nonce(), "", "/", []byte(`{}`)); r.StatusCode != 403 {
		t.Fatalf("agent write escalation got %d", r.StatusCode)
	}
	// 4. Client owner_id spoofing via query, header, or tool arguments -> 400
	if r := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, nonce(), "", "/?owner_id=2", []byte(`{}`)); r.StatusCode != 400 {
		t.Fatalf("query owner_id spoofing got %d", r.StatusCode)
	}
	bodySpoof := []byte(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_events","arguments":{"owner_id":2,"from":"2026-10-28","to":"2026-10-29"}}}`)
	if r := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, nonce(), "", "/", bodySpoof); r.StatusCode != 400 {
		t.Fatalf("body owner_id spoofing got %d", r.StatusCode)
	}
	// 5. Replay protection: reusing the exact same signed nonce is rejected with 401.
	reusedNonce := nonce()
	reqBody := []byte(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}`)
	r1 := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, reusedNonce, "sid-1", "/", reqBody)
	r1.Body.Close()
	if r1.StatusCode == 401 {
		t.Fatalf("first signed request rejected unexpectedly: %d", r1.StatusCode)
	}
	r2 := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, reusedNonce, "sid-1", "/", reqBody)
	r2.Body.Close()
	if r2.StatusCode != 401 {
		t.Fatalf("replayed signed request was not rejected: %d", r2.StatusCode)
	}
	// 6. Revoked session ref -> 401
	revoked["sid-revoked"] = true
	if r := signRaw("core-secret-key", "core", 1, []string{ScopeCalendarRead}, now.Unix(), now.Unix()+30, nonce(), "sid-revoked", "/", reqBody); r.StatusCode != 401 {
		t.Fatalf("revoked session ref got %d", r.StatusCode)
	}
	// 7. Read-only Core token attempting create_event / delete_event -> forbidden_scope tool error.
	roSession := connectMCP(t, srv.URL, signedTransport{
		key: "core-secret-key", ownerID: 1, scopes: []string{ScopeCalendarRead},
		timezone: "UTC", language: "en", now: func() time.Time { return now },
	})
	if res, isErr := callMCPTool(t, roSession, "create_event", map[string]any{"title": "Illegal", "start": "2026-10-28 10:00"}); !isErr || res["code"] != "forbidden_scope" {
		t.Fatalf("read-only scope created event: %v", res)
	}
	if res, isErr := callMCPTool(t, roSession, "delete_event", map[string]any{"id": "any"}); !isErr || res["code"] != "forbidden_scope" {
		t.Fatalf("read-only scope deleted event: %v", res)
	}
}

func TestCalendarDSTGapsFoldsMidnightAndIdempotency(t *testing.T) {
	cal, _ := newTestCalendar(t)
	auth := &ServiceAuthenticator{CoreKey: "k", DefaultLoc: time.UTC, Nonces: cal.NonceStore()}
	srv := startScopedTestServer(t, cal, auth)

	ny := connectMCP(t, srv.URL, signedTransport{
		key: "k", ownerID: 1, scopes: []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
		timezone: "America/New_York", language: "en",
	})

	// 1. Nonexistent local time (spring forward gap: 2026-03-08 02:30 in America/New_York) -> rejected!
	if res, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Spring Gap", "start": "2026-03-08 02:30", "duration_minutes": 30,
	}); !isErr || res["code"] != "nonexistent_local_time" {
		t.Fatalf("expected nonexistent_local_time, got isErr=%v %v", isErr, res)
	}

	// 2. Ambiguous local time (fall back fold: 2026-11-01 01:30 in America/New_York) -> naive rejected!
	if res, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Fall Fold Naive", "start": "2026-11-01 01:30", "duration_minutes": 30,
	}); !isErr || res["code"] != "ambiguous_local_time" {
		t.Fatalf("expected ambiguous_local_time, got isErr=%v %v", isErr, res)
	}

	// 3. Explicit RFC3339 offsets during fall-back fold are BOTH accepted as distinct instants 1 hour apart.
	firstFold, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Before Fallback", "start": "2026-11-01T01:30:00-04:00", "end": "2026-11-01T01:55:00-04:00",
		"reject_on_conflict": true,
	})
	if isErr {
		t.Fatalf("first fold RFC3339 failed: %v", firstFold)
	}
	secondFold, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "After Fallback", "start": "2026-11-01T01:30:00-05:00", "end": "2026-11-01T01:55:00-05:00",
		"reject_on_conflict": true,
	})
	if isErr || len(secondFold["conflicts"].([]any)) != 0 {
		t.Fatalf("second fold RFC3339 should not conflict with first: isErr=%v %v", isErr, secondFold)
	}

	// 4. Midnight crossover: 23:30 -> 01:00 next day appears in BOTH days' listings.
	overnight, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Overnight Deploy", "start": "2026-10-28 23:30", "end": "2026-10-29 01:00",
		"idempotency_key": "idem-overnight-1", "reject_on_conflict": true,
	})
	if isErr {
		t.Fatalf("overnight failed: %v", overnight)
	}
	day1, _ := callMCPTool(t, ny, "list_events", map[string]any{"from": "2026-10-28", "to": "2026-10-28"})
	day2, _ := callMCPTool(t, ny, "list_events", map[string]any{"from": "2026-10-29", "to": "2026-10-29"})
	if len(day1["events"].([]any)) != 1 || len(day2["events"].([]any)) != 1 {
		t.Fatalf("overnight event missing from day1 or day2: day1=%v day2=%v", day1, day2)
	}

	// 5. Idempotency: repeating with same key + same payload returns original event without creating duplicate.
	repeat, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Overnight Deploy", "start": "2026-10-28 23:30", "end": "2026-10-29 01:00",
		"idempotency_key": "idem-overnight-1", "reject_on_conflict": true,
	})
	if isErr || repeat["event"].(map[string]any)["id"] != overnight["event"].(map[string]any)["id"] {
		t.Fatalf("idempotent retry mismatch: isErr=%v %v", isErr, repeat)
	}
	// Reusing same idempotency_key with different payload -> idempotency_conflict.
	conflictKey, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Different Event", "start": "2026-10-28 23:30", "end": "2026-10-29 01:00",
		"idempotency_key": "idem-overnight-1",
	})
	if !isErr || conflictKey["code"] != "idempotency_conflict" {
		t.Fatalf("expected idempotency_conflict, got %v", conflictKey)
	}

	// 6. Conflict rejection: overlapping event with reject_on_conflict=true creates ZERO events.
	conf, isErr := callMCPTool(t, ny, "create_event", map[string]any{
		"title": "Overlap", "start": "2026-10-29 00:15", "end": "2026-10-29 00:45", "reject_on_conflict": true,
	})
	if !isErr || conf["code"] != "calendar_conflict" || len(conf["conflicts"].([]any)) != 1 {
		t.Fatalf("expected calendar_conflict, got isErr=%v %v", isErr, conf)
	}
	day2After, _ := callMCPTool(t, ny, "list_events", map[string]any{"from": "2026-10-29", "to": "2026-10-29"})
	if len(day2After["events"].([]any)) != 1 {
		t.Fatalf("rejected conflicting event was persisted: %v", day2After)
	}

	// 7. Spring-forward 23-hour day free slots calculation (00:00 to 24:00 = 23h in NY).
	slots, isErr := callMCPTool(t, ny, "find_free_slots", map[string]any{
		"date": "2026-03-08", "work_start_hour": 0, "work_end_hour": 24, "duration_minutes": 60,
	})
	if isErr || len(slots["slots"].([]any)) != 1 {
		t.Fatalf("spring forward free slots failed: %v", slots)
	}
	s0 := slots["slots"].([]any)[0].(map[string]any)
	st, _ := time.Parse(time.RFC3339, s0["start_rfc3339"].(string))
	en, _ := time.Parse(time.RFC3339, s0["end_rfc3339"].(string))
	if en.Sub(st) != 23*time.Hour {
		t.Fatalf("expected 23h DST spring day, got %v", en.Sub(st))
	}
}

func TestCalendarLegacyAdoptionAndV2MigrationRollback(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "cal-v1.db")
	oldCalendarFixture(t, path, false)

	// Migrate to v1 only first, simulate v2 collision rollback, then upgrade cleanly to v2.
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	raw.SetMaxOpenConns(1)
	if err := migrateCalendarTo(ctx, raw, 1); err != nil {
		t.Fatal(err)
	}
	if _, err := raw.Exec(`CREATE TABLE calendar_legacy_adoptions(x INTEGER)`); err != nil {
		t.Fatal(err)
	}
	if err := migrateCalendarTo(ctx, raw, 2); err == nil {
		t.Fatal("v2 migration should have failed on colliding table")
	}
	var ver int
	if err := raw.QueryRow(`PRAGMA user_version`).Scan(&ver); err != nil || ver != 1 {
		t.Fatalf("v2 rollback failed: version=%d err=%v", ver, err)
	}
	if _, err := raw.Exec(`DROP TABLE calendar_legacy_adoptions`); err != nil {
		t.Fatal(err)
	}
	if err := raw.Close(); err != nil {
		t.Fatal(err)
	}

	cal, err := NewSQLiteCalendar(path, time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	defer cal.Close()

	// Unassigned historical event is NEVER visible to owner 1 automatically.
	events, err := cal.ListOwnerEvents(ctx, 1, time.Unix(0, 0), time.Unix(500, 0), time.UTC)
	if err != nil || len(events) != 0 {
		t.Fatalf("historical event leaked automatically to owner 1: %v %v", events, err)
	}

	// Reject unconfirmed or evidenceless adoption manifests.
	for _, bad := range []calendarAdoptionManifest{
		{OwnerID: 1, Evidence: "audit", Confirm: false, EventIDs: []string{"historic"}},
		{OwnerID: 1, Evidence: "", Confirm: true, EventIDs: []string{"historic"}},
		{OwnerID: 0, Evidence: "audit", Confirm: true, EventIDs: []string{"historic"}},
		{OwnerID: 1, Evidence: "audit", Confirm: true, EventIDs: []string{"missing"}},
	} {
		if _, err := adoptLegacyCalendarEvents(ctx, cal.db, bad); err == nil {
			t.Fatalf("unsafe adoption succeeded: %+v", bad)
		}
	}

	// Confirmed adoption copies into owner 1 while preserving original owner_id IS NULL row intact.
	manifest := calendarAdoptionManifest{OwnerID: 1, Evidence: "operator verified 2026-12-20", Confirm: true, EventIDs: []string{"historic"}}
	added, err := adoptLegacyCalendarEvents(ctx, cal.db, manifest)
	if err != nil || added != 1 {
		t.Fatalf("adoption failed: added=%d err=%v", added, err)
	}
	// Repeating for same owner is idempotent.
	if again, err := adoptLegacyCalendarEvents(ctx, cal.db, manifest); err != nil || again != 0 {
		t.Fatalf("repeat adoption failed: again=%d err=%v", again, err)
	}
	// Reassigning to owner 2 is rejected.
	wrongOwner := manifest
	wrongOwner.OwnerID = 2
	if _, err := adoptLegacyCalendarEvents(ctx, cal.db, wrongOwner); err == nil || !strings.Contains(err.Error(), "different owner") {
		t.Fatalf("reassignment to owner 2 should fail: %v", err)
	}

	// Verify original historical row is untouched (owner_id IS NULL).
	var origOwner sql.NullInt64
	var origTitle string
	if err := cal.db.QueryRow(`SELECT owner_id, title FROM events WHERE id='historic'`).Scan(&origOwner, &origTitle); err != nil || origOwner.Valid || origTitle != "old event" {
		t.Fatalf("original historical row was altered: owner=%v title=%q err=%v", origOwner, origTitle, err)
	}

	// Owner 1 now sees the adopted event; Owner 2 still sees 0.
	owner1Events, err := cal.ListOwnerEvents(ctx, 1, time.Unix(0, 0), time.Unix(500, 0), time.UTC)
	if err != nil || len(owner1Events) != 1 || owner1Events[0].Title != "old event" || owner1Events[0].Source != "historical_adopted" {
		t.Fatalf("owner 1 adopted event missing: %v %v", owner1Events, err)
	}
	owner2Events, err := cal.ListOwnerEvents(ctx, 2, time.Unix(0, 0), time.Unix(500, 0), time.UTC)
	if err != nil || len(owner2Events) != 0 {
		t.Fatalf("owner 2 saw owner 1 adopted event: %v", owner2Events)
	}

	// Verify persistence across restart (including consumed nonces).
	ns := cal.NonceStore()
	if fresh, err := ns.Consume(ctx, "persist-nonce-12345678", 1, ScopeCalendarWrite, time.Now().Add(time.Hour).Unix(), time.Now().Unix()); err != nil || !fresh {
		t.Fatalf("nonce consume failed: %v %v", fresh, err)
	}
	if err := cal.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := NewSQLiteCalendar(path, time.UTC)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if fresh, err := reopened.NonceStore().Consume(ctx, "persist-nonce-12345678", 1, ScopeCalendarWrite, time.Now().Add(time.Hour).Unix(), time.Now().Unix()); err != nil || fresh {
		t.Fatalf("replayed nonce accepted after restart: fresh=%v err=%v", fresh, err)
	}
	if list, err := reopened.ListOwnerEvents(ctx, 1, time.Unix(0, 0), time.Unix(500, 0), time.UTC); err != nil || len(list) != 1 {
		t.Fatalf("events did not persist across restart: %v %v", list, err)
	}
	var check string
	if err := reopened.db.QueryRow(`PRAGMA integrity_check`).Scan(&check); err != nil || check != "ok" {
		t.Fatalf("integrity_check: %q %v", check, err)
	}
	var fkErrors int
	if err := reopened.db.QueryRow(`SELECT count(*) FROM pragma_foreign_key_check`).Scan(&fkErrors); err != nil || fkErrors != 0 {
		t.Fatalf("foreign_key_check: %d %v", fkErrors, err)
	}
	_ = errors.New
}
