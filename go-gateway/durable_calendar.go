package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
)

func (a *App) runCalendarJob(ctx context.Context, j durableJob, store mailStore) jobOutcome {
	svc := (&mailAPI{app: a}).calendarService()
	if svc == nil {
		return jobOutcome{code: "calendar_not_configured", retry: true}
	}
	var p queuedCalendar
	if err := json.Unmarshal([]byte(j.Payload), &p); err != nil {
		return jobOutcome{code: "invalid_job"}
	}
	if j.Kind == "calendar_message" {
		m, err := store.get(ctx, j.MessageID)
		if err != nil || m.CalendarStatus != "adding" {
			return jobOutcome{code: "resource_changed"}
		}
	}
	ref := j.SessionHash
	if len(ref) > 16 {
		ref = ref[:16]
	}
	caller := calendarCaller{OwnerID: j.OwnerID, SessionRef: ref, Timezone: p.Timezone, Language: p.Language}
	var created createdEvent
	var err error
	if err = verifyJobLease(ctx, a.Jobs.db); err != nil || ctx.Err() != nil {
		return jobOutcome{code: "cancelled"}
	}
	switch j.Kind {
	case "calendar_message", "calendar_create":
		created, err = svc.CreateScopedEvent(ctx, caller, p.Create)
	case "calendar_update":
		created, err = svc.UpdateScopedEvent(ctx, caller, p.ID, p.Update)
	case "calendar_delete":
		err = svc.DeleteScopedEvent(ctx, caller, p.ID)
	}
	if err != nil {
		var tool CalendarToolError
		if errors.As(err, &tool) {
			raw, _ := json.Marshal(tool.Conflicts)
			if tool.Uncertain || tool.Code == "calendar_outcome_unknown" {
				return jobOutcome{code: "calendar_outcome_unknown", uncertain: true}
			}
			switch tool.Code {
			case "not_found", "calendar_conflict", "idempotency_conflict", "duplicate_external_id", "stale_revision", "invalid_datetime", "invalid_timezone", "nonexistent_local_time", "ambiguous_local_time", "invalid_event", "forbidden_scope":
				return jobOutcome{code: tool.Code, result: string(raw)}
			}
			return jobOutcome{code: "calendar_error"}
		}
		if errors.Is(err, errCalendarUnavailable) && ctx.Err() == nil {
			return jobOutcome{code: "calendar_unavailable", retry: true}
		}
		if errors.Is(err, errCalendarAuthFailed) {
			return jobOutcome{code: "calendar_auth_failed"}
		}
		return jobOutcome{code: "calendar_outcome_unknown", uncertain: true}
	}
	result, _ := json.Marshal(created)
	return jobOutcome{result: string(result), apply: func(ctx context.Context, tx *sql.Tx) error {
		if j.Kind == "calendar_message" {
			conflicts, _ := json.Marshal(created.Conflicts)
			if _, err := tx.ExecContext(ctx, `UPDATE message_calendar_links SET status='created',calendar_event_id=?,title=?,start_rfc3339=?,end_rfc3339=?,timezone=?,conflicts_json=?,last_error_code='',updated_at=unixepoch() WHERE owner_id=? AND message_id=? AND status='adding'`, created.Event.ID, created.Event.Title, created.Event.StartRFC3339, created.Event.EndRFC3339, p.Create.Timezone, string(conflicts), j.OwnerID, j.MessageID); err != nil {
				return err
			}
			_, err := tx.ExecContext(ctx, `UPDATE messages SET calendar_event_id=?,calendar_status='created',meeting_title=CASE WHEN meeting_title='' THEN ? ELSE meeting_title END,meeting_start=CASE WHEN meeting_start='' THEN ? ELSE meeting_start END,meeting_end=CASE WHEN meeting_end='' THEN ? ELSE meeting_end END,revision=revision+1 WHERE owner_id=? AND id=? AND calendar_status='adding'`, created.Event.ID, created.Event.Title, created.Event.Start, created.Event.End, j.OwnerID, j.MessageID)
			return err // message trigger records the event atomically
		}
		ev := ScopedEvent{OwnerID: j.OwnerID, AggregateType: "calendar_event", AggregateID: created.Event.ID, Revision: created.Event.Revision, Type: "calendar.event_created", Status: "created"}
		if j.Kind == "calendar_update" {
			ev.Type = "calendar.event_updated"
			ev.Status = "updated"
		}
		if j.Kind == "calendar_delete" {
			ev.AggregateID = p.ID
			ev.Type = "calendar.event_deleted"
			ev.Status = "deleted"
			if _, err := tx.ExecContext(ctx, `UPDATE messages SET calendar_event_id='',calendar_status='',revision=revision+1 WHERE owner_id=? AND calendar_event_id=? AND deleted_at IS NULL`, j.OwnerID, p.ID); err != nil {
				return err
			}
			if _, err := tx.ExecContext(ctx, `DELETE FROM message_calendar_links WHERE owner_id=? AND calendar_event_id=?`, j.OwnerID, p.ID); err != nil {
				return err
			}
		}
		return a.outboxStore.AppendTx(ctx, tx, ev)
	}}
}

