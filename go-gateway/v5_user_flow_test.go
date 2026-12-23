package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestV050MigrationV8ToV9RollbackAndDataPreservation(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	path := filepath.Join(dir, "migration-v8-v9.db")
	raw, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()

	if err = migrateGateway(ctx, raw, dir, gatewayMigrations[:8]); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, raw, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'v9-owner','hash',1)`)
	migrationExec(t, raw, `INSERT INTO user_settings(owner_id,version,language,timezone,default_sync_interval_seconds,notifications_json,ai_json,channels_json,updated_at) VALUES(1,3,'en','Asia/Tokyo',180,'{}','{}','{}',100)`)
	migrationExec(t, raw, `INSERT INTO sessions(token_hash,user_id,auth_version,created_at,expires_at) VALUES('tokhash1',1,1,100,9999999999)`)

	// Inject conflict on v9 column to verify transactional rollback.
	migrationExec(t, raw, `ALTER TABLE sessions ADD COLUMN device_label TEXT NOT NULL DEFAULT ''`)
	if err = migrateGateway(ctx, raw, dir, gatewayMigrations); err == nil {
		t.Fatal("expected v9 DDL rollback when sessions.device_label already exists")
	}
	migrationScalar(t, raw, 8, "PRAGMA user_version")

	// Fresh v8 DB upgrades cleanly to v9 and stays idempotent on repeat.
	path2 := filepath.Join(dir, "migration-v8-v9-clean.db")
	raw2, err := sql.Open("sqlite", path2)
	if err != nil {
		t.Fatal(err)
	}
	defer raw2.Close()
	if err = migrateGateway(ctx, raw2, dir, gatewayMigrations[:8]); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, raw2, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'v9-owner','hash',1)`)
	migrationExec(t, raw2, `INSERT INTO user_settings(owner_id,version,language,timezone,default_sync_interval_seconds,notifications_json,ai_json,channels_json,updated_at) VALUES(1,3,'en','Asia/Tokyo',180,'{}','{}','{}',100)`)
	for i := 0; i < 2; i++ {
		if err = migrateGateway(ctx, raw2, dir, gatewayMigrations); err != nil {
			t.Fatal(err)
		}
	}
	migrationScalar(t, raw2, 10, "PRAGMA user_version")
	migrationScalar(t, raw2, "en", "SELECT language FROM user_settings WHERE owner_id=1")
	migrationScalar(t, raw2, "system", "SELECT theme_mode FROM user_settings WHERE owner_id=1")
	migrationScalar(t, raw2, 0, "SELECT onboarding_completed FROM user_settings WHERE owner_id=1")
	migrationScalar(t, raw2, "ok", "PRAGMA integrity_check")
	migrationScalar(t, raw2, 0, "SELECT count(*) FROM pragma_foreign_key_check")
}

func TestV050ExtendedSettingsPersistenceValidationAndEnforcement(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	tok1, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	a := durableApp(t, database, q)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1}

	// Default settings include v0.5.0 fields.
	def := decodeAPI[userSettings](t, apiCall(t, f, "GET", "/api/settings", tok1, "", 200))
	if def.Appearance.ThemeMode != "system" || !def.Automation.AutoSyncEnabled || !def.Automation.RequireSendConfirmation {
		t.Fatalf("unexpected default v0.5.0 settings: %+v", def)
	}

	// Reject invalid theme_mode and reject disabling require_send_confirmation.
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":1,"appearance":{"theme_mode":"neon"}}`, 400)
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":1,"automation":{"require_send_confirmation":false}}`, 400)

	// Valid patch persists profile, theme, onboarding, automation, AI tone & signature.
	updated := decodeAPI[userSettings](t, apiCall(t, f, "PATCH", "/api/settings", tok1, `{
		"expected_version": 1,
		"onboarding_completed": true,
		"profile": {"display_name": "Daniyal"},
		"appearance": {"theme_mode": "dark"},
		"language": "en",
		"timezone": "Asia/Almaty",
		"ai": {"reply_tone": "concise", "signature": "Best regards, Daniyal"},
		"automation": {"auto_sync_enabled": false, "extract_meetings": false}
	}`, 200))
	if updated.Profile.DisplayName != "Daniyal" || updated.Appearance.ThemeMode != "dark" ||
		!updated.OnboardingCompleted || updated.Automation.AutoSyncEnabled || updated.Automation.ExtractMeetings {
		t.Fatalf("updated settings mismatch: %+v", updated)
	}

	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"language":"en"}`, 400)
	// Stale expected_version returns 409 Conflict.
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":1,"language":"ru"}`, 409)

	// Verify automation.auto_sync_enabled=false is actually enforced by scheduleMail!
	if err := a.scheduleMail(context.Background()); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, 0, `SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND kind='sync'`)

	// Re-enable auto_sync_enabled -> scheduleMail enqueues sync!
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":2,"automation":{"auto_sync_enabled":true}}`, 200)
	if err := a.scheduleMail(context.Background()); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, 1, `SELECT count(*) FROM durable_jobs WHERE owner_id=1 AND kind='sync'`)
}

