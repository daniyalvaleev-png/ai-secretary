package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"
)

func (api *mailAPI) calendarService() ScopedCalendarService {
	if api.app == nil {
		return nil
	}
	if api.app.ScopedCalendar != nil {
		return api.app.ScopedCalendar
	}
	if api.app.Calendar != nil && strings.TrimSpace(api.app.Calendar.URL) != "" && strings.TrimSpace(api.app.Calendar.APIKey) != "" {
		return api.app.Calendar
	}
	return nil
}

func (api *mailAPI) callerForRequest(r *http.Request) (calendarCaller, userSettings, error) {
	store := requestStore(r)
	settings, err := store.getSettings(r.Context())
	if err != nil {
		return calendarCaller{}, userSettings{}, err
	}
	sessionHash := hashToken(bearerToken(r))
	if len(sessionHash) > 16 {
		sessionHash = sessionHash[:16]
	}
	return calendarCaller{
		OwnerID:    store.ownerID,
		SessionRef: sessionHash,
		Timezone:   settings.Timezone,
		Language:   settings.Language,
	}, settings, nil
}

func writeCalendarError(w http.ResponseWriter, lang string, err error) {
	var disabled ErrNotConfigured
	var toolErr CalendarToolError
	switch {
	case errors.As(err, &disabled):
		writeJSON(w, http.StatusServiceUnavailable, map[string]any{
			"error": disabled.Error(),
			"code":  "calendar_not_configured",
		})
	case errors.Is(err, errCalendarUnavailable):
		msg := "сервис календаря временно недоступен"
		if strings.HasPrefix(strings.ToLower(lang), "en") {
			msg = "calendar service is temporarily unavailable"
		}
		writeJSON(w, http.StatusServiceUnavailable, map[string]any{
			"error": msg,
			"code":  "calendar_unavailable",
		})
	case errors.Is(err, errCalendarAuthFailed):
		msg := "ошибка авторизации сервиса календаря"
		if strings.HasPrefix(strings.ToLower(lang), "en") {
			msg = "calendar service authorization failed"
		}
		writeJSON(w, http.StatusServiceUnavailable, map[string]any{
			"error": msg,
			"code":  "calendar_auth_failed",
		})
	case errors.As(err, &toolErr):
		switch toolErr.Code {
		case "not_found":
			msg := "событие не найдено"
			if strings.HasPrefix(strings.ToLower(lang), "en") {
				msg = "calendar event not found"
			}
			writeJSON(w, http.StatusNotFound, map[string]any{"error": msg, "code": toolErr.Code})
		case "calendar_conflict":
			msg := "конфликт времени с существующими событиями календаря"
			if strings.HasPrefix(strings.ToLower(lang), "en") {
				msg = "time conflict with existing calendar events"
			}
			writeJSON(w, http.StatusConflict, map[string]any{
				"error":     msg,
				"code":      toolErr.Code,
				"conflicts": toolErr.Conflicts,
			})
		case "idempotency_conflict", "duplicate_external_id", "stale_revision":
			writeJSON(w, http.StatusConflict, map[string]any{
				"error": localizedCalendarCodeMessage(toolErr.Code, lang),
				"code":  toolErr.Code,
			})
		case "invalid_datetime", "invalid_timezone", "nonexistent_local_time", "ambiguous_local_time", "invalid_event":
			writeJSON(w, http.StatusBadRequest, map[string]any{
				"error": localizedCalendarCodeMessage(toolErr.Code, lang),
				"code":  toolErr.Code,
			})
		case "forbidden_scope":
			writeJSON(w, http.StatusForbidden, map[string]any{
				"error": localizedCalendarCodeMessage(toolErr.Code, lang),
				"code":  toolErr.Code,
			})
		case "calendar_outcome_unknown":
			writeJSON(w, http.StatusServiceUnavailable, map[string]any{
				"error": localizedCalendarCodeMessage(toolErr.Code, lang),
				"code":  toolErr.Code,
			})
		default:
			writeJSON(w, http.StatusBadGateway, map[string]any{
				"error": localizedCalendarCodeMessage("calendar_error", lang),
				"code":  "calendar_error",
			})
		}
	default:
		log.Print("scoped calendar operation failed")
		writeJSON(w, http.StatusInternalServerError, map[string]any{
			"error": "внутренняя ошибка календаря",
			"code":  "internal_error",
		})
	}
}

