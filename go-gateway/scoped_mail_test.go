package main

import (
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
)

type scopedFixture struct {
	server *httptest.Server
	a, b   string
}

func newScopedFixture(t *testing.T, app *App) scopedFixture {
	t.Helper()
	t.Chdir(t.TempDir())
	if err := initDB(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	if err := createUser("owner-a", "fixture-password-a"); err != nil {
		t.Fatal(err)
	}
	if err := createUser("owner-b", "fixture-password-b"); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, db, `INSERT INTO mail_accounts(id,owner_id,provider,account_key,sender_address)
  VALUES(11,1,'imap','a-one','one-a@example.invalid'),(12,1,'imap','a-two','two-a@example.invalid'),
    (21,2,'imap','b-one','one-b@example.invalid'),(22,2,'imap','b-two','two-b@example.invalid')`)
	migrationExec(t, db, `INSERT INTO mailbox_epochs SELECT owner_id,id,'INBOX',100 FROM mail_accounts`)
	migrationExec(t, db, `INSERT INTO messages(id,owner_id,account_id,folder,uidvalidity,uid,from_addr,subject,body,received_at,status,draft)
  VALUES(101,1,11,'INBOX',100,7,'one@example.invalid','secret-owner-a-one','body-a',100,'pending',''),
    (102,1,12,'INBOX',100,7,'two@example.invalid','secret-owner-a-two','body-aa',200,'draft_ready','draft-a'),
    (201,2,21,'INBOX',100,7,'one@example.invalid','secret-owner-b-one','body-b',300,'pending',''),
    (202,2,22,'INBOX',100,7,'two@example.invalid','secret-owner-b-two','body-bb',400,'draft_ready','draft-b')`)
	saveEmail(StoredEmail{UID: 7, From: "legacy@example.invalid", Subject: "legacy-only"})
	saveEmail(StoredEmail{UID: 555, From: "legacy@example.invalid", Subject: "unassigned archive"})
	server := httptest.NewServer(newAPIHandler(nil, app))
	t.Cleanup(server.Close)
	t.Cleanup(app.Wait)
	code, a := login(t, server, "owner-a", "fixture-password-a")
	if code != 200 {
		t.Fatalf("fixture login a: %d", code)
	}
	code, b := login(t, server, "owner-b", "fixture-password-b")
	if code != 200 {
		t.Fatalf("fixture login b: %d", code)
	}
	return scopedFixture{server, a, b}
}

