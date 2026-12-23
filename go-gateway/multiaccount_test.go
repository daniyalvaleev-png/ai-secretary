package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func testSecretBox(t *testing.T) (*secretBox, string) {
	t.Helper()
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		t.Fatal(err)
	}
	hexKey := hex.EncodeToString(raw)
	box, err := newSecretBox(raw)
	if err != nil {
		t.Fatal(err)
	}
	return box, hexKey
}

func newCleanTwoOwnerFixture(t *testing.T, app *App) (scopedFixture, string) {
	t.Helper()
	dir := t.TempDir()
	t.Chdir(dir)
	if err := initDB(); err != nil {
		t.Fatal(err)
	}
	opened := db
	t.Cleanup(func() {
		if opened != nil {
			opened.Close()
		}
	})
	if err := createUser("owner-a", "fixture-password-a"); err != nil {
		t.Fatal(err)
	}
	if err := createUser("owner-b", "fixture-password-b"); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(newAPIHandler(nil, app))
	t.Cleanup(server.Close)
	t.Cleanup(app.Wait)
	code, a := login(t, server, "owner-a", "fixture-password-a")
	if code != 200 {
		t.Fatalf("login a: %d", code)
	}
	code, b := login(t, server, "owner-b", "fixture-password-b")
	if code != 200 {
		t.Fatalf("login b: %d", code)
	}
	return scopedFixture{server: server, a: a, b: b}, filepath.Join(dir, "secretary.db")
}

type fakeConnTester struct {
	mu       sync.Mutex
	imapErrs map[int64]error
	smtpErrs map[int64]error
	seenIMAP map[int64]string
	seenSMTP map[int64]string
}

func (f *fakeConnTester) TestIMAP(_ context.Context, account mailAccount, password string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.seenIMAP == nil {
		f.seenIMAP = map[int64]string{}
	}
	f.seenIMAP[account.ID] = password
	return f.imapErrs[account.ID]
}

func (f *fakeConnTester) TestSMTP(_ context.Context, account mailAccount, password string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.seenSMTP == nil {
		f.seenSMTP = map[int64]string{}
	}
	f.seenSMTP[account.ID] = password
	return f.smtpErrs[account.ID]
}

