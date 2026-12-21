package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/mail"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

var errStalePreview = errors.New("письмо или черновик изменились, обновите предпросмотр")

type mailAPI struct {
	app        *App
	previewKey [32]byte
}

type mailPreview struct {
	MessageID int64  `json:"message_id"`
	AccountID int64  `json:"account_id"`
	Revision  int64  `json:"revision"`
	From      string `json:"from"`
	To        string `json:"to"`
	Subject   string `json:"subject"`
	Draft     string `json:"draft"`
	ExpiresAt int64  `json:"expires_at"`
	Token     string `json:"preview_token,omitempty"`
}

func newMailAPI(app *App) *mailAPI {
	api := &mailAPI{app: app}
	if _, err := rand.Read(api.previewKey[:]); err != nil {
		panic("cannot initialize preview signing key")
	}
	return api
}

func writeActionError(w http.ResponseWriter, err error) {
	var wrong ErrWrongStatus
	var disabled ErrNotConfigured
	switch {
	case errors.Is(err, ErrEmailNotFound), errors.Is(err, errAccountNotFound):
		writeError(w, http.StatusNotFound, err.Error())
	case errors.As(err, &wrong):
		writeJSON(w, http.StatusConflict, map[string]string{"error": wrong.Error(), "status": wrong.Status})
	case errors.Is(err, errStalePreview), errors.Is(err, errAccountConflict), errors.Is(err, errSettingsConflict):
		writeError(w, http.StatusConflict, err.Error())
	case errors.Is(err, ErrBadDraft), errors.Is(err, errInvalidAccount), errors.Is(err, errInvalidSettings),
		errors.Is(err, errBlockedMailHost), errors.Is(err, errInvalidMailHost):
		writeError(w, http.StatusBadRequest, err.Error())
	case errors.As(err, &disabled):
		writeError(w, http.StatusServiceUnavailable, err.Error())
	default:
		log.Print("scoped mail operation failed")
		writeError(w, http.StatusInternalServerError, "внутренняя ошибка")
	}
}

func requestStore(r *http.Request) mailStore {
	return mailStore{db: db, ownerID: currentUser(r).ID}
}

func parseID(w http.ResponseWriter, value string) (int64, bool) {
	id, err := strconv.ParseInt(value, 10, 64)
	if err != nil || id < 1 {
		writeError(w, http.StatusBadRequest, "идентификатор должен быть положительным целым")
		return 0, false
	}
	return id, true
}

func handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func handleListEmails(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	store := requestStore(r)
	filters := r.URL.Query()
	status, query := filters.Get("status"), strings.TrimSpace(filters.Get("q"))
	if status != "" && !allowedStatuses[status] {
		writeError(w, 400, "неизвестный status")
		return
	}
	if utf8.RuneCountInString(query) > 256 {
		writeError(w, 400, "запрос поиска длиннее 256 символов")
		return
	}
	limit := 50
	if raw := filters.Get("limit"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > 500 {
			writeError(w, 400, "limit — число от 1 до 500")
			return
		}
		limit = n
	}
	var accountID int64
	if raw := filters.Get("account_id"); raw != "" {
		id, ok := parseID(w, raw)
		if !ok {
			return
		}
		if _, err := store.account(ctx, id); err != nil {
			writeActionError(w, err)
			return
		}
		accountID = id
	}
	messages, err := store.list(ctx, accountID, status, query, limit)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, messages)
}

type messageAction func(http.ResponseWriter, *http.Request, mailStore, scopedMessage)

// Resolve under the session owner before doing validation that could distinguish
// missing from foreign resources, and scope every subsequent write independently.
func withMessage(action messageAction) http.Handler {
	return requireSession(func(w http.ResponseWriter, r *http.Request) {
		id, ok := parseID(w, r.PathValue("id"))
		if !ok {
			return
		}
		store := requestStore(r)
		message, err := store.get(r.Context(), id)
		if err != nil {
			writeActionError(w, err)
			return
		}
		action(w, r, store, message)
	})
}

func getMessage(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
	writeJSON(w, 200, message)
}

func changeMessageStatus(to string, from ...string) messageAction {
	return func(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
		updated, err := store.update(r.Context(), message.ID, 0, "status=?", []any{to}, from...)
		if err != nil {
			writeActionError(w, err)
			return
		}
		writeJSON(w, 200, updated)
	}
}

