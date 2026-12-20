package main

import (
	"context"
	"errors"
	"sort"
	"strings"
	"time"
)

// Event — событие календаря. Время всегда с часовым поясом.
type Event struct {
	ID          string    `json:"id"`
	OwnerID     int64     `json:"-"`
	Title       string    `json:"title"`
	Start       time.Time `json:"start"`
	End         time.Time `json:"end"`
	Description string    `json:"description,omitempty"`
	Free        bool      `json:"free,omitempty"` // событие есть, но время не занимает (в Google — «Свободен»)
	ExternalID  string    `json:"external_id,omitempty"`
	Source      string    `json:"source,omitempty"`
	SourceRef   string    `json:"source_ref,omitempty"`
	Timezone    string    `json:"timezone,omitempty"`
	Revision    int64     `json:"revision,omitempty"`
}

// EventPatch describes partial/full owner-scoped updates to an existing event.
type EventPatch struct {
	Title            *string
	Start            *time.Time
	End              *time.Time
	Description      *string
	Free             *bool
	Timezone         *string
	ExpectedRevision *int64
	RejectOnConflict bool
}

// Calendar — legacy single-calendar interface kept for existing adapters/tests.
type Calendar interface {
	ListEvents(ctx context.Context, from, to time.Time) ([]Event, error)
	CreateEvent(ctx context.Context, e Event) (Event, error)
	DeleteEvent(ctx context.Context, id string) error
}

// ScopedCalendar enforces strict owner_id isolation on every calendar operation.
type ScopedCalendar interface {
	ListOwnerEvents(ctx context.Context, ownerID int64, from, to time.Time, loc *time.Location) ([]Event, error)
	GetOwnerEvent(ctx context.Context, ownerID int64, id string, loc *time.Location) (Event, error)
	SearchOwnerEvents(ctx context.Context, ownerID int64, query string, from, to *time.Time, loc *time.Location) ([]Event, error)
	CheckOwnerConflicts(ctx context.Context, ownerID int64, start, end time.Time, excludeID string, loc *time.Location) ([]Event, error)
	CreateOwnerEvent(ctx context.Context, ownerID int64, e Event, idempotencyKey string, rejectOnConflict bool, loc *time.Location) (Event, []Event, error)
	UpdateOwnerEvent(ctx context.Context, ownerID int64, id string, patch EventPatch, loc *time.Location) (Event, []Event, error)
	DeleteOwnerEvent(ctx context.Context, ownerID int64, id string) error
}

var (
	ErrEventNotFound = errors.New("событие не найдено")
	ErrInvalidOwner  = errors.New("owner_id must be positive")
	ErrInvalidEvent  = errors.New("некорректные параметры события")
)

type Slot struct {
	Start time.Time `json:"start"`
	End   time.Time `json:"end"`
}

// FreeSlots — свободные окна не короче minDuration в рабочие часы дня day.
func FreeSlots(ctx context.Context, cal Calendar, day time.Time, workStart, workEnd int, minDuration time.Duration) ([]Slot, error) {
	dayStart, dayEnd := workDayBounds(day, workStart, workEnd)
	events, err := cal.ListEvents(ctx, dayStart, dayEnd)
	if err != nil {
		return nil, err
	}
	return computeFreeSlots(events, dayStart, dayEnd, minDuration), nil
}

// FreeOwnerSlots calculates owner-isolated free slots in the owner's timezone,
// correctly handling DST transition days (23-hour and 25-hour days).
func FreeOwnerSlots(ctx context.Context, cal ScopedCalendar, ownerID int64, day time.Time, workStart, workEnd int, minDuration time.Duration, loc *time.Location) ([]Slot, error) {
	if ownerID <= 0 {
		return nil, ErrInvalidOwner
	}
	if loc == nil {
		loc = day.Location()
	}
	dayInLoc := day.In(loc)
	dayStart, dayEnd := workDayBounds(dayInLoc, workStart, workEnd)
	events, err := cal.ListOwnerEvents(ctx, ownerID, dayStart, dayEnd, loc)
	if err != nil {
		return nil, err
	}
	return computeFreeSlots(events, dayStart, dayEnd, minDuration), nil
}

func workDayBounds(day time.Time, workStart, workEnd int) (time.Time, time.Time) {
	loc := day.Location()
	dayStart := time.Date(day.Year(), day.Month(), day.Day(), workStart, 0, 0, 0, loc)
	var dayEnd time.Time
	if workEnd == 24 {
		dayEnd = time.Date(day.Year(), day.Month(), day.Day()+1, 0, 0, 0, 0, loc)
	} else {
		dayEnd = time.Date(day.Year(), day.Month(), day.Day(), workEnd, 0, 0, 0, loc)
	}
	return dayStart, dayEnd
}

