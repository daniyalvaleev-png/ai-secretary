package main

import (
	"context"
	"crypto/subtle"
	"database/sql"
	"errors"
	"fmt"
	"mime"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"
)

const appVersion = "0.5.2"

func sanitizeDeviceLabel(raw, userAgent string) string {
	label := strings.TrimSpace(cleanText(raw))
	if label == "" {
		ua := strings.TrimSpace(cleanText(userAgent))
		switch {
		case strings.Contains(ua, "Edg/"):
			label = "Microsoft Edge"
		case strings.Contains(ua, "Chrome/"):
			label = "Chrome / Web"
		case strings.Contains(ua, "Firefox/"):
			label = "Firefox"
		case strings.Contains(ua, "Safari/") && !strings.Contains(ua, "Chrome/"):
			label = "Safari"
		case strings.Contains(ua, "Dart/") || strings.Contains(ua, "Flutter"):
			label = "AI Secretary App"
		case ua != "":
			label = ua
		default:
			label = "Web / Client"
		}
	}
	if utf8.RuneCountInString(label) > 80 {
		runes := []rune(label)
		label = string(runes[:80])
	}
	return label
}

type sessionView struct {
	ID          int64  `json:"id"`
	DeviceLabel string `json:"device_label"`
	DeviceID    string `json:"device_id"`
	CreatedAt   string `json:"created_at"`
	ExpiresAt   string `json:"expires_at"`
	Current     bool   `json:"current"`
}

func handleListSessions(w http.ResponseWriter, r *http.Request) {
	ownerID := currentUser(r).ID
	currentHash := hashToken(bearerToken(r))
	rows, err := db.QueryContext(r.Context(), `SELECT s.session_id, s.token_hash, s.device_label, s.device_id, s.created_at, s.expires_at
		FROM sessions s JOIN users u ON u.id = s.user_id
		WHERE s.user_id=? AND s.expires_at>? AND s.auth_version=u.auth_version
		ORDER BY s.created_at DESC, s.session_id DESC`, ownerID, time.Now().Unix())
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer rows.Close()
	out := []sessionView{}
	for rows.Next() {
		var id, createdAt, expiresAt int64
		var tokenHash, deviceLabel, deviceID string
		if err = rows.Scan(&id, &tokenHash, &deviceLabel, &deviceID, &createdAt, &expiresAt); err != nil {
			writeActionError(w, err)
			return
		}
		if strings.TrimSpace(deviceLabel) == "" {
			deviceLabel = "Web / Client"
		}
		out = append(out, sessionView{
			ID:          id,
			DeviceLabel: deviceLabel,
			DeviceID:    deviceID,
			CreatedAt:   time.Unix(createdAt, 0).UTC().Format(time.RFC3339),
			ExpiresAt:   time.Unix(expiresAt, 0).UTC().Format(time.RFC3339),
			Current:     tokenHash == currentHash,
		})
	}
	if err = rows.Err(); err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"sessions": out})
}

func handleRevokeSessionByID(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ownerID := currentUser(r).ID
	var tokenHash string
	err := db.QueryRowContext(r.Context(), `DELETE FROM sessions WHERE session_id=? AND user_id=? RETURNING token_hash`, id, ownerID).Scan(&tokenHash)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "сессия не найдена")
		return
	}
	if err != nil {
		writeActionError(w, err)
		return
	}
	activeSessions.revokeSession(tokenHash)
	if tokenHash == hashToken(bearerToken(r)) {
		clearSessionCookie(w, r)
	}
	w.WriteHeader(http.StatusNoContent)
}

