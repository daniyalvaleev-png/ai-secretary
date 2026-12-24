package main

import (
	"bytes"
	"context"
	"crypto/cipher"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/cookiejar"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func writeTempTestCert(t *testing.T, dnsName string, notBefore, notAfter time.Time) (certPath, keyPath string) {
	t.Helper()
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: dnsName},
		NotBefore:    notBefore,
		NotAfter:     notAfter,
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		DNSNames:     []string{dnsName},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalECPrivateKey(priv)
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	certPath = filepath.Join(dir, "server.pem")
	keyPath = filepath.Join(dir, "server.key")
	if err := os.WriteFile(certPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: keyDER}), 0600); err != nil {
		t.Fatal(err)
	}
	return certPath, keyPath
}

func TestReviewV052ProxySecurityBoundaries(t *testing.T) {
	var seenHost, seenProto, seenFwd, seenXFF string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seenHost = r.Host
		seenProto = r.Header.Get("X-Forwarded-Proto")
		seenFwd = r.Header.Get("Forwarded")
		seenXFF = r.Header.Get("X-Forwarded-For")
		body, _ := io.ReadAll(r.Body)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write(body)
	}))
	defer upstream.Close()

	origin, _ := url.Parse("https://localhost:8443")
	upURL, _ := url.Parse(upstream.URL)
	handler := newTLSProxyHandler(origin, upURL)

	// 1. Wrong Host rejected with 403 and transport security headers.
	req := httptest.NewRequest(http.MethodPost, "https://evil.invalid/api/login", strings.NewReader(`{}`))
	req.Host = "evil.invalid"
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 for wrong host, got %d", rec.Code)
	}
	if rec.Header().Get("Strict-Transport-Security") == "" || rec.Header().Get("X-Frame-Options") != "DENY" {
		t.Fatalf("missing security headers on proxy rejection: %v", rec.Header())
	}

	// 2. Normalized setup paths are all blocked at proxy boundary.
	for _, p := range []string{"/api/setup/owner", "//api/setup/owner", "/api/./setup/owner", "/api/setup/status"} {
		req := httptest.NewRequest(http.MethodPost, "https://localhost:8443"+p, strings.NewReader(`{}`))
		req.Host = "localhost:8443"
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusForbidden {
			t.Fatalf("expected 403 for setup path %q, got %d", p, rec.Code)
		}
	}

	// 3. Spoofed forwarding headers are stripped and replaced canonically.
	req = httptest.NewRequest(http.MethodPost, "https://localhost:8443/api/ping", strings.NewReader(`ok`))
	req.Host = "localhost:8443"
	req.RemoteAddr = "198.51.100.42:5555"
	req.Header.Set("X-Forwarded-Proto", "http")
	req.Header.Set("X-Forwarded-For", "1.2.3.4")
	req.Header.Set("Forwarded", "proto=http;for=1.2.3.4")
	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 proxied response, got %d", rec.Code)
	}
	if seenHost != "localhost:8443" || seenProto != "https" || seenFwd != "" || seenXFF != "198.51.100.42" {
		t.Fatalf("unexpected forwarded headers: host=%q proto=%q fwd=%q xff=%q", seenHost, seenProto, seenFwd, seenXFF)
	}

	// 4. /tls-status returns security headers.
	req = httptest.NewRequest(http.MethodGet, "https://localhost:8443/tls-status", nil)
	req.Host = "localhost:8443"
	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK || rec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("unexpected /tls-status response: %d %v", rec.Code, rec.Header())
	}
}

func TestReviewV052TLSConfigValidationEdgeCases(t *testing.T) {
	now := time.Now()
	validCert, validKey := writeTempTestCert(t, "localhost", now.Add(-time.Hour), now.Add(24*time.Hour))
	expiredCert, expiredKey := writeTempTestCert(t, "localhost", now.Add(-48*time.Hour), now.Add(-time.Hour))
	wrongHostCert, wrongHostKey := writeTempTestCert(t, "other.example", now.Add(-time.Hour), now.Add(24*time.Hour))

	// Conflicting native TLS + TRUSTED_PROXY_IP must fail closed (R52-02).
	t.Setenv("PUBLIC_HTTPS_ORIGIN", "https://localhost:8443")
	t.Setenv("TLS_CERT_FILE", validCert)
	t.Setenv("TLS_KEY_FILE", validKey)
	t.Setenv("TRUSTED_PROXY_IP", "10.254.233.2")
	if err := validateTLSConfig(); err == nil {
		t.Fatal("accepted conflicting TLS_CERT_FILE and TRUSTED_PROXY_IP")
	}

	// Valid native TLS without TRUSTED_PROXY_IP passes.
	t.Setenv("TRUSTED_PROXY_IP", "")
	if err := validateTLSConfig(); err != nil {
		t.Fatalf("valid native TLS rejected: %v", err)
	}

	// Expired cert rejected.
	t.Setenv("TLS_CERT_FILE", expiredCert)
	t.Setenv("TLS_KEY_FILE", expiredKey)
	if err := validateTLSConfig(); err == nil {
		t.Fatal("expired TLS cert accepted")
	}

	// Hostname mismatch rejected.
	t.Setenv("PUBLIC_HTTPS_ORIGIN", "https://app.internal:8443")
	t.Setenv("TLS_CERT_FILE", wrongHostCert)
	t.Setenv("TLS_KEY_FILE", wrongHostKey)
	if err := validateTLSConfig(); err == nil {
		t.Fatal("hostname mismatch TLS cert accepted")
	}
}

