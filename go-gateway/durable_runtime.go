package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/mail"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

const durableWorkers = 4

type jobContextKey struct{}

// Check the lease, cancellation and session in the same transaction as a
// local effect, or immediately before an external dispatch.
func verifyJobLease(ctx context.Context, queryer interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}) error {
	j, ok := ctx.Value(jobContextKey{}).(durableJob)
	if !ok {
		return nil
	}
	var found int
	err := queryer.QueryRowContext(ctx, `SELECT 1 FROM durable_jobs j
		WHERE owner_id=? AND id=? AND status='running' AND lease_token=? AND cancel_requested=0 AND lease_until>?
		AND (session_hash='' OR EXISTS(SELECT 1 FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=j.session_hash AND s.user_id=j.owner_id AND s.expires_at>unixepoch() AND s.auth_version=u.auth_version))`,
		j.OwnerID, j.ID, j.LeaseToken, time.Now().UnixMilli()).Scan(&found)
	if errors.Is(err, sql.ErrNoRows) {
		return errJobLost
	}
	return err
}

func fencedSyncExec(ctx context.Context, database *sql.DB, query string, args ...any) (sql.Result, error) {
	if _, ok := ctx.Value(jobContextKey{}).(durableJob); !ok {
		return database.ExecContext(ctx, query, args...)
	}
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if err = verifyJobLease(ctx, tx); err != nil {
		return nil, err
	}
	res, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	return res, tx.Commit()
}

func (a *App) startDurableWorkers(ctx context.Context) {
	for i := 0; i < durableWorkers; i++ {
		worker := newLeaseToken()
		a.background(func() {
			for ctx.Err() == nil {
				j, err := a.Jobs.claim(ctx, worker)
				if err != nil {
					if !errors.Is(err, sql.ErrNoRows) && ctx.Err() == nil {
						log.Print("durable claim failed")
					}
					if !waitPeriod(ctx, 200*time.Millisecond) {
						return
					}
					continue
				}
				a.runDurableJob(ctx, j)
			}
		})
	}
	a.background(func() {
		ticker := time.NewTicker(time.Second)
		defer ticker.Stop()
		cleanup := time.NewTicker(time.Minute)
		defer cleanup.Stop()
		for ctx.Err() == nil {
			if a.SyncService != nil {
				if err := a.scheduleMail(ctx); err != nil && ctx.Err() == nil {
					log.Print("durable scheduler failed")
				}
			}
			if a.Analyzer != nil || (a.SyncService != nil && a.SyncService.analyzer != nil) {
				if err := a.scheduleAnalysis(ctx); err != nil && ctx.Err() == nil {
					log.Print("durable analysis scheduler failed")
				}
			}
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			case <-cleanup.C:
				if err := a.pruneDurableHistory(ctx); err != nil && ctx.Err() == nil {
					log.Print("durable history cleanup failed")
				}
			}
		}
	})
}

const maxRetainedOrdinaryJobsPerOwner = 2000