func apiCall(t *testing.T, f scopedFixture, method, path, token, body string, want int) []byte {
	t.Helper()
	request, err := http.NewRequest(method, f.server.URL+path, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Content-Type", "application/json")
	request.Header.Set("X-Owner-ID", "2")
	if token != "" {
		request.Header.Set("Authorization", "Bearer "+token)
	}
	response, err := f.server.Client().Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	raw, err := io.ReadAll(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	if response.StatusCode != want {
		t.Fatalf("%s %s: status=%d want=%d body=%s", method, path, response.StatusCode, want, raw)
	}
	if response.Header.Get("Cache-Control") != "no-store" {
		t.Fatal("protected response can be cached")
	}
	return raw
}

func decodeAPI[T any](t *testing.T, raw []byte) T {
	t.Helper()
	var v T
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatal(err)
	}
	return v
}

func TestScopedMailPortalIsolatesOwnersAndAccounts(t *testing.T) {
	app := &App{SendOwnedMail: func(context.Context, mailAccount, mailPreview) error {
		t.Error("foreign send reached the transport")
		return nil
	}}
	f := newScopedFixture(t, app)
	for _, test := range []struct {
		token, foreignName                                              string
		ownAccount, foreignAccount, ownID, foreignPending, foreignDraft int
	}{
		{f.a, "owner-b", 11, 21, 101, 201, 202},
		{f.b, "owner-a", 21, 11, 201, 101, 102},
	} {
		rows := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails?owner_id=999", test.token, "", 200))
		if len(rows) != 2 || rows[0].ClientID != rows[0].ID || rows[0].SourceUID != 7 || strings.Contains(rows[0].Subject, test.foreignName) {
			t.Fatal(rows)
		}
		filtered := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", fmt.Sprintf("/api/emails?account_id=%d&q=body", test.ownAccount), test.token, "", 200))
		if len(filtered) != 1 || filtered[0].ID != int64(test.ownID) {
			t.Fatal(filtered)
		}
		for _, q := range []string{test.foreignName, "unassigned", "legacy-only", "%25", "%27%20OR%201%3D1"} {
			if matches := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails?q="+q, test.token, "", 200)); len(matches) != 0 {
				t.Fatalf("foreign/escaped result from %s: %v", q, matches)
			}
		}
		accounts := decodeAPI[[]mailAccount](t, apiCall(t, f, "GET", "/api/accounts?owner_id=999", test.token, "", 200))
		if len(accounts) != 2 || accounts[0].ID != int64(test.ownAccount) {
			t.Fatal(accounts)
		}
		apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", test.ownAccount), test.token, "", 200)
		apiCall(t, f, "GET", fmt.Sprintf("/api/accounts/%d", test.foreignAccount), test.token, "", 404)
		apiCall(t, f, "GET", fmt.Sprintf("/api/emails?account_id=%d&q=secret", test.foreignAccount), test.token, "", 404)
		for _, id := range []int{test.foreignPending, test.foreignDraft, 555, 99999} {
			path := fmt.Sprintf("/api/emails/%d", id)
			apiCall(t, f, "GET", path, test.token, "", 404)
			apiCall(t, f, "DELETE", path, test.token, "", 404)
			apiCall(t, f, "GET", path+"/preview", test.token, "", 404)
			for _, action := range []string{"draft", "confirm", "redraft", "reject", "skip", "not_spam", "send", "calendar"} {
				apiCall(t, f, "POST", path+"/"+action, test.token, `{"owner_id":2,"account_id":21,"draft":"forged"}`, 404)
			}
		}
		path := fmt.Sprintf("/api/emails/%d", test.ownID)
		apiCall(t, f, "POST", path+"/draft", test.token, `{"draft":"changed","owner_id":2,"account_id":21}`, 400)
		apiCall(t, f, "GET", "/api/calendar", test.token, "", 503)
		apiCall(t, f, "POST", path+"/calendar", test.token, "", 503)
		apiCall(t, f, "GET", "/api/events?after=0", test.token, "", 503)
	}
	migrationScalar(t, db, 4, `SELECT count(*) FROM messages WHERE revision=1 AND deleted_at IS NULL`)
	migrationScalar(t, db, 2, `SELECT count(*) FROM emails`)

	apiCall(t, f, "GET", "/api/emails", f.a+"tampered", "", 401)
	apiCall(t, f, "GET", "/api/emails/201", "", "", 401)
	apiCall(t, f, "GET", "/api/emails/101?owner_id=1", f.b, "", 404)
	apiCall(t, f, "POST", "/api/logout", f.b, "", 204)
	apiCall(t, f, "GET", "/api/emails/201", f.b, "", 401)
	apiCall(t, f, "GET", "/api/emails/101", f.a, "", 200)

	apiCall(t, f, "DELETE", "/api/emails/101", f.a, "", 204)
	apiCall(t, f, "GET", "/api/emails/101", f.a, "", 404)
	if rows := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails?q=body-a", f.a, "", 200)); len(rows) != 1 || rows[0].ID != 102 {
		t.Fatal("deleted mail is still indexed", rows)
	}
	migrationScalar(t, db, 1, `SELECT count(*) FROM messages WHERE id=101 AND deleted_at IS NOT NULL`)
}

