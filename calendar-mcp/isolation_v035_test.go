package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestV035ThreeUsersConcurrentCalendarIsolationRestartAndReplayPersistence(t *testing.T) {
	ctx := context.Background()
	loc, _ := time.LoadLocation("Europe/Moscow")
	dbPath := filepath.Join(t.TempDir(), "calendar-v035.db")

	cal, err := NewSQLiteCalendar(dbPath, loc)
	if err != nil {
		t.Fatal(err)
	}

	// Seed an unassigned historical event (owner_id IS NULL): must NEVER leak to any of the 3 owners.
	if _, err := cal.db.ExecContext(ctx, `INSERT INTO events(id,owner_id,title,start_unix,end_unix,description)
		VALUES('legacy-unassigned-1', NULL, 'LEGACY_HISTORY_SECRET', ?, ?, 'secret-history')`,
		time.Date(2026, 11, 15, 10, 0, 0, 0, loc).Unix(),
		time.Date(2026, 11, 15, 11, 0, 0, 0, loc).Unix()); err != nil {
		t.Fatal(err)
	}

	const coreKey = "v035-cal-core-key"
	const agentROKey = "v035-cal-agent-ro-key"
	startServer := func(c *SQLiteCalendar) *httptest.Server {
		server := newMCPServer(c, loc)
		handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
			Stateless:    true,
			JSONResponse: true,
		})
		auth := &ServiceAuthenticator{
			CoreKey:    coreKey,
			AgentROKey: agentROKey,
			DefaultLoc: loc,
			Nonces:     c.NonceStore(),
		}
		return httptest.NewServer(auth.Middleware(handler))
	}

	srv := startServer(cal)

	type ownerSpec struct {
		id   int64
		tz   string
		lang string
	}
	owners := []ownerSpec{
		{id: 1, tz: "Asia/Tokyo", lang: "en"},
		{id: 2, tz: "America/New_York", lang: "ru"},
		{id: 3, tz: "Europe/Moscow", lang: "ru"},
	}

	// 1. All 3 owners concurrently create events with identical external_id and idempotency_key.
	createdIDs := make(map[int64]string)
	var mu sync.Mutex
	var wg sync.WaitGroup
	errCh := make(chan error, 30)

	for _, o := range owners {
		wg.Add(1)
		go func(o ownerSpec) {
			defer wg.Done()
			session := connectMCP(t, srv.URL, signedTransport{
				key:      coreKey,
				issuer:   "core",
				ownerID:  o.id,
				scopes:   []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
				timezone: o.tz,
				language: o.lang,
			})
			res, err := session.CallTool(ctx, &mcp.CallToolParams{
				Name: "create_event",
				Arguments: map[string]any{
					"title":              fmt.Sprintf("Встреча Owner %d", o.id),
					"start":              "2026-11-15 10:00",
					"end":                "2026-11-15 11:00",
					"description":        fmt.Sprintf("SECRET_DESC_OWNER_%d", o.id),
					"external_id":        "shared-external-001",
					"idempotency_key":    "shared-idem-001",
					"reject_on_conflict": true,
				},
			})
			if err != nil || res.IsError {
				errCh <- fmt.Errorf("owner %d create failed: err=%v res=%+v", o.id, err, res)
				return
			}
			var out map[string]any
			_ = json.Unmarshal([]byte(res.Content[0].(*mcp.TextContent).Text), &out)
			ev := out["event"].(map[string]any)
			mu.Lock()
			createdIDs[o.id] = ev["id"].(string)
			mu.Unlock()
		}(o)
	}
	wg.Wait()
	select {
	case err := <-errCh:
		t.Fatal(err)
	default:
	}

	// 2. Verify cross-owner isolation across all 3 owners (list, search, get, update, delete) AND zero legacy leakage.
	for _, o := range owners {
		session := connectMCP(t, srv.URL, signedTransport{
			key: coreKey, issuer: "core", ownerID: o.id,
			scopes:   []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
			timezone: o.tz, language: o.lang,
		})
		listed, isErr := callMCPTool(t, session, "list_events", map[string]any{"from": "2026-11-15", "to": "2026-11-16"})
		if isErr {
			t.Fatalf("owner %d list failed: %+v", o.id, listed)
		}
		events := listed["events"].([]any)
		if len(events) != 1 || events[0].(map[string]any)["id"] != createdIDs[o.id] {
			t.Fatalf("owner %d list leaked/missed events: %+v", o.id, events)
		}

		// Cyrillic search must find ONLY this owner's event, never legacy or other owners.
		searched, isErr := callMCPTool(t, session, "search_events", map[string]any{"q": "встреча"})
		if isErr || len(searched["events"].([]any)) != 1 {
			t.Fatalf("owner %d cyrillic search mismatch: isErr=%v out=%+v", o.id, isErr, searched)
		}
		legacySearch, isErr := callMCPTool(t, session, "search_events", map[string]any{"q": "LEGACY_HISTORY_SECRET"})
		if isErr || len(legacySearch["events"].([]any)) != 0 {
			t.Fatalf("owner %d saw legacy unassigned event: %+v", o.id, legacySearch)
		}

		// Attempt get/update/delete of every other owner's event -> not_found!
		for _, other := range owners {
			if other.id == o.id {
				continue
			}
			for _, tool := range []struct {
				name string
				args map[string]any
			}{
				{"get_event", map[string]any{"id": createdIDs[other.id]}},
				{"update_event", map[string]any{"id": createdIDs[other.id], "title": "Hijacked"}},
				{"delete_event", map[string]any{"id": createdIDs[other.id]}},
			} {
				out, isErr := callMCPTool(t, session, tool.name, tool.args)
				if !isErr || out["code"] != "not_found" {
					t.Fatalf("owner %d %s on owner %d expected not_found, got isErr=%v out=%+v", o.id, tool.name, other.id, isErr, out)
				}
			}
		}
	}

	// 3. Adversarial check: Agent issuer attempting write/delete scope must get 403 Forbidden.
	rawBody := []byte(`{"jsonrpc":"2.0","id":1,"method":"ping"}`)
	sum := sha256.Sum256(rawBody)
	now := time.Now().Unix()
	sign := func(key, issuer string, scopes []string, nonce string) string {
		rawClaims, _ := json.Marshal(ServiceClaims{
			Version: 1, Issuer: issuer, OwnerID: 1, Scopes: scopes,
			IssuedAt: now, ExpiresAt: now + 60, Nonce: nonce,
			Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sum[:]),
		})
		payload := base64.RawURLEncoding.EncodeToString(rawClaims)
		mac := hmac.New(sha256.New, []byte(key))
		mac.Write([]byte("aisec-calendar-v1:"))
		mac.Write([]byte(payload))
		return serviceAuthScheme + payload + "." + hex.EncodeToString(mac.Sum(nil))
	}
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp", bytes.NewReader(rawBody))
	req.Header.Set("Authorization", sign(agentROKey, "agent", []string{ScopeCalendarWrite}, "agent-escalate-nonce-0001"))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("agent issuer with calendar:write expected 403, got %d", resp.StatusCode)
	}

	// 4. Consume a signed nonce, then RESTART Calendar MCP on the SAME SQLite file and replay that token!
	replayAuth := sign(coreKey, "core", []string{ScopeCalendarRead}, "persist-replay-nonce-0001")
	req1, _ := http.NewRequest(http.MethodPost, srv.URL+"/mcp", bytes.NewReader(rawBody))
	req1.Header.Set("Authorization", replayAuth)
	r1, err := http.DefaultClient.Do(req1)
	if err != nil {
		t.Fatal(err)
	}
	r1.Body.Close()
	if r1.StatusCode == http.StatusUnauthorized {
		t.Fatalf("first valid signed request unexpectedly failed with 401")
	}

	// Simulate Calendar MCP process restart!
	srv.Close()
	if err := cal.Close(); err != nil {
		t.Fatal(err)
	}
	cal2, err := NewSQLiteCalendar(dbPath, loc)
	if err != nil {
		t.Fatal(err)
	}
	defer cal2.Close()
	srv2 := startServer(cal2)
	defer srv2.Close()

	// Replay captured token AFTER restart -> MUST STILL BE REJECTED (401) because nonces persist in SQLite!
	req2, _ := http.NewRequest(http.MethodPost, srv2.URL+"/mcp", bytes.NewReader(rawBody))
	req2.Header.Set("Authorization", replayAuth)
	r2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatal(err)
	}
	r2.Body.Close()
	if r2.StatusCode != http.StatusUnauthorized {
		t.Fatalf("replayed token after Calendar MCP restart expected 401, got %d", r2.StatusCode)
	}

	// Verify all 3 owners' events survived restart and legacy unassigned event stayed unassigned & hidden.
	for _, o := range owners {
		evs, err := cal2.ListOwnerEvents(ctx, o.id, time.Date(2026, 11, 14, 0, 0, 0, 0, loc), time.Date(2026, 11, 17, 0, 0, 0, 0, loc), loc)
		if err != nil || len(evs) != 1 || evs[0].ID != createdIDs[o.id] || !strings.Contains(evs[0].Description, fmt.Sprintf("SECRET_DESC_OWNER_%d", o.id)) {
			t.Fatalf("post-restart owner %d events corrupted: err=%v evs=%+v", o.id, err, evs)
		}
	}
	var nullCount int
	if err := cal2.db.QueryRowContext(ctx, `SELECT count(*) FROM events WHERE owner_id IS NULL`).Scan(&nullCount); err != nil || nullCount != 1 {
		t.Fatalf("expected 1 preserved unassigned historical event, got %d (err=%v)", nullCount, err)
	}
}
