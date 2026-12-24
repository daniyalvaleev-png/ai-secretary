package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/bcrypt"
)

// Вход в API.
// Пароль хранится только как bcrypt-хэш. После входа выдаётся случайный токен сессии,
// а в базе лежит только его SHA-256: даже утёкшая база не даёт войти ни паролем, ни сессией.

const (
	sessionTTL    = 30 * 24 * time.Hour
	bcryptCost    = 12 // ~0.25 с на проверку: пользователю незаметно, перебору — больно
	minPasswordLn = 10
)

var loginRe = regexp.MustCompile(`^[a-z0-9_.-]{3,32}$`)

var authSchema = []string{
	`CREATE TABLE IF NOT EXISTS users (
		id            INTEGER PRIMARY KEY AUTOINCREMENT,
		login         TEXT    NOT NULL UNIQUE,
		password_hash TEXT    NOT NULL,
		created_at    INTEGER NOT NULL
	)`,
	`CREATE TABLE IF NOT EXISTS sessions (
		token_hash   TEXT    PRIMARY KEY,
		user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
		created_at   INTEGER NOT NULL,
		expires_at   INTEGER NOT NULL
	)`,
}

type User struct {
	authVersion int64
	ID          int64  `json:"-"`
	Login       string `json:"login"`
}

var ErrUserExists = errors.New("такой пользователь уже есть")

func validateCredentials(login, password string) (string, error) {
	login = strings.ToLower(strings.TrimSpace(login))
	if !loginRe.MatchString(login) {
		return "", fmt.Errorf("логин: 3–32 символа, латиница, цифры и _ . -")
	}
	if len(password) > 72 {
		return "", errors.New("password exceeds 72 bytes")
	}
	if len([]rune(password)) < minPasswordLn {
		return "", fmt.Errorf("пароль короче %d символов", minPasswordLn)
	}
	return login, nil
}

func createUser(login, password string) error {
	login, err := validateCredentials(login, password)
	if err != nil {
		return err
	}

	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcryptCost)
	if err != nil {
		return err
	}

	_, err = db.Exec(`INSERT INTO users (login, password_hash, created_at) VALUES (?, ?, ?)`, login, string(hash), time.Now().Unix())
	if err != nil && strings.Contains(err.Error(), "UNIQUE") {
		return ErrUserExists
	}
	return err
}

// setPassword меняет пароль и выкидывает пользователя со всех устройств
// Check and register atomically so two concurrent setup commands cannot claim the same data directory.
func createInitialOwner(login, password string) error {
	login, err := validateCredentials(login, password)
	if err != nil {
		return err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcryptCost)
	if err != nil {
		return err
	}
	result, err := db.Exec(`INSERT INTO users(login,password_hash,created_at)
 SELECT ?,?,? WHERE NOT EXISTS(SELECT 1 FROM users) AND NOT EXISTS(SELECT 1 FROM emails)
 AND NOT EXISTS(SELECT 1 FROM processed_uids)`, login, string(hash), time.Now().Unix())
	if err != nil {
		return err
	}
	n, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if n != 1 {
		return errors.New("database is already in use; no owner was created")
	}
	return nil
}

// activeSessionWatchers immediately cancels in-flight network operations and event
// subscriptions when a session or user is revoked in this Core process.
type activeSessionWatchers struct {
	mu      sync.Mutex
	nextID  uint64
	byHash  map[string]map[uint64]context.CancelFunc
	byOwner map[int64]map[uint64]context.CancelFunc
	ownerOf map[uint64]int64
	hashOf  map[uint64]string
}

var activeSessions = &activeSessionWatchers{
	byHash:  make(map[string]map[uint64]context.CancelFunc),
	byOwner: make(map[int64]map[uint64]context.CancelFunc),
	ownerOf: make(map[uint64]int64),
	hashOf:  make(map[uint64]string),
}

func (w *activeSessionWatchers) register(tokenHash string, ownerID int64, cancel context.CancelFunc) func() {
	w.mu.Lock()
	w.nextID++
	id := w.nextID
	if w.byHash[tokenHash] == nil {
		w.byHash[tokenHash] = make(map[uint64]context.CancelFunc)
	}
	w.byHash[tokenHash][id] = cancel
	if w.byOwner[ownerID] == nil {
		w.byOwner[ownerID] = make(map[uint64]context.CancelFunc)
	}
	w.byOwner[ownerID][id] = cancel
	w.ownerOf[id] = ownerID
	w.hashOf[id] = tokenHash
	w.mu.Unlock()

	return func() {
		w.mu.Lock()
		defer w.mu.Unlock()
		if h, ok := w.hashOf[id]; ok {
			delete(w.byHash[h], id)
			if len(w.byHash[h]) == 0 {
				delete(w.byHash, h)
			}
			delete(w.hashOf, id)
		}
		if o, ok := w.ownerOf[id]; ok {
			delete(w.byOwner[o], id)
			if len(w.byOwner[o]) == 0 {
				delete(w.byOwner, o)
			}
			delete(w.ownerOf, id)
		}
	}
}

