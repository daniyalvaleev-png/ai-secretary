package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestReviewV034DeleteCalendarEventUnlinksMessageAndAllowsReAdd(t *testing.T) {
	const calKey = "review-v034-unlink-key"
	_, calSrv := newVerifiedMCPCalendarTestServer(t, calKey)
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: calKey}
	app := &App{Calendar: calClient, ScopedCalendar: calClient}
	f := newScopedFixture(t, app)
	app.ScopedEvents = NewScopedEventHub(50, DefaultResourceOwnerVerifier(db))

	if _, err := db.Exec(`UPDATE messages SET meeting_title='Board sync', meeting_start='2026-11-05 14:00', meeting_end='2026-11-05 15:00' WHERE id=101`); err != nil {
		t.Fatal(err)
	}

	// R34-10a: POST /api/emails/{id}/calendar with chunked empty body (ContentLength == -1) must succeed.
	req, err := http.NewRequest(http.MethodPost, f.server.URL+"/api/emails/101/calendar", io.NopCloser(strings.NewReader("")))
	if err != nil {
		t.Fatal(err)
	}
	req.ContentLength = -1
	req.Header.Set("Authorization", "Bearer "+f.a)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	rawBody, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("chunked empty body calendar add expected 201, got %d: %s", resp.StatusCode, rawBody)
	}
	var added struct {
		Event   calendarEvent `json:"event"`
		Message scopedMessage `json:"message"`
	}
	if err := json.Unmarshal(rawBody, &added); err != nil {
		t.Fatal(err)
	}
	if added.Event.ID == "" || added.Message.CalendarEventID != added.Event.ID {
		t.Fatalf("expected linked event ID, got %+v", added)
	}

	// Owner B attempting to delete Owner A's calendar event must fail (404) and MUST NOT unlink Owner A's message.
	apiCall(t, f, http.MethodDelete, "/api/calendar/events/"+added.Event.ID, f.b, "", http.StatusNotFound)
	var stillLinked string
	if err := db.QueryRow(`SELECT calendar_event_id FROM messages WHERE id=101`).Scan(&stillLinked); err != nil || stillLinked != added.Event.ID {
		t.Fatalf("foreign delete corrupted owner A link: %q (err=%v)", stillLinked, err)
	}

	// R34-04 (Core): Owner A deletes the calendar event -> Core unlinks messages + message_calendar_links.
	apiCall(t, f, http.MethodDelete, "/api/calendar/events/"+added.Event.ID, f.a, "", http.StatusNoContent)
	var msgCalID, msgCalStatus string
	if err := db.QueryRow(`SELECT calendar_event_id, calendar_status FROM messages WHERE id=101`).Scan(&msgCalID, &msgCalStatus); err != nil {
		t.Fatal(err)
	}
	if msgCalID != "" || msgCalStatus != "" {
		t.Fatalf("expected message calendar link cleared after delete, got id=%q status=%q", msgCalID, msgCalStatus)
	}
	var linkCount int
	if err := db.QueryRow(`SELECT count(*) FROM message_calendar_links WHERE owner_id=1 AND message_id=101`).Scan(&linkCount); err != nil || linkCount != 0 {
		t.Fatalf("expected message_calendar_links cleaned up, got count=%d err=%v", linkCount, err)
	}

	// Owner A can cleanly re-add the email to calendar now.
	apiCall(t, f, http.MethodPost, "/api/emails/101/calendar", f.a, `{}`, http.StatusCreated)
}

