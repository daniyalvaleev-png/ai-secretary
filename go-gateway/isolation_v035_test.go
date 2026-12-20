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
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// v035FakeFetcher simulates independent IMAP mailboxes per account with optional blocking hooks
// so concurrent sync, mid-sync disable, and mid-sync session revocation can be tested deterministically.
type v035FakeFetcher struct {
	mu          sync.Mutex
	batches     map[int64][]fetchedMessage
	seenSecrets []string
	onFetch     func(ctx context.Context, account mailAccount) error
}

func (f *v035FakeFetcher) FetchBatch(
	ctx context.Context,
	account mailAccount,
	password string,
	isKnown func(uidvalidity, uid uint32) (bool, error),
) (fetchedMailbox, []fetchedMessage, bool, error) {
	f.mu.Lock()
	f.seenSecrets = append(f.seenSecrets, fmt.Sprintf("owner=%d:acc=%d:pass=%s", account.OwnerID, account.ID, password))
	hook := f.onFetch
	all := slices.Clone(f.batches[account.ID])
	f.mu.Unlock()

	if hook != nil {
		if err := hook(ctx, account); err != nil {
			return fetchedMailbox{Folder: account.Folder, UIDValidity: 500}, nil, false, err
		}
	}
	var fresh []fetchedMessage
	for _, m := range all {
		known, err := isKnown(500, m.UID)
		if err != nil {
			return fetchedMailbox{Folder: account.Folder, UIDValidity: 500}, nil, false, err
		}
		if !known {
			fresh = append(fresh, m)
		}
	}
	return fetchedMailbox{Folder: account.Folder, UIDValidity: 500}, fresh, false, nil
}

type v035User struct {
	name      string
	id        int64
	token     string
	token2    string
	imapPass  string
	smtpPass  string
	tz        string
	lang      string
	accountID int64
	msgIDs    []int64
	calID     string
}

func setupThreeUserV035Env(t *testing.T, app *App) (*httptest.Server, [3]*v035User) {
	t.Helper()
	t.Chdir(t.TempDir())
	prevOwner := ownerLogin
	ownerLogin = ""
	t.Cleanup(func() { ownerLogin = prevOwner })
	if err := initDB(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })

	// Seed legacy unassigned records to verify they NEVER leak to any of the 3 owners.
	saveEmail(StoredEmail{UID: 999, From: "legacy@example.invalid", Subject: "LEGACY_UNASSIGNED_SECRET"})

	if app.ScopedEvents == nil {
		app.ScopedEvents = NewScopedEventHub(200, DefaultResourceOwnerVerifier(db))
	}
	if app.SyncService != nil && app.SyncService.events == nil {
		app.SyncService.events = app.ScopedEvents
	}
	srv := httptest.NewServer(newAPIHandler(nil, app))
	t.Cleanup(srv.Close)
	t.Cleanup(app.Wait)

	specs := []struct {
		login, pass, imapPass, smtpPass, tz, lang string
	}{
		{"alice-v035", "alice-strong-pass-1", "ALICE_IMAP_SECRET_111", "ALICE_SMTP_SECRET_111", "Asia/Tokyo", "en"},
		{"bob-v035", "bob-strong-pass-2", "BOB_IMAP_SECRET_222", "BOB_SMTP_SECRET_222", "America/New_York", "ru"},
		{"charlie-v035", "charlie-strong-pass-3", "CHARLIE_IMAP_SECRET_333", "CHARLIE_SMTP_SECRET_333", "Europe/Moscow", "en"},
	}
	var users [3]*v035User
	for i, sp := range specs {
		if err := createUser(sp.login, sp.pass); err != nil {
			t.Fatal(err)
		}
		var uid int64
		if err := db.QueryRow(`SELECT id FROM users WHERE login=?`, sp.login).Scan(&uid); err != nil {
			t.Fatal(err)
		}
		c1, tok1 := login(t, srv, sp.login, sp.pass)
		c2, tok2 := login(t, srv, sp.login, sp.pass)
		if c1 != 200 || c2 != 200 {
			t.Fatalf("login failed for %s: %d / %d", sp.login, c1, c2)
		}
		users[i] = &v035User{
			name:     sp.login,
			id:       uid,
			token:    tok1,
			token2:   tok2,
			imapPass: sp.imapPass,
			smtpPass: sp.smtpPass,
			tz:       sp.tz,
			lang:     sp.lang,
		}
	}
	return srv, users
}

func v035Do(t *testing.T, srv *httptest.Server, method, path, token, body string, headers map[string]string) (int, []byte) {
	t.Helper()
	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, srv.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	return resp.StatusCode, raw
}