func computeFreeSlots(events []Event, dayStart, dayEnd time.Time, minDuration time.Duration) []Slot {
	events = busyOnly(events)
	sort.Slice(events, func(i, j int) bool { return events[i].Start.Before(events[j].Start) })

	var slots []Slot
	cursor := dayStart
	for _, e := range events {
		if e.Start.After(cursor) {
			addSlot(&slots, cursor, minTime(e.Start, dayEnd), minDuration)
		}
		if e.End.After(cursor) {
			cursor = e.End
		}
	}
	addSlot(&slots, cursor, dayEnd, minDuration)
	return slots
}

func addSlot(slots *[]Slot, start, end time.Time, minDuration time.Duration) {
	if end.Sub(start) >= minDuration {
		*slots = append(*slots, Slot{Start: start, End: end})
	}
}

func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

// busyOnly убирает события, которые не занимают время: день рождения друга — не повод отказывать во встрече
func busyOnly(events []Event) []Event {
	busy := []Event{}
	for _, e := range events {
		if !e.Free {
			busy = append(busy, e)
		}
	}
	return busy
}

// singleOwnerAdapter adapts a single-calendar backend (such as fake Google in tests)
// to ScopedCalendar pinned to a single configured ownerID. Never shares data across owners.
type singleOwnerAdapter struct {
	cal     Calendar
	ownerID int64
}

func (a *singleOwnerAdapter) checkOwner(ownerID int64) error {
	if ownerID <= 0 || ownerID != a.ownerID {
		return ErrEventNotFound
	}
	return nil
}

func (a *singleOwnerAdapter) ListOwnerEvents(ctx context.Context, ownerID int64, from, to time.Time, loc *time.Location) ([]Event, error) {
	if ownerID <= 0 || ownerID != a.ownerID {
		return []Event{}, nil
	}
	events, err := a.cal.ListEvents(ctx, from, to)
	if err != nil {
		return nil, err
	}
	for i := range events {
		events[i].OwnerID = ownerID
		if loc != nil {
			events[i].Start = events[i].Start.In(loc)
			events[i].End = events[i].End.In(loc)
			events[i].Timezone = loc.String()
		}
	}
	return events, nil
}

func (a *singleOwnerAdapter) GetOwnerEvent(ctx context.Context, ownerID int64, id string, loc *time.Location) (Event, error) {
	if err := a.checkOwner(ownerID); err != nil {
		return Event{}, err
	}
	return Event{}, ErrEventNotFound
}

func (a *singleOwnerAdapter) SearchOwnerEvents(ctx context.Context, ownerID int64, query string, from, to *time.Time, loc *time.Location) ([]Event, error) {
	if ownerID <= 0 || ownerID != a.ownerID {
		return []Event{}, nil
	}
	f := time.Now().AddDate(-1, 0, 0)
	t := time.Now().AddDate(1, 0, 0)
	if from != nil {
		f = *from
	}
	if to != nil {
		t = *to
	}
	events, err := a.ListOwnerEvents(ctx, ownerID, f, t, loc)
	if err != nil {
		return nil, err
	}
	q := strings.ToLower(strings.TrimSpace(query))
	out := []Event{}
	for _, ev := range events {
		if q == "" || strings.Contains(strings.ToLower(ev.Title), q) || strings.Contains(strings.ToLower(ev.Description), q) {
			out = append(out, ev)
		}
	}
	return out, nil
}

func (a *singleOwnerAdapter) CheckOwnerConflicts(ctx context.Context, ownerID int64, start, end time.Time, excludeID string, loc *time.Location) ([]Event, error) {
	events, err := a.ListOwnerEvents(ctx, ownerID, start, end, loc)
	if err != nil {
		return nil, err
	}
	var out []Event
	for _, ev := range busyOnly(events) {
		if excludeID != "" && ev.ID == excludeID {
			continue
		}
		out = append(out, ev)
	}
	return out, nil
}

func (a *singleOwnerAdapter) CreateOwnerEvent(ctx context.Context, ownerID int64, e Event, _ string, rejectOnConflict bool, loc *time.Location) (Event, []Event, error) {
	if err := a.checkOwner(ownerID); err != nil {
		return Event{}, nil, err
	}
	conflicts, err := a.CheckOwnerConflicts(ctx, ownerID, e.Start, e.End, "", loc)
	if err != nil {
		return Event{}, nil, err
	}
	if rejectOnConflict && len(conflicts) > 0 {
		return Event{}, conflicts, ErrCalendarConflict{Conflicts: conflicts}
	}
	created, err := a.cal.CreateEvent(ctx, e)
	if err != nil {
		return Event{}, nil, err
	}
	created.OwnerID = ownerID
	if loc != nil {
		created.Start = created.Start.In(loc)
		created.End = created.End.In(loc)
		created.Timezone = loc.String()
	}
	return created, conflicts, nil
}

func (a *singleOwnerAdapter) UpdateOwnerEvent(ctx context.Context, ownerID int64, _ string, _ EventPatch, _ *time.Location) (Event, []Event, error) {
	return Event{}, nil, ErrEventNotFound
}

func (a *singleOwnerAdapter) DeleteOwnerEvent(ctx context.Context, ownerID int64, id string) error {
	if err := a.checkOwner(ownerID); err != nil {
		return err
	}
	return a.cal.DeleteEvent(ctx, id)
}
