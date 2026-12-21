package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

const EventSchemaVersion = 1

// ScopedEvent is the versioned, owner-scoped application event contract.
// Payloads carry minimal state metadata and never include email bodies,
// calendar private descriptions, or credentials.
type ScopedEvent struct {
	EventID       string    `json:"event_id"`
	ID            int64     `json:"id"`
	SchemaVersion int       `json:"schema_version"`
	Type          string    `json:"type"`
	OwnerID       int64     `json:"-"`
	AccountID     int64     `json:"account_id,omitempty"`
	AggregateType string    `json:"aggregate_type"`
	AggregateID   string    `json:"aggregate_id"`
	UID           int64     `json:"uid,omitempty"`
	Revision      int64     `json:"revision,omitempty"`
	Status        string    `json:"status,omitempty"`
	OccurredAt    time.Time `json:"occurred_at"`
	CorrelationID string    `json:"correlation_id,omitempty"`
	Text          string    `json:"text,omitempty"`
	Important     bool      `json:"important,omitempty"`
	// Durable explicitly reports whether this event is backed by a persistent outbox.
	// In v0.3.4 volatile live delivery always sets Durable=false; persistent outbox is v0.4.0.
	Durable bool `json:"durable"`
}

// OutboxWriter prepares the transactional persistence seam for v0.4.0 durable outbox.
// Not implemented as persistent in v0.3.4; kept explicit so domain mutations can adopt it cleanly.
type OutboxWriter interface {
	AppendTx(ctx context.Context, tx *sql.Tx, ev ScopedEvent) error
}

// OutboxReader prepares the durable cursor-based consumption seam for v0.4.0 (Web, Android, future Telegram adapter).
type OutboxReader interface {
	ReadAfter(ctx context.Context, ownerID int64, cursor string, limit int) (events []ScopedEvent, nextCursor string, resyncRequired bool, err error)
}

type ResourceOwnerVerifier func(ctx context.Context, ownerID int64, aggregateType, aggregateID string) bool

type ownerEventStream struct {
	lastID int64
	buf    []ScopedEvent
	wake   chan struct{}
}

// ScopedEventHub provides owner-isolated, volatile in-memory live event delivery
// completely independent of Telegram. It is explicitly NOT persistent or durable:
// events do not survive restarts and no guaranteed offline delivery is claimed.
type ScopedEventHub struct {
	mu       sync.Mutex
	max      int
	streams  map[int64]*ownerEventStream
	verifier ResourceOwnerVerifier
}

func NewScopedEventHub(maxPerOwner int, verifier ResourceOwnerVerifier) *ScopedEventHub {
	if maxPerOwner <= 0 {
		maxPerOwner = 200
	}
	return &ScopedEventHub{
		max:      maxPerOwner,
		streams:  make(map[int64]*ownerEventStream),
		verifier: verifier,
	}
}

// DefaultResourceOwnerVerifier checks Core SQLite ownership for message and account aggregates
// before publishing an event to a stream.
func DefaultResourceOwnerVerifier(database *sql.DB) ResourceOwnerVerifier {
	return func(ctx context.Context, ownerID int64, aggregateType, aggregateID string) bool {
		if database == nil || ownerID <= 0 || strings.TrimSpace(aggregateID) == "" {
			return false
		}
		switch aggregateType {
		case "message":
			id, err := strconv.ParseInt(aggregateID, 10, 64)
			if err != nil || id <= 0 {
				return false
			}
			var found int
			return database.QueryRowContext(ctx, `SELECT 1 FROM messages WHERE owner_id=? AND id=?`, ownerID, id).Scan(&found) == nil
		case "account":
			id, err := strconv.ParseInt(aggregateID, 10, 64)
			if err != nil || id <= 0 {
				return false
			}
			var found int
			return database.QueryRowContext(ctx, `SELECT 1 FROM mail_accounts WHERE owner_id=? AND id=?`, ownerID, id).Scan(&found) == nil
		case "calendar_event":
			// Calendar events live in calendar-mcp's isolated SQLite and are already owner-verified
			// by calendar-mcp's signed service authorization before Core publishes the event.
			return true
		default:
			return false
		}
	}
}

func newStableEventID() string {
	raw := make([]byte, 16)
	_, _ = rand.Read(raw)
	return "evt_" + hex.EncodeToString(raw)
}

func (h *ScopedEventHub) streamLocked(ownerID int64) *ownerEventStream {
	st := h.streams[ownerID]
	if st == nil {
		st = &ownerEventStream{wake: make(chan struct{})}
		h.streams[ownerID] = st
	}
	return st
}

