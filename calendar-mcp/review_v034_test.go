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
	"sync"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func TestReviewV034AuthHardeningInjectionQueryAndNegativeTTL(t *testing.T) {
	loc, _ := time.LoadLocation("Europe/Moscow")
	const key = "review-v034-calendar-secret"
	auth := &ServiceAuthenticator{
		CoreKey:    key,
		DefaultLoc: loc,
		Nonces:     NewMemoryNonceStore(),
	}
	handler := auth.Middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	}))
	srv := httptest.NewServer(handler)
	defer srv.Close()

	signRaw := func(rawClaims []byte, body []byte, targetPath string) *http.Request {
		payload := base64.RawURLEncoding.EncodeToString(rawClaims)
		mac := hmac.New(sha256.New, []byte(key))
		mac.Write([]byte("aisec-calendar-v1:"))
		mac.Write([]byte(payload))
		req, err := http.NewRequest(http.MethodPost, srv.URL+targetPath, bytes.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", serviceAuthScheme+payload+"."+hex.EncodeToString(mac.Sum(nil)))
		return req
	}

	now := time.Now().Unix()

	// R34-01a: JSON Unicode-escaped "\u006fwner_id" must be rejected even though raw bytes lack literal "owner_id".
	unicodeBody := []byte(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_events","arguments":{"\u006fwner_id":2,"from":"2026-10-01","to":"2026-10-02"}}}`)
	sumUnicode := sha256.Sum256(unicodeBody)
	claimsUnicode, _ := json.Marshal(ServiceClaims{
		Version: 1, Issuer: "core", OwnerID: 1, Scopes: []string{ScopeCalendarRead},
		IssuedAt: now, ExpiresAt: now + 60, Nonce: "nonce-unicode-escape-0001",
		Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sumUnicode[:]),
	})
	resp, err := http.DefaultClient.Do(signRaw(claimsUnicode, unicodeBody, "/mcp"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("unicode-escaped owner_id expected 400, got %d", resp.StatusCode)
	}

	// R34-01b: JSON-RPC batch array containing nested owner_id must be rejected.
	batchBody := []byte(`[{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_events","arguments":{"owner_id":2}}}]`)
	sumBatch := sha256.Sum256(batchBody)
	claimsBatch, _ := json.Marshal(ServiceClaims{
		Version: 1, Issuer: "core", OwnerID: 1, Scopes: []string{ScopeCalendarRead},
		IssuedAt: now, ExpiresAt: now + 60, Nonce: "nonce-batch-owner-id-0001",
		Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sumBatch[:]),
	})
	resp, err = http.DefaultClient.Do(signRaw(claimsBatch, batchBody, "/mcp"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("batch array owner_id injection expected 400, got %d", resp.StatusCode)
	}

	// R34-01c: Trailing JSON after claims object must be rejected with 401.
	validBody := []byte(`{"jsonrpc":"2.0","id":1,"method":"ping"}`)
	sumValid := sha256.Sum256(validBody)
	baseClaims, _ := json.Marshal(ServiceClaims{
		Version: 1, Issuer: "core", OwnerID: 1, Scopes: []string{ScopeCalendarRead},
		IssuedAt: now, ExpiresAt: now + 60, Nonce: "nonce-trailing-json-0001",
		Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sumValid[:]),
	})
	trailingClaims := append(baseClaims, []byte(`{"extra":true}`)...)
	resp, err = http.DefaultClient.Do(signRaw(trailingClaims, validBody, "/mcp"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("trailing JSON in claims expected 401, got %d", resp.StatusCode)
	}

	// R34-01d: Negative TTL (iat > exp, both within skew/future) must be rejected with 401.
	negClaims, _ := json.Marshal(ServiceClaims{
		Version: 1, Issuer: "core", OwnerID: 1, Scopes: []string{ScopeCalendarRead},
		IssuedAt: now + 20, ExpiresAt: now + 10, Nonce: "nonce-negative-ttl-0001",
		Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sumValid[:]),
	})
	resp, err = http.DefaultClient.Do(signRaw(negClaims, validBody, "/mcp"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("negative TTL (iat > exp) expected 401, got %d", resp.StatusCode)
	}

	// R34-02: Unsigned query parameter tampering (?foo=bar) must be rejected with 400.
	queryClaims, _ := json.Marshal(ServiceClaims{
		Version: 1, Issuer: "core", OwnerID: 1, Scopes: []string{ScopeCalendarRead},
		IssuedAt: now, ExpiresAt: now + 60, Nonce: "nonce-query-tamper-0001",
		Method: http.MethodPost, Path: "/mcp", BodySHA256: hex.EncodeToString(sumValid[:]),
	})
	resp, err = http.DefaultClient.Do(signRaw(queryClaims, validBody, "/mcp?foo=bar"))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("unsigned query parameter expected 400, got %d", resp.StatusCode)
	}
}

