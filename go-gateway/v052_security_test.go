package main

import (
	"context"
	"crypto/cipher"
	"crypto/tls"
	"encoding/json"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestV052HTTPSCookieLifecycle(t *testing.T) {
	database, q := durableFixture(t)
	if err := setPassword("fixture-1", "synthetic-password-123"); err != nil {
		t.Fatal(err)
	}
	if err := setPassword("fixture-2", "synthetic-password-456"); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewTLSServer(transportHandler(newAPIHandler(nil, durableApp(t, database, q))))
	defer srv.Close()
	t.Setenv("PUBLIC_HTTPS_ORIGIN", srv.URL)
	jar, _ := cookiejar.New(nil)
	client := srv.Client()
	client.Jar = jar
	if _, err := http.Get(srv.URL + "/api/health"); err == nil {
		t.Fatal("untrusted cert accepted")
	}
	request := func(method, path, body, origin, context string) (int, map[string]any, []*http.Cookie) {
		t.Helper()
		req, err := http.NewRequest(method, srv.URL+path, strings.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("X-Secretary-Web", "1")
		req.Header.Set("Content-Type", "application/json")
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if context != "" {
			req.Header.Set("X-Session-Context", context)
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		raw, _ := io.ReadAll(resp.Body)
		var result map[string]any
		_ = json.Unmarshal(raw, &result)
		return resp.StatusCode, result, resp.Cookies()
	}
	code, data, cookies := request("POST", "/api/login", `{"login":"fixture-1","password":"synthetic-password-123"}`, srv.URL, "")
	if code != 200 || data["token"] != nil || len(cookies) != 1 || !cookies[0].HttpOnly || !cookies[0].Secure || cookies[0].SameSite != http.SameSiteStrictMode {
		t.Fatal("invalid browser login")
	}
	old := data["session_context"].(string)
	code, data, _ = request("GET", "/api/me?draft_key=1", "", "", "")
	if code != 200 || data["session_context"] != old || data["draft_key"] == nil {
		t.Fatal("cookie bootstrap failed")
	}
	code, _, _ = request("POST", "/api/logout", "", "https://evil.invalid", old)
	if code != 403 {
		t.Fatal("CSRF accepted")
	}
	code, _, _ = request("GET", "/api/settings", "", "", "wrong")
	if code != 401 {
		t.Fatal("stale browser context accepted")
	}
	code, data, _ = request("POST", "/api/login", `{"login":"fixture-2","password":"synthetic-password-456"}`, srv.URL, "")
	if code != 200 {
		t.Fatal("second owner login failed")
	}
	next := data["session_context"].(string)
	code, _, _ = request("GET", "/api/settings", "", "", old)
	if code != 401 {
		t.Fatal("old tab crossed owners")
	}
	code, data, _ = request("GET", "/api/me?draft_key=1", "", "", next)
	if code != 200 || data["login"] != "fixture-2" {
		t.Fatal("wrong owner")
	}
	code, _, _ = request("POST", "/api/logout", "", "", next)
	if code != 403 {
		t.Fatal("missing origin accepted")
	}
	code, _, _ = request("POST", "/api/logout", "", srv.URL, next)
	if code != 204 {
		t.Fatal("logout rejected")
	}
	code, _, _ = request("GET", "/api/me", "", "", "")
	if code != 401 {
		t.Fatal("logout cookie survived")
	}
	expired, _, err := newSession(1)
	if err != nil {
		t.Fatal(err)
	}
	migrationExec(t, database, `UPDATE sessions SET expires_at=1 WHERE token_hash=?`, hashToken(expired))
	u, _ := url.Parse(srv.URL)
	jar.SetCookies(u, []*http.Cookie{{Name: cookieName(), Value: expired, Path: "/", Secure: true, Expires: time.Now().Add(time.Hour)}})
	code, _, _ = request("GET", "/api/me", "", "", "")
	if code != 401 {
		t.Fatal("expired cookie accepted")
	}

}
func TestV052TrustedProxy(t *testing.T) {
	t.Setenv("PUBLIC_HTTPS_ORIGIN", "https://localhost:8443")
	t.Setenv("TRUSTED_PROXY_IP", "172.29.252.2")
	req := httptest.NewRequest("GET", "http://localhost:8443/api/me", nil)
	req.RemoteAddr = "172.29.252.3:1234"
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("X-Secretary-Web", "1")
	req.Header.Set("X-Forwarded-For", "203.0.113.9")
	if clientIP(req) != "172.29.252.3" {
		t.Fatal("spoofed client IP accepted")
	}
	if webMode(req) {
		t.Fatal("spoofed forwarding accepted")
	}
	req.RemoteAddr = "172.29.252.2:1234"
	if clientIP(req) != "203.0.113.9" {
		t.Fatal("trusted client IP rejected")
	}
	if !webMode(req) {
		t.Fatal("trusted proxy rejected")
	}
	req.Host = "evil.invalid"
	if webMode(req) {
		t.Fatal("wrong host accepted")
	}
	req.TLS = &tls.ConnectionState{}
	if webMode(req) {
		t.Fatal("wrong native TLS host accepted")
	}
}
func TestV052RotationRollbackAndRetry(t *testing.T) {
	database, _ := durableFixture(t)
	ctx := context.Background()
	durableAccount(t, database, 1, 11)
	durableAccount(t, database, 2, 21)
	old, _ := newSecretBox([]byte(strings.Repeat("a", 32)))
	next, _ := newSecretBox([]byte(strings.Repeat("b", 32)))
	next.keyVersion = 2
	next.versions = map[int]cipher.AEAD{1: old.aead, 2: next.aead}
	store := accountSecretStore{db: database, box: old}
	tx, _ := database.Begin()
	if err := store.putTx(ctx, tx, 1, 11, secretKindIMAPPassword, "fixture-value-one"); err != nil {
		t.Fatal(err)
	}
	if err := store.putTx(ctx, tx, 2, 21, secretKindSMTPPassword, "fixture-value-two"); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	migrationExec(t, database, `CREATE TRIGGER abort_rotation BEFORE UPDATE ON account_secrets WHEN OLD.owner_id=2 BEGIN SELECT RAISE(ABORT,'fixture failure'); END`)
	if err := checkOrRotateSecrets(ctx, database, next, true); err == nil {
		t.Fatal("rotation should fail")
	}
	migrationScalar(t, database, 2, "SELECT count(*) FROM account_secrets WHERE key_version=1")
	migrationExec(t, database, "DROP TRIGGER abort_rotation")
	for i := 0; i < 2; i++ {
		if err := checkOrRotateSecrets(ctx, database, next, true); err != nil {
			t.Fatal(err)
		}
	}
	migrationScalar(t, database, 2, "SELECT count(*) FROM account_secrets WHERE key_version=2")
	if err := checkOrRotateSecrets(ctx, database, old, false); err == nil {
		t.Fatal("missing active key accepted")
	}
	if err := checkOrRotateSecrets(ctx, database, next, false); err != nil {
		t.Fatal(err)
	}
	store.box = next
	if got, err := store.get(ctx, 2, 21, secretKindSMTPPassword); err != nil || got != "fixture-value-two" {
		t.Fatal("second owner credential lost")
	}
	if got, err := store.get(ctx, 1, 11, secretKindIMAPPassword); err != nil || got != "fixture-value-one" {
		t.Fatal("rotation lost credential")
	}
}

func TestV052TLSInvalidConfiguration(t *testing.T) {
	t.Setenv("PUBLIC_HTTPS_ORIGIN", "https://localhost:8443")
	t.Setenv("TLS_CERT_FILE", "missing-fixture-cert.pem")
	t.Setenv("TLS_KEY_FILE", "missing-fixture-key.pem")
	if validateTLSConfig() == nil {
		t.Fatal("missing cert accepted")
	}
	t.Setenv("TLS_CERT_FILE", "")
	t.Setenv("TLS_KEY_FILE", "")
	t.Setenv("TRUSTED_PROXY_IP", "127.0.0.1")
	if validateTLSConfig() == nil {
		t.Fatal("loopback proxy trusted")
	}
}