func localizedCalendarCodeMessage(code, lang string) string {
	en := strings.HasPrefix(strings.ToLower(lang), "en")
	switch code {
	case "nonexistent_local_time":
		if en {
			return "local time does not exist due to DST transition"
		}
		return "указанное локальное время не существует из-за перехода на летнее время"
	case "ambiguous_local_time":
		if en {
			return "local time is ambiguous due to DST transition; provide an explicit RFC3339 offset"
		}
		return "указанное локальное время неоднозначно при смене времени; укажите RFC3339 со смещением"
	case "invalid_timezone":
		if en {
			return "invalid IANA timezone"
		}
		return "некорректный часовой пояс IANA"
	case "invalid_datetime":
		if en {
			return "invalid date or time format"
		}
		return "некорректный формат даты или времени"
	case "invalid_event":
		if en {
			return "invalid calendar event parameters"
		}
		return "некорректные параметры календарного события"
	case "idempotency_conflict":
		if en {
			return "idempotency key was already used with different event parameters"
		}
		return "ключ идемпотентности уже использован с другими параметрами"
	case "duplicate_external_id":
		if en {
			return "an event with this external_id already exists"
		}
		return "событие с таким внешним идентификатором уже существует"
	case "stale_revision":
		if en {
			return "event was modified concurrently; refresh and retry"
		}
		return "событие изменилось в другом запросе; обновите данные"
	case "forbidden_scope":
		if en {
			return "calendar operation is not permitted"
		}
		return "недостаточно прав для календарной операции"
	case "calendar_outcome_unknown":
		if en {
			return "calendar write outcome is unknown; verify calendar before retrying"
		}
		return "исход записи в календарь неизвестен; проверьте календарь перед повтором"
	default:
		if en {
			return "calendar service error"
		}
		return "ошибка сервиса календаря"
	}
}

func validateOptionalTimezone(tz string) (string, error) {
	tz = strings.TrimSpace(tz)
	if tz == "" {
		return "", nil
	}
	if tz == "Local" || len(tz) > 64 {
		return "", CalendarToolError{Code: "invalid_timezone"}
	}
	if _, err := time.LoadLocation(tz); err != nil {
		return "", CalendarToolError{Code: "invalid_timezone"}
	}
	return tz, nil
}

// GET /api/calendar and GET /api/calendar/events
func (api *mailAPI) listCalendarEvents(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}

	q := r.URL.Query()
	tz, err := validateOptionalTimezone(q.Get("timezone"))
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	effectiveTZ := settings.Timezone
	if tz != "" {
		effectiveTZ = tz
	}

	searchQuery := strings.TrimSpace(q.Get("q"))
	from := strings.TrimSpace(q.Get("from"))
	to := strings.TrimSpace(q.Get("to"))

	if searchQuery != "" {
		res, err := svc.SearchScopedEvents(r.Context(), caller, searchQuery, from, to, effectiveTZ)
		if err != nil {
			writeCalendarError(w, settings.Language, err)
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"events":   res.Events,
			"timezone": res.Timezone,
			"query":    searchQuery,
		})
		return
	}

	if from == "" || to == "" {
		loc, locErr := time.LoadLocation(effectiveTZ)
		if locErr != nil {
			loc = time.UTC
		}
		now := time.Now().In(loc)
		if from == "" {
			from = now.Format("2006-01-02")
		}
		if to == "" {
			to = now.AddDate(0, 0, 7).Format("2006-01-02")
		}
	}

	res, err := svc.ListScopedEvents(r.Context(), caller, from, to, effectiveTZ)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"events":   res.Events,
		"timezone": res.Timezone,
		"from":     from,
		"to":       to,
	})
}

// GET /api/calendar/events/{id}
func (api *mailAPI) getCalendarEvent(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeCalendarError(w, settings.Language, CalendarToolError{Code: "not_found"})
		return
	}
	tz, err := validateOptionalTimezone(r.URL.Query().Get("timezone"))
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	ev, err := svc.GetScopedEvent(r.Context(), caller, id, tz)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	writeJSON(w, http.StatusOK, ev)
}

