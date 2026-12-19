package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"
)

func TestReviewPreviewAccountRevisionExpiryAndCredentialIsolation(t *testing.T) {
	box, _ := testSecretBox(t)
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	transport := &fakeMailTransport{}
	app.SendOwnedMail = newAccountSenderRouter(db, box, map[string]AccountMailTransport{"imap": transport}).SendOwnedMail
	a := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a,
		`{"sender":"review@example.invalid","imap_host":"imap.example.com","imap_password":"synthetic-imap","smtp_host":"smtp.example.com","smtp_password":"synthetic-smtp"}`, 201))
	path := fmt.Sprintf("/api/accounts/%d", a.ID)
	migrationExec(t, db, `INSERT INTO mailbox_epochs VALUES(1,?,'INBOX',1)`, a.ID)
	migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
		VALUES(901,1,?,'INBOX',1,1,'recipient@example.invalid','subject','body',100,'draft_ready','old draft')`, a.ID)
	preview := func() mailPreview {
		return decodeAPI[mailPreview](t, apiCall(t, f, "GET", "/api/emails/901/preview", f.a, "", 200))
	}
	send := func(token string, status int) {
		apiCall(t, f, "POST", "/api/emails/901/send", f.a, fmt.Sprintf(`{"preview_token":%q}`, token), status)
	}
	p := preview()
	if p.ExpiresAt <= time.Now().Unix() || p.ExpiresAt > time.Now().Add(5*time.Minute).Unix() {
		t.Fatal("bad expiry")
	}
	send("1:"+strings.SplitN(p.Token, ":", 2)[1], 409)
	apiCall(t, f, "PATCH", path, f.a, `{"smtp_host":"different.example.com"}`, 409)
	apiCall(t, f, "PATCH", path, f.a, `{"imap_host":"different.example.com","imap_password":"replacement"}`, 409)
	apiCall(t, f, "PATCH", path, f.a, `{"smtp_password":"replacement"}`, 200)
	send(p.Token, 409)
	p = preview()
	apiCall(t, f, "POST", path+"/disable", f.a, "", 200)
	apiCall(t, f, "POST", path+"/enable", f.a, "", 200)
	send(p.Token, 409)
	apiCall(t, f, "POST", "/api/emails/901/draft", f.a, `{"draft":"stale","expected_revision":999}`, 409)
	send(preview().Token, 202)
	app.Wait()
	if len(transport.sends) != 1 || transport.sends[0].smtpPass != "replacement" {
		t.Fatal("wrong transport or credential")
	}
	if effectiveSMTPPassword(a, accountCredentials{IMAPPassword: "synthetic-imap"}) != "" {
		t.Fatal("IMAP password reused by SMTP")
	}
}

type cancelReviewFetcher struct{ started chan struct{} }

func (f cancelReviewFetcher) FetchBatch(ctx context.Context, a mailAccount, _ string, _ func(uint32, uint32) (bool, error)) (fetchedMailbox, []fetchedMessage, bool, error) {
	close(f.started)
	<-ctx.Done()
	// A poorly behaved fetcher can still return a batch after cancellation.
	return fetchedMailbox{Folder: a.Folder, UIDValidity: 2}, []fetchedMessage{{UID: 1, From: "new@example.invalid", Raw: makeRawEmail("new@example.invalid", "subject", "body")}}, false, nil
}

func TestReviewSyncCancellationOnAccountChange(t *testing.T) {
	box, _ := testSecretBox(t)
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	for i, change := range []struct{ method, suffix, body, status string }{
		{"POST", "/disable", "", "disabled"},
		{"PATCH", "", `{"imap_password":"replacement"}`, "idle"},
		{"POST", "/archive", "", "disabled"},
	} {
		a := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a,
			fmt.Sprintf(`{"sender":%q,"imap_host":"imap.example.com","imap_password":"synthetic"}`, fmt.Sprintf("account-%d@example.invalid", i)), 201))
		fetcher := cancelReviewFetcher{started: make(chan struct{})}
		service := newMailSyncService(db, box, fetcher, nil)
		app.SyncService = service
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		result := make(chan error, 1)
		go func() { result <- service.SyncAccount(ctx, 1, a.ID) }()
		select {
		case <-fetcher.started:
		case <-ctx.Done():
			t.Fatal("fetch did not start")
		}
		if err := service.SyncAccount(ctx, 1, a.ID); !errors.Is(err, errAccountConflict) {
			t.Fatalf("duplicate sync: %v", err)
		}
		updated := decodeAPI[mailAccount](t, apiCall(t, f, change.method, fmt.Sprintf("/api/accounts/%d%s", a.ID, change.suffix), f.a, change.body, 200))
		if updated.Sync.Status != change.status {
			t.Fatalf("wrong sync status %q", updated.Sync.Status)
		}
		if err := <-result; !errors.Is(err, context.Canceled) {
			t.Fatalf("sync did not cancel: %v", err)
		}
		cancel()
		migrationScalar(t, db, 0, `SELECT count(*) FROM messages WHERE owner_id=1 AND account_id=?`, a.ID)
	}
}

func TestReviewGuardFloodEpochAndPartialSync(t *testing.T) {
	box, _ := testSecretBox(t)
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	a := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{"sender":"guard@example.invalid","imap_host":"imap.example.com","imap_password":"synthetic"}`, 201))
	fetcher := &fakeIMAPFetcher{boxes: map[int64]*fakeMailboxState{a.ID: {uidvalidity: 2, messages: []fetchedMessage{
		{UID: 1, From: "a@example.invalid"}, {UID: 2, From: "b@example.invalid"}, {UID: 3, From: "c@example.invalid"}, {UID: 4, From: "d@example.invalid"}, {UID: 5, BodyErr: true},
	}}}}
	service := newMailSyncService(db, box, fetcher, nil)
	service.guardCfg = GuardConfig{PerSenderHour: 20, FloodHour: 1}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := service.SyncAccount(ctx, 1, a.ID); err == nil || errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("expected partial, got %v", err)
	}
	migrationScalar(t, db, 4, `SELECT count(*) FROM mail_receipts WHERE account_id=?`, a.ID)
	migrationScalar(t, db, 1, `SELECT count(*) FROM messages WHERE account_id=? AND status='spam'`, a.ID)
	migrationScalar(t, db, "error", `SELECT status FROM mail_account_sync_state WHERE account_id=?`, a.ID)
	g := NewGuard(GuardConfig{PerSenderHour: 1, FloodHour: 100})
	if g.checkSource(guardSourceKey{"INBOX", 1, 7}, "a@example.invalid", nil).Spam {
		t.Fatal("first spam")
	}
	if !g.checkSource(guardSourceKey{"INBOX", 2, 7}, "a@example.invalid", nil).Spam {
		t.Fatal("epoch change bypasses rate guard")
	}
}

