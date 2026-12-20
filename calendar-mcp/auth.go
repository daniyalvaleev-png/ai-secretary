package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	serviceAuthScheme     = "AISec-Service-V1 "
	serviceTokenVersion   = 1
	maxServiceTokenTTL    = 120 // seconds
	maxServiceClockSkew   = 30  // seconds
	maxServiceRequestBody = 256 << 10
)

const (
	ScopeCalendarRead   = "calendar:read"
	ScopeCalendarWrite  = "calendar:write"
	ScopeCalendarDelete = "calendar:delete"
)

// ServiceClaims carries cryptographically authenticated inter-service identity,
// trusted owner context, least-privilege scopes, and per-request replay binding.
type ServiceClaims struct {
	Version    int      `json:"v"`
	Issuer     string   `json:"iss"`
	OwnerID    int64    `json:"sub"`
	Scopes     []string `json:"scopes"`
	IssuedAt   int64    `json:"iat"`
	ExpiresAt  int64    `json:"exp"`
	Nonce      string   `json:"jti"`
	SessionRef string   `json:"sid,omitempty"`
	Timezone   string   `json:"tz,omitempty"`
	Language   string   `json:"lang,omitempty"`
	Method     string   `json:"method"`
	Path       string   `json:"path"`
	BodySHA256 string   `json:"body_sha256"`
}

type ServiceContext struct {
	Claims   ServiceClaims
	Location *time.Location
	Language string
}

func (sc ServiceContext) HasScope(scope string) bool {
	return slices.Contains(sc.Claims.Scopes, scope)
}

type serviceCtxKeyType int

const serviceCtxKey serviceCtxKeyType = 1

func withServiceContext(ctx context.Context, sc ServiceContext) context.Context {
	return context.WithValue(ctx, serviceCtxKey, sc)
}

func serviceContextFrom(ctx context.Context) (ServiceContext, bool) {
	sc, ok := ctx.Value(serviceCtxKey).(ServiceContext)
	return sc, ok && sc.Claims.OwnerID > 0
}

// NonceStore records consumed inter-service request nonces to prevent replay attacks.
type NonceStore interface {
	Consume(ctx context.Context, nonce string, ownerID int64, scope string, expiresAt int64, now int64) (bool, error)
}

// SQLiteNonceStore persists consumed nonces in calendar.db across restarts.
type SQLiteNonceStore struct {
	db *sql.DB
}

func (s *SQLiteNonceStore) Consume(ctx context.Context, nonce string, ownerID int64, scope string, expiresAt int64, now int64) (bool, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `DELETE FROM calendar_service_nonces WHERE expires_at <= ?`, now); err != nil {
		return false, err
	}
	res, err := tx.ExecContext(ctx, `INSERT OR IGNORE INTO calendar_service_nonces(nonce, owner_id, scope, expires_at) VALUES(?, ?, ?, ?)`,
		nonce, ownerID, scope, expiresAt)
	if err != nil {
		return false, err
	}
	rows, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	if err = tx.Commit(); err != nil {
		return false, err
	}
	return rows == 1, nil
}

// MemoryNonceStore is used when Calendar MCP runs against a non-SQLite test adapter.
type MemoryNonceStore struct {
	mu     sync.Mutex
	nonces map[string]int64
}

func NewMemoryNonceStore() *MemoryNonceStore {
	return &MemoryNonceStore{nonces: make(map[string]int64)}
}

func (s *MemoryNonceStore) Consume(_ context.Context, nonce string, _ int64, _ string, expiresAt int64, now int64) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for k, exp := range s.nonces {
		if exp <= now {
			delete(s.nonces, k)
		}
	}
	if _, exists := s.nonces[nonce]; exists {
		return false, nil
	}
	s.nonces[nonce] = expiresAt
	return true, nil
}

type ServiceAuthenticator struct {
	CoreKey      string
	AgentROKey   string // optional; if configured, strictly restricted to calendar:read
	DefaultLoc   *time.Location
	Nonces       NonceStore
	Now          func() time.Time
	RevokedToken func(sessionRef string) bool
}

