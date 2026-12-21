package main

import (
	"bufio"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func durableFixture(t *testing.T) (*sql.DB, *jobQueue) {
	t.Helper()
	path := filepath.Join(t.TempDir(), "durable.db")
	database, err := openGatewayDatabase(context.Background(), path, false)
	if err != nil {
		t.Fatal(err)
	}
	prevDB, prevOwner := db, ownerLogin
	db = database
	ownerLogin = ""
	t.Cleanup(func() { database.Close(); db = prevDB; ownerLogin = prevOwner })
	for i := 1; i <= 3; i++ {
		migrationExec(t, database, `INSERT INTO users(id,login,password_hash,created_at) VALUES(?,?,?,1)`, i, fmt.Sprintf("fixture-%d", i), "not-a-real-hash")
	}
	return database, newJobQueue(database)
}

func durableAccount(t *testing.T, database *sql.DB, owner, id int64) {
	t.Helper()
	migrationExec(t, database, `INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address,imap_host,imap_username) VALUES(?,?,'imap',?,?,'imap.example.com',?)`, id, owner, fmt.Sprint(id), fmt.Sprintf("fixture-%d@example.invalid", id), fmt.Sprintf("fixture-%d", id))
}
func durableMessage(t *testing.T, database *sql.DB, owner, account, id int64, status string) {
	t.Helper()
	migrationExec(t, database, `INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity) VALUES(?,?,'INBOX',10) ON CONFLICT DO NOTHING`, owner, account)
	migrationExec(t, database, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft,analysis_status) VALUES(?,?,?,'INBOX',10,?,'sender@example.invalid','Subject','Body',100,?,'fixture draft','pending')`, id, owner, account, id, status)
}
func mustEnqueue(t *testing.T, q *jobQueue, j durableJob) durableJob {
	t.Helper()
	out, err := q.enqueue(context.Background(), j)
	if err != nil {
		t.Fatal(err)
	}
	return out
}
func mustClaim(t *testing.T, q *jobQueue) durableJob {
	t.Helper()
	j, err := q.claim(context.Background(), "fixture-worker")
	if err != nil {
		t.Fatal(err)
	}
	return j
}
func waitJob(t *testing.T, q *jobQueue, owner, id int64) durableJob {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	j, err := q.wait(ctx, owner, id)
	if err != nil {
		t.Fatalf("wait job %d: %v (state=%s)", id, err, j.Status)
	}
	return j
}

func TestDurableQueueLeaseDedupPriorityCapacity(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 1, 12)
	durableAccount(t, database, 2, 21)
	ctx := context.Background()
	now := time.Now()
	q.now = func() time.Time { return now }
	q.lease = 2 * time.Second
	q.maxOwner = 2
	q.maxTotal = 3
	low := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, Kind: "sync", Key: "same", MaxAttempts: 2})
	dupe := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, Kind: "sync", Key: "same", MaxAttempts: 2})
	if low.ID != dupe.ID {
		t.Fatal("duplicate job")
	}
	high := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 12, Kind: "sync", Key: "high", Priority: 10, MaxAttempts: 2})
	if _, err := q.enqueue(ctx, durableJob{OwnerID: 1, Kind: "calendar_create", Key: "full", MaxAttempts: 1}); !errors.Is(err, errQueueFull) {
		t.Fatalf("owner backpressure: %v", err)
	}
	other := mustEnqueue(t, q, durableJob{OwnerID: 2, AccountID: 21, Kind: "sync", Key: "same", MaxAttempts: 2})
	if _, err := q.enqueue(ctx, durableJob{OwnerID: 3, Kind: "calendar_create", Key: "full", MaxAttempts: 1}); !errors.Is(err, errQueueFull) {
		t.Fatalf("global backpressure: %v", err)
	}
	first := mustClaim(t, q)
	if first.ID != high.ID {
		t.Fatal("priority ignored")
	}
	second := mustClaim(t, q)
	if second.ID != other.ID {
		t.Fatal("fair owner scheduling ignored")
	}
	if !q.heartbeat(ctx, first) {
		t.Fatal("heartbeat failed")
	}
	now = now.Add(3 * time.Second)
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err = q.recoverTx(ctx, tx, now.UnixMilli()); err != nil {
		t.Fatal(err)
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if err = q.finish(ctx, first, jobOutcome{}); !errors.Is(err, errJobLost) {
		t.Fatalf("stale lease accepted: %v", err)
	}
	state, err := q.get(ctx, 1, first.ID)
	if err != nil || state.Status != "retrying" || state.RunAt <= now.UnixMilli() {
		t.Fatalf("expired lease state: %#v %v", state, err)
	}
	if _, err = q.get(ctx, 2, first.ID); !errors.Is(err, sql.ErrNoRows) {
		t.Fatal("cross-owner read")
	}
	now = now.Add(5 * time.Second)
	retry := mustClaim(t, q)
	if retry.Attempts != 2 || retry.LeaseToken == first.LeaseToken {
		t.Fatal("attempt fencing failed")
	}
	if err = q.finish(ctx, retry, jobOutcome{code: "synthetic", retry: true}); err != nil {
		t.Fatal(err)
	}
	state, _ = q.get(ctx, retry.OwnerID, retry.ID)
	if state.Status != "dead" {
		t.Fatal("retry limit not enforced")
	}
	migrationScalar(t, database, 2, `SELECT count(*) FROM job_attempts WHERE job_id=?`, retry.ID)
}

func TestDurableOutboxAtomicCursorAckAndDLQ(t *testing.T) {
	database, _ := durableFixture(t)
	ctx := context.Background()
	o := &durableOutbox{db: database}
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 2, 21)
	h1, _ := o.head(ctx, 1)
	h2, _ := o.head(ctx, 2)
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = tx.Exec(`UPDATE mail_accounts SET display_name='rollback' WHERE id=11`); err != nil {
		t.Fatal(err)
	}
	tx.Rollback()
	if head, _ := o.head(ctx, 1); head != h1 {
		t.Fatal("event escaped rolled back transaction")
	}
	durableMessage(t, database, 1, 11, 101, "pending")
	durableMessage(t, database, 2, 21, 201, "pending")
	events, last, resync, err := o.read(ctx, 1, h1, 200)
	if err != nil || resync || last != h1+1 || len(events) != 1 || events[0].UID != 101 || !events[0].Durable {
		t.Fatalf("owner cursor: %+v %v", events, err)
	}
	other, _, _, _ := o.read(ctx, 2, h2, 200)
	if len(other) != 1 || other[0].UID != 201 {
		t.Fatal("other owner event missing")
	}
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	consumer := hashToken(token)
	for i := 0; i < 10; i++ {
		offers, dead, err := o.attempt(ctx, 1, consumer, events)
		if err != nil || dead || len(offers) != 1 {
			t.Fatalf("attempt %d: %v", i, err)
		}
	}
	offers, dead, err := o.attempt(ctx, 1, consumer, events)
	if err != nil || !dead || len(offers) != 0 {
		t.Fatal("DLQ did not bound attempts")
	}
	if err = o.ack(ctx, 2, consumer, last); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, "dead", `SELECT status FROM outbox_deliveries WHERE owner_id=1 AND event_id=?`, last)
	if err = o.ack(ctx, 1, consumer, last); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, "delivered", `SELECT status FROM outbox_deliveries WHERE owner_id=1 AND event_id=?`, last)
	migrationExec(t, database, `UPDATE outbox_events SET occurred_at=0 WHERE owner_id=1`)
	if err = o.prune(ctx); err != nil {
		t.Fatal(err)
	}
	_, _, resync, err = o.read(ctx, 1, 0, 200)
	if err != nil || !resync {
		t.Fatal("retention did not signal gap")
	}
	if events, _, _, _ := o.read(ctx, 2, h2, 200); len(events) != 1 {
		t.Fatal("cross-owner retention")
	}
}

type durableTestFetcher struct {
	active atomic.Int32
	peak   atomic.Int32
	calls  sync.Map
}

func (f *durableTestFetcher) FetchBatch(ctx context.Context, a mailAccount, _ string, known func(uint32, uint32) (bool, error)) (fetchedMailbox, []fetchedMessage, bool, error) {
	n := f.active.Add(1)
	defer f.active.Add(-1)
	for p := f.peak.Load(); n > p && !f.peak.CompareAndSwap(p, n); p = f.peak.Load() {
	}
	f.calls.Store(a.ID, a.OwnerID)
	if !waitPeriod(ctx, 80*time.Millisecond) {
		return fetchedMailbox{}, nil, false, ctx.Err()
	}
	if a.ID == 11 {
		return fetchedMailbox{}, nil, false, errors.New("synthetic IMAP offline")
	}
	ok, err := known(10, 1)
	if err != nil {
		return fetchedMailbox{}, nil, false, err
	}
	if ok {
		return fetchedMailbox{Folder: a.Folder, UIDValidity: 10}, nil, false, nil
	}
	return fetchedMailbox{Folder: a.Folder, UIDValidity: 10}, []fetchedMessage{{UID: 1, From: "fixture@example.invalid", Subject: "Synthetic", Raw: makeRawEmail("fixture@example.invalid", "Synthetic", "Body")}}, false, nil
}

func durableApp(t *testing.T, database *sql.DB, q *jobQueue) *App {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	a := &App{RuntimeContext: ctx, Jobs: q, outboxStore: &durableOutbox{db: database}, ScopedEvents: NewScopedEventHub(10, DefaultResourceOwnerVerifier(database))}
	t.Cleanup(func() { cancel(); a.Wait() })
	return a
}

func TestDurableThreeOwnersTenAccountsAndAnalysisRecovery(t *testing.T) {
	database, q := durableFixture(t)
	box, _ := testSecretBox(t)
	fetcher := &durableTestFetcher{}
	var aiCalls atomic.Int64
	analyzer := func(ctx context.Context, _, _, _ string) (EmailDecision, error) {
		if aiCalls.Add(1) == 1 {
			return EmailDecision{}, errors.New("Ollama unavailable")
		}
		return EmailDecision{Urgency: "low", SuggestedAction: "safe"}, nil
	}
	app := durableApp(t, database, q)
	app.SyncService = newMailSyncService(database, box, fetcher, analyzer)
	app.SyncService.durable = true
	app.Analyzer = analyzer
	for i := 0; i < 10; i++ {
		owner, id := int64(i%3+1), int64(i+11)
		durableAccount(t, database, owner, id)
		tx, err := database.Begin()
		if err != nil {
			t.Fatal(err)
		}
		if err = (accountSecretStore{db: database, box: box}).putTx(context.Background(), tx, owner, id, secretKindIMAPPassword, "fixture-only"); err != nil {
			tx.Rollback()
			t.Fatal(err)
		}
		if err = tx.Commit(); err != nil {
			t.Fatal(err)
		}
	}
	app.startDurableWorkers(app.RuntimeContext)
	deadline := time.Now().Add(15 * time.Second)
	for {
		var done, received int
		_ = database.QueryRow(`SELECT count(*) FROM messages WHERE analysis_status='done'`).Scan(&done)
		_ = database.QueryRow(`SELECT count(*) FROM messages`).Scan(&received)
		if done == 9 && received == 9 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("scheduler did not recover: received=%d analyzed=%d", received, done)
		}
		time.Sleep(100 * time.Millisecond)
	}
	if peak := fetcher.peak.Load(); peak < 2 || peak > durableWorkers {
		t.Fatalf("concurrency peak=%d", peak)
	}
	for i := 0; i < 10; i++ {
		owner, id := int64(i%3+1), int64(i+11)
		got, ok := fetcher.calls.Load(id)
		if !ok || got != owner {
			t.Fatal("wrong owner or missed account")
		}
	}
	migrationScalar(t, database, 9, `SELECT count(*) FROM mail_receipts`)
	migrationScalar(t, database, 0, `SELECT count(*) FROM messages m JOIN mail_accounts a ON m.account_id=a.id WHERE m.owner_id<>a.owner_id`)
	var retries int
	if err := database.QueryRow(`SELECT count(*) FROM job_attempts WHERE error_code='ai_unavailable'`).Scan(&retries); err != nil || retries != 1 {
		t.Fatalf("AI retry missing: %d %v", retries, err)
	}
}

func TestDurableDraftAPIQueueRevokeAndOwnerMonitoring(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "pending")
	durableMessage(t, database, 1, 11, 102, "pending")
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	other, _, err := newSession(2)
	if err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	blocked := make(chan struct{})
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req draftRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req.UID == 102 {
			close(blocked)
			<-r.Context().Done()
			return
		}
		if calls.Add(1) == 1 {
			w.WriteHeader(503)
			return
		}
		writeJSON(w, 200, draftResponse{UID: req.UID, Draft: "Synthetic valid draft"})
	}))
	defer agent.Close()
	a := durableApp(t, database, q)
	a.AgentURL = agent.URL
	a.AgentKey = "fixture-only"
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token, b: other}
	apiCall(t, f, "POST", "/api/emails/101/confirm", token, "", 202)
	var id int64
	if err = database.QueryRow("SELECT id FROM durable_jobs WHERE owner_id=1 AND message_id=101").Scan(&id); err != nil {
		t.Fatal(err)
	}
	if j := waitJob(t, q, 1, id); j.Status != "completed" || j.Attempts != 2 {
		t.Fatalf("draft retry: %+v", j)
	}
	migrationScalar(t, database, "draft_ready", `SELECT status FROM messages WHERE id=101`)
	apiCall(t, f, "GET", fmt.Sprintf("/api/jobs/%d", id), other, "", 404)
	list := apiCall(t, f, "GET", "/api/jobs", other, "", 200)
	if !strings.Contains(string(list), `"jobs":[]`) {
		t.Fatal("cross-owner jobs")
	}
	apiCall(t, f, "POST", "/api/emails/102/confirm", token, "", 202)
	select {
	case <-blocked:
	case <-time.After(5 * time.Second):
		t.Fatal("draft did not start")
	}
	apiCall(t, f, "POST", "/api/logout", token, "", 204)
	if err = database.QueryRow("SELECT id FROM durable_jobs WHERE owner_id=1 AND message_id=102").Scan(&id); err != nil {
		t.Fatal(err)
	}
	if j := waitJob(t, q, 1, id); j.Status != "failed" {
		t.Fatalf("revoked job: %s", j.Status)
	}
	migrationScalar(t, database, "draft_failed", `SELECT status FROM messages WHERE id=102`)
}

func TestDurableCrashChild(t *testing.T) {
	path := os.Getenv("AISEC_TEST_DURABLE_CRASH_DB")
	if path == "" {
		return
	}
	database, err := openGatewayDatabase(context.Background(), path, true)
	if err != nil {
		t.Fatal(err)
	}
	q := newJobQueue(database)
	q.ownerFilter = ""
	for i := 0; i < 2; i++ {
		if _, err = q.claim(context.Background(), "crashed-process"); err != nil {
			t.Fatal(err)
		}
	}
	fmt.Println("CLAIMED")
	for {
		time.Sleep(time.Second)
	}
}

func TestDurableCrashProcessRecoveryFencesExternalWrite(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 2, 21)
	durableMessage(t, database, 1, 11, 101, "drafting")
	durableMessage(t, database, 2, 21, 201, "sending")
	safe := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, MessageID: 101, Kind: "draft", Key: "draft", Revision: 1, MaxAttempts: 3})
	unsafe := mustEnqueue(t, q, durableJob{OwnerID: 2, AccountID: 21, MessageID: 201, Kind: "send", Key: "send", Revision: 1, MaxAttempts: 1})
	var path string
	var seq int
	var name string
	if err := database.QueryRow("PRAGMA database_list").Scan(&seq, &name, &path); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command(os.Args[0], "-test.run=^TestDurableCrashChild$")
	cmd.Env = append(os.Environ(), "AISEC_TEST_DURABLE_CRASH_DB="+path)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err = cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	ready := make(chan string, 1)
	go func() {
		scanner := bufio.NewScanner(stdout)
		if scanner.Scan() {
			ready <- scanner.Text()
		} else {
			ready <- ""
		}
	}()
	select {
	case line := <-ready:
		if line != "CLAIMED" {
			t.Fatalf("child failed: %q", line)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("child never claimed")
	}
	if err = cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = cmd.Wait()
	// Reopen after the actual process termination and advance the test clock past lease.
	reopened, err := openGatewayDatabase(context.Background(), path, true)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	q2 := newJobQueue(reopened)
	now := time.Now().Add(time.Minute)
	q2.now = func() time.Time { return now }
	_, _ = q2.claim(context.Background(), "recovery")
	j, _ := q2.get(context.Background(), 1, safe.ID)
	if j.Status != "retrying" {
		t.Fatalf("safe job after crash: %s", j.Status)
	}
	j, _ = q2.get(context.Background(), 2, unsafe.ID)
	if j.Status != "dead" {
		t.Fatalf("unsafe job after crash: %s", j.Status)
	}
	migrationScalar(t, reopened, "send_unknown", `SELECT status FROM messages WHERE id=201`)
	migrationScalar(t, reopened, "ok", `PRAGMA integrity_check`)
	migrationScalar(t, reopened, 0, `SELECT count(*) FROM pragma_foreign_key_check`)
	now = now.Add(5 * time.Second)
	j = mustClaim(t, q2)
	if j.ID != safe.ID || j.Attempts != 2 {
		t.Fatal("safe work not resumed")
	}
}

func TestDurableCalendarOutageRetryAndIdempotentDelivery(t *testing.T) {
	database, q := durableFixture(t)
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	other, _, err := newSession(2)
	if err != nil {
		t.Fatal(err)
	}
	st, cal := newVerifiedMCPCalendarTestServer(t, "synthetic-durable-calendar")
	st.mu.Lock()
	st.down = true
	st.mu.Unlock()
	a := durableApp(t, database, q)
	a.ScopedCalendar = &CalendarClient{URL: cal.URL, APIKey: "synthetic-durable-calendar"}
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token, b: other}
	body := `{"title":"Synthetic meeting","start":"2030-02-01 10:00","end":"2030-02-01 11:00","timezone":"UTC","idempotency_key":"durable-test"}`
	done := make(chan error, 1)
	go func() {
		req, err := http.NewRequest("POST", srv.URL+"/api/calendar/events", strings.NewReader(body))
		if err != nil {
			done <- err
			return
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		resp, err := srv.Client().Do(req)
		if err != nil {
			done <- err
			return
		}
		defer resp.Body.Close()
		if resp.StatusCode != 201 {
			done <- fmt.Errorf("calendar status %d", resp.StatusCode)
			return
		}
		done <- nil
	}()
	deadline := time.Now().Add(5 * time.Second)
	for {
		var n int
		_ = database.QueryRow(`SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND kind='calendar_create' AND status='retrying'`).Scan(&n)
		if n == 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("calendar outage did not retry")
		}
		time.Sleep(30 * time.Millisecond)
	}
	st.mu.Lock()
	st.down = false
	st.mu.Unlock()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("calendar recovery timed out")
	}
	apiCall(t, f, "POST", "/api/calendar/events", token, body, 201)
	st.mu.Lock()
	count := len(st.events)
	st.mu.Unlock()
	if count != 1 {
		t.Fatalf("duplicate event: %d", count)
	}
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND kind='calendar_create' AND status='completed'`)
	events, _, _, err := a.outboxStore.read(context.Background(), 1, 0, 200)
	if err != nil {
		t.Fatal(err)
	}
	if len(events) != 1 || events[0].Type != "calendar.event_created" {
		t.Fatalf("calendar outbox: %+v", events)
	}
	foreign, _, _, _ := a.outboxStore.read(context.Background(), 2, 0, 200)
	if len(foreign) != 0 {
		t.Fatal("cross-owner event")
	}
}