func TestReviewIPv6AndConnectionCancellation(t *testing.T) {
	for _, host := range []string{"::192.168.0.1", "2001:10::1", "3fff::1", "64:ff9b::a00:1", "2002:7f00:1::", "::ffff:127.0.0.1", "fe80::1%eth0"} {
		if _, err := validateMailServerHost(host); err == nil {
			t.Fatalf("accepted special address %s", host)
		}
	}
	if _, err := validateMailServerHost("2606:4700:4700::1111"); err != nil {
		t.Fatal(err)
	}
	dialed := false
	dialer := &safeMailDialer{resolver: staticResolver{ips: []netip.Addr{netip.MustParseAddr("93.184.216.34"), netip.MustParseAddr("::192.168.0.1")}}, dialRaw: func(context.Context, string, string) (net.Conn, error) {
		dialed = true
		return nil, errors.New("unexpected dial")
	}}
	if _, err := dialer.dialTCP(context.Background(), "mail.example.com", 993); !errors.Is(err, errBlockedMailHost) || dialed {
		t.Fatal("mixed DNS answers allowed")
	}
	ctx, cancel := context.WithCancel(context.Background())
	left, right := net.Pipe()
	defer right.Close()
	bound := bindConnectionContext(ctx, left, 10*time.Second)
	defer bound.Close()
	result := make(chan error, 1)
	go func() { _, err := bound.Read(make([]byte, 1)); result <- err }()
	cancel()
	select {
	case err := <-result:
		if err == nil {
			t.Fatal("expected closed connection")
		}
	case <-time.After(time.Second):
		t.Fatal("read hung after cancel")
	}
}