func (a *authHandlers) changePassword(w http.ResponseWriter, r *http.Request) {
	var req struct {
		CurrentPassword string `json:"current_password"`
		NewPassword     string `json:"new_password"`
		DeviceLabel     string `json:"device_label"`
	}
	if !decodeMailInput(w, r, &req) {
		return
	}
	user := currentUser(r)
	key := "login:" + user.Login
	if a.perLogin.blocked(key) {
		writeError(w, 429, "too many attempts")
		return
	}
	verified, ok := checkPassword(user.Login, req.CurrentPassword)
	if !ok || verified.ID != user.ID {
		a.perLogin.fail(key)
		writeError(w, http.StatusUnauthorized, "неверный текущий пароль")
		return
	}
	if _, err := validateCredentials(user.Login, req.NewPassword); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(req.NewPassword), bcryptCost)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "ошибка хэширования пароля")
		return
	}
	tx, err := db.BeginTx(r.Context(), nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()
	res, err := tx.ExecContext(r.Context(), `UPDATE users SET password_hash=?,auth_version=auth_version+1
 WHERE id=? AND auth_version=? AND EXISTS (SELECT 1 FROM sessions
 WHERE user_id=users.id AND token_hash=? AND expires_at>? AND auth_version=users.auth_version)`,
		string(hash), user.ID, verified.authVersion, hashToken(bearerToken(r)), time.Now().Unix())
	if err != nil {
		writeActionError(w, err)
		return
	}
	if n, _ := res.RowsAffected(); n != 1 {
		writeError(w, 401, "session expired")
		return
	}
	var deviceID string
	if err = tx.QueryRowContext(r.Context(), `SELECT device_id FROM sessions WHERE token_hash=?`, hashToken(bearerToken(r))).Scan(&deviceID); err != nil {
		writeActionError(w, err)
		return
	}
	if _, err = tx.ExecContext(r.Context(), `DELETE FROM sessions WHERE user_id=?`, user.ID); err != nil {
		writeActionError(w, err)
		return
	}
	device := sanitizeDeviceLabel(req.DeviceLabel, r.UserAgent())
	token, expires, err := issueSession(tx, user.ID, device, verified.authVersion+1, deviceID)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	a.perLogin.reset(key)
	activeSessions.revokeOwner(user.ID)
	writeSessionResponse(w, r, http.StatusOK, token, user.Login, expires)
}

func setupEnabled() bool {
	return os.Getenv("LOCAL_OWNER_SETUP") == "1" && os.Getenv("SECRETARY_CONTAINER") != "1" && ownerLogin != "" && os.Getenv("MULTI_USER_ENABLED") != "1"
}

const setupQuery = `SELECT NOT EXISTS(SELECT 1 FROM users) AND NOT EXISTS(SELECT 1 FROM emails) AND NOT EXISTS(SELECT 1 FROM processed_uids)`

func canSetup(ctx context.Context) bool {
	var empty bool
	return setupEnabled() && db != nil && db.QueryRowContext(ctx, setupQuery).Scan(&empty) == nil && empty
}

func handleSetupStatus(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	var empty bool
	if db == nil || db.QueryRowContext(r.Context(), setupQuery).Scan(&empty) != nil {
		writeError(w, 503, "setup unavailable")
		return
	}
	writeJSON(w, 200, map[string]any{"initialized": !empty || !setupEnabled(), "multi_user_enabled": os.Getenv("MULTI_USER_ENABLED") == "1", "version": appVersion})
}

func validSetupCode(code string) bool {
	expiry, err := strconv.ParseInt(os.Getenv("LOCAL_SETUP_EXPIRES"), 10, 64)
	expected := os.Getenv("LOCAL_SETUP_HASH")
	return err == nil && time.Now().Unix() < expiry && len(expected) == 64 && subtle.ConstantTimeCompare([]byte(hashToken(code)), []byte(expected)) == 1
}

func (a *authHandlers) setupOwner(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	host, _, err := net.SplitHostPort(r.Host)
	if err != nil {
		host = r.Host
	}
	origin := r.Header.Get("Origin")
	media, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type"))
	if !setupEnabled() || !net.ParseIP(clientIP(r)).IsLoopback() || !(net.ParseIP(host).IsLoopback() || host == "localhost") || (origin != "" && origin != "http://"+r.Host && !(secureRequest(r) && origin == publicOrigin())) || media != "application/json" {
		drainBody(r)
		writeError(w, 403, "local setup only")
		return
	}
	if !canSetup(r.Context()) {
		writeError(w, 409, "setup unavailable")
		return
	}
	var req struct {
		SetupCode   string `json:"setup_code"`
		Login       string `json:"login"`
		Password    string `json:"password"`
		DeviceLabel string `json:"device_label"`
		DeviceID    string `json:"device_id"`
	}
	if !decodeMailInput(w, r, &req) {
		return
	}
	if !validSetupCode(req.SetupCode) {
		writeError(w, 403, "Invalid or expired setup code")
		return
	}
	login, err := validateCredentials(req.Login, req.Password)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if ownerLogin != "" && login != ownerLogin {
		writeError(w, http.StatusForbidden, "логин должен совпадать с настроенным OWNER_LOGIN")
		return
	}
	if err := createInitialOwner(login, req.Password); err != nil {
		writeError(w, http.StatusConflict, "пользователь уже создан на этом сервере")
		return
	}
	u, ok := checkPassword(login, req.Password)
	if !ok {
		writeError(w, http.StatusInternalServerError, "не удалось выполнить вход после регистрации")
		return
	}
	device := sanitizeDeviceLabel(req.DeviceLabel, r.Header.Get("User-Agent"))
	token, expires, err := issueSession(db, u.ID, device, u.authVersion, req.DeviceID)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeSessionResponse(w, r, http.StatusCreated, token, u.Login, expires)
}