// POST /api/calendar/events
func (api *mailAPI) createCalendarEvent(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	var input struct {
		Title           string `json:"title"`
		Start           string `json:"start"`
		End             string `json:"end"`
		DurationMinutes int    `json:"duration_minutes"`
		Description     string `json:"description"`
		Free            bool   `json:"free"`
		ExternalID      string `json:"external_id"`
		Timezone        string `json:"timezone"`
		IdempotencyKey  string `json:"idempotency_key"`
		AllowConflicts  bool   `json:"allow_conflicts"`
	}
	if !decodeMailInput(w, r, &input) {
		return
	}
	tz, err := validateOptionalTimezone(input.Timezone)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	idemKey := strings.TrimSpace(input.IdempotencyKey)
	if idemKey == "" {
		idemKey = strings.TrimSpace(r.Header.Get("Idempotency-Key"))
	}

	token := bearerToken(r)
	opCtx, stopSession := sessionOperationContext(r.Context(), token, caller.OwnerID)
	defer stopSession()
	if opCtx.Err() != nil {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	params := calendarCreateParams{
		Title:            input.Title,
		Start:            input.Start,
		End:              input.End,
		DurationMinutes:  input.DurationMinutes,
		Description:      input.Description,
		Free:             input.Free,
		ExternalID:       input.ExternalID,
		Source:           "manual",
		Timezone:         tz,
		IdempotencyKey:   idemKey,
		RejectOnConflict: !input.AllowConflicts,
	}
	if api.app.Jobs != nil {
		result, ok := api.queueCalendar(w, r, caller, "calendar_create", queuedCalendar{Create: params})
		if ok {
			writeJSON(w, http.StatusCreated, result)
		}
		return
	}
	created, err := svc.CreateScopedEvent(opCtx, caller, params)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}

	api.publishScopedEvent(r.Context(), ScopedEvent{
		Type:          "calendar.event_created",
		OwnerID:       caller.OwnerID,
		AggregateType: "calendar_event",
		AggregateID:   created.Event.ID,
		Revision:      created.Event.Revision,
		Status:        "created",
		Text:          localizedCalendarAddedText(settings.Language),
	})

	writeJSON(w, http.StatusCreated, created)
}

// PATCH/PUT /api/calendar/events/{id}
func (api *mailAPI) updateCalendarEvent(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeCalendarError(w, settings.Language, CalendarToolError{Code: "not_found"})
		return
	}
	var input struct {
		Title            *string `json:"title"`
		Start            *string `json:"start"`
		End              *string `json:"end"`
		Description      *string `json:"description"`
		Free             *bool   `json:"free"`
		Timezone         *string `json:"timezone"`
		ExpectedRevision *int64  `json:"expected_revision"`
		AllowConflicts   bool    `json:"allow_conflicts"`
	}
	if !decodeMailInput(w, r, &input) {
		return
	}
	if input.Timezone != nil {
		tz, err := validateOptionalTimezone(*input.Timezone)
		if err != nil {
			writeCalendarError(w, settings.Language, err)
			return
		}
		input.Timezone = &tz
	}

	token := bearerToken(r)
	opCtx, stopSession := sessionOperationContext(r.Context(), token, caller.OwnerID)
	defer stopSession()
	if opCtx.Err() != nil {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	params := calendarUpdateParams{
		Title:            input.Title,
		Start:            input.Start,
		End:              input.End,
		Description:      input.Description,
		Free:             input.Free,
		Timezone:         input.Timezone,
		ExpectedRevision: input.ExpectedRevision,
		RejectOnConflict: !input.AllowConflicts,
	}
	if api.app.Jobs != nil {
		result, ok := api.queueCalendar(w, r, caller, "calendar_update", queuedCalendar{ID: id, Update: params})
		if ok {
			writeJSON(w, http.StatusOK, result)
		}
		return
	}
	updated, err := svc.UpdateScopedEvent(opCtx, caller, id, params)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}

	api.publishScopedEvent(r.Context(), ScopedEvent{
		Type:          "calendar.event_updated",
		OwnerID:       caller.OwnerID,
		AggregateType: "calendar_event",
		AggregateID:   updated.Event.ID,
		Revision:      updated.Event.Revision,
		Status:        "updated",
	})

	writeJSON(w, http.StatusOK, updated)
}