var callerAllowedScopes = map[string]map[string]bool{
	"core": {
		ScopeCalendarRead:   true,
		ScopeCalendarWrite:  true,
		ScopeCalendarDelete: true,
	},
	"agent": {
		ScopeCalendarRead: true,
	},
}

func canonicalRequestPath(p string) string {
	if p == "" {
		return "/"
	}
	return p
}

func signServiceClaims(key string, claims ServiceClaims) (string, error) {
	raw, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	payload := base64.RawURLEncoding.EncodeToString(raw)
	mac := hmac.New(sha256.New, []byte(key))
	mac.Write([]byte("aisec-calendar-v1:"))
	mac.Write([]byte(payload))
	return serviceAuthScheme + payload + "." + hex.EncodeToString(mac.Sum(nil)), nil
}

func (a *ServiceAuthenticator) keyForIssuer(issuer string) (string, bool) {
	switch issuer {
	case "core":
		if strings.TrimSpace(a.CoreKey) != "" {
			return a.CoreKey, true
		}
	case "agent":
		if strings.TrimSpace(a.AgentROKey) != "" {
			return a.AgentROKey, true
		}
	}
	return "", false
}

func (a *ServiceAuthenticator) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// Reject arbitrary client owner_id injection via query or header, and disallow
		// unsigned query parameters on the Streamable HTTP MCP endpoint.
		if r.URL.Query().Has("owner_id") || strings.TrimSpace(r.Header.Get("X-Owner-ID")) != "" {
			http.Error(w, "client-supplied owner_id is forbidden", http.StatusBadRequest)
			return
		}
		if r.URL.RawQuery != "" {
			http.Error(w, "unexpected query parameters on signed service endpoint", http.StatusBadRequest)
			return
		}

		header := r.Header.Get("Authorization")
		token, ok := strings.CutPrefix(header, serviceAuthScheme)
		if !ok || token == "" {
			http.Error(w, "signed service authorization required", http.StatusUnauthorized)
			return
		}

		payloadB64, sigHex, ok := strings.Cut(token, ".")
		if !ok || payloadB64 == "" || sigHex == "" {
			http.Error(w, "malformed service authorization token", http.StatusUnauthorized)
			return
		}

		rawClaims, err := base64.RawURLEncoding.DecodeString(payloadB64)
		if err != nil {
			http.Error(w, "invalid service authorization encoding", http.StatusUnauthorized)
			return
		}
		var claims ServiceClaims
		dec := json.NewDecoder(bytes.NewReader(rawClaims))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&claims); err != nil {
			http.Error(w, "invalid service claims", http.StatusUnauthorized)
			return
		}
		var trailing json.RawMessage
		if err := dec.Decode(&trailing); err != io.EOF {
			http.Error(w, "invalid service claims", http.StatusUnauthorized)
			return
		}

		key, ok := a.keyForIssuer(claims.Issuer)
		if !ok {
			http.Error(w, "unauthorized service caller", http.StatusUnauthorized)
			return
		}
		sigBytes, err := hex.DecodeString(sigHex)
		if err != nil {
			http.Error(w, "invalid service signature", http.StatusUnauthorized)
			return
		}
		mac := hmac.New(sha256.New, []byte(key))
		mac.Write([]byte("aisec-calendar-v1:"))
		mac.Write([]byte(payloadB64))
		if !hmac.Equal(sigBytes, mac.Sum(nil)) {
			http.Error(w, "invalid service signature", http.StatusUnauthorized)
			return
		}

		nowFn := a.Now
		if nowFn == nil {
			nowFn = time.Now
		}
		now := nowFn().Unix()

		if claims.Version != serviceTokenVersion || claims.OwnerID <= 0 || len(claims.Scopes) == 0 {
			http.Error(w, "invalid service token claims", http.StatusUnauthorized)
			return
		}
		if len(claims.Nonce) < 16 || len(claims.Nonce) > 128 {
			http.Error(w, "invalid request nonce", http.StatusUnauthorized)
			return
		}
		if claims.IssuedAt <= 0 || claims.ExpiresAt <= claims.IssuedAt || claims.ExpiresAt <= now || claims.IssuedAt > now+maxServiceClockSkew || claims.ExpiresAt-claims.IssuedAt > maxServiceTokenTTL {
			http.Error(w, "service authorization expired or invalid window", http.StatusUnauthorized)
			return
		}
		if a.RevokedToken != nil && claims.SessionRef != "" && a.RevokedToken(claims.SessionRef) {
			http.Error(w, "service authorization revoked", http.StatusUnauthorized)
			return
		}
		if claims.Method != r.Method || canonicalRequestPath(claims.Path) != canonicalRequestPath(r.URL.Path) {
			http.Error(w, "service authorization does not match request target", http.StatusUnauthorized)
			return
		}

		allowed := callerAllowedScopes[claims.Issuer]
		for _, scope := range claims.Scopes {
			if !allowed[scope] {
				http.Error(w, "service caller lacks requested scope", http.StatusForbidden)
				return
			}
		}

		var bodyBytes []byte
		if r.Body != nil {
			limited := io.LimitReader(r.Body, maxServiceRequestBody+1)
			bodyBytes, err = io.ReadAll(limited)
			if err != nil {
				http.Error(w, "cannot read request body", http.StatusBadRequest)
				return
			}
			if len(bodyBytes) > maxServiceRequestBody {
				http.Error(w, "request body too large", http.StatusRequestEntityTooLarge)
				return
			}
			r.Body = io.NopCloser(bytes.NewReader(bodyBytes))
		}
		sum := sha256.Sum256(bodyBytes)
		if !hmac.Equal([]byte(strings.ToLower(claims.BodySHA256)), []byte(hex.EncodeToString(sum[:]))) {
			http.Error(w, "service authorization body digest mismatch", http.StatusUnauthorized)
			return
		}

		// Reject any MCP tool call attempt that injects owner_id in arguments.
		if containsInjectedOwnerID(bodyBytes) {
			http.Error(w, "owner_id argument is forbidden in tool call", http.StatusBadRequest)
			return
		}

		loc, err := loadValidLocation(claims.Timezone, a.DefaultLoc)
		if err != nil {
			http.Error(w, "invalid timezone in service context", http.StatusBadRequest)
			return
		}

		if a.Nonces == nil {
			http.Error(w, "replay protection unavailable", http.StatusServiceUnavailable)
			return
		}
		fresh, err := a.Nonces.Consume(r.Context(), claims.Nonce, claims.OwnerID, strings.Join(claims.Scopes, ","), claims.ExpiresAt, now)
		if err != nil {
			http.Error(w, "replay protection failure", http.StatusInternalServerError)
			return
		}
		if !fresh {
			http.Error(w, "replayed service request", http.StatusUnauthorized)
			return
		}

		lang := normalizeLang(claims.Language)
		sc := ServiceContext{
			Claims:   claims,
			Location: loc,
			Language: lang,
		}
		next.ServeHTTP(w, r.WithContext(withServiceContext(r.Context(), sc)))
	})
}