func TestV050QuietHoursAndUrgentOnlyEnforcedInOutbox(t *testing.T) {
	// Unit-test overnight quiet hours across timezones.
	utc23 := time.Date(2026, 11, 18, 20, 30, 0, 0, time.UTC) // 23:30 in Europe/Moscow (+03:00), 15:30 in America/New_York (-05:00)
	if !isWithinQuietHours(utc23, "Europe/Moscow", "22:00", "08:00") {
		t.Fatal("23:30 Moscow should be inside 22:00-08:00 quiet hours")
	}
	if isWithinQuietHours(utc23, "America/New_York", "22:00", "08:00") {
		t.Fatal("15:30 New York should NOT be inside 22:00-08:00 quiet hours")
	}

	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	tok1, _, _ := newSession(1)
	a := durableApp(t, database, q)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1}

	// Enable urgent_only=true for owner 1.
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":1,"notifications":{"enabled":true,"urgent_only":true}}`, 200)
	// Insert low-urgency and high-urgency messages.
	durableMessage(t, database, 1, 11, 601, "pending")
	migrationExec(t, database, `UPDATE messages SET urgency='низкая' WHERE id=601`)
	durableMessage(t, database, 1, 11, 602, "pending")
	migrationExec(t, database, `UPDATE messages SET urgency='высокая' WHERE id=602`)

	evs, _, _, err := a.outboxStore.read(context.Background(), 1, 0, 50)
	if err != nil {
		t.Fatal(err)
	}
	var lowImp, highImp *bool
	for _, ev := range evs {
		if ev.Type == "message.received" && ev.UID == 601 {
			v := ev.Important
			lowImp = &v
		}
		if ev.Type == "message.received" && ev.UID == 602 {
			v := ev.Important
			highImp = &v
		}
	}
	if lowImp == nil || highImp == nil {
		t.Fatalf("missing message.received outbox events: %+v", evs)
	}
	if *lowImp {
		t.Fatal("urgent_only=true must suppress Important on low-urgency message")
	}
	if !*highImp {
		t.Fatal("urgent_only=true must keep Important=true on high-urgency message")
	}

	// Disable notifications completely -> Important becomes false even for high urgency.
	apiCall(t, f, "PATCH", "/api/settings", tok1, `{"expected_version":2,"notifications":{"enabled":false}}`, 200)
	evs2, _, _, err := a.outboxStore.read(context.Background(), 1, 0, 50)
	if err != nil {
		t.Fatal(err)
	}
	for _, ev := range evs2 {
		if ev.Important {
			t.Fatalf("notifications.enabled=false must suppress Important on event %+v", ev)
		}
	}
}

