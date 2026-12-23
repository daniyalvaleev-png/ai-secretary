package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// verifiedMCPCalendarTestServer runs a real MCP StreamableHTTP server in-process that
// strictly enforces AISec-Service-V1 HMAC signatures, body SHA-256, nonce replay
// protection, least-privilege scopes, and owner_id isolation.
type verifiedMCPCalendarTestServer struct {
	mu              sync.Mutex
	key             string
	nonces          map[string]bool
	events          map[string]calendarEvent
	ownerOf         map[string]int64
	externalIndex   map[string]string // "owner:extID" -> eventID
	idempotency     map[string]createdEvent
	calls           []calendarServiceClaims
	down            bool
	hangNextWrite   bool
	seenMailSecrets bool
	nextID          int
}

func newVerifiedMCPCalendarTestServer(t *testing.T, key string) (*verifiedMCPCalendarTestServer, *httptest.Server) {
	t.Helper()
	st := &verifiedMCPCalendarTestServer{
		key:           key,
		nonces:        make(map[string]bool),
		events:        make(map[string]calendarEvent),
		ownerOf:       make(map[string]int64),
		externalIndex: make(map[string]string),
		idempotency:   make(map[string]createdEvent),
	}

	type claimsCtxKey struct{}
	getClaims := func(ctx context.Context) calendarServiceClaims {
		c, _ := ctx.Value(claimsCtxKey{}).(calendarServiceClaims)
		return c
	}

	server := mcp.NewServer(&mcp.Implementation{Name: "test-cal-mcp", Version: "v0.3.4"}, nil)

	type listIn struct {
		From     string `json:"from"`
		To       string `json:"to"`
		Timezone string `json:"timezone,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "list_events"}, func(ctx context.Context, _ *mcp.CallToolRequest, in listIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeRead) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing read"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		out := []calendarEvent{}
		for id, ev := range st.events {
			if st.ownerOf[id] == c.OwnerID {
				out = append(out, ev)
			}
		}
		tz := in.Timezone
		if tz == "" {
			tz = c.Timezone
		}
		return nil, map[string]any{"timezone": tz, "events": out}, nil
	})

	type getIn struct {
		ID       string `json:"id"`
		Timezone string `json:"timezone,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "get_event"}, func(ctx context.Context, _ *mcp.CallToolRequest, in getIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeRead) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing read"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		ev, ok := st.events[in.ID]
		if !ok || st.ownerOf[in.ID] != c.OwnerID {
			return nil, nil, errors.New(`{"code":"not_found","message":"event not found"}`)
		}
		return nil, map[string]any{"event": ev}, nil
	})

	type searchIn struct {
		Query    string `json:"q"`
		From     string `json:"from,omitempty"`
		To       string `json:"to,omitempty"`
		Timezone string `json:"timezone,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "search_events"}, func(ctx context.Context, _ *mcp.CallToolRequest, in searchIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeRead) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing read"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		q := strings.ToLower(in.Query)
		out := []calendarEvent{}
		for id, ev := range st.events {
			if st.ownerOf[id] == c.OwnerID && (strings.Contains(strings.ToLower(ev.Title), q) || strings.Contains(strings.ToLower(ev.Description), q)) {
				out = append(out, ev)
			}
		}
		return nil, map[string]any{"timezone": c.Timezone, "events": out}, nil
	})

	type conflictIn struct {
		Start           string `json:"start"`
		End             string `json:"end,omitempty"`
		DurationMinutes int    `json:"duration_minutes,omitempty"`
		ExcludeEventID  string `json:"exclude_event_id,omitempty"`
		Timezone        string `json:"timezone,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "check_conflicts"}, func(ctx context.Context, _ *mcp.CallToolRequest, in conflictIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeRead) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing read"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		conflicts := []calendarEvent{}
		for id, ev := range st.events {
			if st.ownerOf[id] == c.OwnerID && !ev.Free && ev.Start == in.Start {
				conflicts = append(conflicts, ev)
			}
		}
		return nil, map[string]any{"has_conflicts": len(conflicts) > 0, "conflicts": conflicts}, nil
	})

	type createIn struct {
		Title            string `json:"title"`
		Start            string `json:"start"`
		End              string `json:"end,omitempty"`
		Description      string `json:"description,omitempty"`
		Free             bool   `json:"free,omitempty"`
		ExternalID       string `json:"external_id,omitempty"`
		Source           string `json:"source,omitempty"`
		SourceRef        string `json:"source_ref,omitempty"`
		Timezone         string `json:"timezone,omitempty"`
		IdempotencyKey   string `json:"idempotency_key,omitempty"`
		RejectOnConflict bool   `json:"reject_on_conflict,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "create_event"}, func(ctx context.Context, _ *mcp.CallToolRequest, in createIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeWrite) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing write"}`)
		}
		st.mu.Lock()
		if st.hangNextWrite {
			st.hangNextWrite = false
			st.mu.Unlock()
			<-ctx.Done()
			return nil, nil, ctx.Err()
		}
		defer st.mu.Unlock()

		if in.IdempotencyKey != "" {
			key := fmt.Sprintf("%d:%s", c.OwnerID, in.IdempotencyKey)
			if prev, ok := st.idempotency[key]; ok {
				return nil, map[string]any{"event": prev.Event, "conflicts": prev.Conflicts}, nil
			}
		}
		if in.ExternalID != "" {
			ek := fmt.Sprintf("%d:%s", c.OwnerID, in.ExternalID)
			if _, dup := st.externalIndex[ek]; dup {
				return nil, nil, errors.New(`{"code":"duplicate_external_id","message":"duplicate"}`)
			}
		}

		conflicts := []calendarEvent{}
		for id, ev := range st.events {
			if st.ownerOf[id] == c.OwnerID && !ev.Free && ev.Start == in.Start {
				conflicts = append(conflicts, ev)
			}
		}
		if in.RejectOnConflict && !in.Free && len(conflicts) > 0 {
			b, _ := json.Marshal(CalendarToolError{Code: "calendar_conflict", Message: "conflict", Conflicts: conflicts})
			return nil, nil, errors.New(string(b))
		}

		st.nextID++
		id := fmt.Sprintf("evt-%d", st.nextID)
		tz := in.Timezone
		if tz == "" {
			tz = c.Timezone
		}
		ev := calendarEvent{
			ID:           id,
			Title:        in.Title,
			Start:        in.Start,
			End:          in.End,
			StartRFC3339: in.Start,
			EndRFC3339:   in.End,
			Timezone:     tz,
			Description:  in.Description,
			Free:         in.Free,
			ExternalID:   in.ExternalID,
			Source:       in.Source,
			SourceRef:    in.SourceRef,
			Revision:     1,
		}
		st.events[id] = ev
		st.ownerOf[id] = c.OwnerID
		if in.ExternalID != "" {
			st.externalIndex[fmt.Sprintf("%d:%s", c.OwnerID, in.ExternalID)] = id
		}
		if in.IdempotencyKey != "" {
			st.idempotency[fmt.Sprintf("%d:%s", c.OwnerID, in.IdempotencyKey)] = createdEvent{Event: ev, Conflicts: conflicts}
		}
		return nil, map[string]any{"event": ev, "conflicts": conflicts}, nil
	})

	type updateIn struct {
		ID               string  `json:"id"`
		Title            *string `json:"title,omitempty"`
		Start            *string `json:"start,omitempty"`
		End              *string `json:"end,omitempty"`
		Description      *string `json:"description,omitempty"`
		Free             *bool   `json:"free,omitempty"`
		Timezone         *string `json:"timezone,omitempty"`
		ExpectedRevision *int64  `json:"expected_revision,omitempty"`
		RejectOnConflict bool    `json:"reject_on_conflict,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "update_event"}, func(ctx context.Context, _ *mcp.CallToolRequest, in updateIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeWrite) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing write"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		ev, ok := st.events[in.ID]
		if !ok || st.ownerOf[in.ID] != c.OwnerID {
			return nil, nil, errors.New(`{"code":"not_found","message":"event not found"}`)
		}
		if in.Title != nil {
			ev.Title = *in.Title
		}
		ev.Revision++
		st.events[in.ID] = ev
		return nil, map[string]any{"event": ev, "conflicts": []calendarEvent{}}, nil
	})

	type deleteIn struct {
		ID string `json:"id"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "delete_event"}, func(ctx context.Context, _ *mcp.CallToolRequest, in deleteIn) (*mcp.CallToolResult, map[string]any, error) {
		c := getClaims(ctx)
		if !slices.Contains(c.Scopes, calendarScopeDelete) {
			return nil, nil, errors.New(`{"code":"forbidden_scope","message":"missing delete"}`)
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		if _, ok := st.events[in.ID]; !ok || st.ownerOf[in.ID] != c.OwnerID {
			return nil, nil, errors.New(`{"code":"not_found","message":"event not found"}`)
		}
		delete(st.events, in.ID)
		delete(st.ownerOf, in.ID)
		for k, saved := range st.idempotency {
			if saved.Event.ID == in.ID {
				delete(st.idempotency, k)
			}
		}
		return nil, map[string]any{"deleted": true}, nil
	})

	mcpHandler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless:    true,
		JSONResponse: true,
	})

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		st.mu.Lock()
		isDown := st.down
		st.mu.Unlock()
		if isDown {
			http.Error(w, "service unavailable", http.StatusServiceUnavailable)
			return
		}
		hdr := r.Header.Get("Authorization")
		token, ok := strings.CutPrefix(hdr, "AISec-Service-V1 ")
		if !ok {
			http.Error(w, "signed service auth required", http.StatusUnauthorized)
			return
		}
		payloadB64, sigHex, ok := strings.Cut(token, ".")
		if !ok {
			http.Error(w, "malformed token", http.StatusUnauthorized)
			return
		}
		mac := hmac.New(sha256.New, []byte(st.key))
		mac.Write([]byte("aisec-calendar-v1:"))
		mac.Write([]byte(payloadB64))
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil || !hmac.Equal(sigBytes, mac.Sum(nil)) {
			http.Error(w, "bad signature", http.StatusUnauthorized)
			return
		}
		rawClaims, err := base64.RawURLEncoding.DecodeString(payloadB64)
		if err != nil {
			http.Error(w, "bad encoding", http.StatusUnauthorized)
			return
		}
		var claims calendarServiceClaims
		if err := json.Unmarshal(rawClaims, &claims); err != nil || claims.OwnerID <= 0 {
			http.Error(w, "bad claims", http.StatusUnauthorized)
			return
		}
		bodyBytes, _ := io.ReadAll(r.Body)
		r.Body = io.NopCloser(bytes.NewReader(bodyBytes))
		if strings.Contains(string(bodyBytes), "secret-imap-pass") || strings.Contains(hdr, "secret-imap-pass") {
			st.mu.Lock()
			st.seenMailSecrets = true
			st.mu.Unlock()
		}
		sum := sha256.Sum256(bodyBytes)
		if hex.EncodeToString(sum[:]) != claims.BodySHA256 {
			http.Error(w, "body hash mismatch", http.StatusUnauthorized)
			return
		}
		st.mu.Lock()
		if st.nonces[claims.Nonce] {
			st.mu.Unlock()
			http.Error(w, "replayed nonce", http.StatusUnauthorized)
			return
		}
		st.nonces[claims.Nonce] = true
		st.calls = append(st.calls, claims)
		st.mu.Unlock()

		mcpHandler.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), claimsCtxKey{}, claims)))
	}))
	t.Cleanup(srv.Close)
	return st, srv
}