func TestDurableMigrationV7RollbackPreservation(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "migration-v7.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:7]); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, raw, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'fixture-migration','fixture-hash',1)`)
	durableAccount(t, raw, 1, 11)
	durableMessage(t, raw, 1, 11, 101, "draft_ready")
	migrationExec(t, raw, `CREATE TABLE outbox_state(id INTEGER)`)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations); err == nil {
		t.Fatal("expected DDL rollback")
	}
	migrationScalar(t, raw, 7, "PRAGMA user_version")
	migrationScalar(t, raw, 0, "SELECT count(*) FROM sqlite_schema WHERE name='durable_jobs'")
	migrationExec(t, raw, "DROP TABLE outbox_state")
	for i := 0; i < 2; i++ {
		if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:8]); err != nil {
			t.Fatal(err)
		}
	}
	migrationScalar(t, raw, 8, "PRAGMA user_version")
	migrationScalar(t, raw, "fixture draft", "SELECT draft FROM messages WHERE id=101")
	migrationScalar(t, raw, 0, "SELECT count(*) FROM outbox_events")
	migrationScalar(t, raw, 0, "SELECT count(*) FROM pragma_foreign_key_check")
	migrationScalar(t, raw, "ok", "PRAGMA integrity_check")
}

func TestDurableSendNeverRetriesAfterDispatchAndExplicitCancellation(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "draft_ready")
	durableMessage(t, database, 1, 11, 102, "pending")
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	other, _, err := newSession(2)
	if err != nil {
		t.Fatal(err)
	}
	a := durableApp(t, database, q)
	var sends atomic.Int32
	a.SendOwnedMail = func(_ context.Context, account mailAccount, preview mailPreview) error {
		sends.Add(1)
		if account.OwnerID != 1 || account.ID != 11 || preview.Draft != "fixture draft" {
			return errors.New("wrong scope")
		}
		return errors.New("synthetic connection lost after DATA")
	}
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token, b: other}
	preview := decodeAPI[mailPreview](t, apiCall(t, f, "GET", "/api/emails/101/preview", token, "", 200))
	sendBody := fmt.Sprintf(`{"preview_token":%q}`, preview.Token)
	apiCall(t, f, "POST", "/api/emails/101/send", token, sendBody, 202)
	var jobID int64
	if err = database.QueryRow("SELECT id FROM durable_jobs WHERE kind='send'").Scan(&jobID); err != nil {
		t.Fatal(err)
	}
	a.startDurableWorkers(a.RuntimeContext)
	j := waitJob(t, q, 1, jobID)
	if j.Status != "dead" || j.Attempts != 1 || sends.Load() != 1 {
		t.Fatalf("unsafe retry: status=%s attempts=%d calls=%d", j.Status, j.Attempts, sends.Load())
	}
	migrationScalar(t, database, "send_unknown", `SELECT status FROM messages WHERE id=101`)
	apiCall(t, f, "POST", "/api/emails/101/send", token, sendBody, 409)
	// Explicit cancellation of a queued job, with cross-owner cancellation denied.
	msg, err := (mailStore{db: database, ownerID: 1}).get(context.Background(), 102)
	if err != nil {
		t.Fatal(err)
	}
	// Give the queue a different kind with future run time to avoid racing the workers.
	pending := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, MessageID: 102, Kind: "analysis", Key: "cancel-me", Revision: msg.Revision, ConfigRevision: 1, MaxAttempts: 3, RunAt: time.Now().Add(time.Hour).UnixMilli()})
	apiCall(t, f, "POST", fmt.Sprintf("/api/jobs/%d/cancel", pending.ID), other, "", 404)
	apiCall(t, f, "POST", fmt.Sprintf("/api/jobs/%d/cancel", pending.ID), token, "", 202)
	canceled, _ := q.get(context.Background(), 1, pending.ID)
	if canceled.Status != "failed" || canceled.ErrorCode != "cancelled" {
		t.Fatal("cancellation did not settle")
	}
}