func TestV035ThreeUsersConcurrentEndToEndIsolationAndAdversarialIDOR(t *testing.T) {
	box, err := newSecretBoxFromHex(strings.Repeat("b", 64))
	if err != nil {
		t.Fatal(err)
	}
	const calKey = "v035-three-user-cal-key"
	calState, calSrv := newVerifiedMCPCalendarTestServer(t, calKey)

	var agentSeenSecrets atomic.Bool
	allSecrets := []string{
		"ALICE_IMAP_SECRET_111", "ALICE_SMTP_SECRET_111",
		"BOB_IMAP_SECRET_222", "BOB_SMTP_SECRET_222",
		"CHARLIE_IMAP_SECRET_333", "CHARLIE_SMTP_SECRET_333",
		strings.Repeat("b", 64),
	}
	agentSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw, _ := io.ReadAll(r.Body)
		for _, sec := range allSecrets {
			if bytes.Contains(raw, []byte(sec)) {
				agentSeenSecrets.Store(true)
			}
		}
		var req draftRequest
		_ = json.Unmarshal(raw, &req)
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(draftResponse{
			UID:     req.UID,
			Draft:   fmt.Sprintf("Scoped reply for UID %d (%s)", req.UID, req.Timezone),
			Meeting: &draftMeeting{Title: "Sync", Start: "2026-11-12 10:00", End: "2026-11-12 11:00"},
		})
	}))
	defer agentSrv.Close()

	fetcher := &v035FakeFetcher{batches: map[int64][]fetchedMessage{}}
	analyzer := func(ctx context.Context, from, subject, body string) (EmailDecision, error) {
		return EmailDecision{
			Sender:               from,
			Urgency:              "высокая",
			RequiresConfirmation: true,
			SuggestedAction:      "Проверить и ответить: " + subject,
		}, nil
	}

	calClient := &CalendarClient{URL: calSrv.URL, APIKey: calKey}
	app := &App{
		AgentURL:       agentSrv.URL,
		AgentKey:       "v035-agent-key",
		Calendar:       calClient,
		ScopedCalendar: calClient,
		Secrets:        box,
	}
	srv, users := setupThreeUserV035Env(t, app)
	app.SyncService = newMailSyncService(db, box, fetcher, analyzer)
	app.SyncService.events = app.ScopedEvents

	// 1. All 3 users concurrently update settings AND create independent mail accounts with unique secrets.
	var wg sync.WaitGroup
	errCh := make(chan error, 30)
	for _, u := range users {
		wg.Add(1)
		go func(u *v035User) {
			defer wg.Done()
			code, raw := v035Do(t, srv, http.MethodPatch, "/api/settings", u.token,
				fmt.Sprintf(`{"expected_version":1,"timezone":%q,"language":%q,"ai":{"auto_analyze":true,"reply_tone":"concise","signature":"Sig-%s"}}`, u.tz, u.lang, u.name), nil)
			if code != 200 {
				errCh <- fmt.Errorf("%s settings patch: %d %s", u.name, code, raw)
				return
			}
			accPayload := fmt.Sprintf(`{
				"provider":"imap",
				"display_name":"Mail %s",
				"sender":"%s@example.invalid",
				"imap_host":"imap.example.com",
				"imap_port":993,
				"imap_username":"%s@example.invalid",
				"imap_password":%q,
				"smtp_host":"smtp.example.com",
				"smtp_port":587,
				"smtp_username":"%s@example.invalid",
				"smtp_password":%q
			}`, u.name, u.name, u.name, u.imapPass, u.name, u.smtpPass)
			code, raw = v035Do(t, srv, http.MethodPost, "/api/accounts", u.token, accPayload, nil)
			if code != 201 {
				errCh <- fmt.Errorf("%s create account: %d %s", u.name, code, raw)
				return
			}
			for _, sec := range allSecrets {
				if bytes.Contains(raw, []byte(sec)) {
					errCh <- fmt.Errorf("secret leaked in createAccount response for %s", u.name)
				}
			}
			var created mailAccount
			if err := json.Unmarshal(raw, &created); err != nil {
				errCh <- err
				return
			}
			u.accountID = created.ID
		}(u)
	}
	wg.Wait()
	select {
	case err := <-errCh:
		t.Fatal(err)
	default:
	}

	// Seed identical IMAP UIDs (1, 2) for all 3 users, including Cyrillic subjects to verify R35-04.
	fetcher.mu.Lock()
	for _, u := range users {
		fetcher.batches[u.accountID] = []fetchedMessage{
			{
				UID:        1,
				From:       fmt.Sprintf("client-%s@example.invalid", u.name),
				Subject:    fmt.Sprintf("Встреча по проекту %s", u.name),
				ReceivedAt: time.Date(2026, 11, 10, 9, 0, 0, 0, time.UTC),
				Raw:        []byte("From: c@example.invalid\r\nSubject: Meet\r\n\r\nPRIVATE_BODY_" + u.name),
			},
			{
				UID:        2,
				From:       fmt.Sprintf("boss-%s@example.invalid", u.name),
				Subject:    fmt.Sprintf("Budget review %s", u.name),
				ReceivedAt: time.Date(2026, 11, 10, 10, 0, 0, 0, time.UTC),
				Raw:        []byte("From: b@example.invalid\r\nSubject: Budget\r\n\r\nBUDGET_BODY_" + u.name),
			},
		}
	}
	fetcher.mu.Unlock()

	// 2. Open concurrent GET /api/events?after=0 streams for all 3 users while all 3 trigger sync + AI analysis + calendar create!
	type streamRes struct {
		user   *v035User
		events []ScopedEvent
		err    error
	}
	streamOut := make(chan streamRes, 3)
	for _, u := range users {
		go func(u *v035User) {
			code, raw := v035Do(t, srv, http.MethodGet, "/api/events?after=0", u.token, "", nil)
			if code != 200 {
				streamOut <- streamRes{user: u, err: fmt.Errorf("events %s: %d %s", u.name, code, raw)}
				return
			}
			var payload struct {
				Events []ScopedEvent `json:"events"`
			}
			if err := json.Unmarshal(raw, &payload); err != nil {
				streamOut <- streamRes{user: u, err: err}
				return
			}
			streamOut <- streamRes{user: u, events: payload.Events}
		}(u)
	}
	time.Sleep(40 * time.Millisecond)

	// Concurrently sync mail (with AI analysis), create standalone calendar event (matching external_id & idempotency_key), and mutate settings!
	for _, u := range users {
		wg.Add(1)
		go func(u *v035User) {
			defer wg.Done()
			code, raw := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/accounts/%d/sync", u.accountID), u.token, "", nil)
			if code != 200 {
				errCh <- fmt.Errorf("%s sync: %d %s", u.name, code, raw)
				return
			}
			code, raw = v035Do(t, srv, http.MethodPost, "/api/calendar/events", u.token,
				fmt.Sprintf(`{"title":"Cal %s","start":"2026-11-11 10:00","end":"2026-11-11 11:00","external_id":"shared-ext-99","description":"CAL_SECRET_%s"}`, u.name, u.name),
				map[string]string{"Idempotency-Key": "shared-idem-99"})
			if code != 201 {
				errCh <- fmt.Errorf("%s cal create: %d %s", u.name, code, raw)
				return
			}
			var ce createdEvent
			_ = json.Unmarshal(raw, &ce)
			u.calID = ce.Event.ID

			code, raw = v035Do(t, srv, http.MethodPatch, "/api/settings", u.token,
				fmt.Sprintf(`{"expected_version":2,"sync":{"default_interval_seconds":%d}}`, 120+int(u.id)*30), nil)
			if code != 200 {
				errCh <- fmt.Errorf("%s settings v2->v3: %d %s", u.name, code, raw)
			}
		}(u)
	}
	wg.Wait()
	select {
	case err := <-errCh:
		t.Fatal(err)
	default:
	}

	// Verify all 3 users' email lists, AI analysis, Cyrillic search (R35-04), calendar lists, and settings are 100% isolated.
	for _, u := range users {
		code, raw := v035Do(t, srv, http.MethodGet, "/api/emails", u.token, "", nil)
		if code != 200 {
			t.Fatalf("%s list emails: %d", u.name, code)
		}
		var msgs []scopedMessage
		if err := json.Unmarshal(raw, &msgs); err != nil || len(msgs) != 2 {
			t.Fatalf("%s expected 2 emails, got %d (err=%v)", u.name, len(msgs), err)
		}
		for _, m := range msgs {
			u.msgIDs = append(u.msgIDs, m.ID)
			if m.AccountID != u.accountID || m.AnalysisStatus != "done" || !strings.Contains(m.Subject, u.name) {
				t.Fatalf("%s email corruption/leak: %+v", u.name, m)
			}
			for _, other := range users {
				if other.id != u.id && (strings.Contains(m.Body, other.name) || strings.Contains(m.Subject, other.name)) {
					t.Fatalf("cross-owner mail leak: %s saw %s data in %+v", u.name, other.name, m)
				}
			}
		}
		if bytes.Contains(raw, []byte("LEGACY_UNASSIGNED_SECRET")) {
			t.Fatalf("legacy unassigned email leaked to %s", u.name)
		}

		// R35-04: Cyrillic lowercase search finds owner's Cyrillic uppercase subject only.
		code, raw = v035Do(t, srv, http.MethodGet, "/api/emails?q=%D0%B2%D1%81%D1%82%D1%80%D0%B5%D1%87%D0%B0", u.token, "", nil)
		if code != 200 {
			t.Fatalf("%s cyrillic search failed: %d", u.name, code)
		}
		var found []scopedMessage
		_ = json.Unmarshal(raw, &found)
		if len(found) != 1 || !strings.Contains(found[0].Subject, u.name) {
			t.Fatalf("%s cyrillic search expected 1 owned match, got %+v", u.name, found)
		}

		// Calendar isolation & timezone verification.
		code, raw = v035Do(t, srv, http.MethodGet, "/api/calendar?from=2026-11-11&to=2026-11-12", u.token, "", nil)
		if code != 200 {
			t.Fatalf("%s calendar list: %d", u.name, code)
		}
		var calRes calendarListResult
		_ = json.Unmarshal(raw, &calRes)
		if len(calRes.Events) != 1 || calRes.Events[0].ID != u.calID || calRes.Timezone != u.tz {
			t.Fatalf("%s calendar isolation/tz mismatch: %+v", u.name, calRes)
		}

		// Settings isolation verification.
		code, raw = v035Do(t, srv, http.MethodGet, "/api/settings", u.token, "", nil)
		if code != 200 {
			t.Fatalf("%s settings get: %d", u.name, code)
		}
		var st userSettings
		_ = json.Unmarshal(raw, &st)
		if st.Version != 3 || st.Timezone != u.tz || st.Language != u.lang || st.AI.Signature != "Sig-"+u.name {
			t.Fatalf("%s settings mismatch: %+v", u.name, st)
		}
	}

	// Verify event stream isolation (R35-05): each user received ONLY their own account's events!
	for i := 0; i < 3; i++ {
		sr := <-streamOut
		if sr.err != nil {
			t.Fatal(sr.err)
		}
		if len(sr.events) == 0 {
			t.Fatalf("%s received zero scoped events", sr.user.name)
		}
		for _, ev := range sr.events {
			if ev.AccountID != 0 && ev.AccountID != sr.user.accountID {
				t.Fatalf("event leak: %s got event for account %d (own %d): %+v", sr.user.name, ev.AccountID, sr.user.accountID, ev)
			}
			if ev.UID != 0 && !slices.Contains(sr.user.msgIDs, ev.UID) {
				t.Fatalf("event leak: %s got event for foreign msg UID %d: %+v", sr.user.name, ev.UID, ev)
			}
			if ev.AggregateType == "calendar_event" && ev.AggregateID != sr.user.calID {
				t.Fatalf("event leak: %s got foreign calendar event %s", sr.user.name, ev.AggregateID)
			}
		}
	}

	// 3. Adversarial IDOR matrix across ALL 3 users (every pair i != j) + owner_id spoofing in body/query/header!
	for _, attacker := range users {
		// Spoofing owner_id in JSON body must be rejected (400) across mutating endpoints.
		for _, tc := range []struct {
			method, path, body string
		}{
			{http.MethodPost, "/api/accounts", `{"provider":"imap","sender":"x@example.invalid","owner_id":2}`},
			{http.MethodPatch, "/api/settings", `{"timezone":"UTC","owner_id":2}`},
			{http.MethodPost, "/api/calendar/events", `{"title":"X","start":"2026-11-15 10:00","owner_id":2}`},
		} {
			code, _ := v035Do(t, srv, tc.method, tc.path, attacker.token, tc.body, nil)
			if code != http.StatusBadRequest {
				t.Fatalf("body owner_id spoof %s %s expected 400, got %d", tc.method, tc.path, code)
			}
		}

		for _, victim := range users {
			if attacker.id == victim.id {
				continue
			}
			spoofHdr := map[string]string{"X-Owner-ID": fmt.Sprintf("%d", victim.id)}
			spoofQ := fmt.Sprintf("?owner_id=%d", victim.id)
			victimMsg := victim.msgIDs[0]

			// Cross-owner account endpoints -> 404.
			for _, ep := range []struct{ m, p, b string }{
				{http.MethodGet, fmt.Sprintf("/api/accounts/%d%s", victim.accountID, spoofQ), ""},
				{http.MethodPatch, fmt.Sprintf("/api/accounts/%d", victim.accountID), `{"display_name":"Hacked"}`},
				{http.MethodDelete, fmt.Sprintf("/api/accounts/%d", victim.accountID), ""},
				{http.MethodPost, fmt.Sprintf("/api/accounts/%d/disable", victim.accountID), ""},
				{http.MethodPost, fmt.Sprintf("/api/accounts/%d/enable", victim.accountID), ""},
				{http.MethodPost, fmt.Sprintf("/api/accounts/%d/default", victim.accountID), ""},
				{http.MethodPost, fmt.Sprintf("/api/accounts/%d/test", victim.accountID), ""},
				{http.MethodGet, fmt.Sprintf("/api/accounts/%d/sync", victim.accountID), ""},
				{http.MethodPost, fmt.Sprintf("/api/accounts/%d/sync", victim.accountID), ""},
				{http.MethodGet, fmt.Sprintf("/api/emails?account_id=%d&owner_id=%d", victim.accountID, victim.id), ""},
			} {
				code, _ := v035Do(t, srv, ep.m, ep.p, attacker.token, ep.b, spoofHdr)
				if code != http.StatusNotFound {
					t.Fatalf("IDOR (%s -> %s) %s %s expected 404, got %d", attacker.name, victim.name, ep.m, ep.p, code)
				}
			}

			// Cross-owner message endpoints -> 404.
			for _, ep := range []struct{ m, p, b string }{
				{http.MethodGet, fmt.Sprintf("/api/emails/%d%s", victimMsg, spoofQ), ""},
				{http.MethodDelete, fmt.Sprintf("/api/emails/%d", victimMsg), ""},
				{http.MethodPost, fmt.Sprintf("/api/emails/%d/confirm", victimMsg), ""},
				{http.MethodPost, fmt.Sprintf("/api/emails/%d/reject", victimMsg), ""},
				{http.MethodPost, fmt.Sprintf("/api/emails/%d/draft", victimMsg), `{"draft":"injected"}`},
				{http.MethodGet, fmt.Sprintf("/api/emails/%d/preview", victimMsg), ""},
				{http.MethodPost, fmt.Sprintf("/api/emails/%d/send", victimMsg), `{"preview_token":"1:deadbeef"}`},
				{http.MethodPost, fmt.Sprintf("/api/emails/%d/calendar", victimMsg), `{}`},
			} {
				code, _ := v035Do(t, srv, ep.m, ep.p, attacker.token, ep.b, spoofHdr)
				if code != http.StatusNotFound {
					t.Fatalf("IDOR (%s -> %s) %s %s expected 404, got %d", attacker.name, victim.name, ep.m, ep.p, code)
				}
			}

			// Cross-owner calendar endpoints -> 404.
			for _, ep := range []struct{ m, p, b string }{
				{http.MethodGet, fmt.Sprintf("/api/calendar/events/%s%s", victim.calID, spoofQ), ""},
				{http.MethodPatch, fmt.Sprintf("/api/calendar/events/%s", victim.calID), `{"title":"Hacked"}`},
				{http.MethodDelete, fmt.Sprintf("/api/calendar/events/%s", victim.calID), ""},
			} {
				code, _ := v035Do(t, srv, ep.m, ep.p, attacker.token, ep.b, spoofHdr)
				if code != http.StatusNotFound {
					t.Fatalf("IDOR (%s -> %s) %s %s expected 404, got %d", attacker.name, victim.name, ep.m, ep.p, code)
				}
			}
		}
	}

	// Verify zero mail secret leaks into Agent or Calendar MCP.
	if agentSeenSecrets.Load() {
		t.Fatal("mail secrets leaked to Agent!")
	}
	calState.mu.Lock()
	calSecretLeak := calState.seenMailSecrets
	calState.mu.Unlock()
	if calSecretLeak {
		t.Fatal("mail secrets leaked to Calendar MCP!")
	}
}