func containsInjectedOwnerID(body []byte) bool {
	if len(bytes.TrimSpace(body)) == 0 {
		return false
	}
	var payload any
	if err := json.Unmarshal(body, &payload); err != nil {
		return false
	}
	return hasOwnerIDKey(payload)
}

func hasOwnerIDKey(v any) bool {
	switch node := v.(type) {
	case map[string]any:
		for k, val := range node {
			if strings.EqualFold(strings.TrimSpace(k), "owner_id") {
				return true
			}
			if hasOwnerIDKey(val) {
				return true
			}
		}
	case []any:
		for _, item := range node {
			if hasOwnerIDKey(item) {
				return true
			}
		}
	}
	return false
}

func normalizeLang(lang string) string {
	l := strings.ToLower(strings.TrimSpace(lang))
	if strings.HasPrefix(l, "en") {
		return "en"
	}
	return "ru"
}

var (
	ErrForbiddenScope     = errors.New("forbidden scope")
	ErrIdempotencyConflict = errors.New("idempotency key reused with different parameters")
	ErrDuplicateExternalID = errors.New("event with this external_id already exists")
	ErrStaleRevision       = errors.New("event revision mismatch")
)

type ErrCalendarConflict struct {
	Conflicts []Event
}

func (e ErrCalendarConflict) Error() string {
	return fmt.Sprintf("calendar conflict with %d event(s)", len(e.Conflicts))
}
