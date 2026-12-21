package main

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"strconv"
	"strings"
	"time"
)

// Persistent event history is also the delivery queue for the scoped live
// channel. Each session's delivery attempts and ACKs are independent.
type durableOutbox struct{ db *sql.DB }

func (o *durableOutbox) AppendTx(ctx context.Context, tx *sql.Tx, ev ScopedEvent) error {
	if ev.OwnerID <= 0 || ev.AggregateID == "" || ev.Type == "" {
		return errors.New("invalid outbox event")
	}
	if ev.AggregateType != "calendar_event" && ev.AggregateType != "message" && ev.AggregateType != "account" {
		return errors.New("invalid aggregate")
	}
	if ev.AggregateType != "calendar_event" {
		table := "messages"
		if ev.AggregateType == "account" {
			table = "mail_accounts"
		}
		var found int
		if err := tx.QueryRowContext(ctx, "SELECT 1 FROM "+table+" WHERE owner_id=? AND id=?", ev.OwnerID, ev.AggregateID).Scan(&found); err != nil {
			return err
		}
	}
	if _, err := tx.ExecContext(ctx, `INSERT INTO outbox_state(owner_id,last_id) VALUES(?,1) ON CONFLICT(owner_id) DO UPDATE SET last_id=last_id+1`, ev.OwnerID); err != nil {
		return err
	}
	_, err := tx.ExecContext(ctx, `INSERT INTO outbox_events(owner_id,id,event_id,type,account_id,aggregate_type,aggregate_id,revision,status,important,occurred_at)
		SELECT owner_id,last_id,'evt_'||lower(hex(randomblob(16))),?,nullif(?,0),?,?,?,?,?,unixepoch() FROM outbox_state WHERE owner_id=?`,
		ev.Type, ev.AccountID, ev.AggregateType, ev.AggregateID, ev.Revision, ev.Status, ev.Important, ev.OwnerID)
	return err
}
func (o *durableOutbox) append(ctx context.Context, ev ScopedEvent) error {
	tx, err := o.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = o.AppendTx(ctx, tx, ev); err != nil {
		return err
	}
	return tx.Commit()
}

func (o *durableOutbox) read(ctx context.Context, owner, after int64, limit int) ([]ScopedEvent, int64, bool, error) {
	tx, err := o.db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, after, false, err
	}
	defer tx.Rollback()
	var head, floor int64
	err = tx.QueryRowContext(ctx, `SELECT last_id,retained_after FROM outbox_state WHERE owner_id=?`, owner).Scan(&head, &floor)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, after, false, err
	}
	var language string
	_ = tx.QueryRowContext(ctx, "SELECT language FROM user_settings WHERE owner_id=?", owner).Scan(&language)
	english := strings.HasPrefix(strings.ToLower(language), "en")
	resync := after < floor || after > head
	if resync {
		after = floor
	}
	rows, err := tx.QueryContext(ctx, `SELECT id,event_id,type,coalesce(account_id,0),aggregate_type,aggregate_id,revision,status,important,occurred_at FROM outbox_events WHERE owner_id=? AND id>? ORDER BY id LIMIT ?`, owner, after, limit)
	if err != nil {
		return nil, after, false, err
	}
	events := []ScopedEvent{}
	last := after
	for rows.Next() {
		var e ScopedEvent
		var ts int64
		if err = rows.Scan(&e.ID, &e.EventID, &e.Type, &e.AccountID, &e.AggregateType, &e.AggregateID, &e.Revision, &e.Status, &e.Important, &ts); err != nil {
			rows.Close()
			return nil, after, false, err
		}
		e.OwnerID = owner
		e.SchemaVersion = EventSchemaVersion
		e.Durable = true
		switch e.Type {
		case "message.received":
			if e.Important {
				e.Text = "Получено новое письмо"
			}
		case "message.draft_ready":
			e.Text = "Черновик готов"
		case "message.draft_failed":
			e.Text = "Не удалось подготовить черновик"
		case "message.sent":
			e.Text = "Ответ отправлен"
		case "message.send_unknown":
			e.Text = "Исход отправки неизвестен"
		case "calendar.event_created":
			e.Text = "Событие добавлено в календарь"
		}
		if english && e.Text != "" {
			switch e.Type {
			case "message.received":
				e.Text = "New email"
			case "message.draft_ready":
				e.Text = "Draft ready"
			case "message.draft_failed":
				e.Text = "Draft generation failed"
			case "message.sent":
				e.Text = "Reply sent"
			case "message.send_unknown":
				e.Text = "Send outcome unknown"
			case "calendar.event_created":
				e.Text = "Calendar event created"
			}
		}
		e.OccurredAt = time.Unix(ts, 0).UTC()
		if e.AggregateType == "message" {
			e.UID, _ = strconv.ParseInt(e.AggregateID, 10, 64)
		}
		e.Important = shouldNotifyImportant(ctx, tx, owner, e.Type, e.AggregateID, e.Important, time.Now())
		events = append(events, e)
		last = e.ID
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return nil, after, false, err
	}
	if len(events) == 0 {
		last = head
	}
	return events, last, resync, nil
}