func (w *activeSessionWatchers) revokeSession(tokenHash string) {
	w.mu.Lock()
	cancels := make([]context.CancelFunc, 0, len(w.byHash[tokenHash]))
	for _, fn := range w.byHash[tokenHash] {
		cancels = append(cancels, fn)
	}
	w.mu.Unlock()
	for _, fn := range cancels {
		fn()
	}
}

func (w *activeSessionWatchers) revokeOwner(ownerID int64) {
	w.mu.Lock()
	cancels := make([]context.CancelFunc, 0, len(w.byOwner[ownerID]))
	for _, fn := range w.byOwner[ownerID] {
		cancels = append(cancels, fn)
	}
	w.mu.Unlock()
	for _, fn := range cancels {
		fn()
	}
}

func setPassword(login, password string) error {
	login, err := validateCredentials(login, password)
	if err != nil {
		return err
	}

	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcryptCost)
	if err != nil {
		return err
	}

	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()

	var userID int64
	err = tx.QueryRow(`UPDATE users SET password_hash = ?, auth_version = auth_version + 1
		WHERE login = ? RETURNING id`, string(hash), login).Scan(&userID)
	if errors.Is(err, sql.ErrNoRows) {
		return fmt.Errorf("пользователя %q нет", login)
	}
	if err != nil {
		return err
	}

	if _, err = tx.Exec(`DELETE FROM sessions WHERE user_id = ?`, userID); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	activeSessions.revokeOwner(userID)
	return nil
}

func revokeAllUserSessions(userID int64) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	res, err := tx.Exec(`UPDATE users SET auth_version = auth_version + 1 WHERE id = ?`, userID)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return errors.New("пользователь не найден")
	}
	if _, err = tx.Exec(`DELETE FROM sessions WHERE user_id = ?`, userID); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	activeSessions.revokeOwner(userID)
	return nil
}

func countUsers() int {
	var n int
	_ = db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&n)
	return n
}

var (
	dummyHashOnce sync.Once
	dummyHash     []byte
)

// checkPassword. Если логина нет, всё равно гоняем bcrypt по фиктивному хэшу —
// иначе по скорости ответа можно узнать, какие логины существуют.
func checkPassword(login, password string) (User, bool) {
	login = strings.ToLower(strings.TrimSpace(login))

	var u User
	var hash string
	err := db.QueryRow(`SELECT id, login, password_hash, auth_version FROM users WHERE login = ?`, login).Scan(&u.ID, &u.Login, &hash, &u.authVersion)
	if err != nil {
		dummyHashOnce.Do(func() { dummyHash, _ = bcrypt.GenerateFromPassword([]byte("dummy-password"), bcryptCost) })
		_ = bcrypt.CompareHashAndPassword(dummyHash, []byte(password))
		return User{}, false
	}

	if bcrypt.CompareHashAndPassword([]byte(hash), []byte(password)) != nil {
		return User{}, false
	}
	return u, true
}

func hashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func newSession(userID int64) (token string, expires time.Time, err error) {
	return newSessionWithDevice(userID, "")
}

func newSessionWithDevice(userID int64, deviceLabel string) (token string, expires time.Time, err error) {
	return issueSession(db, userID, deviceLabel, 0)
}

type sessionWriter interface {
	Exec(string, ...any) (sql.Result, error)
}

func issueSession(writer sessionWriter, userID int64, deviceLabel string, version int64, deviceIDs ...string) (token string, expires time.Time, err error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", time.Time{}, err
	}
	token = base64.RawURLEncoding.EncodeToString(raw)
	expires = time.Now().Add(sessionTTL)
	deviceID := ""
	if len(deviceIDs) > 0 && regexp.MustCompile(`^[a-f0-9]{32}$`).MatchString(deviceIDs[0]) {
		deviceID = deviceIDs[0]
	}

	res, err := writer.Exec(`INSERT INTO sessions (session_id,device_id,token_hash, user_id, auth_version, device_label, created_at, expires_at)
		SELECT 1+(random() & 4503599627370495), coalesce(nullif(?,''),lower(hex(randomblob(16)))), ?, id, auth_version, ?, ?, ? FROM users WHERE id = ? AND (?=0 OR auth_version=?)`,
		deviceID, hashToken(token), deviceLabel, time.Now().Unix(), expires.Unix(), userID, version, version)
	if err != nil {
		return "", time.Time{}, err
	}
	if n, _ := res.RowsAffected(); n != 1 {
		return "", time.Time{}, sql.ErrNoRows
	}
	return token, expires, nil
}