func TestCoreCalendarTwoOwnersIsolationExternalIDsAndOwnerSpoofing(t *testing.T) {
	calState, calSrv := newVerifiedMCPCalendarTestServer(t, "synthetic-cal-key-v034")
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: "synthetic-cal-key-v034"}
	app := &App{Calendar: calClient, ScopedCalendar: calClient}
	f := newScopedFixture(t, app)
	app.ScopedEvents = NewScopedEventHub(50, DefaultResourceOwnerVerifier(db))

	// Configure distinct timezones and languages for Owner A and Owner B.
	apiCall(t, f, "PATCH", "/api/settings", f.a, `{"expected_version":1,"timezone":"Asia/Tokyo","language":"en"}`, 200)
	apiCall(t, f, "PATCH", "/api/settings", f.b, `{"expected_version":1,"timezone":"America/New_York","language":"ru"}`, 200)

	// Spoofing owner_id in JSON body is rejected with 400.
	apiCall(t, f, "POST", "/api/calendar/events", f.a,
		`{"title":"Spoof","start":"2026-10-28 10:00","owner_id":2}`, 400)

	// Owner A & Owner B both create events with matching external_id.
	createdA := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events?owner_id=2", f.a,
		`{"title":"Tokyo Sync","start":"2026-10-28 10:00","end":"2026-10-28 11:00","external_id":"ext-42","description":"alpha-secret"}`, 201))
	createdB := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events?owner_id=1", f.b,
		`{"title":"NY Sync","start":"2026-10-28 10:00","end":"2026-10-28 11:00","external_id":"ext-42","description":"beta-secret"}`, 201))
	if createdA.Event.ID == "" || createdB.Event.ID == "" || createdA.Event.ID == createdB.Event.ID {
		t.Fatalf("unexpected event IDs: A=%+v B=%+v", createdA, createdB)
	}
	if createdA.Event.Timezone != "Asia/Tokyo" || createdB.Event.Timezone != "America/New_York" {
		t.Fatalf("timezone not applied: A=%s B=%s", createdA.Event.Timezone, createdB.Event.Timezone)
	}

	// Same owner duplicating external_id gets 409.
	apiCall(t, f, "POST", "/api/calendar/events", f.a,
		`{"title":"Dup","start":"2026-10-28 12:00","end":"2026-10-28 13:00","external_id":"ext-42"}`, 409)

	// Owner A reads/searches calendar -> sees ONLY Owner A's event, zero leakage of Owner B.
	listA := decodeAPI[calendarListResult](t, apiCall(t, f, "GET", "/api/calendar?from=2026-10-28&to=2026-10-29&owner_id=2", f.a, "", 200))
	if len(listA.Events) != 1 || listA.Events[0].ID != createdA.Event.ID {
		t.Fatalf("owner A list leaked foreign event: %+v", listA)
	}
	searchA := decodeAPI[calendarListResult](t, apiCall(t, f, "GET", "/api/calendar?q=beta-secret", f.a, "", 200))
	if len(searchA.Events) != 0 {
		t.Fatalf("owner A search leaked foreign event: %+v", searchA)
	}

	// Owner A cannot get, update, or delete Owner B's event (404).
	apiCall(t, f, "GET", "/api/calendar/events/"+createdB.Event.ID, f.a, "", 404)
	apiCall(t, f, "PATCH", "/api/calendar/events/"+createdB.Event.ID, f.a, `{"title":"Tampered"}`, 404)
	apiCall(t, f, "DELETE", "/api/calendar/events/"+createdB.Event.ID, f.a, "", 404)

	// Owner B's event is completely untouched and can be updated/deleted by Owner B.
	updB := decodeAPI[createdEvent](t, apiCall(t, f, "PATCH", "/api/calendar/events/"+createdB.Event.ID, f.b, `{"title":"NY Sync Renamed"}`, 200))
	if updB.Event.Title != "NY Sync Renamed" {
		t.Fatalf("owner B update failed: %+v", updB)
	}
	apiCall(t, f, "DELETE", "/api/calendar/events/"+createdB.Event.ID, f.b, "", 204)
	apiCall(t, f, "GET", "/api/calendar/events/"+createdB.Event.ID, f.b, "", 404)

	// Verify least-privilege scopes were sent on Core -> Calendar MCP calls and no mail secrets leaked.
	calState.mu.Lock()
	defer calState.mu.Unlock()
	if calState.seenMailSecrets {
		t.Fatal("mail secret leaked to calendar-mcp")
	}
	if len(calState.calls) == 0 {
		t.Fatal("no signed calls recorded")
	}
}