func deleteMessage(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
	if message.CalendarStatus == "adding" {
		writeActionError(w, errAccountConflict)
		return
	}
	_, err := store.update(r.Context(), message.ID, message.Revision, "deleted_at=unixepoch()", nil,
		"pending", "confirmed", "rejected", "done", "drafting", "draft_ready", "draft_failed", "approved", "skipped", "sent", "spam")
	if err != nil {
		writeActionError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func decodeMailInput(w http.ResponseWriter, r *http.Request, target any) bool {
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(target); err != nil {
		writeError(w, 400, "недопустимые поля или формат JSON")
		return false
	}
	var extra json.RawMessage
	if err := decoder.Decode(&extra); err != io.EOF {
		writeError(w, 400, "ожидается один объект JSON")
		return false
	}
	return true
}

func editMessageDraft(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
	var input struct {
		Draft            string `json:"draft"`
		ExpectedRevision *int64 `json:"expected_revision"`
	}
	if !decodeMailInput(w, r, &input) {
		return
	}
	if input.ExpectedRevision != nil && *input.ExpectedRevision != message.Revision {
		writeActionError(w, errStalePreview)
		return
	}
	draft := strings.TrimSpace(input.Draft)
	if draft == "" || utf8.RuneCountInString(draft) > 5000 {
		writeActionError(w, ErrBadDraft)
		return
	}
	updated, err := store.update(r.Context(), message.ID, message.Revision, "status='draft_ready',draft=?", []any{draft},
		"pending", "draft_failed", "draft_ready")
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, updated)
}

func (api *mailAPI) draft(from ...string) messageAction {
	return func(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
		if api.app.AgentURL == "" || api.app.AgentKey == "" {
			writeActionError(w, ErrNotConfigured{"изолированный агент черновиков"})
			return
		}
		if api.app.Jobs != nil {
			claimed, err := api.app.Jobs.claimMessage(r.Context(), message, store.ownerID, "draft", hashToken(bearerToken(r)), 0, from...)
			if err != nil {
				queueError(w, err)
				return
			}
			writeJSON(w, 202, claimed)
			return
		}
		settings, err := store.getSettings(r.Context())
		if err != nil {
			settings = defaultUserSettings()
		}
		claimed, err := store.update(r.Context(), message.ID, message.Revision, "status='drafting'", nil, from...)
		if err != nil {
			writeActionError(w, err)
			return
		}
		token := bearerToken(r)
		sessionHash := hashToken(token)
		if len(sessionHash) > 16 {
			sessionHash = sessionHash[:16]
		}
		api.app.background(func() {
			parent := api.app.RuntimeContext
			if parent == nil {
				parent = context.Background()
			}
			opCtx, stopSession := sessionOperationContext(parent, token, store.ownerID)
			defer stopSession()

			var result draftResponse
			var err error
			if opCtx.Err() != nil {
				err = opCtx.Err()
			} else {
				result, err = requestScopedDraftCtx(opCtx, api.app.AgentURL, api.app.AgentKey, claimed, settings)
			}
			status, draft := "draft_failed", claimed.Draft
			meetingTitle, meetingStart, meetingEnd, calendarNote := claimed.MeetingTitle, claimed.MeetingStart, claimed.MeetingEnd, claimed.CalendarNote
			if err == nil && opCtx.Err() == nil && result.UID == claimed.ID && result.Problems == "" && strings.TrimSpace(result.Draft) != "" && utf8.RuneCountInString(result.Draft) <= 5000 {
				status, draft = "draft_ready", applyOwnerSignature(result.Draft, settings.AI.Signature)
				if settings.Automation.ExtractMeetings && result.Meeting != nil && strings.TrimSpace(result.Meeting.Start) != "" {
					meetingTitle = strings.TrimSpace(result.Meeting.Title)
					meetingStart = strings.TrimSpace(result.Meeting.Start)
					meetingEnd = strings.TrimSpace(result.Meeting.End)
					calendarNote = api.checkMeetingAvailabilityNote(opCtx, store.ownerID, sessionHash, settings, meetingStart, meetingEnd)
				}
			}
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			updated, updateErr := store.update(ctx, claimed.ID, claimed.Revision,
				"status=?,draft=?,meeting_title=?,meeting_start=?,meeting_end=?,calendar_note=?",
				[]any{status, draft, meetingTitle, meetingStart, meetingEnd, calendarNote}, "drafting")
			if updateErr != nil {
				log.Print("scoped draft result was not recorded")
				return
			}
			eventType := "message.draft_failed"
			eventText := "Черновик не получился — можно повторить"
			if strings.HasPrefix(strings.ToLower(settings.Language), "en") {
				eventText = "Draft generation failed — you can retry"
			}
			if status == "draft_ready" {
				eventType = "message.draft_ready"
				eventText = "Черновик готов"
				if strings.HasPrefix(strings.ToLower(settings.Language), "en") {
					eventText = "Draft ready"
				}
			}
			api.publishScopedEvent(ctx, ScopedEvent{
				Type:          eventType,
				OwnerID:       store.ownerID,
				AccountID:     updated.AccountID,
				AggregateType: "message",
				AggregateID:   strconv.FormatInt(updated.ID, 10),
				UID:           updated.ID,
				Revision:      updated.Revision,
				Status:        updated.Status,
				Text:          eventText,
				Important:     true,
			})
		})
		writeJSON(w, 202, claimed)
	}
}

// checkMeetingAvailabilityNote checks owner-scoped Calendar MCP availability from Core
// (never from Agent) and produces a safe localized note without mutating the calendar.
func (api *mailAPI) checkMeetingAvailabilityNote(parent context.Context, ownerID int64, sessionRef string, settings userSettings, start, end string) string {
	svc := api.calendarService()
	if svc == nil || parent.Err() != nil {
		return ""
	}
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	en := strings.HasPrefix(strings.ToLower(settings.Language), "en")
	res, err := svc.CheckScopedConflicts(ctx, calendarCaller{
		OwnerID:    ownerID,
		SessionRef: sessionRef,
		Timezone:   settings.Timezone,
		Language:   settings.Language,
	}, start, end, 60, "", settings.Timezone)
	if err != nil {
		if en {
			return "Calendar: availability_unknown (calendar service unavailable)"
		}
		return "Календарь: availability_unknown (сервис календаря недоступен)"
	}
	if res.HasConflicts {
		if en {
			return fmt.Sprintf("Calendar: BUSY (%d conflict(s))", len(res.Conflicts))
		}
		return fmt.Sprintf("Календарь: ЗАНЯТО (пересечений: %d)", len(res.Conflicts))
	}
	if en {
		return "Calendar: FREE"
	}
	return "Календарь: СВОБОДНО"
}

func (api *mailAPI) buildPreview(r *http.Request, store mailStore, m scopedMessage, expiresAt int64) (mailAccount, mailPreview, error) {
	if m.Status != "draft_ready" {
		return mailAccount{}, mailPreview{}, ErrWrongStatus{m.Status}
	}
	if strings.TrimSpace(m.Draft) == "" {
		return mailAccount{}, mailPreview{}, ErrBadDraft
	}
	account, err := store.account(r.Context(), m.AccountID)
	if err != nil {
		return account, mailPreview{}, err
	}
	if account.Archived || !account.Enabled {
		return account, mailPreview{}, fmt.Errorf("%w: почтовый аккаунт отключён или архивирован", errAccountConflict)
	}
	recipient, err := mail.ParseAddress(m.From)
	if err != nil {
		return account, mailPreview{}, errors.New("invalid stored recipient")
	}
	subject := m.Subject
	if !strings.HasPrefix(strings.ToLower(subject), "re:") {
		subject = "Re: " + subject
	}
	preview := mailPreview{MessageID: m.ID, AccountID: m.AccountID, Revision: m.Revision,
		From: account.Sender, To: recipient.Address, Subject: subject, Draft: m.Draft, ExpiresAt: expiresAt}
	payload, err := json.Marshal(preview)
	if err != nil {
		return account, mailPreview{}, err
	}
	mac := hmac.New(sha256.New, api.previewKey[:])
	mac.Write([]byte(hashToken(bearerToken(r))))
	mac.Write([]byte(strconv.FormatInt(store.ownerID, 10)))
	mac.Write([]byte(fmt.Sprintf(":%d:", account.ConfigRevision)))
	mac.Write(payload)
	preview.Token = strconv.FormatInt(expiresAt, 10) + ":" + hex.EncodeToString(mac.Sum(nil))
	return account, preview, nil
}

func (api *mailAPI) preview(w http.ResponseWriter, r *http.Request, store mailStore, m scopedMessage) {
	_, preview, err := api.buildPreview(r, store, m, time.Now().Add(5*time.Minute).Unix())
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, preview)
}