func TestReviewV034DraftCancellationOnSessionRevocationAndNoSecretLeaks(t *testing.T) {
	const imapSecret = "TOP_SECRET_IMAP_PASS_999"
	const smtpSecret = "TOP_SECRET_SMTP_PASS_888"

	agentStarted := make(chan struct{})
	agentCanceled := make(chan struct{})
	var agentSawSecret atomic.Bool
	agentSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		if bytes.Contains(body, []byte(imapSecret)) || bytes.Contains(body, []byte(smtpSecret)) {
			agentSawSecret.Store(true)
		}
		close(agentStarted)
		select {
		case <-r.Context().Done():
			close(agentCanceled)
			return
		case <-time.After(5 * time.Second):
			w.WriteHeader(http.StatusOK)
			_ = json.NewEncoder(w).Encode(draftResponse{
				UID:     101,
				Draft:   "Sure, let's talk tomorrow at 15:00.",
				Meeting: &draftMeeting{Title: "Call", Start: "2026-11-05 15:00", End: "2026-11-05 16:00"},
			})
		}
	}))
	defer agentSrv.Close()

	var calCalls atomic.Int32
	calSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calCalls.Add(1)
		http.Error(w, "should not be called after session revocation", http.StatusInternalServerError)
	}))
	defer calSrv.Close()

	box, err := newSecretBoxFromHex(strings.Repeat("a", 64))
	if err != nil {
		t.Fatal(err)
	}
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: "review-cal-key"}
	app := &App{
		AgentURL:       agentSrv.URL,
		AgentKey:       "review-agent-key",
		Calendar:       calClient,
		ScopedCalendar: calClient,
		Secrets:        box,
	}
	f := newScopedFixture(t, app)
	app.ScopedEvents = NewScopedEventHub(50, DefaultResourceOwnerVerifier(db))

	// Store real encrypted IMAP/SMTP secrets on owner A's account 11 and ensure they never leak.
	for kind, plain := range map[string]string{secretKindIMAPPassword: imapSecret, secretKindSMTPPassword: smtpSecret} {
		nonce, ct, ver, err := box.seal(1, 11, kind, plain)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := db.Exec(`INSERT OR REPLACE INTO account_secrets(owner_id,account_id,kind,ciphertext,nonce,key_version) VALUES(1,11,?,?,?,?)`,
			kind, ct, nonce, ver); err != nil {
			t.Fatal(err)
		}
	}

	// Start drafting (202 Accepted)
	apiCall(t, f, http.MethodPost, "/api/emails/101/confirm", f.a, "", http.StatusAccepted)

	select {
	case <-agentStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("agent request did not start")
	}

	// Revoke session while draft is in flight!
	apiCall(t, f, http.MethodPost, "/api/logout", f.a, "", http.StatusNoContent)

	// R34-06: Agent HTTP request must be canceled promptly and Calendar MCP must NOT be called.
	select {
	case <-agentCanceled:
	case <-time.After(2 * time.Second):
		t.Fatal("in-flight Agent draft request was NOT canceled when session was revoked")
	}
	app.Wait()

	if calCalls.Load() != 0 {
		t.Fatalf("Calendar MCP was called %d time(s) after session revocation", calCalls.Load())
	}
	if agentSawSecret.Load() {
		t.Fatal("mail account secret leaked to Agent request")
	}
	var status string
	if err := db.QueryRow(`SELECT status FROM messages WHERE id=101`).Scan(&status); err != nil || status != "draft_failed" {
		t.Fatalf("expected canceled draft to settle as draft_failed, got %q (err=%v)", status, err)
	}
}