func TestReviewV052Early403ConnectionCloseNoReset(t *testing.T) {
	database, q := durableFixture(t)
	if err := setPassword("fixture-1", "synthetic-password-123"); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewTLSServer(transportHandler(newAPIHandler(nil, durableApp(t, database, q))))
	defer srv.Close()
	t.Setenv("PUBLIC_HTTPS_ORIGIN", srv.URL)

	jar, _ := cookiejar.New(nil)
	tr := srv.Client().Transport.(*http.Transport).Clone()
	tr.DisableKeepAlives = true // Forces Connection: close like Python urllib.request
	tr.TLSClientConfig = tr.TLSClientConfig.Clone()
	tr.TLSClientConfig.MinVersion = tls.VersionTLS12
	client := &http.Client{Transport: tr, Jar: jar, Timeout: 10 * time.Second}

	loginReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/api/login", strings.NewReader(`{"login":"fixture-1","password":"synthetic-password-123"}`))
	loginReq.Header.Set("X-Secretary-Web", "1")
	loginReq.Header.Set("Content-Type", "application/json")
	loginReq.Header.Set("Origin", srv.URL)
	resp, err := client.Do(loginReq)
	if err != nil || resp.StatusCode != 200 {
		t.Fatalf("login failed: resp=%v err=%v", resp, err)
	}
	var loginBody map[string]string
	_ = json.NewDecoder(resp.Body).Decode(&loginBody)
	resp.Body.Close()
	ctxTok := loginBody["session_context"]

	// 25 sequential Connection: close POSTs with body {} and bad Origin must all cleanly receive 403 (0 resets).
	for i := 0; i < 25; i++ {
		req, _ := http.NewRequest(http.MethodPost, srv.URL+"/api/logout", bytes.NewReader([]byte(`{}`)))
		req.Header.Set("X-Secretary-Web", "1")
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Origin", "https://evil.invalid")
		req.Header.Set("X-Session-Context", ctxTok)
		r, err := client.Do(req)
		if err != nil {
			t.Fatalf("iter %d: unexpected transport error (R52-01): %v", i, err)
		}
		_, _ = io.ReadAll(r.Body)
		r.Body.Close()
		if r.StatusCode != http.StatusForbidden {
			t.Fatalf("iter %d: expected 403, got %d", i, r.StatusCode)
		}
	}
}