// DELETE /api/calendar/events/{id}
func (api *mailAPI) deleteCalendarEvent(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" {
		writeCalendarError(w, settings.Language, CalendarToolError{Code: "not_found"})
		return
	}

	token := bearerToken(r)
	opCtx, stopSession := sessionOperationContext(r.Context(), token, caller.OwnerID)
	defer stopSession()
	if opCtx.Err() != nil {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	if api.app.Jobs != nil {
		_, ok := api.queueCalendar(w, r, caller, "calendar_delete", queuedCalendar{ID: id})
		if ok {
			w.WriteHeader(http.StatusNoContent)
		}
		return
	}
	if err := svc.DeleteScopedEvent(opCtx, caller, id); err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}

	// Clean up any Core email->calendar link pointing at the deleted event so the owner
	// does not retain an orphaned broken link and can re-add the email if desired.
	_ = unlinkDeletedCalendarEvent(context.Background(), db, caller.OwnerID, id)

	api.publishScopedEvent(context.Background(), ScopedEvent{
		Type:          "calendar.event_deleted",
		OwnerID:       caller.OwnerID,
		AggregateType: "calendar_event",
		AggregateID:   id,
		Status:        "deleted",
	})

	w.WriteHeader(http.StatusNoContent)
}

// POST /api/calendar/conflicts
func (api *mailAPI) checkCalendarConflicts(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	var input struct {
		Start           string `json:"start"`
		End             string `json:"end"`
		DurationMinutes int    `json:"duration_minutes"`
		ExcludeEventID  string `json:"exclude_event_id"`
		Timezone        string `json:"timezone"`
	}
	if !decodeMailInput(w, r, &input) {
		return
	}
	tz, err := validateOptionalTimezone(input.Timezone)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	res, err := svc.CheckScopedConflicts(r.Context(), caller, input.Start, input.End, input.DurationMinutes, input.ExcludeEventID, tz)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

// GET /api/calendar/free-slots
func (api *mailAPI) findCalendarFreeSlots(w http.ResponseWriter, r *http.Request) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}
	q := r.URL.Query()
	tz, err := validateOptionalTimezone(q.Get("timezone"))
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	effectiveTZ := settings.Timezone
	if tz != "" {
		effectiveTZ = tz
	}
	date := strings.TrimSpace(q.Get("date"))
	if date == "" {
		loc, locErr := time.LoadLocation(effectiveTZ)
		if locErr != nil {
			loc = time.UTC
		}
		date = time.Now().In(loc).Format("2006-01-02")
	}
	var dur int
	if raw := strings.TrimSpace(q.Get("duration_minutes")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil || parsed <= 0 {
			writeCalendarError(w, settings.Language, CalendarToolError{Code: "invalid_event"})
			return
		}
		dur = parsed
	}
	var wsPtr, wePtr *int
	if raw := strings.TrimSpace(q.Get("work_start_hour")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil {
			writeCalendarError(w, settings.Language, CalendarToolError{Code: "invalid_event"})
			return
		}
		wsPtr = &parsed
	}
	if raw := strings.TrimSpace(q.Get("work_end_hour")); raw != "" {
		parsed, err := strconv.Atoi(raw)
		if err != nil {
			writeCalendarError(w, settings.Language, CalendarToolError{Code: "invalid_event"})
			return
		}
		wePtr = &parsed
	}
	res, err := svc.FindScopedFreeSlots(r.Context(), caller, date, dur, wsPtr, wePtr, tz)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	writeJSON(w, http.StatusOK, res)
}

