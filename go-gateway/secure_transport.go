package main

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"path"
	"strings"
	"syscall"
	"time"
)

func publicOrigin() string { return strings.TrimSpace(os.Getenv("PUBLIC_HTTPS_ORIGIN")) }

// drainBody consumes a bounded request body before early HTTP rejections or bodyless
// responses so Connection: close TLS clients (e.g. Python urllib) receive the status
// cleanly instead of a Windows TCP RST (WinError 10054) caused by closing a socket
// with unread bytes in the receive buffer.
func drainBody(r *http.Request) {
	if r != nil && r.Body != nil {
		_, _ = io.Copy(io.Discard, io.LimitReader(r.Body, 4096))
	}
}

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

func isContextExemptWebRequest(r *http.Request) bool {
	if r.URL.Path == "/api/login" || r.URL.Path == "/api/setup/owner" {
		return true
	}
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		switch r.URL.Path {
		case "/api/setup/status", "/api/health", "/livez", "/readyz", "/tls-status":
			return true
		case "/api/me":
			return r.Header.Get("X-Session-Context") == ""
		}
	}
	return false
}

func checkWebRequest(w http.ResponseWriter, r *http.Request) bool {
	if !webMode(r) {
		return true
	}
	origin := r.Header.Get("Origin")
	if (origin != "" && origin != publicOrigin()) || (r.Method != "GET" && r.Method != "HEAD" && origin != publicOrigin()) {
		drainBody(r)
		writeError(w, 403, "same-origin web request required")
		return false
	}
	// Every request except login, explicit profile bootstrap, and public read-only
	// endpoints is bound to the cookie observed by this tab. A replacement login in
	// another tab cannot silently authorize the old tab against another owner.
	if token := cookieToken(r); token != "" && !isContextExemptWebRequest(r) {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Session-Context")), []byte(sessionContext(token))) != 1 {
			drainBody(r)
			writeError(w, 401, "browser session changed")
			return false
		}
	}
	return true
}

func validateTLSConfig() error {
	origin := publicOrigin()
	cert, key := os.Getenv("TLS_CERT_FILE"), os.Getenv("TLS_KEY_FILE")
	trustedProxy := strings.TrimSpace(os.Getenv("TRUSTED_PROXY_IP"))
	if origin == "" && cert == "" && key == "" && trustedProxy == "" {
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
		if trustedProxy != "" {
			return errors.New("TRUSTED_PROXY_IP must not be set alongside native TLS certificates")
		}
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
	} else if ip := net.ParseIP(trustedProxy); ip == nil || ip.IsLoopback() || os.Getenv("SECRETARY_CONTAINER") != "1" {
		return errors.New("HTTPS requires native TLS or an explicit trusted proxy IP")
	}
	return nil
}

func tlsStatus(w http.ResponseWriter, r *http.Request) {
	filePath := os.Getenv("TLS_CERT_FILE")
	if filePath == "" {
		writeJSON(w, 200, map[string]string{"tls": "configured at proxy or disabled"})
		return
	}
	raw, err := os.ReadFile(filePath)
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

func setTransportHeaders(w http.ResponseWriter, secure bool) {
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Referrer-Policy", "no-referrer")
	w.Header().Set("X-Frame-Options", "DENY")
	if secure {
		w.Header().Set("Strict-Transport-Security", "max-age=86400")
	}
}

func transportHandler(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !checkWebRequest(w, r) {
			return
		}
		setTransportHeaders(w, secureRequest(r))
		next.ServeHTTP(w, r)
	})
}

func newTLSProxyHandler(origin, upstream *url.URL) http.Handler {
	proxy := &httputil.ReverseProxy{
		Rewrite: func(p *httputil.ProxyRequest) {
			p.SetURL(upstream)
			p.SetXForwarded()
			p.Out.Host = origin.Host
			p.Out.Header.Set("X-Forwarded-Proto", "https")
			p.Out.Header.Del("Forwarded")
		},
		Transport: &http.Transport{Proxy: nil, ResponseHeaderTimeout: 40 * time.Second},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			setTransportHeaders(w, true)
			log.Printf("TLS proxy upstream error: %v", err)
			writeError(w, http.StatusBadGateway, "upstream unavailable")
		},
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Host != origin.Host {
			drainBody(r)
			setTransportHeaders(w, true)
			http.Error(w, "invalid host", http.StatusForbidden)
			return
		}
		cleaned := path.Clean("/" + r.URL.Path)
		if cleaned == "/tls-status" && r.Method == http.MethodGet {
			setTransportHeaders(w, true)
			tlsStatus(w, r)
			return
		}
		if cleaned == "/api/setup" || strings.HasPrefix(cleaned, "/api/setup/") {
			drainBody(r)
			setTransportHeaders(w, true)
			http.Error(w, "setup disabled", http.StatusForbidden)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		proxy.ServeHTTP(w, r)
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
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	srv := &http.Server{
		Addr:              ":8443",
		Handler:           newTLSProxyHandler(origin, upstream),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      50 * time.Second,
		IdleTimeout:       90 * time.Second,
		MaxHeaderBytes:    32 << 10,
		TLSConfig:         &tls.Config{MinVersion: tls.VersionTLS12},
	}
	serveErr := make(chan error, 1)
	go func() {
		serveErr <- srv.ListenAndServeTLS(os.Getenv("TLS_CERT_FILE"), os.Getenv("TLS_KEY_FILE"))
	}()
	select {
	case err := <-serveErr:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	case <-ctx.Done():
		stopServer(srv)
		return nil
	}
}
