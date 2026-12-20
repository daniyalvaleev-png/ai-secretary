package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Формат времени для отображения: локальное время без секунд по поясу владельца.
// Наряду с ним всегда отдаётся однозначный RFC3339 (start_rfc3339 / end_rfc3339).
const timeLayout = "2006-01-02 15:04"

var (
	weekdaysRU = [...]string{"воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"}
	weekdaysEN = [...]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
)

func weekdayName(w time.Weekday, lang string) string {
	if lang == "en" {
		return weekdaysEN[w]
	}
	return weekdaysRU[w]
}

// tools — owner-scoped MCP-инструменты поверх ScopedCalendar.
type tools struct {
	cal ScopedCalendar
	loc *time.Location
	now func() time.Time // подменяется в тестах
}

func newMCPServer(cal ScopedCalendar, loc *time.Location) *mcp.Server {
	t := &tools{cal: cal, loc: loc, now: time.Now}

	server := mcp.NewServer(&mcp.Implementation{Name: "calendar", Version: "v0.3.4"}, nil)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "now",
		Description: "Текущие дата и время владельца календаря в его IANA-часовом поясе.",
		InputSchema: json.RawMessage(`{"type": "object", "properties": {}}`),
	}, t.nowTool)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "list_events",
		Description: "События календаря текущего владельца за период [from, to).",
	}, t.listEvents)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "get_event",
		Description: "Получить конкретное событие текущего владельца по id.",
	}, t.getEvent)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "search_events",
		Description: "Поиск событий текущего владельца по тексту и опциональному периоду.",
	}, t.searchEvents)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "check_conflicts",
		Description: "Проверить пересечения с занятыми событиями текущего владельца.",
	}, t.checkConflicts)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "find_free_slots",
		Description: "Свободные окна в рабочие часы выбранного дня для текущего владельца.",
	}, t.findFreeSlots)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "create_event",
		Description: "Создать событие в календаре текущего владельца с проверкой конфликтов и идемпотентностью.",
	}, t.createEvent)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "update_event",
		Description: "Изменить событие текущего владельца по id.",
	}, t.updateEvent)

	mcp.AddTool(server, &mcp.Tool{
		Name:        "delete_event",
		Description: "Удалить событие текущего владельца по id.",
	}, t.deleteEvent)

	return server
}

// --- Типы входа и выхода ---

type eventOut struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	Start        string `json:"start"`
	End          string `json:"end"`
	StartRFC3339 string `json:"start_rfc3339"`
	EndRFC3339   string `json:"end_rfc3339"`
	Timezone     string `json:"timezone"`
	Weekday      string `json:"weekday"`
	Description  string `json:"description,omitempty"`
	Free         bool   `json:"free,omitempty"`
	ExternalID   string `json:"external_id,omitempty"`
	Source       string `json:"source,omitempty"`
	SourceRef    string `json:"source_ref,omitempty"`
	Revision     int64  `json:"revision"`
}

type slotOut struct {
	Start        string `json:"start"`
	End          string `json:"end"`
	StartRFC3339 string `json:"start_rfc3339"`
	EndRFC3339   string `json:"end_rfc3339"`
}

type nowIn struct{}

type nowOut struct {
	Now              string `json:"now"`
	NowRFC3339       string `json:"now_rfc3339"`
	Weekday          string `json:"weekday"`
	Timezone         string `json:"timezone"`
	Language         string `json:"language"`
	Tomorrow         string `json:"tomorrow"`
	DayAfterTomorrow string `json:"day_after_tomorrow"`
}

type listEventsIn struct {
	From     string `json:"from" jsonschema:"начало периода: 2026-10-28, 2026-10-28 09:00 или RFC3339"`
	To       string `json:"to" jsonschema:"конец периода: 2026-10-30, 2026-10-30 18:00 или RFC3339"`
	Timezone string `json:"timezone,omitempty" jsonschema:"опциональный IANA часовой пояс"`
}

type listEventsOut struct {
	Timezone string     `json:"timezone"`
	Events   []eventOut `json:"events"`
}