type uncertainDurableCalendar struct {
	ScopedCalendarService
	calls atomic.Int32
}

func (c *uncertainDurableCalendar) CreateScopedEvent(context.Context, calendarCaller, calendarCreateParams) (createdEvent, error) {
	c.calls.Add(1)
	return createdEvent{}, CalendarToolError{Code: "calendar_outcome_unknown", Uncertain: true}
}

func TestDurableCalendarUnknownAndMessageLink(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "pending")
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	a := durableApp(t, database, q)
	cal := &uncertainDurableCalendar{}
	a.ScopedCalendar = cal
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: token}
	body := `{"title":"Synthetic meeting","start":"2030-02-01 10:00","end":"2030-02-01 11:00","timezone":"UTC"}`
	apiCall(t, f, "POST", "/api/emails/101/calendar", token, body, 503)
	migrationScalar(t, database, "unknown", `SELECT calendar_status FROM messages WHERE id=101`)
	migrationScalar(t, database, "dead", `SELECT status FROM durable_jobs WHERE kind='calendar_message'`)
	apiCall(t, f, "POST", "/api/emails/101/calendar", token, body, 409)
	if cal.calls.Load() != 1 {
		t.Fatal("unknown external calendar write repeated")
	}
}

func TestDurableAccountGenerationCancellationAndAtomicBackpressure(t *testing.T) {
	database, q := durableFixture(t)
	ctx := context.Background()
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 1, 12)
	durableMessage(t, database, 1, 12, 101, "pending")
	q.maxTotal = 1
	j := mustEnqueue(t, q, durableJob{OwnerID: 1, AccountID: 11, Kind: "sync", Key: "sync", ConfigRevision: 1, MaxAttempts: 2})
	m, err := (mailStore{db: database, ownerID: 1}).get(ctx, 101)
	if err != nil {
		t.Fatal(err)
	}
	o := durableOutbox{db: database}
	head, _ := o.head(ctx, 1)
	if _, err = q.claimMessage(ctx, m, 1, "draft", "", 0, "pending"); !errors.Is(err, errQueueFull) {
		t.Fatalf("expected backpressure: %v", err)
	}
	migrationScalar(t, database, "pending", `SELECT status FROM messages WHERE id=101`)
	if after, _ := o.head(ctx, 1); after != head {
		t.Fatal("rolled back command produced an event")
	}
	running := mustClaim(t, q)
	if running.ID != j.ID {
		t.Fatal("unexpected job")
	}
	migrationExec(t, database, `UPDATE mail_accounts SET enabled=0 WHERE owner_id=1 AND id=11`)
	canceled, err := q.get(ctx, 1, j.ID)
	if err != nil || !canceled.CancelRequested {
		t.Fatal("account configuration change did not cancel the active job")
	}
	if q.heartbeat(ctx, running) {
		t.Fatal("cancelled lease was renewed")
	}
	if err := verifyJobLease(context.WithValue(ctx, jobContextKey{}, running), database); !errors.Is(err, errJobLost) {
		t.Fatalf("cancelled job passed dispatch fence: %v", err)
	}
	if err = q.finish(ctx, running, jobOutcome{code: "cancelled"}); err != nil {
		t.Fatal(err)
	}
	canceled, _ = q.get(ctx, 1, j.ID)
	if canceled.Status != "failed" {
		t.Fatal("cancel did not reach terminal state")
	}
}