func TestV050SessionsListRevokeAndChangePasswordIsolation(t *testing.T) {
	database, q := durableFixture(t)
	if err := setPassword("fixture-1", "old-password-123"); err != nil {
		t.Fatal(err)
	}
	tok1a, _, err := newSessionWithDevice(1, "Laptop Edge")
	if err != nil {
		t.Fatal(err)
	}
	tok1b, _, err := newSessionWithDevice(1, "Android Phone")
	if err != nil {
		t.Fatal(err)
	}
	tok2, _, err := newSessionWithDevice(2, "Bob Browser")
	if err != nil {
		t.Fatal(err)
	}

	a := durableApp(t, database, q)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1a, b: tok2}

	// Owner 1 sees both of their own sessions and NEVER token_hash.
	raw := apiCall(t, f, "GET", "/api/sessions", tok1a, "", 200)
	if strings.Contains(string(raw), hashToken(tok1a)) || strings.Contains(string(raw), tok1a) {
		t.Fatal("session token or hash leaked in GET /api/sessions")
	}
	list := decodeAPI[struct {
		Sessions []sessionView `json:"sessions"`
	}](t, raw)
	if len(list.Sessions) != 2 {
		t.Fatalf("expected 2 sessions for owner 1, got %d", len(list.Sessions))
	}
	var otherSessionID int64
	for _, s := range list.Sessions {
		if !s.Current {
			otherSessionID = s.ID
		}
	}
	if otherSessionID == 0 {
		t.Fatal("non-current session ID not found")
	}

	// Owner 2 cannot revoke Owner 1's session (404).
	apiCall(t, f, "DELETE", fmt.Sprintf("/api/sessions/%d", otherSessionID), tok2, "", 404)

	// Owner 1 revokes their secondary session -> tok1b is immediately invalid, tok1a stays valid.
	apiCall(t, f, "DELETE", fmt.Sprintf("/api/sessions/%d", otherSessionID), tok1a, "", 204)
	apiCall(t, f, "GET", "/api/me", tok1b, "", 401)
	apiCall(t, f, "GET", "/api/me", tok1a, "", 200)

	// Wrong current password rejected with 401.
	apiCall(t, f, "POST", "/api/security/change-password", tok1a, `{"current_password":"wrong-pass","new_password":"new-password-456"}`, 401)

	// Valid password change revokes tok1a and issues fresh working token.
	changed := decodeAPI[map[string]string](t, apiCall(t, f, "POST", "/api/security/change-password", tok1a, `{"current_password":"old-password-123","new_password":"new-password-456"}`, 200))
	newTok := changed["token"]
	if newTok == "" || newTok == tok1a {
		t.Fatal("change-password did not issue fresh token")
	}
	apiCall(t, f, "GET", "/api/me", tok1a, "", 401)
	apiCall(t, f, "GET", "/api/me", newTok, "", 200)
}

func TestV050InitialOwnerSetupGuard(t *testing.T) {
	path := filepath.Join(t.TempDir(), "empty-setup.db")
	database, err := openGatewayDatabase(context.Background(), path, false)
	if err != nil {
		t.Fatal(err)
	}
	prevDB, prevOwner := db, ownerLogin
	db = database
	ownerLogin = "alice"
	t.Setenv("LOCAL_OWNER_SETUP", "1")
	t.Setenv("LOCAL_SETUP_HASH", hashToken("fixture-code"))
	t.Setenv("LOCAL_SETUP_EXPIRES", fmt.Sprint(time.Now().Add(time.Minute).Unix()))
	t.Cleanup(func() { database.Close(); db = prevDB; ownerLogin = prevOwner })

	srv := httptest.NewServer(newAPIHandler(nil, &App{RuntimeContext: context.Background()}))
	defer srv.Close()
	f := scopedFixture{server: srv}

	for _, origin := range []string{"https://other.invalid", "null"} {
		r := httptest.NewRequest("POST", "http://127.0.0.1:8080/api/setup/owner", nil)
		r.RemoteAddr = "127.0.0.1:3333"
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Origin", origin)
		w := httptest.NewRecorder()
		newAuthHandlers().setupOwner(w, r)
		if w.Code != 403 {
			t.Fatal("foreign setup origin accepted")
		}
	}
	t.Setenv("LOCAL_OWNER_SETUP", "0")
	apiCall(t, f, "POST", "/api/setup/owner", "", "{}", 403)
	t.Setenv("LOCAL_OWNER_SETUP", "1")
	t.Setenv("LOCAL_SETUP_HASH", hashToken("fixture-code"))
	t.Setenv("LOCAL_SETUP_EXPIRES", fmt.Sprint(time.Now().Add(time.Minute).Unix()))
	if !canSetup(context.Background()) {
		t.Fatal("empty instance not eligible")
	}
	st1 := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/setup/status", "", "", 200))
	if st1["initialized"] != false {
		t.Fatalf("empty db reported initialized: %+v", st1)
	}

	apiCall(t, f, "POST", "/api/setup/owner", "", `{"login":"alice","password":"super-secret-password"}`, 403)
	t.Setenv("LOCAL_SETUP_EXPIRES", fmt.Sprint(time.Now().Add(-time.Minute).Unix()))
	apiCall(t, f, "POST", "/api/setup/owner", "", `{"login":"alice","password":"super-secret-password","setup_code":"fixture-code"}`, 403)
	t.Setenv("LOCAL_SETUP_EXPIRES", fmt.Sprint(time.Now().Add(time.Minute).Unix()))
	created := decodeAPI[map[string]string](t, apiCall(t, f, "POST", "/api/setup/owner", "", `{"login":"alice","password":"super-secret-password","setup_code":"fixture-code"}`, 201))
	if created["token"] == "" || created["login"] != "alice" {
		t.Fatalf("unexpected setup owner response: %+v", created)
	}

	// Second setup attempt must be refused with 409 Conflict.
	apiCall(t, f, "POST", "/api/setup/owner", "", `{"login":"bob","password":"another-secret-password"}`, 409)
	st2 := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/setup/status", "", "", 200))
	if st2["initialized"] != true {
		t.Fatalf("initialized db reported false: %+v", st2)
	}
	apiCall(t, f, "GET", "/api/me", created["token"], "", 200)
}

