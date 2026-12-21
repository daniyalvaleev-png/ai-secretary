package main

import (
	"encoding/json"
	"net/http"
	"strings"
)

var allowedStatuses = map[string]bool{
	"pending":      true,
	"confirmed":    true, // старый статус, остался у писем до шага 4b
	"rejected":     true,
	"done":         true,
	"drafting":     true,
	"draft_ready":  true,
	"draft_failed": true,
	"approved":     true,
	"skipped":      true,
	"sent":         true,
	"sending":      true,
	"send_unknown": true,
	"spam":         true, // приглушено защитой от бомбера (intake.go), без модели и уведомлений
}

// newAPIHandler собирает все маршруты. Отдельно от startAPI — чтобы тесты гоняли тот же самый обработчик.
func newAPIHandler(corsOrigins []string, app *App) http.Handler {
	auth := newAuthHandlers()
	mail := newMailAPI(app)
	streams := newStreamLimiter(3)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", handleHealth)
	mux.HandleFunc("GET /api/setup/status", handleSetupStatus)
	mux.HandleFunc("POST /api/setup/owner", auth.setupOwner)
	mux.HandleFunc("POST /api/login", auth.login)
	mux.Handle("POST /api/logout", requireSession(auth.logout))
	mux.Handle("POST /api/logout-all", requireSession(auth.logoutAll))
	mux.Handle("GET /api/sessions", requireSession(handleListSessions))
	mux.Handle("DELETE /api/sessions/{id}", requireSession(handleRevokeSessionByID))
	mux.Handle("POST /api/security/change-password", requireSession(auth.changePassword))
	mux.Handle("GET /api/me", requireSession(handleMe))
	mux.Handle("GET /api/backup/status", requireSession(mail.handleBackupStatus))
	mux.Handle("GET /api/backup/export", requireSession(mail.handleBackupExport))
	mux.Handle("GET /api/settings", requireSession(handleGetSettings))
	mux.Handle("PUT /api/settings", requireSession(handleUpdateSettings))
	mux.Handle("PATCH /api/settings", requireSession(handleUpdateSettings))
	mux.Handle("GET /api/accounts", requireSession(mail.listAccounts))
	mux.Handle("POST /api/accounts", requireSession(mail.createAccount))
	mux.Handle("GET /api/accounts/{id}", requireSession(mail.getAccount))
	mux.Handle("PATCH /api/accounts/{id}", requireSession(mail.updateAccount))
	mux.Handle("PUT /api/accounts/{id}", requireSession(mail.updateAccount))
	mux.Handle("DELETE /api/accounts/{id}", requireSession(mail.archiveAccount))
	mux.Handle("POST /api/accounts/{id}/archive", requireSession(mail.archiveAccount))
	mux.Handle("POST /api/accounts/{id}/purge", requireSession(mail.purgeAccount))
	mux.Handle("POST /api/accounts/{id}/enable", requireSession(mail.setAccountEnabled(true)))
	mux.Handle("POST /api/accounts/{id}/disable", requireSession(mail.setAccountEnabled(false)))
	mux.Handle("POST /api/accounts/{id}/default", requireSession(mail.setDefaultAccount))
	mux.Handle("POST /api/accounts/{id}/test", requireSession(mail.testAccountConnection))
	mux.Handle("GET /api/accounts/{id}/sync", requireSession(mail.getAccountSync))
	mux.Handle("POST /api/accounts/{id}/sync", requireSession(mail.triggerAccountSync))
	mux.Handle("GET /api/emails", requireSession(handleListEmails))
	mux.Handle("GET /api/emails/{id}", withMessage(getMessage))
	mux.Handle("DELETE /api/emails/{id}", withMessage(deleteMessage))
	mux.Handle("POST /api/emails/{id}/confirm", withMessage(mail.draft("pending")))
	mux.Handle("POST /api/emails/{id}/redraft", withMessage(mail.draft("draft_ready", "draft_failed")))
	mux.Handle("POST /api/emails/{id}/reject", withMessage(changeMessageStatus("rejected", "pending")))
	mux.Handle("POST /api/emails/{id}/skip", withMessage(changeMessageStatus("skipped", "draft_ready", "draft_failed")))
	mux.Handle("POST /api/emails/{id}/not_spam", withMessage(changeMessageStatus("pending", "spam")))
	mux.Handle("POST /api/emails/{id}/reconcile", withMessage(mail.reconcileMessage))
	mux.Handle("POST /api/emails/{id}/draft", withMessage(editMessageDraft))
	mux.Handle("GET /api/emails/{id}/preview", withMessage(mail.preview))
	mux.Handle("POST /api/emails/{id}/send", withMessage(mail.send))
	mux.Handle("POST /api/emails/{id}/calendar", withMessage(mail.addMessageToCalendar))
	mux.Handle("GET /api/calendar", requireSession(mail.listCalendarEvents))
	mux.Handle("GET /api/calendar/events", requireSession(mail.listCalendarEvents))
	mux.Handle("POST /api/calendar/events", requireSession(mail.createCalendarEvent))
	mux.Handle("GET /api/calendar/events/{id}", requireSession(mail.getCalendarEvent))
	mux.Handle("PATCH /api/calendar/events/{id}", requireSession(mail.updateCalendarEvent))
	mux.Handle("PUT /api/calendar/events/{id}", requireSession(mail.updateCalendarEvent))
	mux.Handle("DELETE /api/calendar/events/{id}", requireSession(mail.deleteCalendarEvent))
	mux.Handle("POST /api/calendar/conflicts", requireSession(mail.checkCalendarConflicts))
	mux.Handle("GET /api/calendar/free-slots", requireSession(mail.findCalendarFreeSlots))
	mux.Handle("GET /api/events", requireSession(handleScopedEvents(app, streams)))
	if app.Jobs != nil {
		mux.Handle("GET /api/jobs", requireSession(app.Jobs.monitor))
		mux.Handle("GET /api/jobs/{id}", requireSession(app.Jobs.handleJob))
		mux.Handle("GET /api/jobs/workers", requireSession(app.Jobs.handleWorkers))
		mux.Handle("POST /api/jobs/{id}/cancel", requireSession(app.Jobs.handleCancel))
		mux.Handle("POST /api/events/ack", requireSession(app.outboxStore.handleAck))
		mux.Handle("GET /api/events/deliveries", requireSession(app.outboxStore.handleDeliveries))
	}

	// Снаружи внутрь: CORS (в том числе на ответ 429 — чтобы браузер его прочитал) → заголовки → лимит → маршруты
	limiter := newRateLimiter(getenvInt("API_RATE_PER_MIN", 300))
	return withCORS(corsOrigins, securityHeaders(limiter.middleware(mux)))
}

// withCORS разрешает браузеру ходить в API со страниц из списка (Flutter Web на другом порту).
// Токен идёт в заголовке Authorization, а не в cookie, поэтому чужой сайт не может слать запросы от твоего имени.
func withCORS(origins []string, next http.Handler) http.Handler {
	allowed := map[string]bool{}
	for _, o := range origins {
		if o = strings.TrimSpace(o); o != "" {
			allowed[o] = true
		}
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if origin := r.Header.Get("Origin"); allowed[origin] {
			h := w.Header()
			h.Set("Access-Control-Allow-Origin", origin)
			h.Set("Access-Control-Allow-Headers", "Authorization, Content-Type, Idempotency-Key")
			h.Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
			h.Set("Access-Control-Max-Age", "600")
			h.Add("Vary", "Origin")
		}

		// Предварительный запрос браузера (preflight): отвечаем сразу, без проверки входа
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}

		next.ServeHTTP(w, r)
	})
}

// decodeJSON читает тело запроса не больше 64 КБ — гигабайтный JSON не положит сервер
func decodeJSON(w http.ResponseWriter, r *http.Request, v any) error {
	r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
	return json.NewDecoder(r.Body).Decode(v)
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}