func TestScopedPreviewBindsSessionAccountAndDraftRevision(t *testing.T) {
	var sends atomic.Int32
	app := &App{SendOwnedMail: func(ctx context.Context, account mailAccount, p mailPreview) error {
		sends.Add(1)
		if account.OwnerID != 1 || account.ID != 12 || p.AccountID != 12 || p.From != "two-a@example.invalid" ||
			p.To != "two@example.invalid" || p.Draft != "changed draft" || p.Token != "" {
			t.Errorf("unexpected dispatch: %+v %+v", account, p)
		}
		return nil
	}}
	f := newScopedFixture(t, app)
	aPath := "/api/emails/102"
	bPath := "/api/emails/202"
	preview := decodeAPI[mailPreview](t, apiCall(t, f, "GET", aPath+"/preview", f.a, "", 200))
	other := decodeAPI[mailPreview](t, apiCall(t, f, "GET", bPath+"/preview", f.b, "", 200))
	if preview.Token == "" || preview.Token == other.Token || other.From != "two-b@example.invalid" {
		t.Fatal("invalid previews")
	}
	apiCall(t, f, "POST", aPath+"/send", f.a, fmt.Sprintf(`{"preview_token":%q}`, other.Token), 409)
	_, secondSession := login(t, f.server, "owner-a", "fixture-password-a")
	apiCall(t, f, "POST", aPath+"/send", secondSession, fmt.Sprintf(`{"preview_token":%q}`, preview.Token), 409)
	apiCall(t, f, "POST", aPath+"/draft", f.a, `{"draft":"changed draft"}`, 200)
	apiCall(t, f, "POST", aPath+"/send", f.a, fmt.Sprintf(`{"preview_token":%q}`, preview.Token), 409)
	refreshed := decodeAPI[mailPreview](t, apiCall(t, f, "GET", aPath+"/preview", f.a, "", 200))
	apiCall(t, f, "POST", aPath+"/send", f.a, fmt.Sprintf(`{"preview_token":%q,"from":"another@example.invalid"}`, refreshed.Token), 400)

	requestBody := fmt.Sprintf(`{"preview_token":%q}`, refreshed.Token)
	var workers sync.WaitGroup
	statuses := make(chan int, 2)
	for range 2 {
		workers.Go(func() {
			req, err := http.NewRequest("POST", f.server.URL+aPath+"/send", strings.NewReader(requestBody))
			if err != nil {
				statuses <- 0
				return
			}
			req.Header.Set("Authorization", "Bearer "+f.a)
			res, err := f.server.Client().Do(req)
			if err != nil {
				statuses <- 0
				return
			}
			res.Body.Close()
			statuses <- res.StatusCode
		})
	}
	workers.Wait()
	first, second := <-statuses, <-statuses
	if first > second {
		first, second = second, first
	}
	if first != 202 || second != 409 {
		t.Fatal(first, second)
	}
	app.Wait()
	if sends.Load() != 1 {
		t.Fatal(sends.Load())
	}
	migrationScalar(t, db, "sent", `SELECT status FROM messages WHERE id=102`)
	migrationScalar(t, db, "draft_ready", `SELECT status FROM messages WHERE id=202`)
}

func TestScopedFailedSendCannotRetryUncertainOutcome(t *testing.T) {
	var sends atomic.Int32
	app := &App{SendOwnedMail: func(context.Context, mailAccount, mailPreview) error {
		sends.Add(1)
		return errors.New("ambiguous transport timeout")
	}}
	f := newScopedFixture(t, app)
	path := "/api/emails/102"
	preview := decodeAPI[mailPreview](t, apiCall(t, f, "GET", path+"/preview", f.a, "", 200))
	body := fmt.Sprintf(`{"preview_token":%q}`, preview.Token)
	apiCall(t, f, "POST", path+"/send", f.a, body, 202)
	app.Wait()
	apiCall(t, f, "POST", path+"/send", f.a, body, 409)
	apiCall(t, f, "DELETE", path, f.a, "", 409)
	migrationScalar(t, db, "send_unknown", `SELECT status FROM messages WHERE id=102`)
	if sends.Load() != 1 {
		t.Fatal(sends.Load())
	}
}

func TestStartupRecoveryKeepsOtherOwnersUntouched(t *testing.T) {
	newScopedFixture(t, &App{})
	migrationExec(t, db, `UPDATE messages SET status='sending' WHERE id IN (102,202)`)
	if err := recoverScopedMail(context.Background(), db, "owner-a"); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, db, "send_unknown", `SELECT status FROM messages WHERE id=102`)
	migrationScalar(t, db, "sending", `SELECT status FROM messages WHERE id=202`)
}

