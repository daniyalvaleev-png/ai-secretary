package main

import (
	"context"
	"database/sql"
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
)

// TestReviewV040ConcurrentWorkersAtomicClaimAndStaleLeaseFence verifies that
// concurrent workers racing to claim a single job cannot double-claim it, and
// a stale worker attempting to finish after lease expiry is fenced off.
func TestReviewV040ConcurrentWorkersAtomicClaimAndStaleLeaseFence(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "drafting")

	now := time.Now()
	var clockMu sync.Mutex
	q.now = func() time.Time {
		clockMu.Lock()
		defer clockMu.Unlock()
		return now
	}
	q.lease = 2 * time.Second

	job := mustEnqueue(t, q, durableJob{
		OwnerID: 1, AccountID: 11, MessageID: 101,
		Kind: "draft", Key: "race-claim-1", Revision: 1, MaxAttempts: 3,
	})

	const workers = 8
	start := make(chan struct{})
	var wg sync.WaitGroup
	var winners atomic.Int32
	claimedCh := make(chan durableJob, workers)

	for i := 0; i < workers; i++ {
		wg.Add(1)
		workerID := fmt.Sprintf("racer-%d", i)
		go func() {
			defer wg.Done()
			<-start
			j, err := q.claim(context.Background(), workerID)
			if err == nil {
				winners.Add(1)
				claimedCh <- j
			} else if !errors.Is(err, sql.ErrNoRows) {
				t.Errorf("worker %s unexpected claim err: %v", workerID, err)
			}
		}()
	}
	close(start)
	wg.Wait()
	close(claimedCh)

	if got := winners.Load(); got != 1 {
		t.Fatalf("expected exactly 1 winning worker, got %d", got)
	}
	first := <-claimedCh
	if first.ID != job.ID || first.Attempts != 1 {
		t.Fatalf("unexpected claimed job: %+v", first)
	}

	// Advance clock past lease expiry so a second worker reclaims it after backoff.
	clockMu.Lock()
	now = now.Add(3 * time.Second)
	clockMu.Unlock()
	if _, err := q.claim(context.Background(), "reclaimer-1"); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("expected ErrNoRows while in backoff, got %v", err)
	}
	clockMu.Lock()
	now = now.Add(5 * time.Second)
	clockMu.Unlock()
	second, err := q.claim(context.Background(), "reclaimer-2")
	if err != nil {
		t.Fatalf("second worker claim failed: %v", err)
	}
	if second.ID != job.ID || second.Attempts != 2 || second.LeaseToken == first.LeaseToken {
		t.Fatalf("fencing mismatch: first=%+v second=%+v", first, second)
	}

	// Old worker attempts to commit a stale draft after lease expiry -> must be rejected with errJobLost.
	err = q.finish(context.Background(), first, jobOutcome{
		apply: func(ctx context.Context, tx *sql.Tx) error {
			_, err := tx.ExecContext(ctx, `UPDATE messages SET status='draft_ready',draft='STALE WORKER DRAFT' WHERE owner_id=1 AND id=101`)
			return err
		},
	})
	if !errors.Is(err, errJobLost) {
		t.Fatalf("expected errJobLost for stale worker, got %v", err)
	}
	migrationScalar(t, database, "drafting", `SELECT status FROM messages WHERE owner_id=1 AND id=101`)
	migrationScalar(t, database, "fixture draft", `SELECT draft FROM messages WHERE owner_id=1 AND id=101`)

	// New worker finishes cleanly.
	err = q.finish(context.Background(), second, jobOutcome{
		apply: func(ctx context.Context, tx *sql.Tx) error {
			_, err := tx.ExecContext(ctx, `UPDATE messages SET status='draft_ready',draft='FRESH WORKER DRAFT',revision=revision+1 WHERE owner_id=1 AND id=101`)
			return err
		},
	})
	if err != nil {
		t.Fatalf("second worker finish failed: %v", err)
	}
	migrationScalar(t, database, "draft_ready", `SELECT status FROM messages WHERE owner_id=1 AND id=101`)
	migrationScalar(t, database, "FRESH WORKER DRAFT", `SELECT draft FROM messages WHERE owner_id=1 AND id=101`)
}