func TestV050AccountPurgeBackupExportAndReconcile(t *testing.T) {
	database, q := durableFixture(t)
	box, _ := testSecretBox(t)
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 1, 12)
	durableAccount(t, database, 2, 21)
	durableMessage(t, database, 1, 11, 701, "send_unknown")
	durableMessage(t, database, 1, 12, 702, "pending")
	tx, _ := database.Begin()
	_ = (accountSecretStore{db: database, box: box}).putTx(context.Background(), tx, 1, 11, secretKindIMAPPassword, "ULTRA-SECRET-IMAP-PASS")
	_ = tx.Commit()

	tok1, _, _ := newSession(1)
	tok2, _, _ := newSession(2)
	a := durableApp(t, database, q)
	a.Secrets = box
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1, b: tok2}

	// Backup status & export must NEVER leak secrets.
	apiCall(t, f, "GET", "/api/backup/status", tok1, "", 200)
	exportBody := string(apiCall(t, f, "GET", "/api/backup/export", tok1, "", 200))
	if strings.Contains(exportBody, "ULTRA-SECRET-IMAP-PASS") || strings.Contains(exportBody, tok1) {
		t.Fatal("backup export leaked secret")
	}

	// Reconcile send_unknown -> sent works for owner 1, denied for owner 2.
	apiCall(t, f, "POST", "/api/emails/701/reconcile", tok2, `{"resolution":"sent"}`, 404)
	apiCall(t, f, "POST", "/api/emails/701/reconcile", tok1, `{"resolution":"invalid"}`, 400)
	apiCall(t, f, "POST", "/api/emails/701/reconcile", tok1, `{"resolution":"sent"}`, 409)
	apiCall(t, f, "POST", "/api/emails/701/reconcile", tok1, `{"resolution":"sent","expected_revision":1}`, 200)
	migrationScalar(t, database, "sent", `SELECT status FROM messages WHERE id=701`)

	// Purge requires confirm:true and archived state.
	apiCall(t, f, "POST", "/api/accounts/11/purge", tok1, `{"confirm":false}`, 400)
	apiCall(t, f, "POST", "/api/accounts/11/purge", tok1, `{"confirm":true}`, 409)
	apiCall(t, f, "POST", "/api/accounts/11/archive", tok1, "", 200)

	// Cross-owner purge denied (404).
	apiCall(t, f, "POST", "/api/accounts/11/purge", tok2, `{"confirm":true}`, 404)

	migrationExec(t, database, `UPDATE messages SET calendar_status='unknown' WHERE id=701`)
	apiCall(t, f, "POST", "/api/accounts/11/purge", tok1, `{"confirm":true}`, 409)
	migrationScalar(t, database, 1, `SELECT count(*) FROM messages WHERE id=701`)
	migrationExec(t, database, `UPDATE messages SET calendar_status='failed' WHERE id=701`)
	// Owner 1 purges archived account 11 cleanly; account 12 and owner 2's account 21 remain intact.
	apiCall(t, f, "POST", "/api/accounts/11/purge", tok1, `{"confirm":true}`, 204)
	migrationScalar(t, database, 0, `SELECT count(*) FROM mail_accounts WHERE id=11`)
	migrationScalar(t, database, 0, `SELECT count(*) FROM messages WHERE account_id=11`)
	migrationScalar(t, database, 1, `SELECT count(*) FROM mail_accounts WHERE id=12`)
	migrationScalar(t, database, 1, `SELECT count(*) FROM mail_accounts WHERE id=21`)
}

