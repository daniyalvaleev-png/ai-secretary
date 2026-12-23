package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"strings"
	"time"
)

func publicOrigin() string { return strings.TrimSpace(os.Getenv("PUBLIC_HTTPS_ORIGIN")) }
func secureRequest(r *http.Request) bool {
	if r.TLS != nil {
		return true
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	trusted := net.ParseIP(os.Getenv("TRUSTED_PROXY_IP"))
	return err == nil && trusted != nil && trusted.Equal(net.ParseIP(host)) && r.Header.Get("X-Forwarded-Proto") == "https"
}
func cookieName() string {
	hash := sha256.Sum256([]byte(publicOrigin()))
	return "__Host-aisec-" + hex.EncodeToString(hash[:8])
}
func webMode(r *http.Request) bool {
	return publicOrigin() == "https://"+r.Host && secureRequest(r) && r.Header.Get("X-Secretary-Web") == "1"
}
func cookieToken(r *http.Request) string {
	if !webMode(r) {
		return ""
	}
	c, err := r.Cookie(cookieName())
	if err != nil {
		return ""
	}
	return c.Value
}
func sessionContext(token string) string {
	hash := sha256.Sum256([]byte("aisec-context-v1:" + token))
	return hex.EncodeToString(hash[:])
}
func writeSessionResponse(w http.ResponseWriter, r *http.Request, status int, token, login string, expires time.Time) {
	w.Header().Set("Cache-Control", "no-store")
	data := map[string]string{"expires_at": expires.Format(time.RFC3339), "login": login}
	if webMode(r) {
		http.SetCookie(w, &http.Cookie{Name: cookieName(), Value: token, Path: "/", Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode, Expires: expires})
		data["session_context"] = sessionContext(token)
	} else {
		data["token"] = token
	}
	writeJSON(w, status, data)
}
func clearSessionCookie(w http.ResponseWriter, r *http.Request) {
	if webMode(r) {
		http.SetCookie(w, &http.Cookie{Name: cookieName(), Value: "", Path: "/", Secure: true, HttpOnly: true, SameSite: http.SameSiteStrictMode, MaxAge: -1})
	}
}
func checkWebRequest(w http.ResponseWriter, r *http.Request) bool {
	if !webMode(r) {
		return true
	}
	origin := r.Header.Get("Origin")
	if (origin != "" && origin != publicOrigin()) || (r.Method != "GET" && r.Method != "HEAD" && origin != publicOrigin()) {
		writeError(w, 403, "same-origin web request required")
		return false
	}
	// Every request except login and explicit profile bootstrap is bound to the
	// cookie observed by this tab. A replacement login in another tab cannot
	// silently authorize the old tab against another owner.
	if token := cookieToken(r); token != "" && r.URL.Path != "/api/login" && r.URL.Path != "/api/setup/owner" && !(r.Method == "GET" && r.URL.Path == "/api/me" && r.Header.Get("X-Session-Context") == "") {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Session-Context")), []byte(sessionContext(token))) != 1 {
			writeError(w, 401, "browser session changed")
			return false
		}
	}
	return true
}
func validateTLSConfig() error {
	origin := publicOrigin()
	cert, key := os.Getenv("TLS_CERT_FILE"), os.Getenv("TLS_KEY_FILE")
	if origin == "" && cert == "" && key == "" && os.Getenv("TRUSTED_PROXY_IP") == "" {
		return nil
	}
	u, err := url.Parse(origin)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.Path != "" || u.RawQuery != "" || u.Fragment != "" {
		return errors.New("PUBLIC_HTTPS_ORIGIN must be an exact HTTPS origin")
	}
	if (cert == "") != (key == "") {
		return errors.New("both TLS certificate and key files required")
	}
	if cert != "" {
		pair, err := tls.LoadX509KeyPair(cert, key)
		if err != nil {
			return errors.New("invalid TLS certificate/key")
		}
		if pair.Leaf == nil || time.Now().Before(pair.Leaf.NotBefore) || !time.Now().Before(pair.Leaf.NotAfter) || pair.Leaf.VerifyHostname(u.Hostname()) != nil {
			return errors.New("certificate expired, not yet valid or hostname mismatch")
		}
		if time.Until(pair.Leaf.NotAfter) < 30*24*time.Hour {
			println("TLS certificate expires within 30 days")
		}
	} else if ip := net.ParseIP(os.Getenv("TRUSTED_PROXY_IP")); ip == nil || ip.IsLoopback() || os.Getenv("SECRETARY_CONTAINER") != "1" {
		return errors.New("HTTPS requires native TLS or an explicit trusted proxy IP")
	}
	return nil
}
func tlsStatus(w http.ResponseWriter, r *http.Request) {
	path := os.Getenv("TLS_CERT_FILE")
	if path == "" {
		writeJSON(w, 200, map[string]string{"tls": "configured at proxy or disabled"})
		return
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		writeError(w, 503, "certificate unavailable")
		return
	}
	block, _ := pem.Decode(raw)
	if block == nil {
		writeError(w, 503, "certificate invalid")
		return
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		writeError(w, 503, "certificate invalid")
		return
	}
	now := time.Now()
	status := "ok"
	if now.Before(cert.NotBefore) || !now.Before(cert.NotAfter) {
		status = "invalid"
	} else if time.Until(cert.NotAfter) < 30*24*time.Hour {
		status = "expires_soon"
	}
	writeJSON(w, 200, map[string]string{"tls": status, "expires_at": cert.NotAfter.UTC().Format(time.RFC3339)})
}

func transportHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !checkWebRequest(w, r) {
			return
		}
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Frame-Options", "DENY")
		if secureRequest(r) {
			w.Header().Set("Strict-Transport-Security", "max-age=86400")
		}
		next.ServeHTTP(w, r)
	})
}
func runTLSProxy() error {
	if err := validateTLSConfig(); err != nil {
		return err
	}
	if os.Getenv("TLS_CERT_FILE") == "" {
		return errors.New("proxy TLS files required")
	}
	origin, _ := url.Parse(publicOrigin())
	upstream, _ := url.Parse("http://core:8080")
	proxy := &httputil.ReverseProxy{Rewrite: func(p *httputil.ProxyRequest) {
		p.SetURL(upstream)
		p.SetXForwarded()
		p.Out.Host = origin.Host
		p.Out.Header.Set("X-Forwarded-Proto", "https")
		p.Out.Header.Del("Forwarded")
	}, Transport: &http.Transport{Proxy: nil, ResponseHeaderTimeout: 40 * time.Second}}
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != origin.Host {
			http.Error(w, "invalid host", 403)
			return
		}
		if r.URL.Path == "/tls-status" && r.Method == http.MethodGet {
			tlsStatus(w, r)
			return
		}
		if r.URL.Path == "/api/setup/owner" {
			http.Error(w, "setup disabled", 403)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		proxy.ServeHTTP(w, r)
	})
	srv := &http.Server{Addr: ":8443", Handler: handler, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 30 * time.Second, WriteTimeout: 50 * time.Second, IdleTimeout: 90 * time.Second, MaxHeaderBytes: 32 << 10, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12}}
	return srv.ListenAndServeTLS(os.Getenv("TLS_CERT_FILE"), os.Getenv("TLS_KEY_FILE"))
}