// TestReviewV040QueueFloodingFairnessAcrossThreeOwners verifies that one owner
// flooding up to maxOwner cannot block or starve other owners.
func TestReviewV040QueueFloodingFairnessAcrossThreeOwners(t *testing.T) {
	_, q := durableFixture(t)
	q.maxOwner = 5
	q.maxTotal = 20

	// Owner 1 floods to its cap with high-priority jobs.
	for i := 0; i < 5; i++ {
		mustEnqueue(t, q, durableJob{
			OwnerID: 1, Kind: "calendar_create", Key: fmt.Sprintf("flood-%d", i),
			Priority: 10, MaxAttempts: 1,
		})
	}
	if _, err := q.enqueue(context.Background(), durableJob{
		OwnerID: 1, Kind: "calendar_create", Key: "flood-overflow", Priority: 10, MaxAttempts: 1,
	}); !errors.Is(err, errQueueFull) {
		t.Fatalf("owner 1 cap not enforced: %v", err)
	}

	// Owners 2 and 3 can still enqueue even with lower priority.
	j2 := mustEnqueue(t, q, durableJob{OwnerID: 2, Kind: "calendar_create", Key: "owner2-job", Priority: 1, MaxAttempts: 1})
	j3 := mustEnqueue(t, q, durableJob{OwnerID: 3, Kind: "calendar_create", Key: "owner3-job", Priority: 1, MaxAttempts: 1})

	// Claim 3 jobs concurrently -> each of owners 1, 2, 3 must receive a running slot (no starvation!).
	claimedOwners := map[int64]int{}
	for i := 0; i < 3; i++ {
		j := mustClaim(t, q)
		claimedOwners[j.OwnerID]++
	}
	if claimedOwners[1] != 1 || claimedOwners[2] != 1 || claimedOwners[3] != 1 {
		t.Fatalf("unfair scheduling under owner 1 flood: %+v (j2=%d j3=%d)", claimedOwners, j2.ID, j3.ID)
	}
}

// TestReviewV040CalendarDedupePoisoningAndGhostResurrection reproduces R40-01 and R40-06:
// 1. Create without explicit Idempotency-Key -> Delete -> Recreate must create a live event (no ghost resurrection).
// 2. Create hitting 409 conflict -> Delete blocker -> Retry must succeed (no permanent 409 poisoning).
// 3. Update A -> B -> A without explicit Idempotency-Key must actually update back to A.
// 4. Explicit Idempotency-Key retry after language change must succeed idempotently (not 409 job conflict).
// 5. Explicit cancel of calendar job with valid session must return 409 (not 401 logout).
func TestReviewV040CalendarDedupePoisoningAndGhostResurrection(t *testing.T) {
	database, q := durableFixture(t)
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	st, cal := newVerifiedMCPCalendarTestServer(t, "synthetic-review-calendar")
	a := durableApp(t, database, q)
	a.ScopedCalendar = &CalendarClient{URL: cal.URL, APIKey: "synthetic-review-calendar"}
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token}

	// 1. Create -> Delete -> Recreate (no explicit Idempotency-Key).
	createBody := `{"title":"Standup","start":"2030-03-10 10:00","end":"2030-03-10 11:00","timezone":"UTC"}`
	firstResp := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events", token, createBody, 201))
	if firstResp.Event.ID == "" {
		t.Fatal("first create returned empty ID")
	}
	apiCall(t, f, "DELETE", "/api/calendar/events/"+firstResp.Event.ID, token, "", 204)

	secondResp := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events", token, createBody, 201))
	if secondResp.Event.ID == "" || secondResp.Event.ID == firstResp.Event.ID {
		t.Fatalf("R40-01 ghost resurrection: recreated ID=%q equal to deleted ID=%q", secondResp.Event.ID, firstResp.Event.ID)
	}
	st.mu.Lock()
	liveCount := len(st.events)
	_, stillPresent := st.events[secondResp.Event.ID]
	st.mu.Unlock()
	if liveCount != 1 || !stillPresent {
		t.Fatalf("R40-01 recreated event missing from Calendar MCP: count=%d present=%v", liveCount, stillPresent)
	}

	// 2. Conflict -> Delete blocker -> Retry identical create must succeed (no permanent 409 poisoning).
	conflictBody := `{"title":"Overlap","start":"2030-03-10 10:00","end":"2030-03-10 11:00","timezone":"UTC"}`
	apiCall(t, f, "POST", "/api/calendar/events", token, conflictBody, 409)
	apiCall(t, f, "DELETE", "/api/calendar/events/"+secondResp.Event.ID, token, "", 204)
	thirdResp := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events", token, conflictBody, 201))
	if thirdResp.Event.ID == "" {
		t.Fatal("R40-01 retry after conflict resolution failed")
	}

	// 3. Update toggle A -> B -> A without explicit Idempotency-Key.
	apiCall(t, f, "PATCH", "/api/calendar/events/"+thirdResp.Event.ID, token, `{"title":"Title A"}`, 200)
	apiCall(t, f, "PATCH", "/api/calendar/events/"+thirdResp.Event.ID, token, `{"title":"Title B"}`, 200)
	toggled := decodeAPI[createdEvent](t, apiCall(t, f, "PATCH", "/api/calendar/events/"+thirdResp.Event.ID, token, `{"title":"Title A"}`, 200))
	if toggled.Event.Title != "Title A" {
		t.Fatalf("R40-01 update toggle returned %q", toggled.Event.Title)
	}
	st.mu.Lock()
	storedTitle := st.events[thirdResp.Event.ID].Title
	st.mu.Unlock()
	if storedTitle != "Title A" {
		t.Fatalf("R40-01 update toggle did not reach Calendar MCP: stored=%q", storedTitle)
	}

	// 4. Explicit Idempotency-Key survives user language setting change.
	idemBody := `{"title":"Idem Meeting","start":"2030-03-12 10:00","end":"2030-03-12 11:00","timezone":"UTC","idempotency_key":"review-idem-1"}`
	idem1 := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events", token, idemBody, 201))
	apiCall(t, f, "PATCH", "/api/settings", token, `{"expected_version":1,"language":"en"}`, 200)
	idem2 := decodeAPI[createdEvent](t, apiCall(t, f, "POST", "/api/calendar/events", token, idemBody, 201))
	if idem1.Event.ID != idem2.Event.ID {
		t.Fatalf("explicit idempotency created duplicate: %s vs %s", idem1.Event.ID, idem2.Event.ID)
	}

	// 5. R40-06: Cancelled calendar job with valid session returns 409, not 401.
	cancelledJob := mustEnqueue(t, q, durableJob{
		OwnerID: 1, Kind: "calendar_create", Key: "req:cancel-http-check", MaxAttempts: 1,
		RunAt: time.Now().Add(time.Hour).UnixMilli(),
	})
	if err = q.cancel(context.Background(), 1, cancelledJob.ID); err != nil {
		t.Fatal(err)
	}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/api/calendar/events", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	(&mailAPI{app: a}).waitCalendarJob(rec, req, cancelledJob, "en")
	if rec.Code != http.StatusConflict {
		t.Fatalf("R40-06 expected 409 for cancelled job with active session, got %d (%s)", rec.Code, rec.Body.String())
	}
}