func TestDurableGracefulWorkerRestartResumesDraft(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 101, "pending")
	token, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	m, err := (mailStore{db: database, ownerID: 1}).get(context.Background(), 101)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = q.claimMessage(context.Background(), m, 1, "draft", hashToken(token), 0, "pending"); err != nil {
		t.Fatal(err)
	}
	var id int64
	if err = database.QueryRow("SELECT id FROM durable_jobs WHERE kind='draft'").Scan(&id); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	started := make(chan struct{})
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req draftRequest
		_ = json.NewDecoder(r.Body).Decode(&req)
		if calls.Add(1) == 1 {
			close(started)
			<-r.Context().Done()
			return
		}
		writeJSON(w, 200, draftResponse{UID: req.UID, Draft: "Draft restored after graceful stop"})
	}))
	defer agent.Close()
	ctx, stop := context.WithCancel(context.Background())
	first := &App{RuntimeContext: ctx, Jobs: q, outboxStore: &durableOutbox{db: database}, AgentURL: agent.URL, AgentKey: "fixture-only"}
	first.startDurableWorkers(ctx)
	defer func() { stop(); first.Wait() }()
	select {
	case <-started:
	case <-time.After(8 * time.Second):
		t.Fatal("draft never started")
	}
	stop()
	first.Wait()
	j, err := q.get(context.Background(), 1, id)
	if err != nil || j.Status != "retrying" || j.Attempts != 1 {
		t.Fatalf("graceful stop state: %s attempts=%d err=%v", j.Status, j.Attempts, err)
	}
	second := durableApp(t, database, q)
	second.AgentURL = agent.URL
	second.AgentKey = "fixture-only"
	second.startDurableWorkers(second.RuntimeContext)
	finished := waitJob(t, q, 1, id)
	if finished.Status != "completed" || finished.Attempts != 2 || calls.Load() != 2 {
		t.Fatalf("graceful recovery state: %s attempts=%d calls=%d", finished.Status, finished.Attempts, calls.Load())
	}
	migrationScalar(t, database, "draft_ready", `SELECT status FROM messages WHERE id=101`)
}