func TestReviewV034StatelessMCPPreventsSessionFixation(t *testing.T) {
	ctx := context.Background()
	loc, _ := time.LoadLocation("Europe/Moscow")
	cal, err := NewSQLiteCalendar(filepath.Join(t.TempDir(), "calendar.db"), loc)
	if err != nil {
		t.Fatal(err)
	}
	defer cal.Close()

	const key = "review-v034-stateless-key"
	server := newMCPServer(cal, loc)
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, &mcp.StreamableHTTPOptions{
		Stateless:    true,
		JSONResponse: true,
	})
	auth := &ServiceAuthenticator{CoreKey: key, DefaultLoc: loc, Nonces: cal.NonceStore()}
	var seenSessionIDs []string
	var mu sync.Mutex
	srv := httptest.NewServer(auth.Middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, r)
		mu.Lock()
		if sid := rec.Header().Get("Mcp-Session-Id"); sid != "" {
			seenSessionIDs = append(seenSessionIDs, sid)
		}
		mu.Unlock()
		for k, vals := range rec.Header() {
			for _, v := range vals {
				w.Header().Add(k, v)
			}
		}
		w.WriteHeader(rec.Code)
		_, _ = w.Write(rec.Body.Bytes())
	})))
	defer srv.Close()

	// Verify two owners can call tools concurrently over stateless MCP without any Mcp-Session-Id state.
	for _, ownerID := range []int64{1, 2} {
		session := connectMCP(t, srv.URL, signedTransport{
			key:      key,
			issuer:   "core",
			ownerID:  ownerID,
			scopes:   []string{ScopeCalendarRead, ScopeCalendarWrite},
			timezone: "Europe/Moscow",
			language: "ru",
		})
		res, err := session.CallTool(ctx, &mcp.CallToolParams{
			Name: "create_event",
			Arguments: map[string]any{
				"title": fmt.Sprintf("Owner %d Event", ownerID),
				"start": "2026-10-28 11:00",
				"end":   "2026-10-28 12:00",
			},
		})
		if err != nil || res.IsError {
			t.Fatalf("owner %d create_event failed: err=%v res=%+v", ownerID, err, res)
		}
	}

	if len(seenSessionIDs) != 0 {
		t.Fatalf("expected stateless MCP server to emit zero Mcp-Session-Id headers, got %v", seenSessionIDs)
	}
}