func (o *durableOutbox) ReadAfter(ctx context.Context, owner int64, cursor string, limit int) ([]ScopedEvent, string, bool, error) {
	after, err := strconv.ParseInt(cursor, 10, 64)
	if err != nil || after < 0 {
		return nil, cursor, false, errors.New("invalid cursor")
	}
	events, last, resync, err := o.read(ctx, owner, after, min(max(limit, 1), 200))
	return events, strconv.FormatInt(last, 10), resync, err
}

func (o *durableOutbox) head(ctx context.Context, owner int64) (int64, error) {
	var head int64
	err := o.db.QueryRowContext(ctx, `SELECT last_id FROM outbox_state WHERE owner_id=?`, owner).Scan(&head)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	return head, err
}

func (o *durableOutbox) attempt(ctx context.Context, owner int64, consumer string, events []ScopedEvent) ([]ScopedEvent, bool, error) {
	tx, err := o.db.BeginTx(ctx, nil)
	if err != nil {
		return nil, false, err
	}
	defer tx.Rollback()
	out := []ScopedEvent{}
	dead := false
	for _, e := range events {
		var prior string
		err = tx.QueryRowContext(ctx, "SELECT status FROM outbox_deliveries WHERE owner_id=? AND event_id=? AND consumer=?", owner, e.ID, consumer).Scan(&prior)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return nil, false, err
		}
		if prior == "dead" {
			dead = true
			continue
		}
		out = append(out, e)
		// Delivery is at-least-once. A repeated GET with the same cursor is another attempt.
		_, err = tx.ExecContext(ctx, `INSERT INTO outbox_deliveries(owner_id,event_id,consumer,status,attempts,last_attempt_at)
		VALUES(?,?,?,'pending',1,unixepoch()) ON CONFLICT(owner_id,event_id,consumer) DO UPDATE SET
		attempts=attempts+1,last_attempt_at=unixepoch(),status=CASE WHEN attempts+1>=10 THEN 'dead' ELSE 'pending' END
		WHERE status='pending'`, owner, e.ID, consumer)
		if err != nil {
			return nil, false, err
		}
	}
	return out, dead, tx.Commit()
}

func (o *durableOutbox) ack(ctx context.Context, owner int64, consumer string, after int64) error {
	// Only events offered to this authenticated consumer can be acknowledged.
	_, err := o.db.ExecContext(ctx, `UPDATE outbox_deliveries SET status='delivered',acked_at=unixepoch() WHERE owner_id=? AND consumer=? AND event_id<=? AND status<>'delivered'`, owner, consumer, after)
	return err
}

func (o *durableOutbox) handleAck(w http.ResponseWriter, r *http.Request) {
	var in struct {
		After int64 `json:"after"`
	}
	if !decodeMailInput(w, r, &in) {
		return
	}
	if in.After < 0 {
		writeError(w, 400, "invalid cursor")
		return
	}
	if err := o.ack(r.Context(), currentUser(r).ID, hashToken(bearerToken(r)), in.After); err != nil {
		writeActionError(w, err)
		return
	}
	w.WriteHeader(204)
}