// POST /api/emails/{id}/calendar — links and creates a calendar event from an owned email.
// Ownership of the email is already enforced by withMessage (404 for foreign emails).
func (api *mailAPI) addMessageToCalendar(w http.ResponseWriter, r *http.Request, store mailStore, message scopedMessage) {
	svc := api.calendarService()
	if svc == nil {
		writeCalendarError(w, "ru", ErrNotConfigured{"сервис календаря"})
		return
	}
	caller, settings, err := api.callerForRequest(r)
	if err != nil {
		writeActionError(w, err)
		return
	}

	var input struct {
		Title           string `json:"title"`
		Start           string `json:"start"`
		End             string `json:"end"`
		DurationMinutes int    `json:"duration_minutes"`
		Description     string `json:"description"`
		Timezone        string `json:"timezone"`
		AllowConflicts  bool   `json:"allow_conflicts"`
	}
	if r.Body != nil {
		rawBody, readErr := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<10))
		if readErr != nil {
			writeError(w, http.StatusBadRequest, "недопустимые поля или формат JSON")
			return
		}
		if len(bytes.TrimSpace(rawBody)) > 0 {
			r.Body = io.NopCloser(bytes.NewReader(rawBody))
			if !decodeMailInput(w, r, &input) {
				return
			}
		}
	}

	title := strings.TrimSpace(input.Title)
	if title == "" {
		title = strings.TrimSpace(message.MeetingTitle)
	}
	if title == "" {
		title = strings.TrimSpace(message.Subject)
	}
	start := strings.TrimSpace(input.Start)
	if start == "" {
		start = strings.TrimSpace(message.MeetingStart)
	}
	end := strings.TrimSpace(input.End)
	if end == "" {
		end = strings.TrimSpace(message.MeetingEnd)
	}
	if start == "" {
		msg := "в письме нет встречи с временем"
		if strings.HasPrefix(strings.ToLower(settings.Language), "en") {
			msg = "message has no meeting time"
		}
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": msg, "code": "no_meeting"})
		return
	}
	desc := strings.TrimSpace(input.Description)
	if desc == "" {
		desc = fmt.Sprintf("Из письма от %s: %s", message.From, message.Subject)
		if strings.HasPrefix(strings.ToLower(settings.Language), "en") {
			desc = fmt.Sprintf("From email by %s: %s", message.From, message.Subject)
		}
	}
	tz, err := validateOptionalTimezone(input.Timezone)
	if err != nil {
		writeCalendarError(w, settings.Language, err)
		return
	}
	effectiveTZ := settings.Timezone
	if tz != "" {
		effectiveTZ = tz
	}

	// Atomically claim the email->calendar link before contacting calendar-mcp so concurrent
	// or repeated requests can never create duplicate events.
	idemKey := fmt.Sprintf("owner:%d:message:%d", store.ownerID, message.ID)
	var queued durableJob
	var onClaim []func(*sql.Tx) error
	if api.app.Jobs != nil {
		p := queuedCalendar{Timezone: settings.Timezone, Language: settings.Language, Create: calendarCreateParams{Title: title, Start: start, End: end, DurationMinutes: input.DurationMinutes, Description: desc, Source: "email", SourceRef: fmt.Sprintf("message:%d", message.ID), Timezone: effectiveTZ, IdempotencyKey: idemKey, RejectOnConflict: !input.AllowConflicts}}
		onClaim = append(onClaim, func(tx *sql.Tx) error {
			var revision int64
			if err := tx.QueryRowContext(r.Context(), "SELECT revision FROM messages WHERE owner_id=? AND id=?", store.ownerID, message.ID).Scan(&revision); err != nil {
				return err
			}
			var err error
			queued, err = api.app.Jobs.enqueueTx(r.Context(), tx, durableJob{OwnerID: store.ownerID, AccountID: message.AccountID, MessageID: message.ID, Kind: "calendar_message", Key: jobKey(message.ID, revision), Priority: 10, MaxAttempts: 3, SessionHash: hashToken(bearerToken(r)), Revision: revision, Payload: encodeCalendar(p)})
			return err
		})
	}
	claimErrCode, err := claimMessageCalendarLink(r.Context(), store.db, store.ownerID, message.ID, idemKey, title, effectiveTZ, onClaim...)
	if err != nil {
		if claimErrCode != "" {
			writeJSON(w, http.StatusConflict, map[string]any{
				"error": err.Error(),
				"code":  claimErrCode,
			})
			return
		}
		queueError(w, err)
		return
	}
	if api.app.Jobs != nil {
		created, ok := api.waitCalendarJob(w, r, queued, settings.Language)
		if !ok {
			return
		}
		updatedMsg, err := store.get(r.Context(), message.ID)
		if err != nil {
			writeActionError(w, err)
			return
		}
		writeJSON(w, http.StatusCreated, map[string]any{"event": created.Event, "conflicts": created.Conflicts, "message": updatedMsg, "uid": updatedMsg.ID, "id": updatedMsg.ID})
		return
	}

	token := bearerToken(r)
	opCtx, stopSession := sessionOperationContext(r.Context(), token, store.ownerID)
	defer stopSession()
	if opCtx.Err() != nil {
		_ = finalizeMessageCalendarFailure(context.Background(), store.db, store.ownerID, message.ID, "failed", "session_revoked")
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	created, err := svc.CreateScopedEvent(opCtx, caller, calendarCreateParams{
		Title:            title,
		Start:            start,
		End:              end,
		DurationMinutes:  input.DurationMinutes,
		Description:      desc,
		Source:           "email",
		SourceRef:        fmt.Sprintf("message:%d", message.ID),
		Timezone:         effectiveTZ,
		IdempotencyKey:   idemKey,
		RejectOnConflict: !input.AllowConflicts,
	})
	if err != nil {
		var toolErr CalendarToolError
		finalStatus := "failed"
		errCode := "calendar_unavailable"
		if errors.As(err, &toolErr) {
			errCode = toolErr.Code
			if toolErr.Uncertain {
				finalStatus = "unknown"
			}
		} else if errors.Is(err, errCalendarAuthFailed) {
			errCode = "calendar_auth_failed"
		}
		_ = finalizeMessageCalendarFailure(context.Background(), store.db, store.ownerID, message.ID, finalStatus, errCode)
		writeCalendarError(w, settings.Language, err)
		return
	}

	updatedMsg, err := finalizeMessageCalendarSuccess(context.Background(), store, message.ID, created, effectiveTZ)
	if err != nil {
		writeActionError(w, err)
		return
	}

	api.publishScopedEvent(context.Background(), ScopedEvent{
		Type:          "calendar.event_created",
		OwnerID:       store.ownerID,
		AccountID:     updatedMsg.AccountID,
		AggregateType: "message",
		AggregateID:   strconv.FormatInt(updatedMsg.ID, 10),
		UID:           updatedMsg.ID,
		Revision:      updatedMsg.Revision,
		Status:        updatedMsg.Status,
		Text:          localizedCalendarAddedText(settings.Language),
	})

	writeJSON(w, http.StatusCreated, map[string]any{
		"event":     created.Event,
		"conflicts": created.Conflicts,
		"message":   updatedMsg,
		"uid":       updatedMsg.ID,
		"id":        updatedMsg.ID,
	})
}