func userBySession(token string) (User, bool) {
	var u User
	err := db.QueryRow(`SELECT u.id, u.login FROM sessions s JOIN users u ON u.id = s.user_id
		WHERE s.token_hash = ? AND s.expires_at > ? AND s.auth_version = u.auth_version`, hashToken(token), time.Now().Unix()).Scan(&u.ID, &u.Login)
	if err != nil {
		if !errors.Is(err, sql.ErrNoRows) {
			log.Printf("⚠️ Проверка сессии: %v", err)
		}
		return User{}, false
	}
	return u, true
}

// Network operations and live subscriptions need to stop on revocation even after the HTTP
// middleware has admitted the request. Revocation in this process cancels immediately via
// activeSessions; out-of-process CLI revocation is observed within 250ms via SQLite polling.
func sessionOperationContext(parent context.Context, token string, ownerID int64) (context.Context, context.CancelFunc) {
	return sessionHashOperationContext(parent, db, hashToken(token), ownerID)
}

func sessionHashOperationContext(parent context.Context, database *sql.DB, tokenHash string, ownerID int64) (context.Context, context.CancelFunc) {
	ctx, cancel := context.WithCancel(parent)
	valid := func() bool {
		var id int64
		err := database.QueryRowContext(ctx, `SELECT s.user_id FROM sessions s JOIN users u ON u.id = s.user_id
			WHERE s.token_hash=? AND s.expires_at>? AND s.auth_version = u.auth_version`,
			tokenHash, time.Now().Unix()).Scan(&id)
		return err == nil && id == ownerID
	}
	unregister := activeSessions.register(tokenHash, ownerID, cancel)
	if !valid() {
		unregister()
		cancel()
		return ctx, cancel
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		ticker := time.NewTicker(250 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if !valid() {
					cancel()
					return
				}
			}
		}
	}()
	return ctx, func() { unregister(); cancel(); <-done }
}

func deleteSession(token string) error {
	tokenHash := hashToken(token)
	_, err := db.Exec(`DELETE FROM sessions WHERE token_hash = ?`, tokenHash)
	if err != nil {
		return err
	}
	activeSessions.revokeSession(tokenHash)
	return nil
}

func cleanupSessions() {
	if _, err := db.Exec(`DELETE FROM sessions WHERE expires_at <= ?`, time.Now().Unix()); err != nil {
		log.Printf("⚠️ Чистка сессий: %v", err)
	}
}

// --- HTTP ---

type ctxKey int

const userCtxKey ctxKey = 0

func currentUser(r *http.Request) User {
	u, _ := r.Context().Value(userCtxKey).(User)
	return u
}

func bearerToken(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if token, ok := strings.CutPrefix(h, "Bearer "); ok {
		return strings.TrimSpace(token)
	}
	return cookieToken(r)
}

// requireSession пускает только с действующей сессией и кладёт пользователя в контекст запроса
func requireSession(next http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		u, ok := userBySession(bearerToken(r))
		if !ok || (ownerLogin != "" && u.Login != ownerLogin) {
			drainBody(r)
			writeError(w, http.StatusUnauthorized, "нужно войти: POST /api/login")
			return
		}
		next(w, r.WithContext(context.WithValue(r.Context(), userCtxKey, u)))
	})
}

// loginLimiter — защита от перебора паролей: не больше max неудачных попыток за window
type loginLimiter struct {
	mu     sync.Mutex
	fails  map[string][]time.Time
	max    int
	window time.Duration
}

func newLoginLimiter(max int, window time.Duration) *loginLimiter {
	return &loginLimiter{fails: map[string][]time.Time{}, max: max, window: window}
}

func (l *loginLimiter) recent(key string) []time.Time {
	cutoff := time.Now().Add(-l.window)
	kept := l.fails[key][:0]
	for _, t := range l.fails[key] {
		if t.After(cutoff) {
			kept = append(kept, t)
		}
	}
	if len(kept) == 0 {
		delete(l.fails, key)
		return nil
	}
	l.fails[key] = kept
	return kept
}

func (l *loginLimiter) blocked(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.recent(key)) >= l.max
}

func (l *loginLimiter) fail(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.fails[key] = append(l.recent(key), time.Now())
}

func (l *loginLimiter) reset(key string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.fails, key)
}