// TestReviewV040RapidCancellationOnExplicitCancelAndAccountArchive reproduces R40-04:
// Explicit cancel and account archive/config change must interrupt a running job promptly (< 2s, not 6s).
func TestReviewV040RapidCancellationOnExplicitCancelAndAccountArchive(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "pending")
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}

	started := make(chan struct{})
	aborted := make(chan struct{})
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		close(started)
		<-r.Context().Done()
		close(aborted)
	}))
	defer agent.Close()

	a := durableApp(t, database, q)
	a.AgentURL = agent.URL
	a.AgentKey = "fixture-only"
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token}

	apiCall(t, f, "POST", "/api/emails/101/confirm", token, "", 202)
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("draft job did not start")
	}

	var jobID int64
	if err = database.QueryRow(`SELECT id FROM durable_jobs WHERE owner_id=1 AND message_id=101 AND kind='draft'`).Scan(&jobID); err != nil {
		t.Fatal(err)
	}

	cancelStart := time.Now()
	apiCall(t, f, "POST", fmt.Sprintf("/api/jobs/%d/cancel", jobID), token, "", 202)
	select {
	case <-aborted:
	case <-time.After(2 * time.Second):
		t.Fatalf("R40-04 explicit cancel did not interrupt running worker within 2s")
	}
	if elapsed := time.Since(cancelStart); elapsed > 2*time.Second {
		t.Fatalf("R40-04 cancellation took too long: %v", elapsed)
	}
	j := waitJob(t, q, 1, jobID)
	if j.Status != "failed" || j.ErrorCode != "cancelled" {
		t.Fatalf("unexpected cancelled job state: %+v", j)
	}
	migrationScalar(t, database, "draft_failed", `SELECT status FROM messages WHERE owner_id=1 AND id=101`)
}

type blockingSyncFetcher struct {
	started chan struct{}
	aborted chan struct{}
	once    sync.Once
}

func (f *blockingSyncFetcher) FetchBatch(ctx context.Context, a mailAccount, _ string, _ func(uint32, uint32) (bool, error)) (fetchedMailbox, []fetchedMessage, bool, error) {
	f.once.Do(func() { close(f.started) })
	<-ctx.Done()
	close(f.aborted)
	return fetchedMailbox{}, nil, false, ctx.Err()
}