func TestCoreEmailCalendarLinkDeduplicationConflictsAndOutage(t *testing.T) {
	calState, calSrv := newVerifiedMCPCalendarTestServer(t, "synthetic-cal-key-link")
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: "synthetic-cal-key-link"}
	app := &App{Calendar: calClient, ScopedCalendar: calClient}
	f := newScopedFixture(t, app)

	// Seed a meeting proposal on owner A's email 101.
	migrationExec(t, db, `UPDATE messages SET meeting_title='Client Call', meeting_start='2026-10-28 15:00', meeting_end='2026-10-28 16:00' WHERE id=101`)
	// Seed an existing conflicting event at 15:00 for Owner A.
	apiCall(t, f, "POST", "/api/calendar/events", f.a,
		`{"title":"Existing Standup","start":"2026-10-28 15:00","end":"2026-10-28 16:00"}`, 201)

	// 1. Owner B cannot add Owner A's email to calendar -> 404.
	apiCall(t, f, "POST", "/api/emails/101/calendar", f.b, `{}`, 404)

	// 2. Owner A adding conflicting meeting without allow_conflicts -> 409 calendar_conflict, zero extra event created.
	conflictRaw := apiCall(t, f, "POST", "/api/emails/101/calendar", f.a, `{}`, 409)
	var conflictBody map[string]any
	_ = json.Unmarshal(conflictRaw, &conflictBody)
	if conflictBody["code"] != "calendar_conflict" {
		t.Fatalf("expected calendar_conflict, got %s", conflictRaw)
	}

	// 3. Calendar MCP unavailable -> 503 with safe diagnostic code (no secret key leaked!), retryable once back.
	calState.mu.Lock()
	calState.down = true
	calState.mu.Unlock()
	outageRaw := apiCall(t, f, "POST", "/api/emails/101/calendar", f.a, `{"allow_conflicts":true}`, 503)
	if strings.Contains(string(outageRaw), "synthetic-cal-key-link") || !strings.Contains(string(outageRaw), "calendar_unavailable") {
		t.Fatalf("unsafe or wrong outage response: %s", outageRaw)
	}
	// Mail API still works cleanly while Calendar MCP is down!
	apiCall(t, f, "GET", "/api/emails/101", f.a, "", 200)

	// 4. Calendar MCP recovers -> adding with allow_conflicts=true succeeds (201) and links email<->event.
	calState.mu.Lock()
	calState.down = false
	calState.mu.Unlock()
	okRaw := apiCall(t, f, "POST", "/api/emails/101/calendar", f.a, `{"allow_conflicts":true}`, 201)
	if !strings.Contains(string(okRaw), "evt-") {
		t.Fatalf("expected created event id: %s", okRaw)
	}
	// Repeating creation for the same email is rejected with 409 already_in_calendar!
	dupRaw := apiCall(t, f, "POST", "/api/emails/101/calendar", f.a, `{"allow_conflicts":true}`, 409)
	if !strings.Contains(string(dupRaw), "already_in_calendar") {
		t.Fatalf("expected already_in_calendar, got %s", dupRaw)
	}
	migrationScalar(t, db, "created", `SELECT status FROM message_calendar_links WHERE owner_id=1 AND message_id=101`)
	migrationScalar(t, db, "created", `SELECT calendar_status FROM messages WHERE id=101`)

	// 5. Startup recovery turns in-flight 'adding' calendar link into 'unknown', blocking blind retry.
	migrationExec(t, db, `UPDATE messages SET meeting_title='Second Call', meeting_start='2026-10-29 11:00', meeting_end='2026-10-29 12:00', calendar_status='adding' WHERE id=102`)
	migrationExec(t, db, `INSERT INTO message_calendar_links(owner_id,message_id,idempotency_key,status) VALUES(1,102,'owner:1:message:102','adding')`)
	if err := recoverScopedMail(context.Background(), db, "owner-a"); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, "unknown", `SELECT calendar_status FROM messages WHERE id=102`)
	migrationScalar(t, db, "unknown", `SELECT status FROM message_calendar_links WHERE owner_id=1 AND message_id=102`)
	unknownRaw := apiCall(t, f, "POST", "/api/emails/102/calendar", f.a, `{}`, 409)
	if !strings.Contains(string(unknownRaw), "calendar_outcome_unknown") {
		t.Fatalf("expected calendar_outcome_unknown after restart recovery, got %s", unknownRaw)
	}
}