func TestReviewV034FreeSlotsZeroStartValidationAndStatusCodeClassification(t *testing.T) {
	var lastArgs map[string]any
	var mu sync.Mutex
	server := mcp.NewServer(&mcp.Implementation{Name: "slots-test", Version: "v0.3.4"}, nil)
	type slotsIn struct {
		Date            string `json:"date"`
		DurationMinutes int    `json:"duration_minutes,omitempty"`
		WorkStartHour   *int   `json:"work_start_hour,omitempty"`
		WorkEndHour     *int   `json:"work_end_hour,omitempty"`
		Timezone        string `json:"timezone,omitempty"`
	}
	mcp.AddTool(server, &mcp.Tool{Name: "find_free_slots"}, func(_ context.Context, _ *mcp.CallToolRequest, in slotsIn) (*mcp.CallToolResult, map[string]any, error) {
		mu.Lock()
		lastArgs = map[string]any{
			"date":             in.Date,
			"duration_minutes": in.DurationMinutes,
			"has_work_start":   in.WorkStartHour != nil,
			"has_work_end":     in.WorkEndHour != nil,
		}
		if in.WorkStartHour != nil {
			lastArgs["work_start_hour"] = *in.WorkStartHour
		}
		if in.WorkEndHour != nil {
			lastArgs["work_end_hour"] = *in.WorkEndHour
		}
		mu.Unlock()
		return nil, map[string]any{
			"date":     in.Date,
			"weekday":  "среда",
			"timezone": "Europe/Moscow",
			"slots":    []map[string]any{{"start": in.Date + " 00:00", "end": in.Date + " 06:00"}},
		}, nil
	})
	mcpHandler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless:    true,
		JSONResponse: true,
	})
	srv := httptest.NewServer(mcpHandler)
	defer srv.Close()

	calClient := &CalendarClient{URL: srv.URL, APIKey: "slots-key"}
	app := &App{Calendar: calClient, ScopedCalendar: calClient}
	f := newScopedFixture(t, app)

	// R34-09a: Invalid integer query parameters must return 400 instead of silently defaulting.
	for _, path := range []string{
		"/api/calendar/free-slots?date=2026-11-05&duration_minutes=abc",
		"/api/calendar/free-slots?date=2026-11-05&work_start_hour=xyz",
		"/api/calendar/free-slots?date=2026-11-05&work_end_hour=nope",
	} {
		apiCall(t, f, http.MethodGet, path, f.a, "", http.StatusBadRequest)
	}

	// R34-09b: work_start_hour=0 (midnight) must be forwarded verbatim to Calendar MCP!
	apiCall(t, f, http.MethodGet, "/api/calendar/free-slots?date=2026-11-05&work_start_hour=0&work_end_hour=6", f.a, "", http.StatusOK)
	mu.Lock()
	defer mu.Unlock()
	if lastArgs["has_work_start"] != true || lastArgs["work_start_hour"] != 0 || lastArgs["work_end_hour"] != 6 {
		t.Fatalf("expected work_start_hour=0 and work_end_hour=6 forwarded, got %+v", lastArgs)
	}

	// R34-10b: Network error mentioning "401" in address/message must NOT be misclassified as errCalendarAuthFailed.
	badClient := &CalendarClient{
		URL:    "http://127.0.0.1:40199/mcp",
		APIKey: "slots-key",
		HTTPClient: &http.Client{
			Transport: roundTripFunc(func(*http.Request) (*http.Response, error) {
				return nil, errors.New("dial tcp 127.0.0.1:40199: connect: connection refused")
			}),
		},
	}
	_, err := badClient.ListScopedEvents(context.Background(), calendarCaller{OwnerID: 1, Timezone: "UTC", Language: "en"}, "2026-11-05", "2026-11-06", "UTC")
	if !errors.Is(err, errCalendarUnavailable) || errors.Is(err, errCalendarAuthFailed) {
		t.Fatalf("expected errCalendarUnavailable for port 40199 refusal, got %v", err)
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestReviewV034ScopedEventsResyncOnZeroAfterOverflowAndConcurrentEmailCalendarClaim(t *testing.T) {
	const calKey = "review-v034-race-key"
	calState, calSrv := newVerifiedMCPCalendarTestServer(t, calKey)
	calClient := &CalendarClient{URL: calSrv.URL, APIKey: calKey}
	app := &App{Calendar: calClient, ScopedCalendar: calClient}
	f := newScopedFixture(t, app)
	hub := NewScopedEventHub(3, DefaultResourceOwnerVerifier(db))
	app.ScopedEvents = hub

	if _, err := db.Exec(`UPDATE messages SET meeting_title='Sync', meeting_start='2026-11-06 10:00', meeting_end='2026-11-06 11:00' WHERE id=101`); err != nil {
		t.Fatal(err)
	}

	// R34-08: Buffer size 3, publish 5 events -> oldest in buffer is ID 3; client with after=0 MUST get resync_required=true.
	for i := 0; i < 5; i++ {
		if _, err := hub.Publish(context.Background(), ScopedEvent{
			Type:          "calendar.event_created",
			OwnerID:       1,
			AggregateType: "calendar_event",
			AggregateID:   fmt.Sprintf("ev-%d", i),
		}); err != nil {
			t.Fatal(err)
		}
	}
	evs, last, resync := hub.Wait(context.Background(), 1, 0, 50*time.Millisecond)
	if !resync || last != 5 || len(evs) != 3 {
		t.Fatalf("expected resync=true, last=5, len=3 on after=0 overflow; got resync=%v last=%d len=%d", resync, last, len(evs))
	}

	// Concurrent email->calendar claim race: 5 simultaneous POST /api/emails/101/calendar -> exactly 1 succeeds (201), 4 conflict (409), 1 event created.
	var wg sync.WaitGroup
	codes := make(chan int, 5)
	for i := 0; i < 5; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			req, _ := http.NewRequest(http.MethodPost, f.server.URL+"/api/emails/101/calendar", strings.NewReader(`{}`))
			req.Header.Set("Authorization", "Bearer "+f.a)
			req.Header.Set("Content-Type", "application/json")
			resp, err := http.DefaultClient.Do(req)
			if err != nil {
				codes <- 0
				return
			}
			resp.Body.Close()
			codes <- resp.StatusCode
		}()
	}
	wg.Wait()
	close(codes)

	createdCount, conflictCount := 0, 0
	for code := range codes {
		switch code {
		case http.StatusCreated:
			createdCount++
		case http.StatusConflict:
			conflictCount++
		default:
			t.Fatalf("unexpected concurrent calendar claim status %d", code)
		}
	}
	if createdCount != 1 || conflictCount != 4 {
		t.Fatalf("expected exactly 1 Created and 4 Conflict, got created=%d conflict=%d", createdCount, conflictCount)
	}
	calState.mu.Lock()
	eventTotal := len(calState.events)
	calState.mu.Unlock()
	if eventTotal != 1 {
		t.Fatalf("expected exactly 1 calendar event created under concurrency, got %d", eventTotal)
	}
}