func TestReviewSecretWrongKeyNonceAndSessionCancellation(t *testing.T) {
	box, _ := testSecretBox(t)
	other, _ := testSecretBox(t)
	n1, c1, v, err := box.seal(1, 2, secretKindIMAPPassword, "synthetic")
	if err != nil {
		t.Fatal(err)
	}
	n2, _, _, err := box.seal(1, 2, secretKindIMAPPassword, "synthetic")
	if err != nil || string(n1) == string(n2) {
		t.Fatal("nonce reuse")
	}
	if _, err = other.open(1, 2, secretKindIMAPPassword, v, n1, c1); err == nil {
		t.Fatal("wrong key accepted")
	}
	if _, err = box.open(1, 2, secretKindIMAPPassword, v+1, n1, c1); err == nil {
		t.Fatal("wrong version accepted")
	}
	if _, err = box.open(1, 2, secretKindIMAPPassword, v, n1[:1], c1); err == nil {
		t.Fatal("wrong nonce accepted")
	}
	f, _ := newCleanTwoOwnerFixture(t, &App{})
	ctx, cancel := sessionOperationContext(context.Background(), f.a, 1)
	defer cancel()
	if err := deleteSession(f.a); err != nil {
		t.Fatal(err)
	}
	select {
	case <-ctx.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("revoked session stayed active")
	}
}

func TestReviewActiveSendRevocationAndAccountEdit(t *testing.T) {
	box, _ := testSecretBox(t)
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	a := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{"sender":"send@example.invalid"}`, 201))
	migrationExec(t, db, `INSERT INTO mailbox_epochs VALUES(1,?,'INBOX',1)`, a.ID)
	migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
		VALUES(902,1,?,'INBOX',1,1,'recipient@example.invalid','subject','body',100,'draft_ready','draft')`, a.ID)
	started := make(chan struct{})
	canceled := make(chan struct{})
	app.SendOwnedMail = func(ctx context.Context, _ mailAccount, _ mailPreview) error {
		close(started)
		<-ctx.Done()
		close(canceled)
		return ctx.Err()
	}
	p := decodeAPI[mailPreview](t, apiCall(t, f, "GET", "/api/emails/902/preview", f.a, "", 200))
	body := fmt.Sprintf(`{"preview_token":%q}`, p.Token)
	apiCall(t, f, "POST", "/api/emails/902/send", f.a, body, 202)
	select {
	case <-started:
	case <-time.After(time.Second):
		t.Fatal("send not dispatched")
	}
	apiCall(t, f, "PATCH", fmt.Sprintf("/api/accounts/%d", a.ID), f.a, `{"sender":"other@example.invalid"}`, 409)
	apiCall(t, f, "POST", "/api/emails/902/send", f.a, body, 409)
	apiCall(t, f, "POST", "/api/logout", f.a, "", 204)
	select {
	case <-canceled:
	case <-time.After(2 * time.Second):
		t.Fatal("send not canceled after logout")
	}
	app.Wait()
	migrationScalar(t, db, "send_unknown", `SELECT status FROM messages WHERE id=902`)
}