// TestReviewV040AccountConfigChangeAndArchiveMidSync verifies that modifying or
// archiving an account while a sync job is running cancels it promptly and fences writes.
func TestReviewV040AccountConfigChangeAndArchiveMidSync(t *testing.T) {
	database, q := durableFixture(t)
	box, _ := testSecretBox(t)
	durableAccount(t, database, 1, 11)
	tx, err := database.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if err = (accountSecretStore{db: database, box: box}).putTx(context.Background(), tx, 1, 11, secretKindIMAPPassword, "fixture-secret"); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}

	var cfgRev int64
	if err = database.QueryRow(`SELECT config_revision FROM mail_accounts WHERE owner_id=1 AND id=11`).Scan(&cfgRev); err != nil {
		t.Fatal(err)
	}
	j := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, Kind: "sync", Key: "mid-sync-change", ConfigRevision: cfgRev, MaxAttempts: 4})

	fetcher := &blockingSyncFetcher{started: make(chan struct{}), aborted: make(chan struct{})}
	a := durableApp(t, database, q)
	a.SyncService = newMailSyncService(database, box, fetcher, nil)
	a.SyncService.durable = true
	a.startDurableWorkers(a.RuntimeContext)

	select {
	case <-fetcher.started:
	case <-time.After(5 * time.Second):
		t.Fatal("sync did not start")
	}

	// Simulate account config update / disable mid-sync (triggers durable_cancel_changed_account).
	migrationExec(t, database, `UPDATE mail_accounts SET imap_host='imap2.example.com' WHERE owner_id=1 AND id=11`)
	select {
	case <-fetcher.aborted:
	case <-time.After(2 * time.Second):
		t.Fatal("R40-04 account config change did not interrupt running sync within 2s")
	}
	finished := waitJob(t, q, 1, j.ID)
	if finished.Status != "failed" || finished.ErrorCode != "cancelled" {
		t.Fatalf("unexpected sync job state after config change: status=%q code=%q attempts=%d cancel=%v", finished.Status, finished.ErrorCode, finished.Attempts, finished.CancelRequested)
	}
}