type getEventIn struct {
	ID       string `json:"id" jsonschema:"id события"`
	Timezone string `json:"timezone,omitempty"`
}

type getEventOut struct {
	Event eventOut `json:"event"`
}

type searchEventsIn struct {
	Query    string `json:"q" jsonschema:"поисковая строка по названию и описанию"`
	From     string `json:"from,omitempty"`
	To       string `json:"to,omitempty"`
	Timezone string `json:"timezone,omitempty"`
}

type checkConflictsIn struct {
	Start           string `json:"start" jsonschema:"начало интервала"`
	End             string `json:"end,omitempty" jsonschema:"конец интервала"`
	DurationMinutes int    `json:"duration_minutes,omitempty"`
	ExcludeEventID  string `json:"exclude_event_id,omitempty"`
	Timezone        string `json:"timezone,omitempty"`
}

type checkConflictsOut struct {
	HasConflicts bool       `json:"has_conflicts"`
	Conflicts    []eventOut `json:"conflicts"`
}

type freeSlotsIn struct {
	Date            string `json:"date" jsonschema:"день: 2026-10-28"`
	DurationMinutes int    `json:"duration_minutes,omitempty" jsonschema:"минимальная длина окна в минутах, по умолчанию 60"`
	WorkStartHour   *int   `json:"work_start_hour,omitempty" jsonschema:"начало рабочего дня, час 0-23, по умолчанию 9"`
	WorkEndHour     *int   `json:"work_end_hour,omitempty" jsonschema:"конец рабочего дня, час 1-24, по умолчанию 19"`
	Timezone        string `json:"timezone,omitempty"`
}

type freeSlotsOut struct {
	Date     string    `json:"date"`
	Weekday  string    `json:"weekday"`
	Timezone string    `json:"timezone"`
	Slots    []slotOut `json:"slots"`
}

type createEventIn struct {
	Title            string `json:"title" jsonschema:"название события"`
	Start            string `json:"start" jsonschema:"начало: 2026-10-28 13:59 или RFC3339"`
	End              string `json:"end,omitempty" jsonschema:"конец: 2026-10-28 15:00 или RFC3339"`
	DurationMinutes  int    `json:"duration_minutes,omitempty" jsonschema:"длительность в минутах, если нет end; по умолчанию 60"`
	Description      string `json:"description,omitempty"`
	Free             bool   `json:"free,omitempty"`
	ExternalID       string `json:"external_id,omitempty"`
	Source           string `json:"source,omitempty"`
	SourceRef        string `json:"source_ref,omitempty"`
	Timezone         string `json:"timezone,omitempty"`
	IdempotencyKey   string `json:"idempotency_key,omitempty"`
	RejectOnConflict bool   `json:"reject_on_conflict,omitempty"`
}

type createEventOut struct {
	Event     eventOut   `json:"event"`
	Conflicts []eventOut `json:"conflicts"`
}

type updateEventIn struct {
	ID               string  `json:"id"`
	Title            *string `json:"title,omitempty"`
	Start            *string `json:"start,omitempty"`
	End              *string `json:"end,omitempty"`
	Description      *string `json:"description,omitempty"`
	Free             *bool   `json:"free,omitempty"`
	Timezone         *string `json:"timezone,omitempty"`
	ExpectedRevision *int64  `json:"expected_revision,omitempty"`
	RejectOnConflict bool    `json:"reject_on_conflict,omitempty"`
}

type deleteEventIn struct {
	ID string `json:"id" jsonschema:"id события"`
}

type deleteEventOut struct {
	Deleted bool `json:"deleted"`
}

// --- Structured tool errors for Core ---

type toolErrorPayload struct {
	Code      string     `json:"code"`
	Message   string     `json:"message"`
	Conflicts []eventOut `json:"conflicts,omitempty"`
}

func formatToolError(code, msg string, conflicts ...eventOut) error {
	payload := toolErrorPayload{Code: code, Message: msg, Conflicts: conflicts}
	b, _ := json.Marshal(payload)
	return errors.New(string(b))
}