func (o *durableOutbox) handleDeliveries(w http.ResponseWriter, r *http.Request) {
	owner := currentUser(r).ID
	rows, err := o.db.QueryContext(r.Context(), `SELECT event_id,status,attempts,last_attempt_at,acked_at FROM outbox_deliveries WHERE owner_id=? AND consumer=? ORDER BY event_id DESC LIMIT 200`, owner, hashToken(bearerToken(r)))
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer rows.Close()
	out := []map[string]any{}
	for rows.Next() {
		var id, last, ack int64
		var status string
		var attempts int
		if err = rows.Scan(&id, &status, &attempts, &last, &ack); err != nil {
			writeActionError(w, err)
			return
		}
		out = append(out, map[string]any{"event_id": id, "status": status, "attempts": attempts, "last_attempt_at": last, "acked_at": ack})
	}
	if err = rows.Err(); err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"deliveries": out})
}

func (o *durableOutbox) wait(ctx context.Context, owner, after int64, timeout time.Duration) ([]ScopedEvent, int64, bool, error) {
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	ticker := time.NewTicker(250 * time.Millisecond)
	defer ticker.Stop()
	for {
		events, last, resync, err := o.read(ctx, owner, after, 200)
		if err != nil || len(events) > 0 || resync {
			return events, last, resync, err
		}
		select {
		case <-ctx.Done():
			return nil, after, false, ctx.Err()
		case <-timer.C:
			return events, last, false, nil
		case <-ticker.C:
		}
	}
}

// Retain a bounded history (30 days or newest 5000 per owner). Lagging
// consumers receive a resync flag, so expired events can't be silently skipped.
func (o *durableOutbox) prune(ctx context.Context) error {
	tx, err := o.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `UPDATE outbox_state SET retained_after=max(retained_after,coalesce((SELECT max(id) FROM outbox_events e WHERE e.owner_id=outbox_state.owner_id AND (e.occurred_at<unixepoch()-2592000 OR e.id<=outbox_state.last_id-5000)),0))`); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `DELETE FROM outbox_events WHERE id<=(SELECT retained_after FROM outbox_state WHERE owner_id=outbox_events.owner_id)`); err != nil {
		return err
	}
	// Expired or auth_version-revoked sessions cannot receive deliveries; preserve event history.
	if _, err = tx.ExecContext(ctx, `DELETE FROM outbox_deliveries WHERE NOT EXISTS(SELECT 1 FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=outbox_deliveries.consumer AND s.user_id=outbox_deliveries.owner_id AND s.expires_at>unixepoch() AND s.auth_version=u.auth_version)`); err != nil {
		return err
	}
	return tx.Commit()
}

func (o *durableOutbox) handle(w http.ResponseWriter, r *http.Request, streams *streamLimiter) {
	owner := currentUser(r).ID
	w.Header().Set("X-Events-Durability", "sqlite-outbox")
	cursor := strings.TrimSpace(r.URL.Query().Get("after"))
	if cursor == "" {
		head, err := o.head(r.Context(), owner)
		if err != nil {
			writeActionError(w, err)
			return
		}
		writeJSON(w, 200, map[string]any{"events": []ScopedEvent{}, "last_id": head, "schema_version": EventSchemaVersion, "durable": true, "resync_required": false})
		return
	}
	after, err := strconv.ParseInt(cursor, 10, 64)
	if err != nil || after < 0 {
		writeError(w, 400, "invalid cursor")
		return
	}
	release, ok := streams.acquire(owner)
	if !ok {
		writeError(w, 429, "too many event streams")
		return
	}
	defer release()
	ctx, stop := sessionOperationContext(r.Context(), bearerToken(r), owner)
	defer stop()
	events, last, resync, err := o.wait(ctx, owner, after, eventsWait)
	if ctx.Err() != nil {
		if r.Context().Err() == nil {
			writeError(w, 401, "session revoked")
		}
		return
	}
	if err != nil {
		writeActionError(w, err)
		return
	}
	dead := false
	if len(events) > 0 {
		events, dead, err = o.attempt(ctx, owner, hashToken(bearerToken(r)), events)
		if err != nil {
			writeActionError(w, err)
			return
		}
	}
	if u, valid := userBySession(bearerToken(r)); !valid || u.ID != owner {
		writeError(w, 401, "session revoked")
		return
	}
	writeJSON(w, 200, map[string]any{"events": events, "last_id": last, "schema_version": EventSchemaVersion, "durable": true, "resync_required": resync || dead})
}