func localizedCalendarAddedText(lang string) string {
	if strings.HasPrefix(strings.ToLower(lang), "en") {
		return "Added to calendar"
	}
	return "Добавлено в календарь"
}

func claimMessageCalendarLink(ctx context.Context, database *sql.DB, ownerID, messageID int64, idemKey, title, tz string, onClaim ...func(*sql.Tx) error) (string, error) {
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()

	var msgCalID, msgCalStatus string
	err = tx.QueryRowContext(ctx, `SELECT calendar_event_id, calendar_status FROM messages
		WHERE owner_id=? AND id=? AND deleted_at IS NULL`, ownerID, messageID).Scan(&msgCalID, &msgCalStatus)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrEmailNotFound
	}
	if err != nil {
		return "", err
	}
	if msgCalID != "" || msgCalStatus == "created" {
		return "already_in_calendar", ErrAlreadyInCalendar
	}
	if msgCalStatus == "adding" {
		return "calendar_operation_pending", errors.New("событие уже добавляется в календарь")
	}
	if msgCalStatus == "unknown" {
		return "calendar_outcome_unknown", errors.New("исход предыдущего добавления в календарь неизвестен; проверьте календарь")
	}

	var existingStatus, existingEventID string
	err = tx.QueryRowContext(ctx, `SELECT status, calendar_event_id FROM message_calendar_links
		WHERE owner_id=? AND message_id=?`, ownerID, messageID).Scan(&existingStatus, &existingEventID)
	if err == nil {
		switch existingStatus {
		case "created":
			return "already_in_calendar", ErrAlreadyInCalendar
		case "adding":
			return "calendar_operation_pending", errors.New("событие уже добавляется в календарь")
		case "unknown":
			return "calendar_outcome_unknown", errors.New("исход предыдущего добавления в календарь неизвестен; проверьте календарь")
		}
		if _, err = tx.ExecContext(ctx, `UPDATE message_calendar_links
			SET status='adding', idempotency_key=?, title=?, timezone=?, last_error_code='', updated_at=unixepoch()
			WHERE owner_id=? AND message_id=?`, idemKey, title, tz, ownerID, messageID); err != nil {
			return "", err
		}
	} else if errors.Is(err, sql.ErrNoRows) {
		if _, err = tx.ExecContext(ctx, `INSERT INTO message_calendar_links(
			owner_id, message_id, idempotency_key, status, title, timezone)
			VALUES(?, ?, ?, 'adding', ?, ?)`, ownerID, messageID, idemKey, title, tz); err != nil {
			return "", err
		}
	} else {
		return "", err
	}

	if _, err = tx.ExecContext(ctx, `UPDATE messages SET calendar_status='adding', revision=revision+1
		WHERE owner_id=? AND id=? AND deleted_at IS NULL`, ownerID, messageID); err != nil {
		return "", err
	}

	for _, apply := range onClaim {
		if err = apply(tx); err != nil {
			return "", err
		}
	}
	return "", tx.Commit()
}