func TestV050AgentDraftForwardsReplyToneExtractMeetingsAndSignature(t *testing.T) {
	database, q := durableFixture(t)
	durableAccount(t, database, 1, 11)
	durableMessage(t, database, 1, 11, 801, "pending")
	tok1, _, _ := newSession(1)

	var seenReq draftRequest
	agent := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&seenReq)
		writeJSON(w, 200, draftResponse{
			UID:   seenReq.UID,
			Draft: "Hello, thanks for reaching out.",
		})
	}))
	defer agent.Close()

	a := durableApp(t, database, q)
	a.AgentURL = agent.URL
	a.AgentKey = "fixture-key"
	a.startDurableWorkers(a.RuntimeContext)
	srv := httptest.NewServer(newAPIHandler(nil, a))
	defer srv.Close()
	f := scopedFixture{server: srv, a: tok1}

	apiCall(t, f, "PATCH", "/api/settings", tok1, `{
        "expected_version":1,
		"language": "en",
		"ai": {"reply_tone": "formal", "signature": "Best regards, Alice"},
		"automation": {"extract_meetings": false}
	}`, 200)

	apiCall(t, f, "POST", "/api/emails/801/confirm", tok1, "", 202)
	var jobID int64
	if err := database.QueryRow(`SELECT id FROM durable_jobs WHERE owner_id=1 AND message_id=801 AND kind='draft'`).Scan(&jobID); err != nil {
		t.Fatal(err)
	}
	j := waitJob(t, q, 1, jobID)
	if j.Status != "completed" {
		t.Fatalf("draft job did not complete: %s (%s)", j.Status, j.ErrorCode)
	}
	if seenReq.ReplyTone != "formal" || seenReq.ExtractMeetings == nil || *seenReq.ExtractMeetings {
		t.Fatalf("expected formal tone and extract_meetings=false forwarded, got: %+v", seenReq)
	}
	migrationScalar(t, database, "Hello, thanks for reaching out.\n\nBest regards, Alice", `SELECT draft FROM messages WHERE id=801`)
}

func TestReviewSessionFenceAndRollback(t *testing.T) {
	database, q := durableFixture(t)
	tok, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	if err = revokeAllUserSessions(1); err != nil {
		t.Fatal(err)
	}
	if _, _, err = issueSession(database, 1, "stale", 1); err == nil {
		t.Fatal("stale password check issued session")
	}
	if _, ok := userBySession(tok); ok {
		t.Fatal("revoked session accepted")
	}
	const original = "synthetic-pass-123"
	if err = setPassword("fixture-1", original); err != nil {
		t.Fatal(err)
	}
	tok, _, err = newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	migrationExec(t, database, `CREATE TRIGGER reject_new_session BEFORE INSERT ON sessions BEGIN SELECT RAISE(ABORT,'unavailable'); END`)
	srv := httptest.NewServer(newAPIHandler(nil, durableApp(t, database, q)))
	defer srv.Close()
	f := scopedFixture{server: srv}
	apiCall(t, f, "POST", "/api/security/change-password", tok, `{"current_password":"synthetic-pass-123","new_password":"synthetic-pass-456"}`, 500)
	apiCall(t, f, "GET", "/api/me", tok, "", 200)
	if _, ok := checkPassword("fixture-1", original); !ok {
		t.Fatal("password changed despite rollback")
	}
}

func TestReviewSetupLegacyAndFailure(t *testing.T) {
	database, _ := durableFixture(t)
	t.Setenv("LOCAL_OWNER_SETUP", "1")
	t.Setenv("LOCAL_SETUP_HASH", hashToken("fixture-code"))
	t.Setenv("LOCAL_SETUP_EXPIRES", fmt.Sprint(time.Now().Add(time.Minute).Unix()))
	ownerLogin = "alice"
	migrationExec(t, database, `DELETE FROM users`)
	migrationExec(t, database, `INSERT INTO processed_uids(uid) VALUES (99)`)
	if canSetup(context.Background()) {
		t.Fatal("legacy data eligible")
	}
	migrationExec(t, database, `DROP TABLE processed_uids`)
	w := httptest.NewRecorder()
	handleSetupStatus(w, httptest.NewRequest("GET", "/api/setup/status", nil))
	if w.Code != 503 {
		t.Fatal("DB failure masked as empty setup")
	}
}