func TestReviewLateAnalysisPreservesUserDecision(t *testing.T) {
	box, _ := testSecretBox(t)
	app := &App{Secrets: box}
	f, _ := newCleanTwoOwnerFixture(t, app)
	a := decodeAPI[mailAccount](t, apiCall(t, f, "POST", "/api/accounts", f.a, `{"sender":"analysis@example.invalid","imap_host":"imap.example.com","imap_password":"synthetic"}`, 201))
	fetcher := &fakeIMAPFetcher{boxes: map[int64]*fakeMailboxState{a.ID: {uidvalidity: 3, messages: []fetchedMessage{{UID: 1, From: "sender@example.invalid", Subject: "subject", Raw: makeRawEmail("sender@example.invalid", "subject", "body")}}}}}
	started, finish := make(chan struct{}), make(chan struct{})
	analyzer := func(ctx context.Context, _, _, _ string) (EmailDecision, error) {
		close(started)
		select {
		case <-finish:
			return EmailDecision{Suspicious: true, SuggestedAction: "synthetic"}, nil
		case <-ctx.Done():
			return EmailDecision{}, ctx.Err()
		}
	}
	service := newMailSyncService(db, box, fetcher, analyzer)
	app.SyncService = service
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	result := make(chan error, 1)
	go func() { result <- service.SyncAccount(ctx, 1, a.ID) }()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("analysis not reached")
	}
	var id int64
	if err := db.QueryRow(`SELECT id FROM messages WHERE account_id=?`, a.ID).Scan(&id); err != nil {
		t.Fatal(err)
	}
	apiCall(t, f, "POST", fmt.Sprintf("/api/emails/%d/draft", id), f.a, `{"draft":"manual content"}`, 200)
	close(finish)
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, "manual content", `SELECT draft FROM messages WHERE id=?`, id)
	migrationScalar(t, db, "draft_ready", `SELECT status FROM messages WHERE id=?`, id)
	migrationScalar(t, db, 0, `SELECT suspicious FROM messages WHERE id=?`, id)
}

func TestReviewFailedLogoutAndTimezoneValidation(t *testing.T) {
	f, _ := newCleanTwoOwnerFixture(t, &App{})
	apiCall(t, f, "PATCH", "/api/settings", f.a, `{"timezone":"Local"}`, 400)
	migrationExec(t, db, `CREATE TRIGGER reject_session_delete BEFORE DELETE ON sessions BEGIN SELECT RAISE(ABORT,'synthetic failure'); END`)
	apiCall(t, f, "POST", "/api/logout", f.a, "", 500)
	apiCall(t, f, "GET", "/api/me", f.a, "", 200)
	migrationExec(t, db, `DROP TRIGGER reject_session_delete`)
	apiCall(t, f, "POST", "/api/logout", f.a, "", 204)
	apiCall(t, f, "GET", "/api/me", f.a, "", 401)
}

func TestReviewSMTPRequiresSTARTTLSAndRejectsUntrustedTLS(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	left, right := net.Pipe()
	defer right.Close()
	got := make(chan string, 1)
	go func() {
		defer right.Close()
		_, _ = fmt.Fprint(right, "220 synthetic.example ESMTP\r\n")
		reader := bufio.NewReader(right)
		line, err := reader.ReadString('\n')
		if err != nil || !strings.HasPrefix(line, "EHLO") {
			got <- line
			return
		}
		_, _ = fmt.Fprint(right, "250-synthetic.example\r\n250 AUTH PLAIN\r\n")
		line, _ = reader.ReadString('\n')
		got <- line
	}()
	dialer := &safeMailDialer{dialRaw: func(context.Context, string, string) (net.Conn, error) { return left, nil }}
	transport := realSMTPTransport{dialer: dialer}
	if _, err := transport.connectAndAuth(ctx, mailAccount{SMTPHost: "93.184.216.34", SMTPPort: 587, SMTPUsername: "synthetic"}, "synthetic"); err == nil || !strings.Contains(err.Error(), "STARTTLS") {
		t.Fatalf("STARTTLS not required: %v", err)
	}
	select {
	case command := <-got:
		if command != "" {
			t.Fatal("unexpected plaintext SMTP command")
		}
	case <-ctx.Done():
		t.Fatal("connection remained open")
	}

	server := httptest.NewTLSServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	defer server.Close()
	testDialer := &safeMailDialer{dialRaw: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "tcp", server.Listener.Addr().String())
	}}
	if conn, err := testDialer.dialTLS(ctx, "93.184.216.34", 465); err == nil {
		conn.Close()
		t.Fatal("untrusted TLS accepted")
	}
}