func finalizeMessageCalendarFailure(ctx context.Context, database *sql.DB, ownerID, messageID int64, status, errCode string) error {
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `UPDATE message_calendar_links
		SET status=?, last_error_code=?, updated_at=unixepoch()
		WHERE owner_id=? AND message_id=? AND status='adding'`, status, errCode, ownerID, messageID); err != nil {
		return err
	}
	msgStatus := ""
	if status == "unknown" {
		msgStatus = "unknown"
	} else if status == "failed" {
		msgStatus = "failed"
	}
	if _, err = tx.ExecContext(ctx, `UPDATE messages SET calendar_status=?, revision=revision+1
		WHERE owner_id=? AND id=? AND calendar_status='adding'`, msgStatus, ownerID, messageID); err != nil {
		return err
	}
	return tx.Commit()
}

func finalizeMessageCalendarSuccess(ctx context.Context, store mailStore, messageID int64, created createdEvent, tz string) (scopedMessage, error) {
	conflictsJSON, _ := json.Marshal(created.Conflicts)
	tx, err := store.db.BeginTx(ctx, nil)
	if err != nil {
		return scopedMessage{}, err
	}
	defer tx.Rollback()

	if _, err = tx.ExecContext(ctx, `UPDATE message_calendar_links
		SET status='created', calendar_event_id=?, title=?, start_rfc3339=?, end_rfc3339=?,
		    timezone=?, conflicts_json=?, last_error_code='', updated_at=unixepoch()
		WHERE owner_id=? AND message_id=?`,
		created.Event.ID, created.Event.Title, created.Event.StartRFC3339, created.Event.EndRFC3339,
		tz, string(conflictsJSON), store.ownerID, messageID); err != nil {
		return scopedMessage{}, err
	}
	if _, err = tx.ExecContext(ctx, `UPDATE messages
		SET calendar_event_id=?, calendar_status='created',
		    meeting_title=CASE WHEN meeting_title='' THEN ? ELSE meeting_title END,
		    meeting_start=CASE WHEN meeting_start='' THEN ? ELSE meeting_start END,
		    meeting_end=CASE WHEN meeting_end='' THEN ? ELSE meeting_end END,
		    revision=revision+1
		WHERE owner_id=? AND id=? AND deleted_at IS NULL`,
		created.Event.ID, created.Event.Title, created.Event.Start, created.Event.End, store.ownerID, messageID); err != nil {
		return scopedMessage{}, err
	}
	if err = tx.Commit(); err != nil {
		return scopedMessage{}, err
	}
	return store.get(ctx, messageID)
}

func unlinkDeletedCalendarEvent(ctx context.Context, database *sql.DB, ownerID int64, calendarEventID string) error {
	if database == nil || ownerID <= 0 || strings.TrimSpace(calendarEventID) == "" {
		return nil
	}
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, `UPDATE messages
		SET calendar_event_id='', calendar_status='', revision=revision+1
		WHERE owner_id=? AND calendar_event_id=? AND deleted_at IS NULL`, ownerID, calendarEventID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `DELETE FROM message_calendar_links
		WHERE owner_id=? AND calendar_event_id=?`, ownerID, calendarEventID); err != nil {
		return err
	}
	return tx.Commit()
}