func (a *App) pruneDurableHistory(ctx context.Context) error {
	if a.outboxStore != nil {
		if err := a.outboxStore.prune(ctx); err != nil {
			return err
		}
	}
	if a.Jobs == nil {
		return nil
	}
	cutoffMs := a.Jobs.now().Add(-30 * 24 * time.Hour).UnixMilli()
	// Expire old ordinary work while preserving dead/uncertain external writes,
	// explicit-idempotency calendar records, and failed analysis tombstones (with their attempts).
	// ON DELETE CASCADE cleans up job_attempts atomically with the deleted parent durable_jobs rows.
	if _, err := a.Jobs.db.ExecContext(ctx, `DELETE FROM durable_jobs
		WHERE status IN ('completed','failed') AND updated_at<?
		AND (kind IN ('sync','draft')
			OR (kind='analysis' AND status='completed')
			OR (kind IN ('calendar_create','calendar_update','calendar_delete') AND dedupe_key LIKE 'req:%'))`, cutoffMs); err != nil {
		return err
	}
	// Enforce per-owner bounded history even within the 30-day window so high-frequency
	// sync/draft workloads cannot grow SQLite unboundedly.
	if _, err := a.Jobs.db.ExecContext(ctx, `DELETE FROM durable_jobs
		WHERE id IN (
			SELECT id FROM (
				SELECT id, row_number() OVER (PARTITION BY owner_id ORDER BY updated_at DESC, id DESC) AS rn
				FROM durable_jobs
				WHERE status IN ('completed','failed')
				AND (kind IN ('sync','draft')
					OR (kind='analysis' AND status='completed')
					OR (kind IN ('calendar_create','calendar_update','calendar_delete') AND dedupe_key LIKE 'req:%'))
			) WHERE rn > ?
		)`, maxRetainedOrdinaryJobsPerOwner); err != nil {
		return err
	}
	_, _ = a.Jobs.db.ExecContext(ctx, `PRAGMA wal_checkpoint(PASSIVE)`)
	return nil
}