func (api *mailAPI) send(w http.ResponseWriter, r *http.Request, store mailStore, m scopedMessage) {
	// The old process-wide Mailer is deliberately never used by this handler.
	if api.app.SendOwnedMail == nil {
		writeActionError(w, ErrNotConfigured{"отправка для почтового аккаунта"})
		return
	}
	var input struct {
		PreviewToken string `json:"preview_token"`
	}
	if !decodeMailInput(w, r, &input) {
		return
	}
	expires, _, ok := strings.Cut(input.PreviewToken, ":")
	expiry, parseErr := strconv.ParseInt(expires, 10, 64)
	if !ok || parseErr != nil || expiry <= time.Now().Unix() {
		writeActionError(w, errStalePreview)
		return
	}
	_, release, err := api.app.accountOperations().acquire(r.Context(), accountGuardKey{store.ownerID, m.AccountID}, false, false)
	if err != nil {
		writeActionError(w, err)
		return
	}
	handedOff := false
	defer func() {
		if !handedOff {
			release()
		}
	}()
	token := bearerToken(r)
	if u, valid := userBySession(token); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	account, preview, err := api.buildPreview(r, store, m, expiry)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if !hmac.Equal([]byte(input.PreviewToken), []byte(preview.Token)) {
		writeActionError(w, errStalePreview)
		return
	}
	if _, err = mail.ParseAddress(account.Sender); err != nil {
		writeActionError(w, ErrNotConfigured{"адрес отправителя почтового аккаунта"})
		return
	}
	if api.app.Jobs != nil {
		// The transaction rechecks the account revision; release the in-memory gate
		// before the worker can claim the new job.
		release()
		handedOff = true
		claimed, err := api.app.Jobs.claimMessage(r.Context(), m, store.ownerID, "send", hashToken(token), account.ConfigRevision, "draft_ready")
		if err != nil {
			queueError(w, err)
			return
		}
		writeJSON(w, 202, claimed)
		return
	}
	claimed, err := store.update(r.Context(), m.ID, m.Revision, "status='sending'", nil, "draft_ready")
	if err != nil {
		writeActionError(w, err)
		return
	}
	preview.Token = ""
	handedOff = true
	api.app.background(func() {
		defer release()
		parent := api.app.RuntimeContext
		if parent == nil {
			parent = context.Background()
		}
		ctx, cancel := context.WithTimeout(parent, 30*time.Second)
		defer cancel()
		ctx, stopSession := sessionOperationContext(ctx, token, store.ownerID)
		defer stopSession()
		outcome := "draft_ready"
		if ctx.Err() == nil {
			err := api.app.SendOwnedMail(ctx, account, preview)
			outcome = "sent"
			if err != nil {
				outcome = "send_unknown"
			}
		} // an external side effect may already have occurred
		done, release := context.WithTimeout(context.Background(), 5*time.Second)
		defer release()
		updated, updateErr := store.update(done, claimed.ID, claimed.Revision, "status=?", []any{outcome}, "sending")
		if updateErr != nil {
			log.Print("scoped send result was not recorded")
			return
		}
		evType := "message.send_failed"
		if outcome == "sent" {
			evType = "message.sent"
		} else if outcome == "send_unknown" {
			evType = "message.send_unknown"
		}
		api.publishScopedEvent(done, ScopedEvent{
			Type:          evType,
			OwnerID:       store.ownerID,
			AccountID:     updated.AccountID,
			AggregateType: "message",
			AggregateID:   strconv.FormatInt(updated.ID, 10),
			UID:           updated.ID,
			Revision:      updated.Revision,
			Status:        updated.Status,
			Important:     outcome != "sent",
		})
	})
	writeJSON(w, 202, claimed)
}

func unavailableScopedIntegration(w http.ResponseWriter, r *http.Request) {
	writeError(w, 503, "интеграция заблокирована до изоляции владельцев")
}