func TestReviewV052WebCookieSetupStatusAndSessionRevokeClearsCookie(t *testing.T) {
	database, q := durableFixture(t)
	if err := setPassword("fixture-1", "synthetic-password-123"); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewTLSServer(transportHandler(newAPIHandler(nil, durableApp(t, database, q))))
	defer srv.Close()
	t.Setenv("PUBLIC_HTTPS_ORIGIN", srv.URL)

	jar, _ := cookiejar.New(nil)
	client := srv.Client()
	client.Jar = jar

	doReq := func(method, p, body, origin, ctxTok string) (*http.Response, map[string]any) {
		t.Helper()
		req, err := http.NewRequest(method, srv.URL+p, strings.NewReader(body))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("X-Secretary-Web", "1")
		req.Header.Set("Content-Type", "application/json")
		if origin != "" {
			req.Header.Set("Origin", origin)
		}
		if ctxTok != "" {
			req.Header.Set("X-Session-Context", ctxTok)
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		raw, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		var out map[string]any
		_ = json.Unmarshal(raw, &out)
		return resp, out
	}

	resp, data := doReq(http.MethodPost, "/api/login", `{"login":"fixture-1","password":"synthetic-password-123"}`, srv.URL, "")
	if resp.StatusCode != 200 {
		t.Fatalf("login failed: %d", resp.StatusCode)
	}
	ctxTok := data["session_context"].(string)

	// R52-03: Public GET /api/setup/status with an existing browser cookie and NO X-Session-Context must still return 200.
	resp, _ = doReq(http.MethodGet, "/api/setup/status", "", "", "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/setup/status with cookie and empty context returned %d, want 200", resp.StatusCode)
	}

	// List sessions to get current session ID.
	resp, sessData := doReq(http.MethodGet, "/api/sessions", "", "", ctxTok)
	if resp.StatusCode != 200 {
		t.Fatalf("list sessions failed: %d", resp.StatusCode)
	}
	sessions := sessData["sessions"].([]any)
	if len(sessions) != 1 {
		t.Fatalf("expected 1 session, got %d", len(sessions))
	}
	sessID := int64(sessions[0].(map[string]any)["id"].(float64))

	// R52-03: Revoking current session via DELETE /api/sessions/{id} must clear the HttpOnly cookie.
	resp, _ = doReq(http.MethodDelete, "/api/sessions/"+strings.TrimSpace(json.Number(string(mustJSON(t, sessID))).String()), "", srv.URL, ctxTok)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("DELETE /api/sessions/{id} returned %d", resp.StatusCode)
	}
	cleared := false
	for _, c := range resp.Cookies() {
		if c.Name == cookieName() && c.MaxAge < 0 {
			cleared = true
		}
	}
	if !cleared {
		t.Fatalf("DELETE current session did not clear browser cookie: %+v", resp.Cookies())
	}

	// Bootstrap GET /api/me must now return 401.
	resp, _ = doReq(http.MethodGet, "/api/me", "", "", "")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("revoked session still accepted: %d", resp.StatusCode)
	}
}

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestReviewV052KeyringValidationAndProcessLock(t *testing.T) {
	dir := t.TempDir()
	k1 := strings.Repeat("1", 64)
	k2 := strings.Repeat("2", 64)
	k3 := strings.Repeat("3", 64)

	// Duplicate key material across versions rejected (R52-05).
	dupPath := filepath.Join(dir, "dup.json")
	if err := os.WriteFile(dupPath, []byte(`{"active":2,"keys":{"1":"`+k1+`","2":"`+strings.ToUpper(k1)+`"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadKeyring(dupPath); err == nil {
		t.Fatal("duplicate key material accepted in keyring")
	}

	// Unknown JSON fields rejected (R52-05).
	unkPath := filepath.Join(dir, "unk.json")
	if err := os.WriteFile(unkPath, []byte(`{"active":1,"keys":{"1":"`+k1+`"},"extra":true}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadKeyring(unkPath); err == nil {
		t.Fatal("unknown field accepted in keyring")
	}

	// Multi-step rotation v1 -> v2 -> v3 + AAD tamper protection + old key compatibility.
	database, _ := durableFixture(t)
	ctx := context.Background()
	durableAccount(t, database, 1, 11)
	b1, _ := newSecretBoxFromHex(k1)
	b2, _ := newSecretBoxFromHex(k2)
	b3, _ := newSecretBoxFromHex(k3)
	ring2 := &secretBox{keyVersion: 2, aead: b2.aead, versions: map[int]cipher.AEAD{1: b1.aead, 2: b2.aead}}
	ring3 := &secretBox{keyVersion: 3, aead: b3.aead, versions: map[int]cipher.AEAD{1: b1.aead, 2: b2.aead, 3: b3.aead}}

	tx, _ := database.Begin()
	if err := (accountSecretStore{db: database, box: b1}).putTx(ctx, tx, 1, 11, secretKindIMAPPassword, "secret-v1"); err != nil {
		t.Fatal(err)
	}
	if err := tx.Commit(); err != nil {
		t.Fatal(err)
	}
	if err := checkOrRotateSecrets(ctx, database, ring2, true); err != nil {
		t.Fatalf("v1->v2 rotation failed: %v", err)
	}
	if err := checkOrRotateSecrets(ctx, database, ring3, true); err != nil {
		t.Fatalf("v2->v3 rotation failed: %v", err)
	}
	if got, err := (accountSecretStore{db: database, box: ring3}).get(ctx, 1, 11, secretKindIMAPPassword); err != nil || got != "secret-v1" {
		t.Fatalf("post v3 secret mismatch: got=%q err=%v", got, err)
	}
	// Downgrade to ring2 must fail closed.
	if err := checkOrRotateSecrets(ctx, database, ring2, true); err == nil {
		t.Fatal("key version downgrade accepted")
	}
	// AAD binding check: ciphertext for owner 1 cannot open for owner 2.
	var v int
	var nonce, ct []byte
	if err := database.QueryRow(`SELECT key_version,nonce,ciphertext FROM account_secrets WHERE owner_id=1 AND account_id=11`).Scan(&v, &nonce, &ct); err != nil {
		t.Fatal(err)
	}
	if _, err := ring3.open(2, 11, secretKindIMAPPassword, v, nonce, ct); err == nil {
		t.Fatal("cross-owner AAD decrypt succeeded")
	}

	// R52-04: Process lock prevents concurrent rotate-credentials even without supervisor.pid.
	dbPath := filepath.Join(dir, "core", "secretary.db")
	if err := os.MkdirAll(filepath.Dir(dbPath), 0700); err != nil {
		t.Fatal(err)
	}
	lock, err := acquireDBProcessLock(dbPath)
	if err != nil {
		t.Fatalf("failed to acquire initial DB lock: %v", err)
	}
	defer lock.Release()
	ringPath := filepath.Join(dir, "ring.json")
	if err := os.WriteFile(ringPath, []byte(`{"active":2,"keys":{"1":"`+k1+`","2":"`+k2+`"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MAIL_KEYRING_FILE", ringPath)
	if err := rotateCredentials([]string{dbPath}); err == nil || !strings.Contains(err.Error(), "running Core") {
		t.Fatalf("expected concurrent rotate-credentials to fail on DB lock, got: %v", err)
	}
}