// purgeAccount permanently deletes an ALREADY-ARCHIVED mail account belonging to the
// current owner after verifying no active jobs or uncertain sends/calendar links exist.
func (api *mailAPI) purgeAccount(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	var in struct {
		Confirm bool `json:"confirm"`
	}
	if !decodeMailInput(w, r, &in) {
		return
	}
	if !in.Confirm {
		writeError(w, http.StatusBadRequest, "требуется явное подтверждение удаления (confirm: true)")
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	_, release, lockErr := api.app.accountOperations().acquire(ctx, accountGuardKey{store.ownerID, id}, false, true)
	if lockErr != nil {
		writeActionError(w, lockErr)
		return
	}
	defer release()
	if u, valid := userBySession(bearerToken(r)); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	current, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if !current.Archived {
		writeActionError(w, fmt.Errorf("%w: сначала архивируйте аккаунт перед безвозвратным удалением", errAccountConflict))
		return
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()

	var blockers int
	if err = tx.QueryRowContext(ctx, `SELECT
		(SELECT count(*) FROM messages WHERE owner_id=? AND account_id=? AND (status IN ('sending','send_unknown') OR calendar_status IN ('adding','unknown') OR EXISTS (SELECT 1 FROM message_calendar_links l WHERE l.owner_id=messages.owner_id AND l.message_id=messages.id AND l.status IN ('adding','unknown'))))
		+ (SELECT count(*) FROM durable_jobs WHERE owner_id=? AND account_id=? AND status IN ('pending','running','retrying'))`,
		store.ownerID, id, store.ownerID, id).Scan(&blockers); err != nil {
		writeActionError(w, err)
		return
	}
	if blockers > 0 {
		writeActionError(w, fmt.Errorf("%w: невозможно удалить аккаунт с активными задачами или незавершёнными отправками", errAccountConflict))
		return
	}
	// Clean dependent rows in foreign-key order strictly scoped to (owner_id, account_id).
	for _, q := range []string{
		`DELETE FROM durable_jobs WHERE owner_id=? AND account_id=?`,
		`DELETE FROM message_calendar_links WHERE owner_id=? AND message_id IN (SELECT id FROM messages WHERE owner_id=? AND account_id=?)`,
		`DELETE FROM mail_receipts WHERE owner_id=? AND account_id=?`,
		`DELETE FROM messages WHERE owner_id=? AND account_id=?`,
		`DELETE FROM mailbox_epochs WHERE owner_id=? AND account_id=?`,
		`DELETE FROM mail_account_sync_state WHERE owner_id=? AND account_id=?`,
		`DELETE FROM account_secrets WHERE owner_id=? AND account_id=?`,
		`DELETE FROM mail_accounts WHERE owner_id=? AND id=? AND archived_at IS NOT NULL`,
	} {
		var execErr error
		if strings.Contains(q, "message_calendar_links") {
			_, execErr = tx.ExecContext(ctx, q, store.ownerID, store.ownerID, id)
		} else {
			_, execErr = tx.ExecContext(ctx, q, store.ownerID, id)
		}
		if execErr != nil {
			writeActionError(w, execErr)
			return
		}
	}
	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (api *mailAPI) reconcileMessage(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
	var in struct {
		ExpectedRevision int64  `json:"expected_revision"`
		Resolution       string `json:"resolution"`
	}
	if !decodeMailInput(w, r, &in) {
		return
	}
	target := strings.TrimSpace(in.Resolution)
	if target != "sent" && target != "draft_ready" {
		writeError(w, http.StatusBadRequest, "resolution должен быть sent или draft_ready")
		return
	}
	if in.ExpectedRevision != message.Revision {
		writeError(w, 409, "stale revision")
		return
	}
	updated, err := store.update(r.Context(), message.ID, message.Revision, "status=?", []any{target}, "send_unknown")
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, updated)
}

func (api *mailAPI) handleBackupStatus(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	ownerID := currentUser(r).ID
	var schemaVersion, accountsCount, archivedAccounts, messagesCount, outboxCount, activeJobs, deadJobs int64
	var journal string
	err := db.QueryRowContext(ctx, `SELECT (SELECT user_version FROM pragma_user_version),
 (SELECT journal_mode FROM pragma_journal_mode),
 (SELECT count(*) FROM mail_accounts WHERE owner_id=?1 AND archived_at IS NULL),
 (SELECT count(*) FROM mail_accounts WHERE owner_id=?1 AND archived_at IS NOT NULL),
 (SELECT count(*) FROM messages WHERE owner_id=?1 AND deleted_at IS NULL),
 (SELECT count(*) FROM outbox_events WHERE owner_id=?1),
 (SELECT count(*) FROM durable_jobs WHERE owner_id=?1 AND status IN ('pending','running','retrying')),
 (SELECT count(*) FROM durable_jobs WHERE owner_id=?1 AND status='dead')`, ownerID).Scan(&schemaVersion, &journal, &accountsCount, &archivedAccounts, &messagesCount, &outboxCount, &activeJobs, &deadJobs)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"version":           appVersion,
		"journal_mode":      journal,
		"schema_version":    schemaVersion,
		"accounts_active":   accountsCount,
		"accounts_archived": archivedAccounts,
		"messages_count":    messagesCount,
		"outbox_events":     outboxCount,
		"active_jobs":       activeJobs,
		"dead_jobs":         deadJobs,
		"backup_command":    "./secretary.ps1 backup",
		"restore_command":   "./secretary.ps1 restore <snapshot-dir>",
		"secrets_included":  false,
	})
}