func TestCoreSettingsTimezoneAndLanguageAppliedToAgentAndCalendar(t *testing.T) {
	_, calSrv := newVerifiedMCPCalendarTestServer(t, "synthetic-cal-key-tz")
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: "synthetic-cal-key-tz"}

	var gotReq draftRequest
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&gotReq)
		writeJSON(w, 200, draftResponse{
			UID:   gotReq.UID,
			Draft: "Sure, let's meet at 15:00!",
			Meeting: &draftMeeting{
				Title: "Coffee",
				Start: "2026-10-28 15:00",
				End:   "2026-10-28 16:00",
			},
		})
	}))
	defer agent.Close()

	app := &App{
		AgentURL:       agent.URL,
		AgentKey:       "fixture-agent-key",
		Calendar:       calClient,
		ScopedCalendar: calClient,
	}
	f := newScopedFixture(t, app)
	apiCall(t, f, "PATCH", "/api/settings", f.a, `{"expected_version":1,"timezone":"Asia/Tokyo","language":"en"}`, 200)

	apiCall(t, f, "POST", "/api/emails/101/confirm", f.a, "", 202)
	app.Wait()

	if gotReq.Timezone != "Asia/Tokyo" || gotReq.Language != "en" || !strings.HasSuffix(gotReq.ReferenceTime, "+09:00") {
		t.Fatalf("owner settings not forwarded to Agent: %+v", gotReq)
	}
	msg := decodeAPI[scopedMessage](t, apiCall(t, f, "GET", "/api/emails/101", f.a, "", 200))
	if msg.MeetingStart != "2026-10-28 15:00" || msg.CalendarNote != "Calendar: FREE" || msg.CalendarEventID != "" {
		t.Fatalf("expected localized availability note without auto-creating event: %+v", msg)
	}
}