func (api *mailAPI) queueCalendar(w http.ResponseWriter, r *http.Request, caller calendarCaller, kind string, p queuedCalendar) (createdEvent, bool) {
	p.Timezone = caller.Timezone
	p.Language = caller.Language
	var key string
	if kind == "calendar_create" {
		if explicit := strings.TrimSpace(p.Create.IdempotencyKey); explicit != "" {
			hash := sha256.Sum256([]byte(explicit))
			key = hex.EncodeToString(hash[:])
		} else {
			reqKey := newLeaseToken()
			p.Create.IdempotencyKey = "core:" + reqKey
			key = "req:" + reqKey
		}
	} else if explicit := strings.TrimSpace(r.Header.Get("Idempotency-Key")); explicit != "" {
		// A client can distinguish a new, intentional update/delete from replay.
		hash := sha256.Sum256([]byte(explicit))
		key = "explicit:" + hex.EncodeToString(hash[:])
	} else {
		key = "req:" + newLeaseToken()
	}
	j, err := api.app.Jobs.enqueue(r.Context(), durableJob{OwnerID: caller.OwnerID, Kind: kind, Key: key, Priority: 10, MaxAttempts: 3, SessionHash: hashToken(bearerToken(r)), Payload: encodeCalendar(p)})
	if err != nil {
		queueError(w, err)
		return createdEvent{}, false
	}
	return api.waitCalendarJob(w, r, j, caller.Language)
}

func (api *mailAPI) waitCalendarJob(w http.ResponseWriter, r *http.Request, j durableJob, lang string) (createdEvent, bool) {
	opCtx, stop := sessionOperationContext(r.Context(), bearerToken(r), j.OwnerID)
	defer stop()
	ctx, cancel := context.WithTimeout(opCtx, 20*time.Second)
	defer cancel()
	finished, err := api.app.Jobs.wait(ctx, j.OwnerID, j.ID)
	if err != nil {
		if opCtx.Err() != nil && r.Context().Err() == nil {
			writeError(w, 401, "session revoked")
			return createdEvent{}, false
		}
		writeJSON(w, 503, map[string]any{"error": "calendar operation pending", "code": "calendar_operation_pending", "job_id": j.ID})
		return createdEvent{}, false
	}
	if finished.Status != "completed" {
		code := finished.ErrorCode
		if finished.Status == "dead" && code == "lease_expired" {
			code = "calendar_outcome_unknown"
		}
		switch code {
		case "calendar_unavailable":
			writeCalendarError(w, lang, errCalendarUnavailable)
		case "calendar_auth_failed":
			writeCalendarError(w, lang, errCalendarAuthFailed)
		case "session_revoked":
			writeError(w, 401, "session revoked")
		case "cancelled":
			if u, valid := userBySession(bearerToken(r)); !valid || u.ID != j.OwnerID {
				writeError(w, 401, "session revoked")
			} else {
				writeJSON(w, http.StatusConflict, map[string]any{"error": "calendar operation cancelled", "code": "cancelled"})
			}
		default:
			var conflicts []calendarEvent
			_ = json.Unmarshal([]byte(finished.Result), &conflicts)
			writeCalendarError(w, lang, CalendarToolError{Code: code, Conflicts: conflicts})
		}
		return createdEvent{}, false
	}
	var result createdEvent
	if err = json.Unmarshal([]byte(finished.Result), &result); err != nil {
		writeActionError(w, err)
		return result, false
	}
	return result, true
}