func (t *tools) requireContext(ctx context.Context, requiredScope, tzOverride string) (ServiceContext, *time.Location, error) {
	sc, ok := serviceContextFrom(ctx)
	if !ok {
		return ServiceContext{}, nil, formatToolError("unauthorized", "missing verified owner context")
	}
	if !sc.HasScope(requiredScope) {
		return ServiceContext{}, nil, formatToolError("forbidden_scope", fmt.Sprintf("missing required scope %s", requiredScope))
	}
	fallback := sc.Location
	if fallback == nil {
		fallback = t.loc
	}
	loc, err := loadValidLocation(tzOverride, fallback)
	if err != nil {
		return ServiceContext{}, nil, formatToolError("invalid_timezone", err.Error())
	}
	return sc, loc, nil
}

func mapTimeParseError(err error) error {
	switch {
	case errors.Is(err, ErrNonexistentLocalTime):
		return formatToolError("nonexistent_local_time", err.Error())
	case errors.Is(err, ErrAmbiguousLocalTime):
		return formatToolError("ambiguous_local_time", err.Error())
	case errors.Is(err, ErrInvalidTimezone):
		return formatToolError("invalid_timezone", err.Error())
	default:
		return formatToolError("invalid_datetime", err.Error())
	}
}

func (t *tools) mapStoreError(err error, loc *time.Location, lang string) error {
	var conflict ErrCalendarConflict
	switch {
	case errors.As(err, &conflict):
		return formatToolError("calendar_conflict", conflict.Error(), t.toOut(conflict.Conflicts, loc, lang)...)
	case errors.Is(err, ErrEventNotFound):
		return formatToolError("not_found", "event not found")
	case errors.Is(err, ErrIdempotencyConflict):
		return formatToolError("idempotency_conflict", err.Error())
	case errors.Is(err, ErrDuplicateExternalID):
		return formatToolError("duplicate_external_id", err.Error())
	case errors.Is(err, ErrStaleRevision):
		return formatToolError("stale_revision", err.Error())
	case errors.Is(err, ErrInvalidEvent), errors.Is(err, ErrInvalidOwner):
		return formatToolError("invalid_event", err.Error())
	default:
		return formatToolError("internal_error", "calendar storage failure")
	}
}

// --- Обработчики инструментов ---

func (t *tools) nowTool(ctx context.Context, _ *mcp.CallToolRequest, _ nowIn) (*mcp.CallToolResult, nowOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, "")
	if err != nil {
		return nil, nowOut{}, err
	}
	now := t.now().In(loc)
	return nil, nowOut{
		Now:              now.Format(timeLayout),
		NowRFC3339:       now.Format(time.RFC3339),
		Weekday:          weekdayName(now.Weekday(), sc.Language),
		Timezone:         loc.String(),
		Language:         sc.Language,
		Tomorrow:         dayLabel(now.AddDate(0, 0, 1), sc.Language),
		DayAfterTomorrow: dayLabel(now.AddDate(0, 0, 2), sc.Language),
	}, nil
}

func (t *tools) listEvents(ctx context.Context, _ *mcp.CallToolRequest, in listEventsIn) (*mcp.CallToolResult, listEventsOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, in.Timezone)
	if err != nil {
		return nil, listEventsOut{}, err
	}
	from, _, err := parseStrictTime(in.From, loc)
	if err != nil {
		return nil, listEventsOut{}, mapTimeParseError(fmt.Errorf("from: %w", err))
	}
	to, dateOnly, err := parseStrictTime(in.To, loc)
	if err != nil {
		return nil, listEventsOut{}, mapTimeParseError(fmt.Errorf("to: %w", err))
	}
	if dateOnly {
		to = time.Date(to.Year(), to.Month(), to.Day()+1, 0, 0, 0, 0, loc)
	}
	if !to.After(from) {
		return nil, listEventsOut{}, formatToolError("invalid_datetime", "to must be after from")
	}

	events, err := t.cal.ListOwnerEvents(ctx, sc.Claims.OwnerID, from, to, loc)
	if err != nil {
		return nil, listEventsOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	return nil, listEventsOut{Timezone: loc.String(), Events: t.toOut(events, loc, sc.Language)}, nil
}