func TestScopedGenerationCallsOnlyStatelessAgentForOwnedMail(t *testing.T) {
	var calls atomic.Int32
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		var input draftRequest
		err := json.NewDecoder(r.Body).Decode(&input)
		if err != nil || r.URL.Path != "/draft/scoped" || r.Header.Get("Authorization") != "Bearer fixture" ||
			input.UID != 101 || input.Body != "body-a" {
			t.Error("wrong scoped agent invocation", input, err)
		}
		writeJSON(w, 200, draftResponse{UID: input.UID, Draft: "generated only from owner A's message"})
	}))
	defer agent.Close()
	app := &App{AgentURL: agent.URL, AgentKey: "fixture"}
	f := newScopedFixture(t, app)
	apiCall(t, f, "POST", "/api/emails/201/confirm", f.a, "", 404)
	apiCall(t, f, "POST", "/api/emails/101/confirm", f.a, "", 202)
	app.Wait()
	if calls.Load() != 1 {
		t.Fatal(calls.Load())
	}
	migrationScalar(t, db, "generated only from owner A's message", `SELECT draft FROM messages WHERE id=101`)
	migrationScalar(t, db, "pending", `SELECT status FROM messages WHERE id=201`)
	apiCall(t, f, "POST", "/api/emails/101/send", f.a, "{}", 503)
}

func TestLegacyAdoptionRequiresEvidenceAndNeverReassignsOrOverwrites(t *testing.T) {
	f := newScopedFixture(t, &App{})
	ctx := context.Background()
	migrationExec(t, db, `UPDATE emails SET draft='historical calendar derived draft',status='draft_ready' WHERE uid=7`)
	manifest := adoptionManifest{OwnerLogin: "owner-a", Provider: "imap", AccountKey: "historical", Sender: "historic@example.invalid",
		Evidence: "fixture server export 2026-01-02", Confirm: true, Records: []adoptionRecord{{7, "Archive", 19}}}
	noEpoch := manifest
	noEpoch.Records = []adoptionRecord{{7, "Archive", 0}}
	next := manifest
	next.Records = []adoptionRecord{{7, "Archive", 19}, {9999, "Archive", 19}}
	for _, rejected := range []adoptionManifest{noEpoch, next, {}, {
		OwnerLogin: "owner-a", Provider: "imap", AccountKey: "a-one", Sender: "one-a@example.invalid", Evidence: "fixture", Confirm: true,
		Records: []adoptionRecord{{7, "INBOX", 100}},
	}} {
		if _, err := adoptLegacy(ctx, db, rejected); err == nil {
			t.Fatal("unsafe adoption succeeded", rejected)
		}
		migrationScalar(t, db, 4, `SELECT count(*) FROM mail_accounts`)
		migrationScalar(t, db, 4, `SELECT count(*) FROM messages`)
	}
	if added, err := adoptLegacy(ctx, db, manifest); err != nil || added != 1 {
		t.Fatal(added, err)
	}
	if added, err := adoptLegacy(ctx, db, manifest); err != nil || added != 0 {
		t.Fatal(added, err)
	}
	migrationScalar(t, db, 1, `SELECT count(*) FROM legacy_mail_adoptions`)
	migrationScalar(t, db, "historical calendar derived draft", `SELECT draft FROM emails WHERE uid=7`)
	migrationScalar(t, db, "", `SELECT m.draft FROM messages m JOIN legacy_mail_adoptions a ON a.message_id=m.id WHERE a.legacy_uid=7`)
	wrong := manifest
	wrong.OwnerLogin = "owner-b"
	if _, err := adoptLegacy(ctx, db, wrong); err == nil {
		t.Fatal("historical ownership was changed")
	}
	migrationScalar(t, db, 0, `SELECT count(*) FROM mail_accounts WHERE owner_id=2 AND account_key='historical'`)
	imported := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails?q=legacy-only", f.a, "", 200))
	if len(imported) != 1 || imported[0].SourceUID != 7 || imported[0].Folder != "Archive" || imported[0].UIDValidity != 19 {
		t.Fatal(imported)
	}
	if foreign := decodeAPI[[]scopedMessage](t, apiCall(t, f, "GET", "/api/emails?q=legacy-only", f.b, "", 200)); len(foreign) != 0 {
		t.Fatal(foreign)
	}
}