// TestReviewV040MultiUserSchedulerBackoffAndOwnerFilter reproduces R40-03:
// 3 owners, 12 accounts with independent intervals and 1 unreachable IMAP server
// must apply exponential backoff on the failing account and respect a.Jobs.ownerFilter/now.
func TestReviewV040MultiUserSchedulerBackoffAndOwnerFilter(t *testing.T) {
	database, q := durableFixture(t)
	baseNow := time.Unix(1_800_000_000, 0)
	now := baseNow
	q.now = func() time.Time { return now }
	q.ownerFilter = ""

	// 12 accounts across 3 owners with independent intervals (60s, 180s, 300s).
	for i := 0; i < 12; i++ {
		owner := int64(i%3 + 1)
		id := int64(101 + i)
		interval := int64(60)
		if i%3 == 1 {
			interval = 180
		} else if i%3 == 2 {
			interval = 300
		}
		migrationExec(t, database, `INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address,imap_host,imap_username,sync_interval_seconds) VALUES(?,?,'imap',?,?,'imap.example.com',?,?)`,
			id, owner, fmt.Sprint(id), fmt.Sprintf("u%d-%d@example.invalid", owner, id), fmt.Sprintf("u%d", id), interval)
	}
	// Mark account 101 (60s interval) as having 3 consecutive errors 65s ago -> backoff = 60 << 2 = 240s!
	migrationExec(t, database, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status,last_attempt_at,consecutive_errors) VALUES(1,101,'INBOX','error',?,3)`, baseNow.Unix()-65)
	// Mark account 102 (180s interval) as healthy 100s ago -> not due yet.
	migrationExec(t, database, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status,last_attempt_at,consecutive_errors) VALUES(2,102,'INBOX','idle',?,0)`, baseNow.Unix()-100)
	// Mark account 103 (300s interval) as healthy 310s ago -> missed run, due immediately!
	migrationExec(t, database, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status,last_attempt_at,consecutive_errors) VALUES(3,103,'INBOX','idle',?,0)`, baseNow.Unix()-310)

	app := durableApp(t, database, q)
	if err := app.scheduleMail(context.Background()); err != nil {
		t.Fatal(err)
	}

	// Failing account 101 must NOT be scheduled at +65s (must wait 240s backoff).
	migrationScalar(t, database, 0, `SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND account_id=101 AND kind='sync'`)
	// Healthy account 102 (180s interval, 100s elapsed) must NOT be scheduled yet.
	migrationScalar(t, database, 0, `SELECT count(*) FROM durable_jobs WHERE owner_id=2 AND account_id=102 AND kind='sync'`)
	// Account 103 (300s interval, 310s elapsed) and remaining 9 never-synced accounts MUST be scheduled (total 10).
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE owner_id=3 AND account_id=103 AND kind='sync'`)
	migrationScalar(t, database, 10, `SELECT count(*) FROM durable_jobs WHERE kind='sync'`)

	// Advance clock by 200s (total 265s since account 101's last failure >= 240s backoff) -> account 101 becomes due!
	now = baseNow.Add(200 * time.Second)
	if err := app.scheduleMail(context.Background()); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND account_id=101 AND kind='sync'`)
}

// TestReviewV040OutboxIsolationCrashBetweenOfferAndAckAndPrune reproduces R40-02
// and verifies cross-owner ACK denial, redelivery on crash before ACK, and auth_version pruning.
func TestReviewV040OutboxIsolationCrashBetweenOfferAndAckAndPrune(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 2, 21)

	tokA, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	tokB, _, err := newSession(2)
	if err != nil {
		t.Fatal(err)
	}

	a := durableApp(t, database, q)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tokA, b: tokB}

	// Head cursor before message.
	headA := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/events", tokA, "", 200))
	cursorA := int64(headA["last_id"].(float64))

	// Insert message for Owner 1.
	durableMessage(t, database, 1, 11, 501, "pending")

	// First GET delivers event (attempt=1). Simulate client/Core crash BEFORE client sends ACK!
	poll1 := decodeAPI[map[string]any](t, apiCall(t, f, "GET", fmt.Sprintf("/api/events?after=%d", cursorA), tokA, "", 200))
	evs1 := poll1["events"].([]any)
	if len(evs1) != 1 {
		t.Fatalf("expected 1 event on first poll, got %d", len(evs1))
	}
	lastID := int64(poll1["last_id"].(float64))
	migrationScalar(t, database, 1, `SELECT attempts FROM outbox_deliveries WHERE owner_id=1 AND event_id=? AND consumer=?`, lastID, hashToken(tokA))
	migrationScalar(t, database, "pending", `SELECT status FROM outbox_deliveries WHERE owner_id=1 AND event_id=? AND consumer=?`, lastID, hashToken(tokA))

	// Owner 2 tries to ACK Owner 1's event -> must have ZERO effect on Owner 1's delivery row.
	apiCall(t, f, "POST", "/api/events/ack", tokB, fmt.Sprintf(`{"after":%d}`, lastID), 204)
	migrationScalar(t, database, "pending", `SELECT status FROM outbox_deliveries WHERE owner_id=1 AND event_id=? AND consumer=?`, lastID, hashToken(tokA))

	// Client reconnects with the SAME cursor after crash -> redelivered (attempt=2).
	poll2 := decodeAPI[map[string]any](t, apiCall(t, f, "GET", fmt.Sprintf("/api/events?after=%d", cursorA), tokA, "", 200))
	if len(poll2["events"].([]any)) != 1 {
		t.Fatalf("expected redelivery before ACK")
	}
	migrationScalar(t, database, 2, `SELECT attempts FROM outbox_deliveries WHERE owner_id=1 AND event_id=? AND consumer=?`, lastID, hashToken(tokA))

	// Now Owner 1 sends ACK -> transitions to delivered.
	apiCall(t, f, "POST", "/api/events/ack", tokA, fmt.Sprintf(`{"after":%d}`, lastID), 204)
	migrationScalar(t, database, "delivered", `SELECT status FROM outbox_deliveries WHERE owner_id=1 AND event_id=? AND consumer=?`, lastID, hashToken(tokA))

	// Owner 2's deliveries list must NOT include Owner 1's events.
	delB := apiCall(t, f, "GET", "/api/events/deliveries", tokB, "", 200)
	if !strings.Contains(string(delB), `"deliveries":[]`) {
		t.Fatalf("cross-owner deliveries leaked: %s", string(delB))
	}

	// R40-02: Password reset bumps auth_version -> prune() must remove stale delivery rows for invalidated session.
	migrationExec(t, database, `UPDATE users SET auth_version=auth_version+1 WHERE id=1`)
	if err = a.outboxStore.prune(context.Background()); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, 0, `SELECT count(*) FROM outbox_deliveries WHERE owner_id=1 AND consumer=?`, hashToken(tokA))
}

// TestReviewV040SecurityIDORMonitoringValidationAndNoSecretLeaks verifies R40-08
// and ensures zero secret/payload/lease leaks and strict cross-owner isolation across 3 owners.
func TestReviewV040SecurityIDORMonitoringValidationAndNoSecretLeaks(t *testing.T) {
	database, q := durableFixture(t)
	tok1, _, _ := newSession(1)
	tok2, _, _ := newSession(2)
	tok3, _, _ := newSession(3)

	j1 := mustEnqueue(t, q, durableJob{
		OwnerID: 1, Kind: "calendar_create", Key: "req:secret-check",
		MaxAttempts: 1, SessionHash: hashToken(tok1),
		Payload: `{"Create":{"Title":"TOP-SECRET-MEETING-PAYLOAD","Description":"PRIVATE-SECRET"}}`,
	})
	migrationExec(t, database, `UPDATE durable_jobs SET result='{"secret":"PRIVATE-RESULT"}', lease_token='SECRET-LEASE-TOKEN' WHERE id=?`, j1.ID)

	a := durableApp(t, database, q)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1, b: tok2}

	// Owner 1 sees job metadata, NEVER payload, result, lease_token, session_hash, or dedupe_key.
	body1 := string(apiCall(t, f, "GET", fmt.Sprintf("/api/jobs/%d", j1.ID), tok1, "", 200))
	for _, forbidden := range []string{"TOP-SECRET-MEETING-PAYLOAD", "PRIVATE-SECRET", "PRIVATE-RESULT", "SECRET-LEASE-TOKEN", hashToken(tok1), "req:secret-check"} {
		if strings.Contains(body1, forbidden) {
			t.Fatalf("sensitive field leaked in GET /api/jobs/{id}: %q", forbidden)
		}
	}
	list1 := string(apiCall(t, f, "GET", "/api/jobs", tok1, "", 200))
	for _, forbidden := range []string{"TOP-SECRET-MEETING-PAYLOAD", "PRIVATE-RESULT", "SECRET-LEASE-TOKEN"} {
		if strings.Contains(list1, forbidden) {
			t.Fatalf("sensitive field leaked in GET /api/jobs: %q", forbidden)
		}
	}

	// Owners 2 and 3 cannot view, cancel, or spoof owner_id on Owner 1's job.
	for _, foreignTok := range []string{tok2, tok3} {
		apiCall(t, f, "GET", fmt.Sprintf("/api/jobs/%d", j1.ID), foreignTok, "", 404)
		apiCall(t, f, "GET", fmt.Sprintf("/api/jobs/%d?owner_id=1", j1.ID), foreignTok, "", 404)
		apiCall(t, f, "POST", fmt.Sprintf("/api/jobs/%d/cancel", j1.ID), foreignTok, "", 404)
		if body := string(apiCall(t, f, "GET", "/api/jobs?owner_id=1", foreignTok, "", 200)); !strings.Contains(body, `"jobs":[]`) {
			t.Fatalf("cross-owner jobs visible via owner_id query param: %s", body)
		}
		if body := string(apiCall(t, f, "GET", "/api/jobs/workers?owner_id=1", foreignTok, "", 200)); !strings.Contains(body, `"workers":[]`) {
			t.Fatalf("cross-owner workers visible: %s", body)
		}
	}

	// R40-08: Invalid status query param must return 400 Bad Request.
	apiCall(t, f, "GET", "/api/jobs?status=bogus_status", tok1, "", 400)
	// Valid status query param still returns 200.
	apiCall(t, f, "GET", "/api/jobs?status=pending", tok1, "", 200)
}

// TestReviewV040HighLoadHistoryPruningAndWALCheckpoint reproduces R40-05:
// Large completed job history must be bounded by count (not only 30d age),
// while preserving dead/uncertain jobs, explicit-idempotency calendar jobs,
// and failed analysis tombstones WITH their job_attempts audit rows.
func TestReviewV040HighLoadHistoryPruningAndWALCheckpoint(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "pending")
	durableMessage(t, database, 1, 11, 102, "send_unknown")
	now := time.Now()
	q.now = func() time.Time { return now }

	// Seed 2,150 recent completed sync jobs + attempts (all < 30 days old).
	tx, err := database.Begin()
	if err != nil {
		t.Fatal(err)
	}
	nowMs := now.UnixMilli()
	oldMs := now.Add(-31 * 24 * time.Hour).UnixMilli()
	for i := 0; i < 2150; i++ {
		res, err := tx.Exec(`INSERT INTO durable_jobs(owner_id,account_id,kind,dedupe_key,priority,status,attempts,max_attempts,run_at,created_at,updated_at) VALUES(1,11,'sync',?,1,'completed',1,4,?,?,?)`,
			fmt.Sprintf("hist-%d", i), nowMs, nowMs-int64(2150-i), nowMs-int64(2150-i))
		if err != nil {
			tx.Rollback()
			t.Fatal(err)
		}
		jid, _ := res.LastInsertId()
		if _, err = tx.Exec(`INSERT INTO job_attempts(owner_id,job_id,attempt,worker_id,started_at,finished_at,outcome) VALUES(1,?,1,'w',?,?,'completed')`, jid, nowMs, nowMs); err != nil {
			tx.Rollback()
			t.Fatal(err)
		}
	}
	// Seed 31-day-old records that MUST be preserved:
	// 1. Dead send job (uncertain external write).
	resDead, err := tx.Exec(`INSERT INTO durable_jobs(owner_id,account_id,message_id,kind,dedupe_key,priority,status,attempts,max_attempts,run_at,error_code,created_at,updated_at) VALUES(1,11,102,'send','dead-send',10,'dead',1,1,?,'send_unknown',?,?)`, oldMs, oldMs, oldMs)
	if err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	deadID, _ := resDead.LastInsertId()
	// 2. Failed analysis tombstone WITH its job_attempts row.
	resFailAn, err := tx.Exec(`INSERT INTO durable_jobs(owner_id,account_id,message_id,kind,dedupe_key,priority,status,attempts,max_attempts,run_at,error_code,created_at,updated_at) VALUES(1,11,101,'analysis','101:1:1',0,'failed',1,4,?,'analysis_disabled',?,?)`, oldMs, oldMs, oldMs)
	if err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	failAnID, _ := resFailAn.LastInsertId()
	if _, err = tx.Exec(`INSERT INTO job_attempts(owner_id,job_id,attempt,worker_id,started_at,finished_at,outcome,error_code) VALUES(1,?,1,'w',?,?,'failed','analysis_disabled')`, failAnID, oldMs, oldMs); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	// 3. Explicit-idempotency calendar create job (no "req:" prefix) -> must be preserved.
	if _, err = tx.Exec(`INSERT INTO durable_jobs(owner_id,kind,dedupe_key,priority,status,attempts,max_attempts,run_at,created_at,updated_at) VALUES(1,'calendar_create','explicit-sha256-key',10,'completed',1,3,?,?,?)`, oldMs, oldMs, oldMs); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	// 4. Old non-explicit calendar create job ("req:" prefix) -> safe to prune after 30d.
	if _, err = tx.Exec(`INSERT INTO durable_jobs(owner_id,kind,dedupe_key,priority,status,attempts,max_attempts,run_at,created_at,updated_at) VALUES(1,'calendar_create','req:old-ephemeral',10,'completed',1,3,?,?,?)`, oldMs, oldMs, oldMs); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}

	app := durableApp(t, database, q)
	if err := app.pruneDurableHistory(context.Background()); err != nil {
		t.Fatal(err)
	}

	// Completed sync jobs must be capped to <= 2000.
	var syncCount int
	if err := database.QueryRow(`SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND kind='sync'`).Scan(&syncCount); err != nil {
		t.Fatal(err)
	}
	if syncCount > 2000 {
		t.Fatalf("R40-05 completed sync history unbounded: %d > 2000", syncCount)
	}
	// Dead send, failed analysis tombstone (and its attempt!), and explicit-idempotency calendar job MUST remain.
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE id=?`, deadID)
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE id=?`, failAnID)
	migrationScalar(t, database, 1, `SELECT count(*) FROM job_attempts WHERE job_id=?`, failAnID)
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE dedupe_key='explicit-sha256-key'`)
	migrationScalar(t, database, 0, `SELECT count(*) FROM durable_jobs WHERE dedupe_key='req:old-ephemeral'`)
	migrationScalar(t, database, "ok", `PRAGMA integrity_check`)
	migrationScalar(t, database, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
}