func (t *tools) getEvent(ctx context.Context, _ *mcp.CallToolRequest, in getEventIn) (*mcp.CallToolResult, getEventOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, in.Timezone)
	if err != nil {
		return nil, getEventOut{}, err
	}
	ev, err := t.cal.GetOwnerEvent(ctx, sc.Claims.OwnerID, in.ID, loc)
	if err != nil {
		return nil, getEventOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	return nil, getEventOut{Event: t.toOut([]Event{ev}, loc, sc.Language)[0]}, nil
}

func (t *tools) searchEvents(ctx context.Context, _ *mcp.CallToolRequest, in searchEventsIn) (*mcp.CallToolResult, listEventsOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, in.Timezone)
	if err != nil {
		return nil, listEventsOut{}, err
	}
	var fromPtr, toPtr *time.Time
	if strings.TrimSpace(in.From) != "" {
		f, _, err := parseStrictTime(in.From, loc)
		if err != nil {
			return nil, listEventsOut{}, mapTimeParseError(fmt.Errorf("from: %w", err))
		}
		fromPtr = &f
	}
	if strings.TrimSpace(in.To) != "" {
		to, dateOnly, err := parseStrictTime(in.To, loc)
		if err != nil {
			return nil, listEventsOut{}, mapTimeParseError(fmt.Errorf("to: %w", err))
		}
		if dateOnly {
			to = time.Date(to.Year(), to.Month(), to.Day()+1, 0, 0, 0, 0, loc)
		}
		toPtr = &to
	}
	if fromPtr != nil && toPtr != nil && !toPtr.After(*fromPtr) {
		return nil, listEventsOut{}, formatToolError("invalid_datetime", "to must be after from")
	}

	events, err := t.cal.SearchOwnerEvents(ctx, sc.Claims.OwnerID, in.Query, fromPtr, toPtr, loc)
	if err != nil {
		return nil, listEventsOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	return nil, listEventsOut{Timezone: loc.String(), Events: t.toOut(events, loc, sc.Language)}, nil
}

func (t *tools) checkConflicts(ctx context.Context, _ *mcp.CallToolRequest, in checkConflictsIn) (*mcp.CallToolResult, checkConflictsOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, in.Timezone)
	if err != nil {
		return nil, checkConflictsOut{}, err
	}
	start, dateOnly, err := parseStrictTime(in.Start, loc)
	if err != nil {
		return nil, checkConflictsOut{}, mapTimeParseError(fmt.Errorf("start: %w", err))
	}
	if dateOnly {
		return nil, checkConflictsOut{}, formatToolError("invalid_datetime", "start requires time, not date only")
	}
	duration := orDefault(in.DurationMinutes, 60)
	if duration <= 0 || duration > 31*24*60 {
		return nil, checkConflictsOut{}, formatToolError("invalid_event", "duration_minutes out of range")
	}
	end := start.Add(time.Duration(duration) * time.Minute)
	if strings.TrimSpace(in.End) != "" {
		var endDateOnly bool
		end, endDateOnly, err = parseStrictTime(in.End, loc)
		if err != nil {
			return nil, checkConflictsOut{}, mapTimeParseError(fmt.Errorf("end: %w", err))
		}
		if endDateOnly {
			return nil, checkConflictsOut{}, formatToolError("invalid_datetime", "end requires time, not date only")
		}
	}
	if !end.After(start) {
		return nil, checkConflictsOut{}, formatToolError("invalid_datetime", "end must be after start")
	}

	conflicts, err := t.cal.CheckOwnerConflicts(ctx, sc.Claims.OwnerID, start, end, in.ExcludeEventID, loc)
	if err != nil {
		return nil, checkConflictsOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	out := t.toOut(conflicts, loc, sc.Language)
	return nil, checkConflictsOut{HasConflicts: len(out) > 0, Conflicts: out}, nil
}