func clientIP(r *http.Request) string {
	if r.TLS == nil && secureRequest(r) {
		if forwarded := net.ParseIP(r.Header.Get("X-Forwarded-For")); forwarded != nil {
			return forwarded.String()
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

type authHandlers struct {
	perLogin *loginLimiter // против перебора пароля к одному логину
	perIP    *loginLimiter // против перебора логинов с одного адреса
}

func newAuthHandlers() *authHandlers {
	return &authHandlers{
		perLogin: newLoginLimiter(5, 15*time.Minute),
		perIP:    newLoginLimiter(20, 15*time.Minute),
	}
}

// POST /api/login {"login":"...","password":"..."} → {"token":"...","expires_at":"...","login":"..."}
func (a *authHandlers) login(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Login       string `json:"login"`
		Password    string `json:"password"`
		DeviceLabel string `json:"device_label"`
		DeviceID    string `json:"device_id"`
	}
	if err := decodeJSON(w, r, &req); err != nil {
		writeError(w, http.StatusBadRequest, "тело должно быть JSON: {\"login\":\"...\",\"password\":\"...\"}")
		return
	}

	loginKey := "login:" + strings.ToLower(strings.TrimSpace(req.Login))
	ipKey := "ip:" + clientIP(r)
	if a.perLogin.blocked(loginKey) || a.perIP.blocked(ipKey) {
		writeError(w, http.StatusTooManyRequests, "слишком много неудачных попыток — подожди 15 минут")
		return
	}

	u, ok := checkPassword(req.Login, req.Password)
	if !ok || (ownerLogin != "" && u.Login != ownerLogin) {
		a.perLogin.fail(loginKey)
		a.perIP.fail(ipKey)
		log.Printf("Login failed from %s", clientIP(r))
		// Одинаковый ответ для «нет логина» и «не тот пароль» — не подсказываем, что угадано
		writeError(w, http.StatusUnauthorized, "неверный логин или пароль")
		return
	}

	a.perLogin.reset(loginKey)
	device := sanitizeDeviceLabel(req.DeviceLabel, r.Header.Get("User-Agent"))
	token, expires, err := issueSession(db, u.ID, device, u.authVersion, req.DeviceID)
	if err != nil {
		log.Printf("⚠️ Создание сессии: %v", err)
		writeError(w, http.StatusInternalServerError, "ошибка базы")
		return
	}

	if previous := cookieToken(r); previous != "" && previous != token {
		if err := deleteSession(previous); err != nil {
			_ = deleteSession(token)
			writeError(w, 500, "could not replace browser session")
			return
		}
	}
	log.Printf("🔓 Вход: %s с %s", u.Login, clientIP(r))
	writeSessionResponse(w, r, http.StatusOK, token, u.Login, expires)
}

// POST /api/logout — закрывает текущую сессию
func (a *authHandlers) logout(w http.ResponseWriter, r *http.Request) {
	drainBody(r)
	if err := deleteSession(bearerToken(r)); err != nil {
		log.Print("session revocation failed")
		writeError(w, http.StatusInternalServerError, "не удалось завершить сессию")
		return
	}
	clearSessionCookie(w, r)
	w.WriteHeader(http.StatusNoContent)
}

// POST /api/logout-all — отзывает все сессии текущего владельца транзакционно через auth_version
func (a *authHandlers) logoutAll(w http.ResponseWriter, r *http.Request) {
	drainBody(r)
	if err := revokeAllUserSessions(currentUser(r).ID); err != nil {
		log.Print("global session revocation failed")
		writeError(w, http.StatusInternalServerError, "не удалось завершить все сессии")
		return
	}
	clearSessionCookie(w, r)
	w.WriteHeader(http.StatusNoContent)
}

// GET /api/me — кто я
func handleMe(w http.ResponseWriter, r *http.Request) {
	var instance string
	if err := db.QueryRowContext(r.Context(), `SELECT instance_id FROM server_identity WHERE id=1`).Scan(&instance); err != nil {
		writeActionError(w, err)
		return
	}
	response := map[string]any{"login": currentUser(r).Login, "owner_id": currentUser(r).ID, "instance_id": instance}
	if webMode(r) {
		response["session_context"] = sessionContext(bearerToken(r))
	}
	if r.URL.Query().Get("draft_key") == "1" {
		owner := currentUser(r).ID
		if _, err := db.ExecContext(r.Context(), `INSERT INTO owner_client_keys(owner_id,draft_key) VALUES(?,randomblob(32)) ON CONFLICT(owner_id) DO NOTHING`, owner); err != nil {
			writeActionError(w, err)
			return
		}
		var key []byte
		if err := db.QueryRowContext(r.Context(), `SELECT draft_key FROM owner_client_keys WHERE owner_id=?`, owner).Scan(&key); err != nil {
			writeActionError(w, err)
			return
		}
		response["draft_key"] = base64.StdEncoding.EncodeToString(key)
	}
	writeJSON(w, http.StatusOK, response)
}