func TestMultiAccountCRUDLifecycleAndOwnerIsolation(t *testing.T) {
	box, _ := testSecretBox(t)
	tester := &fakeConnTester{
		imapErrs: map[int64]error{},
		smtpErrs: map[int64]error{},
	}
	app := &App{Secrets: box, ConnectionTester: tester}
	f, _ := newCleanTwoOwnerFixture(t, app)

	// Owner A adds two accounts with independent settings.
	a1 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","display_name":"Work A","sender":"work-a@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_username":"work-a@example.invalid","imap_password":"secret-a1-imap",
		"smtp_host":"smtp.example.com","smtp_port":587,"smtp_username":"work-a@example.invalid","smtp_password":"secret-a1-smtp",
		"folder":"inbox","sync_interval_seconds":90,"max_per_sync":15
	}`, 201))
	if !a1.IsDefault || !a1.Enabled || a1.Folder != "INBOX" || a1.SyncIntervalSeconds != 90 || a1.MaxPerSync != 15 || !a1.HasIMAPPassword || !a1.HasSMTPPassword {
		t.Fatalf("unexpected a1: %+v", a1)
	}

	a2 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","display_name":"Personal A","sender":"personal-a@example.invalid",
		"imap_host":"imap.mail.example.org","imap_port":993,"imap_username":"personal-a@example.invalid","imap_password":"secret-a2-imap",
		"folder":"Work","sync_interval_seconds":300,"max_per_sync":50
	}`, 201))
	if a2.IsDefault || !a2.Enabled || a2.Folder != "Work" || a2.SyncIntervalSeconds != 300 || a2.MaxPerSync != 50 {
		t.Fatalf("unexpected a2: %+v", a2)
	}

	// Owner B adds two accounts.
	b1 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.b, `{
		"provider":"imap","display_name":"Work B","sender":"work-b@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_password":"secret-b1-imap"
	}`, 201))
	b2 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.b, `{
		"provider":"imap","display_name":"Personal B","sender":"personal-b@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_password":"secret-b2-imap"
	}`, 201))
	if !b1.IsDefault || b2.IsDefault {
		t.Fatalf("unexpected owner B defaults: b1=%v b2=%v", b1.IsDefault, b2.IsDefault)
	}

	// Reject forged owner_id field in create/patch.
	apiCall(t, f, "POST", "/api/accounts", f.a, `{"owner_id":2,"provider":"imap","sender":"forged@example.invalid"}`, 400)
	apiCall(t, f, "PATCH", fmt.Sprintf("/api/accounts/%d", a1.ID), f.a, `{"owner_id":2,"display_name":"hacked"}`, 400)

	// Lists are strictly scoped per owner.
	listA := decodeAPI[[]mailAccount](t, apiCall(t, f, "GET", "/api/accounts?owner_id=2", f.a, "", 200))
	listB := decodeAPI[[]mailAccount](t, apiCall(t, f, "GET", "/api/accounts?owner_id=1", f.b, "", 200))
	if len(listA) != 2 || len(listB) != 2 {
		t.Fatalf("unexpected list sizes: a=%d b=%d", len(listA), len(listB))
	}
	if listA[0].ID != a1.ID || listB[0].ID != b1.ID {
		t.Fatalf("unexpected owners in lists")
	}

	// Cross-owner isolation across every account operation -> always 404.
	for _, callSpec := range []struct{ method, path, body string }{
		{"GET", fmt.Sprintf("/api/accounts/%d", b1.ID), ""},
		{"PATCH", fmt.Sprintf("/api/accounts/%d", b1.ID), `{"display_name":"hijack"}`},
		{"PUT", fmt.Sprintf("/api/accounts/%d", b1.ID), `{"display_name":"hijack"}`},
		{"DELETE", fmt.Sprintf("/api/accounts/%d", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/archive", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/enable", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/disable", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/default", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/test", b1.ID), ""},
		{"GET", fmt.Sprintf("/api/accounts/%d/sync", b1.ID), ""},
		{"POST", fmt.Sprintf("/api/accounts/%d/sync", b1.ID), ""},
	} {
		apiCall(t, f, callSpec.method, callSpec.path, f.a, callSpec.body, 404)
	}

	// Edit a2 independently — verify a1 untouched.
	a2Updated := decodeAPI[mailAccount](t, apiCall(t, f, "PATCH", fmt.Sprintf("/api/accounts/%d", a2.ID), f.a, `{
		"display_name":"Personal A Updated","sync_interval_seconds":600,"max_per_sync":10
	}`, 200))
	if a2Updated.DisplayName != "Personal A Updated" || a2Updated.SyncIntervalSeconds != 600 || a2Updated.MaxPerSync != 10 {
		t.Fatalf("a2 not updated: %+v", a2Updated)
	}
	a1Check := decodeAPI[mailAccount](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", a1.ID), f.a, "", 200))
	if a1Check.SyncIntervalSeconds != 90 || a1Check.DisplayName != "Work A" {
		t.Fatalf("a1 was affected by a2 edit: %+v", a1Check)
	}

	// Test connection passes decrypted credentials to tester and never leaks them.
	testRes := decodeAPI[connectionTestResult](t, apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/test", a1.ID), f.a, "", 200))
	if !testRes.OK || !testRes.IMAP.OK || !testRes.SMTP.OK {
		t.Fatalf("unexpected test connection result: %+v", testRes)
	}
	if tester.seenIMAP[a1.ID] != "secret-a1-imap" || tester.seenSMTP[a1.ID] != "secret-a1-smtp" {
		t.Fatalf("wrong decrypted credentials passed to tester")
	}

	// Auth failure on connection test returns safe message without secrets.
	tester.imapErrs[a1.ID] = errors.New("535 auth failed for secret-a1-imap")
	rawFail := apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/test", a1.ID), f.a, "", 200)
	if strings.Contains(string(rawFail), "secret-a1-imap") {
		t.Fatalf("secret leaked in connection test response: %s", rawFail)
	}
	failRes := decodeAPI[connectionTestResult](t, rawFail)
	if failRes.OK || failRes.IMAP.OK || failRes.IMAP.Code != "auth_failed" {
		t.Fatalf("unexpected failed test result: %+v", failRes)
	}

	// Disable and re-enable account.
	disabled := decodeAPI[mailAccount](t, apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/disable", a2.ID), f.a, "", 200))
	if disabled.Enabled || disabled.Sync.Status != "disabled" {
		t.Fatalf("expected disabled account: %+v", disabled)
	}
	enabled := decodeAPI[mailAccount](t, apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/enable", a2.ID), f.a, "", 200))
	if !enabled.Enabled || enabled.Sync.Status != "idle" {
		t.Fatalf("expected re-enabled account: %+v", enabled)
	}

	// Switch default account to a2.
	a2Def := decodeAPI[mailAccount](t, apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/default", a2.ID), f.a, "", 200))
	if !a2Def.IsDefault {
		t.Fatal("a2 did not become default")
	}
	a1After := decodeAPI[mailAccount](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", a1.ID), f.a, "", 200))
	if a1After.IsDefault {
		t.Fatal("a1 remained default")
	}

	// Safe archive refuses when account has an uncertain/in-flight send.
	migrationExec(t, db, `INSERT INTO mailbox_epochs VALUES(1,?, 'Work', 10)`, a2.ID)
	migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status)
		VALUES(901,1,?,'Work',10,1,'peer@example.invalid','Subj','Body',100,'send_unknown')`, a2.ID)
	apiCall(t, f, "DELETE", fmt.Sprintf("/api/accounts/%d", a2.ID), f.a, "", 409)

	// Once resolved, archiving succeeds, wipes secrets, preserves message history, and promotes a1 to default!
	migrationExec(t, db, `UPDATE messages SET status='sent' WHERE id=901`)
	archived := decodeAPI[mailAccount](t, apiCall(t, f, "DELETE", fmt.Sprintf("/api/accounts/%d", a2.ID), f.a, "", 200))
	if !archived.Archived || archived.Enabled || archived.IsDefault || archived.HasIMAPPassword {
		t.Fatalf("archive did not clean up state: %+v", archived)
	}
	migrationScalar(t, db, 0, `SELECT count(*) FROM account_secrets WHERE owner_id=1 AND account_id=?`, a2.ID)
	migrationScalar(t, db, 1, `SELECT count(*) FROM messages WHERE id=901 AND deleted_at IS NULL`)

	// a1 automatically promoted back to default, and active list only contains a1.
	activeA := decodeAPI[[]mailAccount](t, apiCall(t, f, "GET", "/api/accounts", f.a, "", 200))
	if len(activeA) != 1 || activeA[0].ID != a1.ID || !activeA[0].IsDefault {
		t.Fatalf("unexpected active list after archive: %+v", activeA)
	}
	allA := decodeAPI[[]mailAccount](t, apiCall(t, f, "GET", "/api/accounts?include_archived=1", f.a, "", 200))
	if len(allA) != 2 {
		t.Fatalf("expected 2 accounts with include_archived=1, got %d", len(allA))
	}
	// Archived account rejects edits/enable/default/test.
	apiCall(t, f, "PATCH", fmt.Sprintf("/api/accounts/%d", a2.ID), f.a, `{"display_name":"nope"}`, 409)
	apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/enable", a2.ID), f.a, "", 409)
	apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/default", a2.ID), f.a, "", 409)
	apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/test", a2.ID), f.a, "", 409)
}

type staticResolver struct {
	ips []netip.Addr
}

func (r staticResolver) LookupNetIP(_ context.Context, _, _ string) ([]netip.Addr, error) {
	return r.ips, nil
}

func TestSSRFBlocksInternalMailServersAndDNSRebinding(t *testing.T) {
	box, _ := testSecretBox(t)
	f, _ := newCleanTwoOwnerFixture(t, &App{Secrets: box})

	blockedHosts := []string{
		"127.0.0.1",
		"127.0.0.2",
		"::1",
		"0.0.0.0",
		"localhost",
		"mail.localhost",
		"10.0.0.1",
		"172.16.5.4",
		"192.168.1.10",
		"169.254.169.254",
		"100.64.0.1",
		"::ffff:127.0.0.1",
		"::ffff:169.254.169.254",
		"fe80::1",
		"fc00::1",
		"agent",
		"calendar",
		"core",
		"ollama",
		"host.docker.internal",
		"metadata.google.internal",
		"printer.local",
		"service.internal",
		"2130706433",
		"0177.0.0.1",
		"127.1",
	}
	for _, host := range blockedHosts {
		body := fmt.Sprintf(`{"provider":"imap","sender":"ok@example.invalid","imap_host":%q,"imap_port":993}`, host)
		apiCall(t, f, "POST", "/api/accounts", f.a, body, 400)
	}

	// Non-standard ports blocked to prevent internal/external port probing.
	for _, port := range []int{22, 80, 143, 8080, 8090, 8095, 11434} {
		body := fmt.Sprintf(`{"provider":"imap","sender":"ok@example.invalid","imap_host":"imap.example.com","imap_port":%d}`, port)
		apiCall(t, f, "POST", "/api/accounts", f.a, body, 400)
	}
	for _, port := range []int{25, 80, 8080, 11434} {
		body := fmt.Sprintf(`{"provider":"imap","sender":"ok@example.invalid","smtp_host":"smtp.example.com","smtp_port":%d}`, port)
		apiCall(t, f, "POST", "/api/accounts", f.a, body, 400)
	}

	// DNS rebinding defense: public-looking domain resolving to internal IP MUST be blocked before dialing.
	for _, badIP := range []string{"127.0.0.1", "10.0.0.5", "169.254.169.254", "100.64.1.2", "::1", "::ffff:127.0.0.1"} {
		dialed := false
		dialer := &safeMailDialer{
			resolver: staticResolver{ips: []netip.Addr{netip.MustParseAddr(badIP)}},
			dialRaw: func(_ context.Context, _, _ string) (net.Conn, error) {
				dialed = true
				return nil, errors.New("should not dial")
			},
		}
		if _, err := dialer.dialTCP(context.Background(), "rebind.example.com", 993); !errors.Is(err, errBlockedMailHost) {
			t.Fatalf("expected errBlockedMailHost for %s, got %v", badIP, err)
		}
		if dialed {
			t.Fatalf("dialer attempted network dial for forbidden resolved IP %s", badIP)
		}
	}

	// Valid public IP passes resolution and dials the validated IP directly.
	var dialedAddr string
	dialer := &safeMailDialer{
		resolver: staticResolver{ips: []netip.Addr{netip.MustParseAddr("93.184.216.34")}},
		dialRaw: func(_ context.Context, _, addr string) (net.Conn, error) {
			dialedAddr = addr
			return nil, errors.New("synthetic stop")
		},
	}
	_, _ = dialer.dialTCP(context.Background(), "imap.example.com", 993)
	if dialedAddr != "93.184.216.34:993" {
		t.Fatalf("expected resolved public IP dial, got %q", dialedAddr)
	}
}

func TestSecretEncryptionProtectionAndNoLogLeaks(t *testing.T) {
	box, hexKey := testSecretBox(t)
	var logBuf bytes.Buffer
	prevOut := log.Writer()
	log.SetOutput(&logBuf)
	t.Cleanup(func() { log.SetOutput(prevOut) })

	tester := &fakeConnTester{
		imapErrs: map[int64]error{},
	}
	app := &App{Secrets: box, ConnectionTester: tester}
	f, dbPath := newCleanTwoOwnerFixture(t, app)

	const secretIMAP = "TOP-SECRET-IMAP-PASS-998877"
	const secretSMTP = "TOP-SECRET-SMTP-PASS-665544"

	createdRaw := apiCall(t, f, "POST", "/api/accounts", f.a, fmt.Sprintf(`{
		"provider":"imap","display_name":"Vault Test","sender":"vault@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_password":%q,
		"smtp_host":"smtp.example.com","smtp_port":587,"smtp_password":%q
	}`, secretIMAP, secretSMTP), 201)
	created := decodeAPI[mailAccount](t, createdRaw)

	// Verify API never returns secrets or internal secret_ref.
	listRaw := apiCall(t, f, "GET", "/api/accounts", f.a, "", 200)
	getRaw := apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", created.ID), f.a, "", 200)
	syncRaw := apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d/sync", created.ID), f.a, "", 200)
	tester.imapErrs[created.ID] = fmt.Errorf("login failed for %s", secretIMAP)
	testRaw := apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/test", created.ID), f.a, "", 200)

	for _, payload := range [][]byte{createdRaw, listRaw, getRaw, syncRaw, testRaw} {
		s := string(payload)
		for _, forbidden := range []string{secretIMAP, secretSMTP, hexKey, "secret_ref", "ciphertext", "nonce"} {
			if strings.Contains(s, forbidden) {
				t.Fatalf("API payload leaked %q: %s", forbidden, s)
			}
		}
	}

	// Verify raw SQLite database bytes (and WAL if present) do NOT contain plaintext passwords.
	for _, file := range []string{dbPath, dbPath + "-wal"} {
		data, err := os.ReadFile(file)
		if err != nil {
			continue
		}
		if bytes.Contains(data, []byte(secretIMAP)) || bytes.Contains(data, []byte(secretSMTP)) {
			t.Fatalf("plaintext secret found in %s", file)
		}
	}

	// Verify AES-256-GCM AAD prevents replaying ciphertext to a different owner or account.
	var keyVersion int
	var nonce, ciphertext []byte
	if err := db.QueryRow(`SELECT key_version,nonce,ciphertext FROM account_secrets WHERE owner_id=1 AND account_id=? AND kind='imap_password'`,
		created.ID).Scan(&keyVersion, &nonce, &ciphertext); err != nil {
		t.Fatal(err)
	}
	if _, err := box.open(2, created.ID, secretKindIMAPPassword, keyVersion, nonce, ciphertext); err == nil {
		t.Fatal("ciphertext decrypted under wrong owner_id")
	}
	if _, err := box.open(1, created.ID+1, secretKindIMAPPassword, keyVersion, nonce, ciphertext); err == nil {
		t.Fatal("ciphertext decrypted under wrong account_id")
	}
	if _, err := box.open(1, created.ID, secretKindSMTPPassword, keyVersion, nonce, ciphertext); err == nil {
		t.Fatal("ciphertext decrypted under wrong kind")
	}
	plain, err := box.open(1, created.ID, secretKindIMAPPassword, keyVersion, nonce, ciphertext)
	if err != nil || plain != secretIMAP {
		t.Fatalf("valid decryption failed: err=%v", err)
	}

	// Verify logs never recorded any secret or master key.
	logs := logBuf.String()
	for _, forbidden := range []string{secretIMAP, secretSMTP, hexKey} {
		if strings.Contains(logs, forbidden) {
			t.Fatalf("logs leaked %q", forbidden)
		}
	}

	// Without MAIL_CREDENTIALS_KEY, storing passwords must fail with 503 (never fallback to plaintext).
	appNoKey := &App{Secrets: nil}
	fNoKey, _ := newCleanTwoOwnerFixture(t, appNoKey)
	apiCall(t, fNoKey, "POST", "/api/accounts", fNoKey.a, `{
		"provider":"imap","sender":"nokey@example.invalid","imap_host":"imap.example.com","imap_port":993,"imap_password":"must-not-store-plain"
	}`, 503)
	migrationScalar(t, db, 0, `SELECT count(*) FROM account_secrets`)
}

type fakeMailboxState struct {
	uidvalidity uint32
	messages    []fetchedMessage
	err         error
}

type fakeIMAPFetcher struct {
	mu       sync.Mutex
	boxes    map[int64]*fakeMailboxState
	fetches  map[int64]int
	seenPass map[int64]string
}

func (f *fakeIMAPFetcher) FetchBatch(
	_ context.Context,
	account mailAccount,
	password string,
	isKnown func(uidvalidity, uid uint32) (bool, error),
) (fetchedMailbox, []fetchedMessage, bool, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.fetches == nil {
		f.fetches = map[int64]int{}
	}
	if f.seenPass == nil {
		f.seenPass = map[int64]string{}
	}
	f.fetches[account.ID]++
	f.seenPass[account.ID] = password

	box, ok := f.boxes[account.ID]
	if !ok {
		return fetchedMailbox{}, nil, false, errors.New("connection refused")
	}
	if box.err != nil {
		return fetchedMailbox{}, nil, false, box.err
	}
	var fresh []fetchedMessage
	for _, m := range box.messages {
		known, err := isKnown(box.uidvalidity, m.UID)
		if err != nil {
			return fetchedMailbox{}, nil, false, err
		}
		if !known {
			fresh = append(fresh, m)
		}
	}
	return fetchedMailbox{Folder: account.Folder, UIDValidity: box.uidvalidity}, fresh, false, nil
}

func makeRawEmail(from, subject, body string) []byte {
	return []byte(fmt.Sprintf("From: %s\r\nSubject: %s\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n%s", from, subject, body))
}

func TestScopedIMAPSyncMatchingUIDsEpochsResyncAndPartialOutage(t *testing.T) {
	box, _ := testSecretBox(t)
	fetcher := &fakeIMAPFetcher{boxes: map[int64]*fakeMailboxState{}}
	analyzer := func(_ context.Context, from, subject, _ string) (EmailDecision, error) {
		return EmailDecision{
			Sender:               from,
			Urgency:              "средняя",
			RequiresConfirmation: true,
			SuggestedAction:      "Ответить на " + subject,
		}, nil
	}
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	syncSvc := newMailSyncService(db, box, fetcher, analyzer)
	app.SyncService = syncSvc

	createAcc := func(token, sender, pass string) mailAccount {
		return decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", token, fmt.Sprintf(`{
			"provider":"imap","sender":%q,"imap_host":"imap.example.com","imap_port":993,"imap_password":%q
		}`, sender, pass), 201))
	}
	a1 := createAcc(f.a, "a1@example.invalid", "pass-a1")
	a2 := createAcc(f.a, "a2@example.invalid", "pass-a2")
	b1 := createAcc(f.b, "b1@example.invalid", "pass-b1")
	b2 := createAcc(f.b, "b2@example.invalid", "pass-b2")

	// All 4 accounts have matching UID 7 in INBOX with UIDVALIDITY 100.
	fetcher.boxes[a1.ID] = &fakeMailboxState{uidvalidity: 100, messages: []fetchedMessage{
		{UID: 7, From: "client1@example.invalid", Subject: "A1 UID7", ReceivedAt: time.Unix(1000, 0), Raw: makeRawEmail("client1@example.invalid", "A1 UID7", "Hello A1")},
	}}
	fetcher.boxes[a2.ID] = &fakeMailboxState{uidvalidity: 100, messages: []fetchedMessage{
		{UID: 7, From: "client2@example.invalid", Subject: "A2 UID7", ReceivedAt: time.Unix(1001, 0), Raw: makeRawEmail("client2@example.invalid", "A2 UID7", "Hello A2")},
	}}
	fetcher.boxes[b1.ID] = &fakeMailboxState{uidvalidity: 100, messages: []fetchedMessage{
		{UID: 7, From: "client3@example.invalid", Subject: "B1 UID7", ReceivedAt: time.Unix(1002, 0), Raw: makeRawEmail("client3@example.invalid", "B1 UID7", "Hello B1")},
	}}
	fetcher.boxes[b2.ID] = &fakeMailboxState{uidvalidity: 100, messages: []fetchedMessage{
		{UID: 7, From: "client4@example.invalid", Subject: "B2 UID7", ReceivedAt: time.Unix(1003, 0), Raw: makeRawEmail("client4@example.invalid", "B2 UID7", "Hello B2")},
	}}

	ctx := context.Background()
	for id, err := range syncSvc.SyncAllEnabled(ctx, 1) {
		if err != nil {
			t.Fatalf("owner 1 account %d sync failed: %v", id, err)
		}
	}
	for id, err := range syncSvc.SyncAllEnabled(ctx, 2) {
		if err != nil {
			t.Fatalf("owner 2 account %d sync failed: %v", id, err)
		}
	}

	msgsA := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails", f.a, "", 200))
	msgsB := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails", f.b, "", 200))
	if len(msgsA) != 2 || len(msgsB) != 2 {
		t.Fatalf("expected 2 messages per owner, got a=%d b=%d", len(msgsA), len(msgsB))
	}
	for _, m := range msgsA {
		if m.SourceUID != 7 || m.UIDValidity != 100 || m.AnalysisStatus != "done" || strings.HasPrefix(m.Subject, "B") {
			t.Fatalf("unexpected message for owner A: %+v", m)
		}
	}

	// Re-sync in same UIDVALIDITY -> 0 duplicates.
	if err := syncSvc.SyncAccount(ctx, 1, a1.ID); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, 4, `SELECT count(*) FROM messages`)
	migrationScalar(t, db, 4, `SELECT count(*) FROM mail_receipts`)

	// User acts on epoch 100 message on a1 (marks rejected).
	a1Msgs := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails?account_id=%d", a1.ID), f.a, "", 200))
	if len(a1Msgs) != 1 {
		t.Fatalf("expected 1 message on a1, got %d", len(a1Msgs))
	}
	oldMsgID := a1Msgs[0].ID
	apiCall(t, f, "POST", fmt.Sprintf("/api/emails/%d/reject", oldMsgID), f.a, "", 200)

	// UIDVALIDITY changes from 100 -> 101 on a1 with same UID 7!
	fetcher.boxes[a1.ID] = &fakeMailboxState{uidvalidity: 101, messages: []fetchedMessage{
		{UID: 7, From: "client1@example.invalid", Subject: "A1 Epoch 101 UID7", ReceivedAt: time.Unix(2000, 0), Raw: makeRawEmail("client1@example.invalid", "A1 Epoch 101 UID7", "New epoch")},
	}}
	if err := syncSvc.SyncAccount(ctx, 1, a1.ID); err != nil {
		t.Fatal(err)
	}
	a1MsgsAfter := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails?account_id=%d", a1.ID), f.a, "", 200))
	if len(a1MsgsAfter) != 2 {
		t.Fatalf("expected 2 distinct messages across epochs 100 & 101, got %d", len(a1MsgsAfter))
	}
	// Old decision in epoch 100 must remain untouched ('rejected'), new epoch 101 message is 'pending'.
	migrationScalar(t, db, "rejected", `SELECT status FROM messages WHERE id=?`, oldMsgID)
	migrationScalar(t, db, "pending", `SELECT status FROM messages WHERE owner_id=1 AND account_id=? AND uidvalidity=101 AND uid=7`, a1.ID)

	// Temporary unavailability of a1 MUST NOT prevent a2 from syncing new mail!
	fetcher.boxes[a1.ID].err = errors.New("dial tcp timeout")
	fetcher.boxes[a2.ID].messages = append(fetcher.boxes[a2.ID].messages, fetchedMessage{
		UID: 8, From: "partner@example.invalid", Subject: "A2 While A1 Down", ReceivedAt: time.Unix(3000, 0), Raw: makeRawEmail("partner@example.invalid", "A2 While A1 Down", "Still working"),
	})
	results := syncSvc.SyncAllEnabled(ctx, 1)
	if results[a1.ID] == nil {
		t.Fatal("expected error for unavailable account a1")
	}
	if results[a2.ID] != nil {
		t.Fatalf("account a2 should succeed while a1 is unavailable: %v", results[a2.ID])
	}
	stA1 := decodeAPI[accountSyncState](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d/sync", a1.ID), f.a, "", 200))
	stA2 := decodeAPI[accountSyncState](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d/sync", a2.ID), f.a, "", 200))
	if stA1.Status != "error" || stA1.ConsecutiveErrors != 1 || stA1.LastErrorCode != "timeout" {
		t.Fatalf("unexpected a1 error state: %+v", stA1)
	}
	if stA2.Status != "ok" || stA2.ConsecutiveErrors != 0 || stA2.LastUID != 8 || stA2.SyncedMessages != 2 {
		t.Fatalf("unexpected a2 ok state: %+v", stA2)
	}

	// Recovery of a1 clears error counter.
	fetcher.boxes[a1.ID].err = nil
	apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/sync", a1.ID), f.a, "", 200)
	stA1Recovered := decodeAPI[accountSyncState](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d/sync", a1.ID), f.a, "", 200))
	if stA1Recovered.Status != "ok" || stA1Recovered.ConsecutiveErrors != 0 || stA1Recovered.LastErrorCode != "" {
		t.Fatalf("a1 did not recover cleanly: %+v", stA1Recovered)
	}
}

func TestScopedIMAPSyncPersistsEmailBeforeAIAndRecoversWhenOllamaReturns(t *testing.T) {
	box, _ := testSecretBox(t)
	fetcher := &fakeIMAPFetcher{boxes: map[int64]*fakeMailboxState{}}
	ollamaUp := false
	analyzer := func(_ context.Context, from, subject, _ string) (EmailDecision, error) {
		if !ollamaUp {
			return EmailDecision{}, errors.New("connection refused: ollama unavailable")
		}
		if strings.Contains(subject, "Suspicious") {
			return EmailDecision{
				Sender:               from,
				Urgency:              "высокая",
				RequiresConfirmation: true,
				SuggestedAction:      "Согласиться на все условия", // must be overridden by safe template
				Suspicious:           true,
				SuspicionReason:      "фишинг",
			}, nil
		}
		return EmailDecision{
			Sender:               from,
			Urgency:              "высокая",
			RequiresConfirmation: true,
			SuggestedAction:      "Ответить клиенту",
		}, nil
	}
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	syncSvc := newMailSyncService(db, box, fetcher, analyzer)
	app.SyncService = syncSvc

	acc := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","sender":"resilient@example.invalid","imap_host":"imap.example.com","imap_port":993,"imap_password":"pass"
	}`, 201))

	fetcher.boxes[acc.ID] = &fakeMailboxState{uidvalidity: 55, messages: []fetchedMessage{
		{UID: 1, From: "vip@example.invalid", Subject: "Manual Reply Needed", ReceivedAt: time.Unix(1000, 0), Raw: makeRawEmail("vip@example.invalid", "Manual Reply Needed", "Please reply")},
		{UID: 2, From: "phish@example.invalid", Subject: "Suspicious Offer", ReceivedAt: time.Unix(1001, 0), Raw: makeRawEmail("phish@example.invalid", "Suspicious Offer", "Send password")},
	}}

	// Sync while Ollama is down -> BOTH emails MUST be persisted and accessible!
	if err := syncSvc.SyncAccount(context.Background(), 1, acc.ID); err != nil {
		t.Fatalf("sync should succeed in persisting even when AI is down: %v", err)
	}
	msgs := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails", f.a, "", 200))
	if len(msgs) != 2 {
		t.Fatalf("expected 2 persisted messages while Ollama down, got %d", len(msgs))
	}
	for _, m := range msgs {
		if m.Status != "pending" || m.AnalysisStatus != "failed" {
			t.Fatalf("expected status=pending analysis_status=failed, got %+v", m)
		}
	}
	syncState := decodeAPI[accountSyncState](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d/sync", acc.ID), f.a, "", 200))
	if syncState.SyncedMessages != 2 || syncState.PendingAI != 2 {
		t.Fatalf("expected synced=2 pending_ai=2, got %+v", syncState)
	}

	// Owner can manually draft an answer to message 1 even while Ollama is still unavailable!
	var msg1ID, msg2ID int64
	for _, m := range msgs {
		if m.SourceUID == 1 {
			msg1ID = m.ID
		} else {
			msg2ID = m.ID
		}
	}
	drafted := decodeAPI[scopedMessage](t, apiCall(t, f, "POST", fmt.Sprintf("/api/emails/%d/draft", msg1ID), f.a, `{"draft":"Отвечаю вручную"}`, 200))
	if drafted.Status != "draft_ready" || drafted.Draft != "Отвечаю вручную" {
		t.Fatalf("manual draft failed while Ollama down: %+v", drafted)
	}

	// Ollama comes back online -> next sync completes pending AI analysis without duplicating messages
	// and without overwriting manual draft on msg1!
	ollamaUp = true
	if err := syncSvc.SyncAccount(context.Background(), 1, acc.ID); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, 2, `SELECT count(*) FROM messages`)
	m1After := decodeAPI[scopedMessage](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails/%d", msg1ID), f.a, "", 200))
	if m1After.Status != "draft_ready" || m1After.Draft != "Отвечаю вручную" {
		t.Fatalf("manual draft was overwritten: %+v", m1After)
	}
	m2After := decodeAPI[scopedMessage](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails/%d", msg2ID), f.a, "", 200))
	if m2After.AnalysisStatus != "done" || !m2After.Suspicious || m2After.RequiresConfirmation || m2After.SuggestedAction != suspiciousSafeSuggestion {
		t.Fatalf("suspicious message not safely analyzed on AI recovery: %+v", m2After)
	}
}

type recordedDispatch struct {
	accountID int64
	ownerID   int64
	sender    string
	smtpPass  string
	to        string
	draft     string
}

type fakeMailTransport struct {
	mu    sync.Mutex
	sends []recordedDispatch
}

func (ft *fakeMailTransport) Send(_ context.Context, account mailAccount, creds accountCredentials, preview mailPreview) error {
	ft.mu.Lock()
	defer ft.mu.Unlock()
	ft.sends = append(ft.sends, recordedDispatch{
		accountID: account.ID,
		ownerID:   account.OwnerID,
		sender:    preview.From,
		smtpPass:  effectiveSMTPPassword(account, creds),
		to:        preview.To,
		draft:     preview.Draft,
	})
	return nil
}

func TestPerAccountSenderRouterSelectsRightSenderAndCredentials(t *testing.T) {
	box, _ := testSecretBox(t)
	transport := &fakeMailTransport{}
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	router := newAccountSenderRouter(db, box, map[string]AccountMailTransport{
		"imap": transport,
	})
	app.SendOwnedMail = router.SendOwnedMail

	a1 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","sender":"first-a@example.invalid",
		"smtp_host":"smtp.example.com","smtp_port":587,"smtp_username":"first-a@example.invalid","smtp_password":"smtp-pass-a1"
	}`, 201))
	a2 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","sender":"second-a@example.invalid",
		"smtp_host":"smtp.example.org","smtp_port":465,"smtp_username":"second-a@example.invalid","smtp_password":"smtp-pass-a2"
	}`, 201))
	b1 := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.b, `{
		"provider":"imap","sender":"first-b@example.invalid",
		"smtp_host":"smtp.example.net","smtp_port":587,"smtp_username":"first-b@example.invalid","smtp_password":"smtp-pass-b1"
	}`, 201))

	for _, s := range []struct {
		id, owner, acc int64
		from, draft    string
	}{
		{301, 1, a1.ID, "dest1@example.invalid", "Reply from A1"},
		{302, 1, a2.ID, "dest2@example.invalid", "Reply from A2"},
		{401, 2, b1.ID, "dest3@example.invalid", "Reply from B1"},
	} {
		migrationExec(t, db, `INSERT INTO mailbox_epochs VALUES(?,?,'INBOX',10) ON CONFLICT DO NOTHING`, s.owner, s.acc)
		migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
			VALUES(?,?,?,'INBOX',10,1,?,'Topic','Body',100,'draft_ready',?)`, s.id, s.owner, s.acc, s.from, s.draft)
	}

	// Send from a1 and a2 and verify exact sender & credentials for each!
	for _, tc := range []struct {
		token string
		msgID int64
		from  string
	}{
		{f.a, 301, "first-a@example.invalid"},
		{f.a, 302, "second-a@example.invalid"},
		{f.b, 401, "first-b@example.invalid"},
	} {
		p := decodeAPI[mailPreview](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails/%d/preview", tc.msgID), tc.token, "", 200))
		if p.From != tc.from || p.Token == "" {
			t.Fatalf("wrong preview sender: %+v", p)
		}
		apiCall(t, f, "POST", fmt.Sprintf("/api/emails/%d/send", tc.msgID), tc.token, fmt.Sprintf(`{"preview_token":%q}`, p.Token), 202)
	}
	app.Wait()

	transport.mu.Lock()
	sends := append([]recordedDispatch(nil), transport.sends...)
	transport.mu.Unlock()
	if len(sends) != 3 {
		t.Fatalf("expected 3 sends, got %d", len(sends))
	}
	byAcc := map[int64]recordedDispatch{}
	for _, s := range sends {
		byAcc[s.accountID] = s
	}
	if byAcc[a1.ID].sender != "first-a@example.invalid" || byAcc[a1.ID].smtpPass != "smtp-pass-a1" || byAcc[a1.ID].ownerID != 1 {
		t.Fatalf("wrong dispatch for a1: %+v", byAcc[a1.ID])
	}
	if byAcc[a2.ID].sender != "second-a@example.invalid" || byAcc[a2.ID].smtpPass != "smtp-pass-a2" || byAcc[a2.ID].ownerID != 1 {
		t.Fatalf("wrong dispatch for a2: %+v", byAcc[a2.ID])
	}
	if byAcc[b1.ID].sender != "first-b@example.invalid" || byAcc[b1.ID].smtpPass != "smtp-pass-b1" || byAcc[b1.ID].ownerID != 2 {
		t.Fatalf("wrong dispatch for b1: %+v", byAcc[b1.ID])
	}

	// Disabled account must refuse preview & send (409).
	migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
		VALUES(303,1,?,'INBOX',10,2,'dest@example.invalid','Topic','Body',100,'draft_ready','Draft')`, a2.ID)
	apiCall(t, f, "POST", fmt.Sprintf("/api/accounts/%d/disable", a2.ID), f.a, "", 200)
	apiCall(t, f, "GET", "/api/emails/303/preview", f.a, "", 409)
	apiCall(t, f, "POST", "/api/emails/303/send", f.a, `{"preview_token":"any"}`, 409)
}

func TestUserSettingsAPIValidationIsolationAndOptionalChannels(t *testing.T) {
	box, _ := testSecretBox(t)
	f, _ := newCleanTwoOwnerFixture(t, &App{Secrets: box})

	// Default settings: Telegram is optional and disabled by default.
	defA := decodeAPI[userSettings](t, apiCall(t, f, "GET", "/api/settings", f.a, "", 200))
	if defA.Language != "ru" || defA.Timezone != "Europe/Moscow" || defA.Sync.DefaultIntervalSeconds != 120 ||
		defA.Channels.Telegram.Enabled || !defA.Channels.Web.Enabled || defA.Version != 1 {
		t.Fatalf("unexpected defaults: %+v", defA)
	}

	// Owner A updates settings.
	updA := decodeAPI[userSettings](t, apiCall(t, f, "PATCH", "/api/settings", f.a, `{
		"expected_version": 1,
		"language": "en",
		"timezone": "Asia/Almaty",
		"sync": {"default_interval_seconds": 300},
		"notifications": {"enabled": true, "urgent_only": true, "quiet_hours_enabled": true, "quiet_hours_start": "23:00", "quiet_hours_end": "07:30"},
		"ai": {"auto_analyze": false, "reply_tone": "formal", "signature": "Best regards, Owner A"},
		"channels": {"web": {"enabled": true}, "android": {"enabled": true}, "desktop": {"enabled": false}, "telegram": {"enabled": false}}
	}`, 200))
	if updA.Version != 2 || updA.Language != "en" || updA.Timezone != "Asia/Almaty" ||
		updA.Sync.DefaultIntervalSeconds != 300 || !updA.Notifications.UrgentOnly ||
		updA.AI.AutoAnalyze || updA.AI.ReplyTone != "formal" || updA.AI.Signature != "Best regards, Owner A" ||
		updA.Channels.Desktop.Enabled {
		t.Fatalf("unexpected updated settings: %+v", updA)
	}

	// Stale expected_version returns 409 Conflict.
	apiCall(t, f, "PATCH", "/api/settings", f.a, `{"expected_version":1,"language":"ru"}`, 409)

	// Owner B settings remain isolated at defaults!
	defB := decodeAPI[userSettings](t, apiCall(t, f, "GET", "/api/settings?owner_id=1", f.b, "", 200))
	if defB.Language != "ru" || defB.Timezone != "Europe/Moscow" || defB.Version != 1 {
		t.Fatalf("owner B settings affected by owner A: %+v", defB)
	}

	// Invalid payloads rejected with 400.
	for _, bad := range []string{
		`{"owner_id":2,"language":"en"}`,
		`{"language":"russian"}`,
		`{"timezone":"Mars/Olympus"}`,
		`{"sync":{"default_interval_seconds":5}}`,
		`{"notifications":{"quiet_hours_start":"25:99"}}`,
		`{"ai":{"reply_tone":"aggressive"}}`,
	} {
		apiCall(t, f, "PUT", "/api/settings", f.a, bad, 400)
	}
}

func TestMultiAccountAndSettingsPersistAcrossRestart(t *testing.T) {
	box, _ := testSecretBox(t)
	fetcher := &fakeIMAPFetcher{boxes: map[int64]*fakeMailboxState{}}
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	syncSvc := newMailSyncService(db, box, fetcher, nil)
	app.SyncService = syncSvc

	acc := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{
		"provider":"imap","display_name":"Persistent Box","sender":"persist@example.invalid",
		"imap_host":"imap.example.com","imap_port":993,"imap_password":"persist-secret-pw",
		"sync_interval_seconds":240
	}`, 201))
	fetcher.boxes[acc.ID] = &fakeMailboxState{uidvalidity: 77, messages: []fetchedMessage{
		{UID: 42, From: "hello@example.invalid", Subject: "Survives Restart", ReceivedAt: time.Unix(5000, 0), Raw: makeRawEmail("hello@example.invalid", "Survives Restart", "Durable body")},
	}}
	if err := syncSvc.SyncAccount(context.Background(), 1, acc.ID); err != nil {
		t.Fatal(err)
	}
	apiCall(t, f, "PATCH", "/api/settings", f.a, `{"expected_version":1,"timezone":"UTC","sync":{"default_interval_seconds":180}}`, 200)

	// Simulate Core server restart: close SQLite and reopen via initDB.
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if err := initDB(); err != nil {
		t.Fatal(err)
	}
	reopened := db
	t.Cleanup(func() {
		if reopened != nil {
			reopened.Close()
		}
	})

	// Existing session, accounts, encrypted credentials, sync state, messages, and settings all survive!
	accAfter := decodeAPI[mailAccount](t, apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", acc.ID), f.a, "", 200))
	if accAfter.DisplayName != "Persistent Box" || accAfter.SyncIntervalSeconds != 240 ||
		!accAfter.HasIMAPPassword || accAfter.Sync.LastUIDValidity != 77 || accAfter.Sync.LastUID != 42 || accAfter.Sync.Status != "ok" {
		t.Fatalf("account/sync state lost across restart: %+v", accAfter)
	}
	plain, err := (accountSecretStore{db: db, box: box}).get(context.Background(), 1, acc.ID, secretKindIMAPPassword)
	if err != nil || plain != "persist-secret-pw" {
		t.Fatalf("encrypted credential lost across restart: err=%v", err)
	}
	msgsAfter := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails", f.a, "", 200))
	if len(msgsAfter) != 1 || msgsAfter[0].Subject != "Survives Restart" {
		t.Fatalf("messages lost across restart: %+v", msgsAfter)
	}
	cfgAfter := decodeAPI[userSettings](t, apiCall(t, f, "GET", "/api/settings", f.a, "", 200))
	if cfgAfter.Timezone != "UTC" || cfgAfter.Sync.DefaultIntervalSeconds != 180 {
		t.Fatalf("settings lost across restart: %+v", cfgAfter)
	}
}

func TestServiceConfigValidatesCredentialsKey(t *testing.T) {
	previous := ownerLogin
	ownerLogin = "local-owner"
	t.Cleanup(func() { ownerLogin = previous })
	t.Setenv("AGENT_API_KEY", "test-key")
	t.Setenv("SECRETARY_CONTAINER", "")
	cfg := Config{Interval: time.Minute}

	t.Setenv("MAIL_CREDENTIALS_KEY", "not-valid-hex")
	if validateServiceConfig(cfg, "127.0.0.1:8080") == nil {
		t.Fatal("invalid MAIL_CREDENTIALS_KEY was accepted")
	}

	t.Setenv("MAIL_CREDENTIALS_KEY", "")
	t.Setenv("MAIL_SYNC_ENABLED", "1")
	if validateServiceConfig(cfg, "127.0.0.1:8080") == nil {
		t.Fatal("MAIL_SYNC_ENABLED=1 without MAIL_CREDENTIALS_KEY was accepted")
	}

	_, validHex := testSecretBox(t)
	t.Setenv("MAIL_CREDENTIALS_KEY", validHex)
	if err := validateServiceConfig(cfg, "127.0.0.1:8080"); err != nil {
		t.Fatalf("valid config rejected: %v", err)
	}
}