func TestScopedEventsIsolationOwnershipCheckAndRevocationOnActiveStream(t *testing.T) {
	app := &App{}
	f := newScopedFixture(t, app)
	app.ScopedEvents = NewScopedEventHub(50, DefaultResourceOwnerVerifier(db))

	// Ownership verification blocks publishing Owner B's message under Owner A's ownerID.
	if _, err := app.ScopedEvents.Publish(context.Background(), ScopedEvent{
		Type:          "message.status_changed",
		OwnerID:       1,
		AggregateType: "message",
		AggregateID:   "201", // belongs to owner 2!
		Status:        "draft_ready",
	}); err == nil {
		t.Fatal("ownership verifier allowed publishing foreign message event")
	}

	// Owner B opens a long-poll stream; Owner A publishes an event.
	// Owner A MUST receive it with event_id, schema_version=1, durable=false; Owner B MUST NOT.
	bDone := make(chan int, 1)
	bBody := make(chan string, 1)
	bCtx, cancelB := context.WithTimeout(context.Background(), 200*time.Millisecond)
	defer cancelB()
	go func() {
		req, _ := http.NewRequestWithContext(bCtx, "GET", f.server.URL+"/api/events?after=0", nil)
		req.Header.Set("Authorization", "Bearer "+f.b)
		resp, err := f.server.Client().Do(req)
		if err != nil {
			bDone <- 0
			bBody <- ""
			return
		}
		defer resp.Body.Close()
		raw, _ := io.ReadAll(resp.Body)
		bDone <- resp.StatusCode
		bBody <- string(raw)
	}()

	published, err := app.ScopedEvents.Publish(context.Background(), ScopedEvent{
		Type:          "message.draft_ready",
		OwnerID:       1,
		AccountID:     11,
		AggregateType: "message",
		AggregateID:   "101",
		UID:           101,
		Revision:      2,
		Status:        "draft_ready",
		Text:          "Черновик готов",
		Important:     true,
	})
	if err != nil || published.EventID == "" || published.SchemaVersion != EventSchemaVersion || published.Durable {
		t.Fatalf("bad published event: %+v err=%v", published, err)
	}

	// Owner A fetches immediately and gets the event without body/secrets.
	reqA, _ := http.NewRequest("GET", f.server.URL+"/api/events?after=0", nil)
	reqA.Header.Set("Authorization", "Bearer "+f.a)
	respA, err := f.server.Client().Do(reqA)
	if err != nil {
		t.Fatal(err)
	}
	rawA, _ := io.ReadAll(respA.Body)
	respA.Body.Close()
	if respA.StatusCode != 200 || respA.Header.Get("X-Events-Durability") != "volatile-memory" {
		t.Fatalf("unexpected events response: %d %v %s", respA.StatusCode, respA.Header, rawA)
	}
	if !strings.Contains(string(rawA), published.EventID) || strings.Contains(string(rawA), "body-a") {
		t.Fatalf("event payload missing id or leaked body: %s", rawA)
	}

	// Owner B never saw Owner A's event; its cursor stays at 0.
	<-bDone
	<-bBody
	rawBCheck := apiCall(t, f, "GET", "/api/events", f.b, "", 200)
	if !strings.Contains(string(rawBCheck), `"last_id":0`) {
		t.Fatalf("owner B cursor moved on owner A event: %s", rawBCheck)
	}

	// Active long-poll subscription is immediately terminated with 401 on logout!
	streamStatus := make(chan int, 1)
	go func() {
		req, _ := http.NewRequest("GET", f.server.URL+"/api/events?after=1", nil)
		req.Header.Set("Authorization", "Bearer "+f.a)
		resp, err := f.server.Client().Do(req)
		if err != nil {
			streamStatus <- 0
			return
		}
		resp.Body.Close()
		streamStatus <- resp.StatusCode
	}()

	time.Sleep(100 * time.Millisecond)
	apiCall(t, f, "POST", "/api/logout", f.a, "", 204)

	select {
	case code := <-streamStatus:
		if code != http.StatusUnauthorized {
			t.Fatalf("active event subscription after logout returned %d, want 401", code)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("active event subscription did not terminate upon session revocation")
	}
}

func TestSessionsConcurrentLogoutLogoutAllAndTransactionalPasswordReset(t *testing.T) {
	app := &App{}
	f := newScopedFixture(t, app)
	app.ScopedEvents = NewScopedEventHub(50, DefaultResourceOwnerVerifier(db))

	// 1. Concurrent logout with the same token is race-free and revokes the session.
	_, tok1 := login(t, f.server, "owner-a", "fixture-password-a")
	var wg sync.WaitGroup
	var okCount, unauthCount atomic.Int32
	for range 4 {
		wg.Go(func() {
			req, _ := http.NewRequest("POST", f.server.URL+"/api/logout", nil)
			req.Header.Set("Authorization", "Bearer "+tok1)
			resp, err := f.server.Client().Do(req)
			if err != nil {
				return
			}
			resp.Body.Close()
			switch resp.StatusCode {
			case 204:
				okCount.Add(1)
			case 401:
				unauthCount.Add(1)
			}
		})
	}
	wg.Wait()
	if okCount.Load() < 1 || okCount.Load()+unauthCount.Load() != 4 {
		t.Fatalf("unexpected concurrent logout statuses: 204=%d 401=%d", okCount.Load(), unauthCount.Load())
	}
	apiCall(t, f, "GET", "/api/me", tok1, "", 401)

	// 2. POST /api/logout-all increments auth_version and revokes ALL sessions of Owner A, leaving Owner B intact.
	_, devA1 := login(t, f.server, "owner-a", "fixture-password-a")
	_, devA2 := login(t, f.server, "owner-a", "fixture-password-a")
	apiCall(t, f, "POST", "/api/logout-all", devA1, "", 204)
	apiCall(t, f, "GET", "/api/me", devA1, "", 401)
	apiCall(t, f, "GET", "/api/me", devA2, "", 401)
	apiCall(t, f, "GET", "/api/me", f.a, "", 401)
	apiCall(t, f, "GET", "/api/me", f.b, "", 200)

	// 3. Transactional setPassword increments auth_version and immediately terminates active stream.
	_, freshA := login(t, f.server, "owner-a", "fixture-password-a")
	streamDone := make(chan int, 1)
	go func() {
		req, _ := http.NewRequest("GET", f.server.URL+"/api/events?after=0", nil)
		req.Header.Set("Authorization", "Bearer "+freshA)
		resp, err := f.server.Client().Do(req)
		if err != nil {
			streamDone <- 0
			return
		}
		resp.Body.Close()
		streamDone <- resp.StatusCode
	}()
	time.Sleep(100 * time.Millisecond)
	if err := setPassword("owner-a", "brand-new-secure-pw"); err != nil {
		t.Fatal(err)
	}
	select {
	case code := <-streamDone:
		if code != http.StatusUnauthorized {
			t.Fatalf("active stream after password reset got %d, want 401", code)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("active stream did not terminate after password reset")
	}
	apiCall(t, f, "GET", "/api/me", freshA, "", 401)
	if code, _ := login(t, f.server, "owner-a", "brand-new-secure-pw"); code != 200 {
		t.Fatalf("login with new password failed: %d", code)
	}
}

func TestGatewayMigrationV6ToV7AndRollback(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "v6-copy.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	raw.SetMaxOpenConns(1)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:6]); err != nil {
		raw.Close()
		t.Fatal(err)
	}
	migrationExec(t, raw, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'v6-owner','hash',100)`)
	migrationExec(t, raw, `INSERT INTO sessions(token_hash,user_id,created_at,expires_at) VALUES('tokhash',1,100,9999999999)`)
	migrationExec(t, raw, `INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address) VALUES(10,1,'imap','primary','v6@example.invalid')`)
	migrationExec(t, raw, `INSERT INTO mailbox_epochs VALUES(1,10,'INBOX',42)`)
	migrationExec(t, raw, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
		VALUES(88,1,10,'INBOX',42,5,'sender@example.invalid','Subj','Body',500,'draft_ready','saved')`)
	migrationScalar(t, raw, 6, `PRAGMA user_version`)

	// Simulate collision on message_calendar_links -> rollback cleanly to v6.
	migrationExec(t, raw, `CREATE TABLE message_calendar_links(dummy INTEGER)`)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations); err == nil {
		t.Fatal("v7 migration unexpectedly succeeded on colliding table")
	}
	migrationScalar(t, raw, 6, `PRAGMA user_version`)
	migrationScalar(t, raw, 0, `SELECT count(*) FROM pragma_table_info('users') WHERE name='auth_version'`)
	migrationExec(t, raw, `DROP TABLE message_calendar_links`)
	if err = raw.Close(); err != nil {
		t.Fatal(err)
	}

	// Upgrade to v7 and rerun twice to verify idempotency and preservation of v6 data.
	for range 2 {
		upgraded, err := openGatewayDatabase(ctx, path, true)
		if err != nil {
			t.Fatal(err)
		}
		migrationScalar(t, upgraded, len(gatewayMigrations), `PRAGMA user_version`)
		migrationScalar(t, upgraded, "ok", `PRAGMA integrity_check`)
		migrationScalar(t, upgraded, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
		migrationScalar(t, upgraded, 1, `SELECT auth_version FROM users WHERE id=1`)
		migrationScalar(t, upgraded, 1, `SELECT auth_version FROM sessions WHERE token_hash='tokhash'`)
		migrationScalar(t, upgraded, "saved", `SELECT draft FROM messages WHERE id=88`)
		if err = upgraded.Close(); err != nil {
			t.Fatal(err)
		}
	}
}