func TestV035RevocationDisableArchiveCalendarRestartAndCrashRecovery(t *testing.T) {
	box, err := newSecretBoxFromHex(strings.Repeat("c", 64))
	if err != nil {
		t.Fatal(err)
	}

	// Agent server that blocks Alice's draft until canceled so we can revoke all sessions mid-generation.
	aliceDraftStarted := make(chan struct{})
	aliceDraftCanceled := make(chan struct{})
	agentSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req draftRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		if strings.Contains(req.Subject, "ALICE_HOLD") {
			close(aliceDraftStarted)
			select {
			case <-r.Context().Done():
				close(aliceDraftCanceled)
				return
			case <-time.After(5 * time.Second):
			}
		}
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(draftResponse{UID: req.UID, Draft: "Normal reply"})
	}))
	defer agentSrv.Close()

	// Real restartable in-process Calendar MCP HTTP server backed by persistent state,
	// plus an abrupt mid-write TCP connection reset switch to test R35-03!
	const calKey = "v035-restart-cal-key"
	calState, calInner := newVerifiedMCPCalendarTestServer(t, calKey)
	var dropWriteConn atomic.Bool
	var calOffline atomic.Bool
	calProxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if calOffline.Load() {
			http.Error(w, "unavailable", http.StatusServiceUnavailable)
			return
		}
		body, _ := io.ReadAll(r.Body)
		r.Body = io.NopCloser(bytes.NewReader(body))
		if dropWriteConn.Load() && bytes.Contains(body, []byte(`"create_event"`)) {
			// Simulate abrupt Calendar MCP crash/restart right as write arrives (TCP close/reset).
			if hj, ok := w.(http.Hijacker); ok {
				conn, _, err := hj.Hijack()
				if err == nil {
					_ = conn.Close()
					return
				}
			}
		}
		proxyReq, _ := http.NewRequestWithContext(r.Context(), r.Method, calInner.URL+r.URL.RequestURI(), bytes.NewReader(body))
		proxyReq.Header = r.Header.Clone()
		resp, err := http.DefaultClient.Do(proxyReq)
		if err != nil {
			http.Error(w, "proxy error", http.StatusBadGateway)
			return
		}
		defer resp.Body.Close()
		for k, vals := range resp.Header {
			for _, v := range vals {
				w.Header().Add(k, v)
			}
		}
		w.WriteHeader(resp.StatusCode)
		_, _ = io.Copy(w, resp.Body)
	}))
	defer calProxy.Close()

	// Fetcher with blocking hooks for Alice's mid-sync revocation and Bob's mid-sync disable.
	aliceSyncStarted := make(chan struct{})
	bobSyncStarted := make(chan struct{})
	fetcher := &v035FakeFetcher{
		batches: map[int64][]fetchedMessage{},
		onFetch: func(ctx context.Context, acc mailAccount) error {
			switch acc.DisplayName {
			case "AliceSyncRevoke":
				select {
				case <-aliceSyncStarted:
				default:
					close(aliceSyncStarted)
				}
				<-ctx.Done()
				return ctx.Err()
			case "BobSyncDisable":
				select {
				case <-bobSyncStarted:
				default:
					close(bobSyncStarted)
				}
				<-ctx.Done()
				return ctx.Err()
			}
			return nil
		},
	}

	calClient := &CalendarClient{URL: calProxy.URL, APIKey: calKey}
	app := &App{
		AgentURL:       agentSrv.URL,
		AgentKey:       "v035-agent-key",
		Calendar:       calClient,
		ScopedCalendar: calClient,
		Secrets:        box,
	}
	srv, users := setupThreeUserV035Env(t, app)
	app.SyncService = newMailSyncService(db, box, fetcher, nil)
	app.SyncService.events = app.ScopedEvents
	alice, bob, charlie := users[0], users[1], users[2]

	// Create one account per user.
	accNames := []string{"AliceSyncRevoke", "BobSyncDisable", "CharlieArchive"}
	for i, u := range users {
		code, raw := v035Do(t, srv, http.MethodPost, "/api/accounts", u.token, fmt.Sprintf(`{
			"provider":"imap","display_name":%q,"sender":"%s@example.invalid",
			"imap_host":"imap.example.com","imap_port":993,"imap_password":%q,
			"smtp_host":"smtp.example.com","smtp_port":587,"smtp_password":%q
		}`, accNames[i], u.name, u.imapPass, u.smtpPass), nil)
		if code != 201 {
			t.Fatalf("create account %s: %d %s", u.name, code, raw)
		}
		var a mailAccount
		_ = json.Unmarshal(raw, &a)
		u.accountID = a.ID
		if _, err := db.Exec(`INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity) VALUES(?,?,'INBOX',500)`, u.id, u.accountID); err != nil {
			t.Fatal(err)
		}
	}

	// Seed owned messages for Alice, Bob, Charlie.
	seedMsg := func(u *v035User, uid uint32, subj, status string) int64 {
		res, err := db.Exec(`INSERT INTO messages(owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,meeting_title,meeting_start,meeting_end)
			VALUES(?,?,'INBOX',500,?,'peer@example.invalid',?,'body',1000,?,'Meet','2026-11-12 10:00','2026-11-12 11:00')`,
			u.id, u.accountID, uid, subj, status)
		if err != nil {
			t.Fatal(err)
		}
		id, _ := res.LastInsertId()
		return id
	}
	aliceMsg := seedMsg(alice, 10, "ALICE_HOLD", "pending")
	bobMsg1 := seedMsg(bob, 10, "BOB_CAL_CRASH", "draft_ready")
	bobMsg2 := seedMsg(bob, 11, "BOB_CAL_RETRY", "draft_ready")
	charlieMsg := seedMsg(charlie, 10, "CHARLIE_HIST", "draft_ready")
	if _, err := db.Exec(`UPDATE messages SET draft='Draft text' WHERE id=?`, charlieMsg); err != nil {
		t.Fatal(err)
	}

	// --- Scenario A: Alice revokes ALL sessions mid-generation, mid-sync (R35-02), and mid-event-stream! ---
	eventsCodeCh := make(chan int, 1)
	go func() {
		code, _ := v035Do(t, srv, http.MethodGet, "/api/events?after=0", alice.token2, "", nil)
		eventsCodeCh <- code
	}()
	syncCodeCh := make(chan int, 1)
	go func() {
		code, _ := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/accounts/%d/sync", alice.accountID), alice.token2, "", nil)
		syncCodeCh <- code
	}()
	code, _ := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/emails/%d/confirm", aliceMsg), alice.token, "", nil)
	if code != 202 {
		t.Fatalf("alice confirm expected 202, got %d", code)
	}

	select {
	case <-aliceDraftStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("alice draft did not start")
	}
	select {
	case <-aliceSyncStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("alice sync did not start")
	}

	// Alice revokes ALL sessions via token 1.
	code, _ = v035Do(t, srv, http.MethodPost, "/api/logout-all", alice.token, "", nil)
	if code != 204 {
		t.Fatalf("alice logout-all expected 204, got %d", code)
	}

	// Verify BOTH Alice sessions are dead, draft is canceled, active stream returns 401, mid-sync returns 401 (R35-02)!
	select {
	case <-aliceDraftCanceled:
	case <-time.After(2 * time.Second):
		t.Fatal("alice draft was not canceled on logout-all")
	}
	if evCode := <-eventsCodeCh; evCode != http.StatusUnauthorized {
		t.Fatalf("alice active event stream expected 401 after logout-all, got %d", evCode)
	}
	if syncCode := <-syncCodeCh; syncCode != http.StatusUnauthorized {
		t.Fatalf("alice mid-sync expected 401 after logout-all (R35-02), got %d", syncCode)
	}
	if c, _ := v035Do(t, srv, http.MethodGet, "/api/me", alice.token2, "", nil); c != 401 {
		t.Fatalf("alice second session still valid after logout-all: %d", c)
	}
	// Bob and Charlie sessions MUST remain unaffected!
	if c, _ := v035Do(t, srv, http.MethodGet, "/api/me", bob.token, "", nil); c != 200 {
		t.Fatalf("bob session broken by alice logout-all: %d", c)
	}
	if c, _ := v035Do(t, srv, http.MethodGet, "/api/me", charlie.token, "", nil); c != 200 {
		t.Fatalf("charlie session broken by alice logout-all: %d", c)
	}

	// --- Scenario B: Bob disables his mail account DURING an active sync! ---
	bobSyncDone := make(chan int, 1)
	go func() {
		c, _ := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/accounts/%d/sync", bob.accountID), bob.token, "", nil)
		bobSyncDone <- c
	}()
	select {
	case <-bobSyncStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("bob sync did not start")
	}
	code, raw := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/accounts/%d/disable", bob.accountID), bob.token, "", nil)
	if code != 200 {
		t.Fatalf("bob disable mid-sync expected 200, got %d: %s", code, raw)
	}
	<-bobSyncDone
	var bobAcc mailAccount
	_ = json.Unmarshal(raw, &bobAcc)
	if bobAcc.Enabled || bobAcc.Sync.Status != "disabled" {
		t.Fatalf("bob account should be disabled after mid-sync disable, got %+v", bobAcc)
	}

	// --- Scenario C: Charlie deletes/archives his mail account ---
	code, raw = v035Do(t, srv, http.MethodDelete, fmt.Sprintf("/api/accounts/%d", charlie.accountID), charlie.token, "", nil)
	if code != 200 {
		t.Fatalf("charlie archive expected 200, got %d: %s", code, raw)
	}
	var secretCount int
	if err := db.QueryRow(`SELECT count(*) FROM account_secrets WHERE owner_id=? AND account_id=?`, charlie.id, charlie.accountID).Scan(&secretCount); err != nil || secretCount != 0 {
		t.Fatalf("charlie secrets not purged on archive: count=%d err=%v", secretCount, err)
	}
	// Charlie cannot preview/send/sync archived account (409), but historical email stays readable to Charlie (200) and hidden from Bob (404).
	if c, _ := v035Do(t, srv, http.MethodGet, fmt.Sprintf("/api/emails/%d/preview", charlieMsg), charlie.token, "", nil); c != 409 {
		t.Fatalf("preview on archived account expected 409, got %d", c)
	}
	if c, _ := v035Do(t, srv, http.MethodGet, fmt.Sprintf("/api/emails/%d", charlieMsg), charlie.token, "", nil); c != 200 {
		t.Fatalf("charlie historical email should remain readable: %d", c)
	}
	if c, _ := v035Do(t, srv, http.MethodGet, fmt.Sprintf("/api/emails/%d", charlieMsg), bob.token, "", nil); c != 404 {
		t.Fatalf("bob accessed charlie archived email: %d", c)
	}

	// --- Scenario D: Calendar MCP abrupt crash/restart mid-write (R35-03) and clean recovery ---
	dropWriteConn.Store(true)
	code, raw = v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/emails/%d/calendar", bobMsg1), bob.token, `{}`, nil)
	if code != 503 || !bytes.Contains(raw, []byte("calendar_outcome_unknown")) {
		t.Fatalf("abrupt mid-write drop expected 503 calendar_outcome_unknown (R35-03), got %d: %s", code, raw)
	}
	// Blind retry on unknown email must be blocked with 409!
	dropWriteConn.Store(false)
	code, raw = v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/emails/%d/calendar", bobMsg1), bob.token, `{}`, nil)
	if code != 409 || !bytes.Contains(raw, []byte("calendar_outcome_unknown")) {
		t.Fatalf("retry on unknown calendar link expected 409, got %d: %s", code, raw)
	}

	// Calendar MCP completely offline before write -> 503 calendar_unavailable -> marks failed -> succeeds after restart!
	calOffline.Store(true)
	code, _ = v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/emails/%d/calendar", bobMsg2), bob.token, `{}`, nil)
	if code != 503 {
		t.Fatalf("offline calendar expected 503, got %d", code)
	}
	calOffline.Store(false)
	code, raw = v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/emails/%d/calendar", bobMsg2), bob.token, `{}`, nil)
	if code != 201 {
		t.Fatalf("calendar retry after restart expected 201, got %d: %s", code, raw)
	}
	calState.mu.Lock()
	totalCalEvents := len(calState.events)
	calState.mu.Unlock()
	if totalCalEvents != 1 {
		t.Fatalf("expected 1 persisted event after restart recovery, got %d", totalCalEvents)
	}

	// --- Scenario E: Core crash/restart recovery across ALL 3 users (R35-01) ---
	app.Wait()
	if _, err := db.Exec(`UPDATE messages SET status='drafting' WHERE id=?`, aliceMsg); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE messages SET status='sending' WHERE id=?`, bobMsg1); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status) VALUES(?,?,'INBOX','syncing')
		ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET status='syncing'`, bob.id, bob.accountID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`UPDATE messages SET calendar_status='adding' WHERE id=?`, charlieMsg); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT OR REPLACE INTO message_calendar_links(owner_id,message_id,idempotency_key,status) VALUES(?,?,'idem-crash','adding')`, charlie.id, charlieMsg); err != nil {
		t.Fatal(err)
	}

	// Multi-owner recovery (ownerLogin == "") must recover ALL 3 users atomically!
	if err := recoverScopedMail(context.Background(), db, ""); err != nil {
		t.Fatalf("multi-owner crash recovery failed: %v", err)
	}
	var aStatus, bStatus, bSync, cCalStatus, cLinkStatus string
	_ = db.QueryRow(`SELECT status FROM messages WHERE id=?`, aliceMsg).Scan(&aStatus)
	_ = db.QueryRow(`SELECT status FROM messages WHERE id=?`, bobMsg1).Scan(&bStatus)
	_ = db.QueryRow(`SELECT status FROM mail_account_sync_state WHERE owner_id=? AND account_id=? AND folder='INBOX'`, bob.id, bob.accountID).Scan(&bSync)
	_ = db.QueryRow(`SELECT calendar_status FROM messages WHERE id=?`, charlieMsg).Scan(&cCalStatus)
	_ = db.QueryRow(`SELECT status FROM message_calendar_links WHERE owner_id=? AND message_id=?`, charlie.id, charlieMsg).Scan(&cLinkStatus)

	if aStatus != "draft_failed" || bStatus != "send_unknown" || bSync != "idle" || cCalStatus != "unknown" || cLinkStatus != "unknown" {
		t.Fatalf("unexpected crash recovery states: alice=%s bob=%s bobSync=%s charlieCal=%s charlieLink=%s",
			aStatus, bStatus, bSync, cCalStatus, cLinkStatus)
	}

	// Verify SQLite integrity & foreign keys after all concurrent + crash recovery scenarios.
	var integrity string
	if err := db.QueryRow(`PRAGMA integrity_check`).Scan(&integrity); err != nil || integrity != "ok" {
		t.Fatalf("integrity_check failed: %q err=%v", integrity, err)
	}
	fkRows, err := db.Query(`PRAGMA foreign_key_check`)
	if err != nil {
		t.Fatal(err)
	}
	defer fkRows.Close()
	if fkRows.Next() {
		t.Fatal("foreign_key_check reported violations after v0.3.5 scenarios")
	}
}

func TestV035TestAccountConnectionRevocationReturns401(t *testing.T) {
	box, err := newSecretBoxFromHex(strings.Repeat("d", 64))
	if err != nil {
		t.Fatal(err)
	}
	started := make(chan struct{})
	tester := v035BlockingConnTester{
		onTest: func(ctx context.Context) error {
			close(started)
			<-ctx.Done()
			return ctx.Err()
		},
	}
	app := &App{Secrets: box, ConnectionTester: tester}
	srv, users := setupThreeUserV035Env(t, app)
	alice := users[0]

	code, raw := v035Do(t, srv, http.MethodPost, "/api/accounts", alice.token, `{
		"provider":"imap","display_name":"TestRevoke","sender":"a@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_password":"secret"
	}`, nil)
	if code != 201 {
		t.Fatalf("create account: %d %s", code, raw)
	}
	var a mailAccount
	_ = json.Unmarshal(raw, &a)

	resCh := make(chan int, 1)
	go func() {
		c, _ := v035Do(t, srv, http.MethodPost, fmt.Sprintf("/api/accounts/%d/test", a.ID), alice.token, "", nil)
		resCh <- c
	}()
	select {
	case <-started:
	case <-time.After(2 * time.Second):
		t.Fatal("connection test did not start")
	}
	c, _ := v035Do(t, srv, http.MethodPost, "/api/logout", alice.token, "", nil)
	if c != 204 {
		t.Fatalf("logout expected 204, got %d", c)
	}
	if got := <-resCh; got != http.StatusUnauthorized {
		t.Fatalf("mid-test session revocation expected 401 (R35-02), got %d", got)
	}
}

type v035BlockingConnTester struct {
	onTest func(ctx context.Context) error
}

func (b v035BlockingConnTester) TestIMAP(ctx context.Context, _ mailAccount, _ string) error {
	return b.onTest(ctx)
}

func (b v035BlockingConnTester) TestSMTP(ctx context.Context, _ mailAccount, _ string) error {
	return errors.New("unused")
}