func (t *tools) findFreeSlots(ctx context.Context, _ *mcp.CallToolRequest, in freeSlotsIn) (*mcp.CallToolResult, freeSlotsOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarRead, in.Timezone)
	if err != nil {
		return nil, freeSlotsOut{}, err
	}
	day, _, err := parseStrictTime(in.Date, loc)
	if err != nil {
		return nil, freeSlotsOut{}, mapTimeParseError(fmt.Errorf("date: %w", err))
	}

	duration := orDefault(in.DurationMinutes, 60)
	if duration < 5 || duration > 24*60 {
		return nil, freeSlotsOut{}, formatToolError("invalid_event", "duration_minutes must be between 5 and 1440")
	}
	workStart := 9
	if in.WorkStartHour != nil {
		workStart = *in.WorkStartHour
	}
	workEnd := 19
	if in.WorkEndHour != nil {
		workEnd = *in.WorkEndHour
	}
	if workStart < 0 || workEnd > 24 || workStart >= workEnd {
		return nil, freeSlotsOut{}, formatToolError("invalid_event", "work hours must be within 0-24 and start < end")
	}

	slots, err := FreeOwnerSlots(ctx, t.cal, sc.Claims.OwnerID, day, workStart, workEnd, time.Duration(duration)*time.Minute, loc)
	if err != nil {
		return nil, freeSlotsOut{}, t.mapStoreError(err, loc, sc.Language)
	}

	out := freeSlotsOut{
		Date:     day.Format("2006-01-02"),
		Weekday:  weekdayName(day.Weekday(), sc.Language),
		Timezone: loc.String(),
		Slots:    []slotOut{},
	}
	for _, s := range slots {
		out.Slots = append(out.Slots, slotOut{
			Start:        s.Start.In(loc).Format(timeLayout),
			End:          s.End.In(loc).Format(timeLayout),
			StartRFC3339: s.Start.In(loc).Format(time.RFC3339),
			EndRFC3339:   s.End.In(loc).Format(time.RFC3339),
		})
	}
	return nil, out, nil
}

func (t *tools) createEvent(ctx context.Context, _ *mcp.CallToolRequest, in createEventIn) (*mcp.CallToolResult, createEventOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarWrite, in.Timezone)
	if err != nil {
		return nil, createEventOut{}, err
	}
	if strings.TrimSpace(in.Title) == "" {
		return nil, createEventOut{}, formatToolError("invalid_event", "title is required")
	}

	start, dateOnly, err := parseStrictTime(in.Start, loc)
	if err != nil {
		return nil, createEventOut{}, mapTimeParseError(fmt.Errorf("start: %w", err))
	}
	if dateOnly {
		return nil, createEventOut{}, formatToolError("invalid_datetime", fmt.Sprintf("start requires time, e.g. %s 10:00", start.Format("2006-01-02")))
	}

	duration := orDefault(in.DurationMinutes, 60)
	if duration <= 0 || duration > 31*24*60 {
		return nil, createEventOut{}, formatToolError("invalid_event", "duration_minutes out of range")
	}
	end := start.Add(time.Duration(duration) * time.Minute)
	if strings.TrimSpace(in.End) != "" {
		var endDateOnly bool
		if end, endDateOnly, err = parseStrictTime(in.End, loc); err != nil {
			return nil, createEventOut{}, mapTimeParseError(fmt.Errorf("end: %w", err))
		}
		if endDateOnly {
			return nil, createEventOut{}, formatToolError("invalid_datetime", "end requires time, not date only")
		}
	}

	ev, conflicts, err := t.cal.CreateOwnerEvent(ctx, sc.Claims.OwnerID, Event{
		Title:       in.Title,
		Start:       start,
		End:         end,
		Description: in.Description,
		Free:        in.Free,
		ExternalID:  in.ExternalID,
		Source:      in.Source,
		SourceRef:   in.SourceRef,
		Timezone:    loc.String(),
	}, in.IdempotencyKey, in.RejectOnConflict, loc)
	if err != nil {
		return nil, createEventOut{}, t.mapStoreError(err, loc, sc.Language)
	}

	return nil, createEventOut{
		Event:     t.toOut([]Event{ev}, loc, sc.Language)[0],
		Conflicts: t.toOut(conflicts, loc, sc.Language),
	}, nil
}