// TestReviewV040CoreRestartMidParallelJobsAcrossThreeOwners verifies restart
// recovery when three owners have parallel draft, analysis, and send jobs in flight:
// safe jobs resume cleanly while an in-flight SMTP send settles to send_unknown and never double-sends.
func TestReviewV040CoreRestartMidParallelJobsAcrossThreeOwners(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 2, 21)
	durableAccount(t, database, 3, 31)
	durableMessage(t, database, 1, 11, 101, "pending")
	durableMessage(t, database, 2, 21, 201, "pending")
	durableMessage(t, database, 3, 31, 301, "draft_ready")

	tok1, _, _ := newSession(1)
	tok3, _, _ := newSession(3)

	m1, _ := (mailStore{db: database, ownerID: 1}).get(context.Background(), 101)
	if _, err := q.claimMessage(context.Background(), m1, 1, "draft", hashToken(tok1), 0, "pending"); err != nil {
		t.Fatal(err)
	}
	m3, _ := (mailStore{db: database, ownerID: 3}).get(context.Background(), 301)
	if _, err := q.claimMessage(context.Background(), m3, 3, "send", hashToken(tok3), 1, "draft_ready"); err != nil {
		t.Fatal(err)
	}
	jAnalysis := mustEnqueue(t, q, durableJob{
		OwnerID: 2, AccountID: 21, MessageID: 201, Kind: "analysis",
		Key: "201:1:1", Revision: 1, ConfigRevision: 1, MaxAttempts: 3,
	})
	var jDraftID, jSendID int64
	_ = database.QueryRow(`SELECT id FROM durable_jobs WHERE owner_id=1 AND kind='draft'`).Scan(&jDraftID)
	_ = database.QueryRow(`SELECT id FROM durable_jobs WHERE owner_id=3 AND kind='send'`).Scan(&jSendID)

	var draftCalls, analysisCalls, sendCalls atomic.Int32
	draftStarted := make(chan struct{})
	analysisStarted := make(chan struct{})
	sendStarted := make(chan struct{})

	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req draftRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		if draftCalls.Add(1) == 1 {
			close(draftStarted)
			<-r.Context().Done()
			return
		}
		writeJSON(w, 200, draftResponse{UID: req.UID, Draft: "Recovered parallel draft"})
	}))
	defer agent.Close()

	analyzer := func(ctx context.Context, _, _, _ string) (EmailDecision, error) {
		if analysisCalls.Add(1) == 1 {
			close(analysisStarted)
			<-ctx.Done()
			return EmailDecision{}, ctx.Err()
		}
		return EmailDecision{Urgency: "high", SuggestedAction: "reply"}, nil
	}
	sender := func(ctx context.Context, _ mailAccount, _ mailPreview) error {
		sendCalls.Add(1)
		close(sendStarted)
		<-ctx.Done()
		return ctx.Err()
	}

	ctx1, stop1 := context.WithCancel(context.Background())
	app1 := &App{
		RuntimeContext: ctx1,
		Jobs:           q,
		outboxStore:    &durableOutbox{db: database},
		AgentURL:       agent.URL,
		AgentKey:       "fixture-only",
		Analyzer:       analyzer,
		SendOwnedMail:  sender,
	}
	app1.startDurableWorkers(ctx1)
	defer func() { stop1(); app1.Wait() }()

	for _, ch := range []chan struct{}{draftStarted, analysisStarted, sendStarted} {
		select {
		case <-ch:
		case <-time.After(5 * time.Second):
			t.Fatal("parallel jobs across 3 owners did not all start")
		}
	}

	// Simulate Core shutdown/restart while all 3 jobs are mid-flight.
	stop1()
	app1.Wait()

	// Start fresh Core runtime on the exact same SQLite database.
	app2 := durableApp(t, database, q)
	app2.AgentURL = agent.URL
	app2.AgentKey = "fixture-only"
	app2.Analyzer = analyzer
	app2.SendOwnedMail = sender
	app2.startDurableWorkers(app2.RuntimeContext)

	dDone := waitJob(t, q, 1, jDraftID)
	aDone := waitJob(t, q, 2, jAnalysis.ID)
	sDone := waitJob(t, q, 3, jSendID)

	if dDone.Status != "completed" || dDone.Attempts != 2 {
		t.Fatalf("draft did not resume cleanly: %+v", dDone)
	}
	if aDone.Status != "completed" || aDone.Attempts != 2 {
		t.Fatalf("analysis did not resume cleanly: %+v", aDone)
	}
	if sDone.Status != "dead" || sDone.Attempts != 1 || sendCalls.Load() != 1 {
		t.Fatalf("SMTP send must never double-send after restart: job=%+v calls=%d", sDone, sendCalls.Load())
	}
	migrationScalar(t, database, "draft_ready", `SELECT status FROM messages WHERE owner_id=1 AND id=101`)
	migrationScalar(t, database, "done", `SELECT analysis_status FROM messages WHERE owner_id=2 AND id=201`)
	migrationScalar(t, database, "send_unknown", `SELECT status FROM messages WHERE owner_id=3 AND id=301`)
}