func TestReviewV034IdempotencyLiveStateCyrillicSearchYearBoundsAndConcurrency(t *testing.T) {
	ctx := context.Background()
	loc, _ := time.LoadLocation("Europe/Moscow")
	cal, err := NewSQLiteCalendar(filepath.Join(t.TempDir(), "calendar.db"), loc)
	if err != nil {
		t.Fatal(err)
	}
	defer cal.Close()

	// R34-04a: Idempotency hit after UpdateOwnerEvent must return LIVE event (updated title + revision=2).
	start := time.Date(2026, 10, 28, 10, 0, 0, 0, loc)
	end := time.Date(2026, 10, 28, 11, 0, 0, 0, loc)
	created, _, err := cal.CreateOwnerEvent(ctx, 1, Event{
		Title: "Встреча с Васей", Start: start, End: end, Description: "Обсудить Архитектуру",
	}, "idem-live-1", true, loc)
	if err != nil {
		t.Fatalf("create failed: %v", err)
	}
	newTitle := "Встреча с Васей (перенесена)"
	updated, _, err := cal.UpdateOwnerEvent(ctx, 1, created.ID, EventPatch{Title: &newTitle}, loc)
	if err != nil {
		t.Fatalf("update failed: %v", err)
	}
	retried, _, err := cal.CreateOwnerEvent(ctx, 1, Event{
		Title: "Встреча с Васей", Start: start, End: end, Description: "Обсудить Архитектуру",
	}, "idem-live-1", true, loc)
	if err != nil {
		t.Fatalf("idempotent retry failed: %v", err)
	}
	if retried.ID != created.ID || retried.Title != newTitle || retried.Revision != updated.Revision {
		t.Fatalf("idempotency returned stale snapshot: got id=%s title=%q rev=%d, want title=%q rev=%d",
			retried.ID, retried.Title, retried.Revision, newTitle, updated.Revision)
	}

	// R34-11a: Cyrillic case-insensitive search (SQLite lower() is ASCII-only).
	found, err := cal.SearchOwnerEvents(ctx, 1, "встреча", nil, nil, loc)
	if err != nil || len(found) != 1 || found[0].ID != created.ID {
		t.Fatalf("Cyrillic lowercase search failed: err=%v found=%+v", err, found)
	}
	foundDesc, err := cal.SearchOwnerEvents(ctx, 1, "АРХИТЕКТУРУ", nil, nil, loc)
	if err != nil || len(foundDesc) != 1 || foundDesc[0].ID != created.ID {
		t.Fatalf("Cyrillic uppercase description search failed: err=%v found=%+v", err, foundDesc)
	}

	// R34-04b: Deleting event purges idempotency record so retry creates a real live event instead of returning a deleted ghost.
	if err := cal.DeleteOwnerEvent(ctx, 1, created.ID); err != nil {
		t.Fatalf("delete failed: %v", err)
	}
	recreated, _, err := cal.CreateOwnerEvent(ctx, 1, Event{
		Title: "Встреча с Васей", Start: start, End: end, Description: "Обсудить Архитектуру",
	}, "idem-live-1", true, loc)
	if err != nil {
		t.Fatalf("recreate after delete failed: %v", err)
	}
	if recreated.ID == created.ID {
		t.Fatalf("retry after delete resurrected deleted ghost event ID %s", created.ID)
	}
	if _, err := cal.GetOwnerEvent(ctx, 1, recreated.ID, loc); err != nil {
		t.Fatalf("recreated event does not actually exist in DB: %v", err)
	}

	// R34-11b: RFC3339 year bounds [1970, 2100].
	for _, bad := range []string{"0001-01-01T00:00:00Z", "1969-12-31T23:59:59Z", "2101-01-01T00:00:00Z", "9999-12-31T23:59:59Z"} {
		if _, _, err := parseStrictTime(bad, loc); err == nil {
			t.Fatalf("expected RFC3339 out-of-range year %q to be rejected", bad)
		}
	}

	// Concurrent multi-owner SQLite writes + nonce consumption must not fail with SQLITE_BUSY or leak across owners.
	var wg sync.WaitGroup
	errs := make(chan error, 20)
	nonces := cal.NonceStore()
	for owner := int64(10); owner < 14; owner++ {
		for j := 0; j < 5; j++ {
			wg.Add(1)
			go func(oid int64, idx int) {
				defer wg.Done()
				fresh, nerr := nonces.Consume(ctx, fmt.Sprintf("concurrent-nonce-%d-%d-abcdef", oid, idx), oid, ScopeCalendarWrite, time.Now().Unix()+60, time.Now().Unix())
				if nerr != nil || !fresh {
					errs <- fmt.Errorf("nonce owner=%d idx=%d fresh=%v err=%v", oid, idx, fresh, nerr)
					return
				}
				s := time.Date(2026, 11, 10, 9+idx, 0, 0, 0, loc)
				e := s.Add(30 * time.Minute)
				_, _, cerr := cal.CreateOwnerEvent(ctx, oid, Event{
					Title: fmt.Sprintf("Owner %d Slot %d", oid, idx),
					Start: s, End: e,
				}, fmt.Sprintf("k-%d-%d", oid, idx), true, loc)
				if cerr != nil {
					errs <- fmt.Errorf("create owner=%d idx=%d: %w", oid, idx, cerr)
				}
			}(owner, j)
		}
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
	for owner := int64(10); owner < 14; owner++ {
		evs, err := cal.ListOwnerEvents(ctx, owner, time.Date(2026, 11, 10, 0, 0, 0, 0, loc), time.Date(2026, 11, 11, 0, 0, 0, 0, loc), loc)
		if err != nil || len(evs) != 5 {
			t.Fatalf("owner %d expected 5 concurrent events, got %d (err=%v)", owner, len(evs), err)
		}
	}
}