func (api *mailAPI) handleBackupExport(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	store := requestStore(r)
	settings, err := store.getSettings(ctx)
	if err != nil {
		writeActionError(w, err)
		return
	}
	accounts, err := store.accounts(ctx)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"exported_at":      time.Now().UTC().Format(time.RFC3339),
		"version":          appVersion,
		"owner":            currentUser(r).Login,
		"secrets_included": false,
		"settings":         settings,
		"accounts":         accounts,
	})
}

func isWithinQuietHours(now time.Time, tzName, startHHMM, endHHMM string) bool {
	loc, err := time.LoadLocation(tzName)
	if err != nil {
		loc = time.UTC
	}
	local := now.In(loc)
	curMin := local.Hour()*60 + local.Minute()
	startMin, ok1 := parseHHMMMinutes(startHHMM)
	endMin, ok2 := parseHHMMMinutes(endHHMM)
	if !ok1 || !ok2 || startMin == endMin {
		return false
	}
	if startMin < endMin {
		return curMin >= startMin && curMin < endMin
	}
	// Overnight wraparound (e.g., 22:00 -> 08:00).
	return curMin >= startMin || curMin < endMin
}

func parseHHMMMinutes(v string) (int, bool) {
	if !hhmmRe.MatchString(v) {
		return 0, false
	}
	h := int(v[0]-'0')*10 + int(v[1]-'0')
	m := int(v[3]-'0')*10 + int(v[4]-'0')
	return h*60 + m, true
}

func shouldNotifyImportant(ctx context.Context, tx *sql.Tx, owner int64, eventType, aggregateID string, rawImportant bool, now time.Time) bool {
	if !rawImportant {
		return false
	}
	var tz, notifRaw string
	err := tx.QueryRowContext(ctx, `SELECT timezone, notifications_json FROM user_settings WHERE owner_id=?`, owner).Scan(&tz, &notifRaw)
	if err != nil {
		return errors.Is(err, sql.ErrNoRows)
	}
	notif := defaultUserSettings().Notifications
	if notifRaw != "" && notifRaw != "{}" {
		if decodeJSONString(notifRaw, &notif) != nil {
			return false
		}
	}
	if !notif.Enabled {
		return false
	}
	if notif.QuietHoursEnabled && isWithinQuietHours(now, tz, notif.QuietHoursStart, notif.QuietHoursEnd) {
		return false
	}
	if notif.UrgentOnly && eventType == "message.received" {
		var urgency string
		if err := tx.QueryRowContext(ctx, `SELECT urgency FROM messages WHERE owner_id=? AND id=?`, owner, aggregateID).Scan(&urgency); err != nil {
			return false
		} else {
			u := strings.ToLower(strings.TrimSpace(urgency))
			if u != "высокая" && u != "high" {
				return false
			}
		}
	}
	return true
}
