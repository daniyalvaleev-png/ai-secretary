package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"
)

var ownerLogin string

func validateServiceConfig(cfg Config, addr string) error {
	if err := validateTLSConfig(); err != nil {
		return err
	}
	host, _, err := net.SplitHostPort(addr)
	if err != nil || (host != "127.0.0.1" && host != "::1" &&
		!(os.Getenv("SECRETARY_CONTAINER") == "1" && host == "0.0.0.0")) {
		return errors.New("API_ADDR must bind to loopback outside the Compose network")
	}
	if !loginRe.MatchString(ownerLogin) {
		return errors.New("set OWNER_LOGIN to the confirmed existing owner (or create it on an empty database)")
	}
	if cfg.Interval <= 0 {
		return errors.New("CHECK_INTERVAL must be positive")
	}
	for _, key := range []string{"AGENT_URL", "OLLAMA_URL", "CALENDAR_URL"} {
		value := os.Getenv(key)
		if value == "" {
			continue
		}
		u, err := url.Parse(value)
		if err != nil || u.Hostname() == "" || u.User != nil || (u.Scheme != "http" && u.Scheme != "https") {
			return fmt.Errorf("%s must be an HTTP(S) URL without credentials", key)
		}
	}
	if strings.TrimSpace(os.Getenv("AGENT_API_KEY")) == "" {
		return errors.New("AGENT_API_KEY is required")
	}
	if _, err := newSecretBoxFromEnv(); err != nil {
		return err
	}
	if (os.Getenv("MAIL_SYNC_ENABLED") == "1" || os.Getenv("MAIL_SEND_ENABLED") == "1") &&
		strings.TrimSpace(os.Getenv("MAIL_CREDENTIALS_KEY")) == "" && os.Getenv("MAIL_KEYRING_FILE") == "" {
		return errors.New("MAIL_CREDENTIALS_KEY is required when MAIL_SYNC_ENABLED=1 or MAIL_SEND_ENABLED=1")
	}

	return nil
}

func confirmedOwner(ctx context.Context) bool {
	var id int64
	if ownerLogin == "" && os.Getenv("MULTI_USER_ENABLED") == "1" {
		return db != nil && db.QueryRowContext(ctx, "SELECT id FROM users LIMIT 1").Scan(&id) == nil
	}
	return db != nil && db.QueryRowContext(ctx, "SELECT id FROM users WHERE login = ?", ownerLogin).Scan(&id) == nil
}

type integrationState struct {
	mu     sync.RWMutex
	states map[string]string
}

func (s *integrationState) set(name, state string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.states[name] = state
}
func (s *integrationState) snapshot() map[string]string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	result := make(map[string]string, len(s.states)+4)
	for k, v := range s.states {
		result[k] = v
	}
	return result
}
func operationStatus(err error) string {
	if err != nil {
		return "unavailable"
	}
	return "ok"
}

type observedSender struct {
	sender ReplySender
	health *integrationState
	mode   string
}

func (s observedSender) SendReply(email StoredEmail) error {
	err := s.sender.SendReply(email)
	s.health.set(s.mode, operationStatus(err))
	return err
}

func databaseReady(ctx context.Context) bool {
	var result int
	return db != nil && db.QueryRowContext(ctx, "SELECT 1 FROM sqlite_schema LIMIT 1").Scan(&result) == nil
}

func readiness(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	ready := databaseReady(ctx) && (ownerLogin == "" || confirmedOwner(ctx))
	code := http.StatusServiceUnavailable
	state := "unavailable"
	if ready {
		code = http.StatusOK
		state = "ok"
	}
	writeJSON(w, code, map[string]string{"status": state})
}

func (s *integrationState) diagnose(w http.ResponseWriter, r *http.Request, app *App, ollama string) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	states := s.snapshot()
	states["core"] = "ok"
	states["sqlite"] = "unavailable"
	if databaseReady(ctx) {
		states["sqlite"] = "ok"
	}
	states["owner"] = "unavailable"
	if confirmedOwner(ctx) {
		states["owner"] = "ok"
	}
	endpoints := map[string]string{"agent": app.AgentURL + "/readyz", "ollama": ollama + "/api/tags"}
	if app.Calendar != nil && strings.TrimSpace(app.Calendar.URL) != "" {
		calBase := strings.TrimSuffix(strings.TrimSpace(app.Calendar.URL), "/mcp")
		endpoints["calendar"] = strings.TrimRight(calBase, "/") + "/readyz"
	} else {
		states["calendar"] = "blocked"
	}
	if app.ScopedEvents != nil {
		states["events"] = "volatile"
		if app.outboxStore != nil {
			states["events"] = "durable"
		}
	} else {
		states["events"] = "disabled"
	}
	type result struct{ name, state string }
	results := make(chan result, len(endpoints))
	for name, endpoint := range endpoints {
		go func() {
			status := "unavailable"
			req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
			if err == nil {
				client := http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
				if resp, err := client.Do(req); err == nil {
					resp.Body.Close()
					if resp.StatusCode == http.StatusOK {
						status = "ok"
					}
				}
			}
			results <- result{name, status}
		}()
	}
	for range endpoints {
		r := <-results
		states[r.name] = r.state
	}
	writeJSON(w, http.StatusOK, states)
}

func operationalHandler(app *App, state *integrationState, cfg Config) http.Handler {
	api := newAPIHandler(strings.Split(os.Getenv("API_CORS_ORIGINS"), ","), app)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /livez", handleHealth)
	mux.HandleFunc("GET /readyz", readiness)
	mux.HandleFunc("GET /tls-status", tlsStatus)
	mux.HandleFunc("GET /api/status", func(w http.ResponseWriter, r *http.Request) { state.diagnose(w, r, app, cfg.OllamaURL) })
	mux.Handle("/api/", api)
	if dir := os.Getenv("WEB_ROOT"); dir != "" {
		mux.Handle("/", http.FileServer(http.Dir(dir)))
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if publicOrigin() != "" && !secureRequest(r) {
			remote, _, _ := net.SplitHostPort(r.RemoteAddr)
			if !net.ParseIP(remote).IsLoopback() || (r.URL.Path != "/readyz" && r.URL.Path != "/livez") {
				drainBody(r)
				http.Error(w, "HTTPS required", 403)
				return
			}
		}
		if secureRequest(r) && publicOrigin() != "" && publicOrigin() != "https://"+r.Host {
			drainBody(r)
			http.Error(w, "invalid host", 403)
			return
		}
		host, _, err := net.SplitHostPort(r.Host)
		if err != nil {
			host = r.Host
		}
		if host != "localhost" && host != "127.0.0.1" && host != "[::1]" && host != "::1" && !(secureRequest(r) && publicOrigin() == "https://"+r.Host) {
			drainBody(r)
			http.Error(w, "local host required", http.StatusForbidden)
			return
		}
		transportHandler(mux).ServeHTTP(w, r)
	})
}

func stopServer(srv *http.Server) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if err := srv.Shutdown(ctx); err != nil {
		log.Print("HTTP shutdown deadline reached")
		_ = srv.Close()
	}
}

func waitPeriod(ctx context.Context, duration time.Duration) bool {
	timer := time.NewTimer(duration)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}