func (a *App) runDurableJob(parent context.Context, j durableJob) {
	timeout := 3 * time.Minute
	if unsafeOnExpiry(j.Kind) {
		timeout = 30 * time.Second
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	a.Jobs.registerCancel(j.ID, cancel)
	defer a.Jobs.unregisterCancel(j.ID)
	stopSession := func() {}
	if j.SessionHash != "" {
		ctx, stopSession = sessionHashOperationContext(ctx, a.Jobs.db, j.SessionHash, j.OwnerID)
	}
	defer stopSession()
	ctx = context.WithValue(ctx, jobContextKey{}, j)
	heartbeatDone := make(chan struct{})
	heartbeatStop := make(chan struct{})
	go func() {
		defer close(heartbeatDone)
		hbInterval := a.Jobs.lease / 5
		if hbInterval < 50*time.Millisecond {
			hbInterval = 50 * time.Millisecond
		}
		pollInterval := min(hbInterval, 250*time.Millisecond)
		ticker := time.NewTicker(pollInterval)
		defer ticker.Stop()
		lastHB := time.Now()
		for {
			select {
			case <-heartbeatStop:
				return
			case <-ctx.Done():
				return
			case <-ticker.C:
				if time.Since(lastHB) >= hbInterval {
					if !a.Jobs.heartbeat(ctx, j) {
						cancel()
						return
					}
					lastHB = time.Now()
				} else {
					var active int
					err := a.Jobs.db.QueryRowContext(ctx, `SELECT 1 FROM durable_jobs WHERE owner_id=? AND id=? AND status='running' AND lease_token=? AND cancel_requested=0`, j.OwnerID, j.ID, j.LeaseToken).Scan(&active)
					if errors.Is(err, sql.ErrNoRows) {
						cancel()
						return
					}
				}
			}
		}
	}()
	out := jobOutcome{code: "session_revoked"}
	if ctx.Err() == nil {
		out = a.executeJob(ctx, j)
	}
	if ctx.Err() != nil && !unsafeOnExpiry(j.Kind) {
		out = jobOutcome{code: "cancelled"}
		// Shutdown/timeout and a still-valid session permit safe retries.
		if parent.Err() != nil || errors.Is(ctx.Err(), context.DeadlineExceeded) {
			out = jobOutcome{code: "interrupted", retry: true}
		}
	}
	close(heartbeatStop)
	<-heartbeatDone
	done, release := context.WithTimeout(context.Background(), 5*time.Second)
	defer release()
	if err := a.Jobs.finish(done, j, out); err != nil && !errors.Is(err, errJobLost) {
		log.Print("durable outcome will be recovered")
	}
}

func (a *App) executeJob(ctx context.Context, j durableJob) jobOutcome {
	store := mailStore{db: a.Jobs.db, ownerID: j.OwnerID}
	switch j.Kind {
	case "sync":
		if a.SyncService == nil {
			return jobOutcome{code: "sync_disabled", retry: true}
		}
		account, err := store.account(ctx, j.AccountID)
		if err != nil || !account.Enabled || account.Archived || account.ConfigRevision != j.ConfigRevision {
			return jobOutcome{code: "account_changed"}
		}
		if err = a.SyncService.SyncAccount(ctx, j.OwnerID, j.AccountID); err != nil {
			code, _ := classifySafeMailError(err)
			return jobOutcome{code: code, retry: true}
		}
		return jobOutcome{}
	case "analysis":
		return a.runAnalysis(ctx, j, store)
	case "draft":
		return a.runDraft(ctx, j, store)
	case "send":
		return a.runSend(ctx, j, store)
	case "calendar_message", "calendar_create", "calendar_update", "calendar_delete":
		return a.runCalendarJob(ctx, j, store)
	default:
		return jobOutcome{code: "unknown_kind"}
	}
}

func (a *App) runAnalysis(ctx context.Context, j durableJob, store mailStore) jobOutcome {
	analyzer := a.Analyzer
	if analyzer == nil && a.SyncService != nil {
		analyzer = a.SyncService.analyzer
	}
	if analyzer == nil {
		return jobOutcome{code: "analysis_unavailable", retry: true}
	}
	m, err := store.get(ctx, j.MessageID)
	if err != nil || m.Revision != j.Revision || m.Status != "pending" || (m.AnalysisStatus != "pending" && m.AnalysisStatus != "failed") {
		return jobOutcome{code: "resource_changed"}
	}
	account, err := store.account(ctx, j.AccountID)
	if err != nil || !account.Enabled || account.Archived || account.ConfigRevision != j.ConfigRevision {
		return jobOutcome{code: "account_changed"}
	}
	settings, err := store.getSettings(ctx)
	if err != nil {
		return jobOutcome{code: "settings_unavailable", retry: true}
	}
	if !settings.AI.AutoAnalyze {
		return jobOutcome{code: "analysis_disabled"}
	}
	decision, err := analyzer(ctx, m.From, m.Subject, m.Body)
	if err != nil {
		return jobOutcome{code: "ai_unavailable", retry: true}
	}
	if decision.Suspicious {
		decision.RequiresConfirmation = false
		decision.SuggestedAction = suspiciousSafeSuggestion
	}
	return jobOutcome{apply: func(ctx context.Context, tx *sql.Tx) error {
		// Compare the current account generation and message version in the same write.
		res, err := tx.ExecContext(ctx, `UPDATE messages SET urgency=?,requires_confirmation=?,suggested_action=?,suspicious=?,suspicion_reason=?,analysis_status='done',analysis_error='',revision=revision+1
			WHERE owner_id=? AND id=? AND revision=? AND status='pending' AND deleted_at IS NULL AND analysis_status IN ('pending','failed')
			AND EXISTS(SELECT 1 FROM mail_accounts a WHERE a.owner_id=messages.owner_id AND a.id=messages.account_id AND a.enabled=1 AND a.archived_at IS NULL AND a.config_revision=?) AND coalesce((SELECT json_extract(ai_json,'$.auto_analyze') FROM user_settings WHERE owner_id=messages.owner_id),1)<>0`,
			decision.Urgency, boolToInt(decision.RequiresConfirmation), decision.SuggestedAction, boolToInt(decision.Suspicious), decision.SuspicionReason, j.OwnerID, j.MessageID, j.Revision, j.ConfigRevision)
		if err != nil {
			return err
		}
		if n, err := res.RowsAffected(); err != nil {
			return err
		} else if n != 1 {
			return errJobConflict
		}
		_, err = tx.ExecContext(ctx, `UPDATE mail_account_sync_state SET pending_ai=(SELECT count(*) FROM messages m WHERE m.owner_id=? AND m.account_id=? AND m.folder=? AND m.deleted_at IS NULL AND m.status='pending' AND m.analysis_status IN ('pending','failed')) WHERE owner_id=? AND account_id=? AND folder=?`, j.OwnerID, j.AccountID, m.Folder, j.OwnerID, j.AccountID, m.Folder)
		return err
	}}
}

func (a *App) runDraft(ctx context.Context, j durableJob, store mailStore) jobOutcome {
	m, err := store.get(ctx, j.MessageID)
	if err != nil || m.Revision != j.Revision || m.Status != "drafting" {
		return jobOutcome{code: "resource_changed"}
	}
	settings, err := store.getSettings(ctx)
	if err != nil {
		return jobOutcome{code: "settings_unavailable", retry: true}
	}
	result, err := requestScopedDraftCtx(ctx, a.AgentURL, a.AgentKey, m, settings)
	if err != nil {
		return jobOutcome{code: "agent_unavailable", retry: true}
	}
	if result.UID != m.ID || result.Problems != "" || strings.TrimSpace(result.Draft) == "" || utf8.RuneCountInString(result.Draft) > 5000 {
		return jobOutcome{code: "draft_invalid"}
	}
	draftText := applyOwnerSignature(result.Draft, settings.AI.Signature)
	meetingTitle, meetingStart, meetingEnd, calendarNote := m.MeetingTitle, m.MeetingStart, m.MeetingEnd, m.CalendarNote
	if settings.Automation.ExtractMeetings && result.Meeting != nil && strings.TrimSpace(result.Meeting.Start) != "" {
		meetingTitle = strings.TrimSpace(result.Meeting.Title)
		meetingStart = strings.TrimSpace(result.Meeting.Start)
		meetingEnd = strings.TrimSpace(result.Meeting.End)
		ref := j.SessionHash
		if len(ref) > 16 {
			ref = ref[:16]
		}
		calendarNote = (&mailAPI{app: a}).checkMeetingAvailabilityNote(ctx, j.OwnerID, ref, settings, meetingStart, meetingEnd)
	}
	return jobOutcome{apply: func(ctx context.Context, tx *sql.Tx) error {
		res, err := tx.ExecContext(ctx, `UPDATE messages SET status='draft_ready',draft=?,meeting_title=?,meeting_start=?,meeting_end=?,calendar_note=?,revision=revision+1 WHERE owner_id=? AND id=? AND revision=? AND status='drafting' AND deleted_at IS NULL`, draftText, meetingTitle, meetingStart, meetingEnd, calendarNote, j.OwnerID, j.MessageID, j.Revision)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n != 1 {
			return errJobConflict
		}
		return nil
	}}
}

func (a *App) runSend(ctx context.Context, j durableJob, store mailStore) jobOutcome {
	if a.SendOwnedMail == nil {
		return jobOutcome{code: "send_disabled"}
	}
	_, release, err := a.accountOperations().acquire(ctx, accountGuardKey{j.OwnerID, j.AccountID}, false, false)
	if err != nil {
		return jobOutcome{code: "account_busy"}
	}
	defer release()
	m, err := store.get(ctx, j.MessageID)
	if err != nil || m.Revision != j.Revision || m.Status != "sending" {
		return jobOutcome{code: "resource_changed"}
	}
	account, err := store.account(ctx, j.AccountID)
	if err != nil || !account.Enabled || account.Archived || account.ConfigRevision != j.ConfigRevision {
		return jobOutcome{code: "account_changed"}
	}
	to, err := mail.ParseAddress(m.From)
	if err != nil {
		return jobOutcome{code: "invalid_recipient"}
	}
	subject := m.Subject
	if !strings.HasPrefix(strings.ToLower(subject), "re:") {
		subject = "Re: " + subject
	}
	if err := verifyJobLease(ctx, a.Jobs.db); err != nil || ctx.Err() != nil {
		return jobOutcome{code: "cancelled"}
	}
	p := mailPreview{MessageID: m.ID, AccountID: account.ID, Revision: m.Revision, From: account.Sender, To: to.Address, Subject: subject, Draft: m.Draft}
	// Once the transport is invoked, even a timeout or cancellation is uncertain.
	if err = a.SendOwnedMail(ctx, account, p); err != nil {
		return jobOutcome{code: "send_unknown", uncertain: true}
	}
	return jobOutcome{apply: func(ctx context.Context, tx *sql.Tx) error {
		_, err := tx.ExecContext(ctx, `UPDATE messages SET status='sent',revision=revision+1 WHERE owner_id=? AND id=? AND status='sending'`, j.OwnerID, j.MessageID)
		return err
	}}
}

func syncBackoffSeconds(interval, consecutiveErrors int64) int64 {
	if interval <= 0 {
		interval = 60
	}
	if consecutiveErrors <= 0 {
		return interval
	}
	shift := consecutiveErrors - 1
	if shift > 6 {
		shift = 6
	}
	maxBackoff := int64(3600)
	if interval > maxBackoff {
		maxBackoff = interval
	}
	backoff := interval << shift
	if backoff <= 0 || backoff > maxBackoff {
		return maxBackoff
	}
	return backoff
}

func (a *App) scheduleMail(ctx context.Context) error {
	// All configured owners are scheduled independently. Closed single-owner
	// installs retain their restriction; multi-owner mode requires explicit opt-in.
	now := a.Jobs.now().Unix()
	filter := a.Jobs.ownerFilter
	rows, err := a.Jobs.db.QueryContext(ctx, `SELECT a.owner_id,a.id,a.config_revision,a.sync_interval_seconds,coalesce(s.last_attempt_at,0),coalesce(s.consecutive_errors,0)
		FROM mail_accounts a JOIN users u ON u.id=a.owner_id
		LEFT JOIN mail_account_sync_state s ON s.owner_id=a.owner_id AND s.account_id=a.id AND s.folder=a.folder
		LEFT JOIN user_settings st ON st.owner_id=a.owner_id
		WHERE a.enabled=1 AND a.archived_at IS NULL AND a.imap_host<>'' AND (?='' OR u.login=?)
		AND coalesce(json_extract(st.automation_json,'$.auto_sync_enabled'),1)<>0
		AND coalesce(s.last_attempt_at,0)+a.sync_interval_seconds<=?
		AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=a.owner_id AND j.account_id=a.id AND j.kind='sync' AND j.status IN ('pending','running','retrying'))
		ORDER BY (SELECT count(*) FROM durable_jobs j WHERE j.owner_id=a.owner_id AND j.status IN ('pending','running','retrying')),coalesce(s.last_attempt_at,0),a.owner_id,a.id LIMIT 200`, filter, filter, now)
	if err != nil {
		return err
	}
	var jobs []durableJob
	for rows.Next() {
		var j durableJob
		var interval, lastAttempt, consecutiveErrors int64
		if err = rows.Scan(&j.OwnerID, &j.AccountID, &j.ConfigRevision, &interval, &lastAttempt, &consecutiveErrors); err != nil {
			rows.Close()
			return err
		}
		if lastAttempt > 0 && lastAttempt+syncBackoffSeconds(interval, consecutiveErrors) > now {
			continue
		}
		if interval <= 0 {
			interval = 60
		}
		j.Kind = "sync"
		j.Key = fmt.Sprintf("%d:%d:%d:%d", j.AccountID, j.ConfigRevision, consecutiveErrors, now/interval)
		j.MaxAttempts = 4
		j.Priority = 1
		jobs = append(jobs, j)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, j := range jobs {
		if _, err = a.Jobs.enqueue(ctx, j); err != nil && !errors.Is(err, errQueueFull) {
			return err
		}
	}
	return nil
}

func (a *App) scheduleAnalysis(ctx context.Context) error {
	filter := a.Jobs.ownerFilter
	rows, err := a.Jobs.db.QueryContext(ctx, `SELECT m.owner_id,m.account_id,m.id,m.revision,a.config_revision
		FROM messages m JOIN mail_accounts a ON a.owner_id=m.owner_id AND a.id=m.account_id JOIN users u ON u.id=m.owner_id
		LEFT JOIN user_settings st ON st.owner_id=m.owner_id
		WHERE m.deleted_at IS NULL AND m.status='pending' AND m.analysis_status IN ('pending','failed')
		AND a.enabled=1 AND a.archived_at IS NULL AND (?='' OR u.login=?)
		AND coalesce(json_extract(st.ai_json,'$.auto_analyze'),1)<>0
		AND NOT EXISTS(SELECT 1 FROM durable_jobs j WHERE j.owner_id=m.owner_id AND j.message_id=m.id AND j.kind='analysis' AND j.revision=m.revision AND j.config_revision=a.config_revision)
		ORDER BY (SELECT count(*) FROM durable_jobs j WHERE j.owner_id=m.owner_id AND j.status IN ('pending','running','retrying')),m.id LIMIT 200`, filter, filter)
	if err != nil {
		return err
	}
	var jobs []durableJob
	for rows.Next() {
		var j durableJob
		if err = rows.Scan(&j.OwnerID, &j.AccountID, &j.MessageID, &j.Revision, &j.ConfigRevision); err != nil {
			rows.Close()
			return err
		}
		j.Kind = "analysis"
		j.Key = jobKey(j.MessageID, j.Revision) + ":" + strconv.FormatInt(j.ConfigRevision, 10)
		j.MaxAttempts = 4
		jobs = append(jobs, j)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, j := range jobs {
		if _, err = a.Jobs.enqueue(ctx, j); err != nil && !errors.Is(err, errQueueFull) {
			return err
		}
	}
	return nil
}

func (q *jobQueue) claimMessage(ctx context.Context, m scopedMessage, owner int64, kind, sessionHash string, configRevision int64, from ...string) (scopedMessage, error) {
	tx, err := q.db.BeginTx(ctx, nil)
	if err != nil {
		return scopedMessage{}, err
	}
	defer tx.Rollback()
	target := "drafting"
	maxAttempts := 4
	if kind == "send" {
		target = "sending"
		maxAttempts = 1
		var valid int
		if err = tx.QueryRowContext(ctx, `SELECT count(*) FROM mail_accounts WHERE owner_id=? AND id=? AND config_revision=? AND enabled=1 AND archived_at IS NULL`, owner, m.AccountID, configRevision).Scan(&valid); err != nil {
			return scopedMessage{}, err
		}
		if valid != 1 {
			return scopedMessage{}, errStalePreview
		}
	}
	allowed := false
	for _, status := range from {
		if m.Status == status {
			allowed = true
		}
	}
	if !allowed {
		return scopedMessage{}, ErrWrongStatus{m.Status}
	}
	updated, err := scanScopedMessage(tx.QueryRowContext(ctx, `UPDATE messages SET status=?,revision=revision+1 WHERE owner_id=? AND id=? AND revision=? AND status=? AND deleted_at IS NULL RETURNING `+scopedMessageColumns, target, owner, m.ID, m.Revision, m.Status))
	if errors.Is(err, sql.ErrNoRows) {
		return updated, errStalePreview
	}
	if err != nil {
		return updated, err
	}
	_, err = q.enqueueTx(ctx, tx, durableJob{OwnerID: owner, AccountID: m.AccountID, MessageID: m.ID, Kind: kind, Key: jobKey(m.ID, updated.Revision), Priority: 10, MaxAttempts: maxAttempts, SessionHash: sessionHash, Revision: updated.Revision, ConfigRevision: configRevision})
	if err != nil {
		return updated, err
	}
	return updated, tx.Commit()
}

// Only private job storage carries the calendar request, not event metadata or monitoring.
type queuedCalendar struct {
	ID       string
	Create   calendarCreateParams
	Update   calendarUpdateParams
	Timezone string
	Language string
}

func encodeCalendar(p queuedCalendar) string { raw, _ := json.Marshal(p); return string(raw) }