// Publish verifies ownership and publishes a minimal, versioned event strictly to ev.OwnerID's stream.
func (h *ScopedEventHub) Publish(ctx context.Context, ev ScopedEvent) (ScopedEvent, error) {
	if h == nil {
		return ScopedEvent{}, errors.New("event hub unavailable")
	}
	if ev.OwnerID <= 0 {
		return ScopedEvent{}, errors.New("event requires positive owner_id")
	}
	if strings.TrimSpace(ev.Type) == "" || strings.TrimSpace(ev.AggregateType) == "" || strings.TrimSpace(ev.AggregateID) == "" {
		return ScopedEvent{}, errors.New("event requires type, aggregate_type, and aggregate_id")
	}
	if h.verifier != nil && !h.verifier(ctx, ev.OwnerID, ev.AggregateType, ev.AggregateID) {
		return ScopedEvent{}, errors.New("resource ownership verification failed before event publication")
	}

	if ev.EventID == "" {
		ev.EventID = newStableEventID()
	}
	ev.SchemaVersion = EventSchemaVersion
	ev.Durable = false
	if ev.OccurredAt.IsZero() {
		ev.OccurredAt = time.Now().UTC()
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	st := h.streamLocked(ev.OwnerID)
	st.lastID++
	ev.ID = st.lastID
	st.buf = append(st.buf, ev)
	if len(st.buf) > h.max {
		st.buf = st.buf[len(st.buf)-h.max:]
	}
	close(st.wake)
	st.wake = make(chan struct{})
	return ev, nil
}

func (h *ScopedEventHub) after(ownerID, after int64) ([]ScopedEvent, int64, bool, <-chan struct{}) {
	h.mu.Lock()
	defer h.mu.Unlock()
	st := h.streamLocked(ownerID)
	var out []ScopedEvent
	resync := after > st.lastID
	if len(st.buf) > 0 && after < st.buf[0].ID-1 {
		resync = true
	}
	for _, e := range st.buf {
		if e.ID > after {
			out = append(out, e)
		}
	}
	return out, st.lastID, resync, st.wake
}

// Wait blocks until ownerID has new events after cursor, timeout elapses, or ctx is canceled
// (including immediate cancellation upon session revocation).
func (h *ScopedEventHub) Wait(ctx context.Context, ownerID, after int64, timeout time.Duration) ([]ScopedEvent, int64, bool) {
	evs, last, resync, wake := h.after(ownerID, after)
	if len(evs) > 0 || resync {
		return evs, last, resync
	}
	t := time.NewTimer(timeout)
	defer t.Stop()
	select {
	case <-wake:
		evs, last, resync, _ = h.after(ownerID, after)
	case <-t.C:
	case <-ctx.Done():
	}
	return evs, last, resync
}

func (api *mailAPI) publishScopedEvent(ctx context.Context, ev ScopedEvent) {
	if api == nil || api.app == nil || api.app.ScopedEvents == nil || api.app.outboxStore != nil {
		return
	}
	_, _ = api.app.ScopedEvents.Publish(ctx, ev)
}

func handleScopedEvents(app *App, streams *streamLimiter) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if app != nil && app.outboxStore != nil {
			app.outboxStore.handle(w, r, streams)
			return
		}
		if app == nil || app.ScopedEvents == nil {
			unavailableScopedIntegration(w, r)
			return
		}
		ownerID := currentUser(r).ID
		if ownerID <= 0 {
			writeError(w, http.StatusUnauthorized, "нужно войти: POST /api/login")
			return
		}
		w.Header().Set("X-Events-Durability", "volatile-memory")

		s := r.URL.Query().Get("after")
		if s == "" {
			_, last, _, _ := app.ScopedEvents.after(ownerID, 0)
			writeJSON(w, http.StatusOK, map[string]any{
				"events":          []ScopedEvent{},
				"last_id":         last,
				"schema_version":  EventSchemaVersion,
				"durable":         false,
				"resync_required": false,
			})
			return
		}
		after, err := strconv.ParseInt(s, 10, 64)
		if err != nil || after < 0 {
			writeError(w, http.StatusBadRequest, "after — номер события, число от 0")
			return
		}

		release, ok := streams.acquire(ownerID)
		if !ok {
			writeError(w, http.StatusTooManyRequests, "слишком много открытых подключений к ленте")
			return
		}
		defer release()

		token := bearerToken(r)
		waitCtx, stopSession := sessionOperationContext(r.Context(), token, ownerID)
		defer stopSession()

		if waitCtx.Err() != nil && r.Context().Err() == nil {
			writeError(w, http.StatusUnauthorized, "сессия отозвана или истекла")
			return
		}

		evs, last, resync := app.ScopedEvents.Wait(waitCtx, ownerID, after, eventsWait)

		// If the session was revoked/expired while waiting (not client disconnect), return 401 immediately.
		if waitCtx.Err() != nil && r.Context().Err() == nil {
			writeError(w, http.StatusUnauthorized, "сессия отозвана или истекла")
			return
		}
		if u, valid := userBySession(token); !valid || u.ID != ownerID {
			writeError(w, http.StatusUnauthorized, "сессия отозвана или истекла")
			return
		}

		if evs == nil {
			evs = []ScopedEvent{}
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"events":          evs,
			"last_id":         last,
			"schema_version":  EventSchemaVersion,
			"durable":         false,
			"resync_required": resync,
		})
	}
}