func (t *tools) updateEvent(ctx context.Context, _ *mcp.CallToolRequest, in updateEventIn) (*mcp.CallToolResult, createEventOut, error) {
	tzOverride := ""
	if in.Timezone != nil {
		tzOverride = *in.Timezone
	}
	sc, loc, err := t.requireContext(ctx, ScopeCalendarWrite, tzOverride)
	if err != nil {
		return nil, createEventOut{}, err
	}
	if strings.TrimSpace(in.ID) == "" {
		return nil, createEventOut{}, formatToolError("not_found", "event id is required")
	}

	patch := EventPatch{
		Title:            in.Title,
		Description:      in.Description,
		Free:             in.Free,
		ExpectedRevision: in.ExpectedRevision,
		RejectOnConflict: in.RejectOnConflict,
	}
	if in.Timezone != nil {
		tzStr := loc.String()
		patch.Timezone = &tzStr
	}
	if in.Start != nil {
		s, dateOnly, err := parseStrictTime(*in.Start, loc)
		if err != nil {
			return nil, createEventOut{}, mapTimeParseError(fmt.Errorf("start: %w", err))
		}
		if dateOnly {
			return nil, createEventOut{}, formatToolError("invalid_datetime", "start requires time, not date only")
		}
		patch.Start = &s
	}
	if in.End != nil {
		e, dateOnly, err := parseStrictTime(*in.End, loc)
		if err != nil {
			return nil, createEventOut{}, mapTimeParseError(fmt.Errorf("end: %w", err))
		}
		if dateOnly {
			return nil, createEventOut{}, formatToolError("invalid_datetime", "end requires time, not date only")
		}
		patch.End = &e
	}

	ev, conflicts, err := t.cal.UpdateOwnerEvent(ctx, sc.Claims.OwnerID, in.ID, patch, loc)
	if err != nil {
		return nil, createEventOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	return nil, createEventOut{
		Event:     t.toOut([]Event{ev}, loc, sc.Language)[0],
		Conflicts: t.toOut(conflicts, loc, sc.Language),
	}, nil
}

func (t *tools) deleteEvent(ctx context.Context, _ *mcp.CallToolRequest, in deleteEventIn) (*mcp.CallToolResult, deleteEventOut, error) {
	sc, loc, err := t.requireContext(ctx, ScopeCalendarDelete, "")
	if err != nil {
		return nil, deleteEventOut{}, err
	}
	if err := t.cal.DeleteOwnerEvent(ctx, sc.Claims.OwnerID, in.ID); err != nil {
		return nil, deleteEventOut{}, t.mapStoreError(err, loc, sc.Language)
	}
	return nil, deleteEventOut{Deleted: true}, nil
}

// --- Помощники ---

func (t *tools) toOut(events []Event, loc *time.Location, lang string) []eventOut {
	out := []eventOut{}
	for _, e := range events {
		st := e.Start.In(loc)
		en := e.End.In(loc)
		out = append(out, eventOut{
			ID:           e.ID,
			Title:        e.Title,
			Start:        st.Format(timeLayout),
			End:          en.Format(timeLayout),
			StartRFC3339: st.Format(time.RFC3339),
			EndRFC3339:   en.Format(time.RFC3339),
			Timezone:     loc.String(),
			Weekday:      weekdayName(st.Weekday(), lang),
			Description:  e.Description,
			Free:         e.Free,
			ExternalID:   e.ExternalID,
			Source:       e.Source,
			SourceRef:    e.SourceRef,
			Revision:     e.Revision,
		})
	}
	return out
}

func dayLabel(d time.Time, lang string) string {
	return d.Format("2006-01-02") + " (" + weekdayName(d.Weekday(), lang) + ")"
}

func orDefault(v, def int) int {
	if v == 0 {
		return def
	}
	return v
}