func TestV051StableSessionAndInstanceIdentity(t *testing.T) {
	database, _ := durableFixture(t)
	token, _, err := issueSession(database, 1, "device", 1, "0123456789abcdef0123456789abcdef")
	if err != nil {
		t.Fatal(err)
	}
	var id int64
	var device, instance string
	if err = database.QueryRow("SELECT session_id,device_id FROM sessions WHERE token_hash=?", hashToken(token)).Scan(&id, &device); err != nil {
		t.Fatal(err)
	}
	if id <= 0 || device != "0123456789abcdef0123456789abcdef" {
		t.Fatal("invalid identifiers")
	}
	if err = database.QueryRow("SELECT instance_id FROM server_identity").Scan(&instance); err != nil {
		t.Fatal(err)
	}
	if _, err = database.Exec("VACUUM"); err != nil {
		t.Fatal(err)
	}
	migrationScalar(t, database, id, "SELECT session_id FROM sessions WHERE token_hash=?", hashToken(token))
	migrationScalar(t, database, instance, "SELECT instance_id FROM server_identity")
}

func TestV051DraftKeysThreeOwners(t *testing.T) {
	database, q := durableFixture(t)
	srv := httptest.NewServer(newAPIHandler(nil, durableApp(t, database, q)))
	defer srv.Close()
	f := scopedFixture{server: srv}
	seen := map[string]bool{}
	for owner := int64(1); owner <= 3; owner++ {
		token, _, err := newSession(owner)
		if err != nil {
			t.Fatal(err)
		}
		key := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/me?draft_key=1", token, "", 200))["draft_key"].(string)
		if len(key) != 44 || seen[key] {
			t.Fatal("missing or shared owner draft key")
		}
		seen[key] = true
		other := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/me?draft_key=1&owner_id=99", token, "", 200))
		if other["draft_key"] != key {
			t.Fatal("owner scope changed")
		}
		ordinary := decodeAPI[map[string]any](t, apiCall(t, f, "GET", "/api/me", token, "", 200))
		if _, ok := ordinary["draft_key"]; ok {
			t.Fatal("ordinary profile includes draft key")
		}
	}
	apiCall(t, f, "GET", "/api/me?draft_key=1", "", "", 401)
}

func TestV051MigrationV9RollbackAndResume(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	database, err := sql.Open("sqlite", filepath.Join(dir, "v9.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	if err = migrateGateway(ctx, database, dir, gatewayMigrations[:9]); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, database, `INSERT INTO users(id,login,password_hash,created_at) VALUES(1,'legacy-owner','fixture',1)`)
	migrationExec(t, database, `INSERT INTO sessions(rowid,token_hash,user_id,auth_version,created_at,expires_at,device_label) VALUES(12,'fixture-hash',1,1,100,9999999999,'legacy device')`)
	migrationExec(t, database, `ALTER TABLE sessions ADD COLUMN device_id TEXT NOT NULL DEFAULT ''`)
	if err = migrateGateway(ctx, database, dir, gatewayMigrations); err == nil {
		t.Fatal("expected migration failure")
	}
	migrationScalar(t, database, 9, "PRAGMA user_version")
	migrationScalar(t, database, 0, "SELECT count(*) FROM sqlite_master WHERE name='server_identity'")
	migrationScalar(t, database, 0, "SELECT count(*) FROM pragma_table_info('sessions') WHERE name='session_id'")
	migrationExec(t, database, `ALTER TABLE sessions DROP COLUMN device_id`)
	for i := 0; i < 2; i++ {
		if err = migrateGateway(ctx, database, dir, gatewayMigrations); err != nil {
			t.Fatal(err)
		}
	}
	migrationScalar(t, database, 10, "PRAGMA user_version")
	migrationScalar(t, database, 12, "SELECT session_id FROM sessions WHERE token_hash='fixture-hash'")
	migrationScalar(t, database, "legacy device", "SELECT device_label FROM sessions WHERE token_hash='fixture-hash'")
	migrationScalar(t, database, 32, "SELECT length(device_id) FROM sessions")
	migrationScalar(t, database, "ok", "PRAGMA integrity_check")
	migrationScalar(t, database, 0, "SELECT count(*) FROM pragma_foreign_key_check")
}
