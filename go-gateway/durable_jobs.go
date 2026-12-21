package main

import (
	"context"
	cryptorand "crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	randv2 "math/rand/v2"
	"net/http"
	"strconv"
	"sync"
	"time"
)

const jobColumns = `id,owner_id,coalesce(account_id,0),coalesce(message_id,0),kind,dedupe_key,priority,status,
	attempts,max_attempts,run_at,lease_until,lease_token,worker_id,cancel_requested,
	session_hash,revision,config_revision,payload,result,error_code,created_at,updated_at`

var (
	errQueueFull   = errors.New("durable job queue is full")
	errJobConflict = errors.New("job cannot be changed")
	errJobLost     = errors.New("job lease lost")
)

type durableJob struct {
	ID              int64  `json:"id"`
	OwnerID         int64  `json:"-"`
	AccountID       int64  `json:"account_id,omitempty"`
	MessageID       int64  `json:"message_id,omitempty"`
	Kind            string `json:"kind"`
	Key             string `json:"-"`
	Priority        int    `json:"priority"`
	Status          string `json:"status"`
	Attempts        int    `json:"attempts"`
	MaxAttempts     int    `json:"max_attempts"`
	RunAt           int64  `json:"run_at_ms"`
	LeaseUntil      int64  `json:"lease_until_ms,omitempty"`
	LeaseToken      string `json:"-"`
	WorkerID        string `json:"worker_id,omitempty"`
	CancelRequested bool   `json:"cancel_requested"`
	SessionHash     string `json:"-"`
	Revision        int64  `json:"-"`
	ConfigRevision  int64  `json:"-"`
	Payload         string `json:"-"`
	Result          string `json:"-"`
	ErrorCode       string `json:"error_code,omitempty"`
	CreatedAt       int64  `json:"created_at_ms"`
	UpdatedAt       int64  `json:"updated_at_ms"`
}

type jobQueue struct {
	db          *sql.DB
	now         func() time.Time
	lease       time.Duration
	maxTotal    int
	maxOwner    int
	ownerFilter string

	cancelMu sync.Mutex
	cancels  map[int64]context.CancelFunc
}

func newJobQueue(database *sql.DB) *jobQueue {
	return &jobQueue{
		db:          database,
		now:         time.Now,
		lease:       30 * time.Second,
		maxTotal:    2000,
		maxOwner:    250,
		ownerFilter: ownerLogin,
		cancels:     map[int64]context.CancelFunc{},
	}
}

func (q *jobQueue) registerCancel(jobID int64, cancel context.CancelFunc) {
	q.cancelMu.Lock()
	if q.cancels == nil {
		q.cancels = map[int64]context.CancelFunc{}
	}
	q.cancels[jobID] = cancel
	q.cancelMu.Unlock()
}

func (q *jobQueue) unregisterCancel(jobID int64) {
	q.cancelMu.Lock()
	delete(q.cancels, jobID)
	q.cancelMu.Unlock()
}

func (q *jobQueue) notifyCancel(jobID int64) {
	q.cancelMu.Lock()
	fn := q.cancels[jobID]
	q.cancelMu.Unlock()
	if fn != nil {
		fn()
	}
}

func sameJobPayload(kind, a, b string) bool {
	if a == b {
		return true
	}
	if kind == "calendar_create" || kind == "calendar_update" || kind == "calendar_delete" || kind == "calendar_message" {
		var pa, pb queuedCalendar
		if json.Unmarshal([]byte(a), &pa) == nil && json.Unmarshal([]byte(b), &pb) == nil {
			pa.Language = ""
			pb.Language = ""
			return encodeCalendar(pa) == encodeCalendar(pb)
		}
	}
	return false
}

func scanJob(row interface{ Scan(...any) error }) (durableJob, error) {
	var j durableJob
	err := row.Scan(&j.ID, &j.OwnerID, &j.AccountID, &j.MessageID, &j.Kind, &j.Key, &j.Priority, &j.Status,
		&j.Attempts, &j.MaxAttempts, &j.RunAt, &j.LeaseUntil, &j.LeaseToken, &j.WorkerID, &j.CancelRequested,
		&j.SessionHash, &j.Revision, &j.ConfigRevision, &j.Payload, &j.Result, &j.ErrorCode, &j.CreatedAt, &j.UpdatedAt)
	return j, err
}

func (q *jobQueue) enqueue(ctx context.Context, j durableJob) (durableJob, error) {
	tx, err := q.db.BeginTx(ctx, nil)
	if err != nil {
		return durableJob{}, err
	}
	defer tx.Rollback()
	job, err := q.enqueueTx(ctx, tx, j)
	if err != nil {
		return job, err
	}
	return job, tx.Commit()
}

func (q *jobQueue) enqueueTx(ctx context.Context, tx *sql.Tx, j durableJob) (durableJob, error) {
	if j.OwnerID <= 0 || j.Key == "" || len(j.Key) > 256 || len(j.Payload) > 64<<10 || j.MaxAttempts < 1 || j.MaxAttempts > 10 {
		return durableJob{}, errors.New("invalid durable job")
	}
	// Verify the account/message relationship at the queue boundary, not only in the HTTP handler.
	if j.MessageID > 0 {
		var accountID int64
		if err := tx.QueryRowContext(ctx, `SELECT account_id FROM messages WHERE owner_id=? AND id=? AND deleted_at IS NULL`, j.OwnerID, j.MessageID).Scan(&accountID); err != nil {
			return durableJob{}, err
		}
		if accountID != j.AccountID {
			return durableJob{}, ErrEmailNotFound
		}
	}
	existing, err := scanJob(tx.QueryRowContext(ctx, "SELECT "+jobColumns+" FROM durable_jobs WHERE owner_id=? AND kind=? AND dedupe_key=?", j.OwnerID, j.Kind, j.Key))
	if err == nil {
		if !sameJobPayload(j.Kind, existing.Payload, j.Payload) || existing.AccountID != j.AccountID || existing.MessageID != j.MessageID {
			return durableJob{}, errJobConflict
		}
		return existing, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return durableJob{}, err
	}
	if j.Kind == "sync" {
		existing, err = scanJob(tx.QueryRowContext(ctx, "SELECT "+jobColumns+" FROM durable_jobs WHERE owner_id=? AND account_id=? AND kind='sync' AND status IN ('pending','running','retrying')", j.OwnerID, j.AccountID))
		if err == nil {
			return existing, nil
		}
		if !errors.Is(err, sql.ErrNoRows) {
			return durableJob{}, err
		}
	}
	var total, owner int
	if err = tx.QueryRowContext(ctx, `SELECT count(*),coalesce(sum(owner_id=?),0) FROM durable_jobs WHERE status IN ('pending','running','retrying')`, j.OwnerID).Scan(&total, &owner); err != nil {
		return durableJob{}, err
	}
	if total >= q.maxTotal || owner >= q.maxOwner {
		return durableJob{}, errQueueFull
	}
	now := q.now().UnixMilli()
	if j.RunAt == 0 {
		j.RunAt = now
	}
	return scanJob(tx.QueryRowContext(ctx, `INSERT INTO durable_jobs(owner_id,account_id,message_id,kind,dedupe_key,priority,max_attempts,run_at,session_hash,revision,config_revision,payload,created_at,updated_at)
		VALUES(?,nullif(?,0),nullif(?,0),?,?,?,?,?,?,?,?,?,?,?) RETURNING `+jobColumns,
		j.OwnerID, j.AccountID, j.MessageID, j.Kind, j.Key, j.Priority, j.MaxAttempts, j.RunAt, j.SessionHash, j.Revision, j.ConfigRevision, j.Payload, now, now))
}

func newLeaseToken() string {
	raw := make([]byte, 16)
	if _, err := cryptorand.Read(raw); err != nil {
		panic("cannot create job lease")
	}
	return hex.EncodeToString(raw)
}

func retryDelay(attempt int) time.Duration {
	if attempt < 1 {
		attempt = 1
	}
	base := time.Second * time.Duration(1<<min(attempt-1, 8))
	return base + time.Duration(randv2.Int64N(int64(base/2)+1))
}

func unsafeOnExpiry(kind string) bool {
	return kind == "send" || kind == "calendar_message" || kind == "calendar_create" || kind == "calendar_update" || kind == "calendar_delete"
}

// settleResourceTx resolves the domain state when no further attempt will run.
// A claimed external write can have taken effect, so the conservative outcome is unknown.
func settleResourceTx(ctx context.Context, tx *sql.Tx, j durableJob, code string, uncertain bool) error {
	switch j.Kind {
	case "sync":
		_, err := tx.ExecContext(ctx, `UPDATE mail_account_sync_state SET status='idle' WHERE owner_id=? AND account_id=? AND status='syncing'`, j.OwnerID, j.AccountID)
		return err
	case "draft":
		_, err := tx.ExecContext(ctx, `UPDATE messages SET status='draft_failed',revision=revision+1 WHERE owner_id=? AND id=? AND status='drafting' AND deleted_at IS NULL`, j.OwnerID, j.MessageID)
		return err
	case "send":
		status := "draft_ready"
		if uncertain {
			status = "send_unknown"
		}
		_, err := tx.ExecContext(ctx, `UPDATE messages SET status=?,revision=revision+1 WHERE owner_id=? AND id=? AND status='sending' AND deleted_at IS NULL`, status, j.OwnerID, j.MessageID)
		return err
	case "calendar_message":
		status := "failed"
		if uncertain {
			status = "unknown"
		}
		if _, err := tx.ExecContext(ctx, `UPDATE message_calendar_links SET status=?,last_error_code=?,updated_at=unixepoch() WHERE owner_id=? AND message_id=? AND status='adding'`, status, code, j.OwnerID, j.MessageID); err != nil {
			return err
		}
		_, err := tx.ExecContext(ctx, `UPDATE messages SET calendar_status=?,revision=revision+1 WHERE owner_id=? AND id=? AND calendar_status='adding'`, status, j.OwnerID, j.MessageID)
		return err
	case "analysis":
		_, err := tx.ExecContext(ctx, `UPDATE messages SET analysis_status='failed',analysis_error=? WHERE owner_id=? AND id=? AND revision=? AND status='pending' AND analysis_status IN ('pending','failed') AND deleted_at IS NULL`, code, j.OwnerID, j.MessageID, j.Revision)
		return err
	}
	return nil
}

func (q *jobQueue) recoverTx(ctx context.Context, tx *sql.Tx, now int64) error {
	rows, err := tx.QueryContext(ctx, `SELECT `+jobColumns+` FROM durable_jobs j
		WHERE ((status='running' AND lease_until<=?) OR
		(status IN ('pending','retrying') AND (cancel_requested=1 OR
			(session_hash<>'' AND NOT EXISTS(SELECT 1 FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=j.session_hash AND s.user_id=j.owner_id AND s.expires_at>? AND s.auth_version=u.auth_version))))) AND (?='' OR EXISTS(SELECT 1 FROM users u WHERE u.id=j.owner_id AND u.login=?))
		ORDER BY id LIMIT 100`, now, now/1000, q.ownerFilter, q.ownerFilter)
	if err != nil {
		return err
	}
	var jobs []durableJob
	for rows.Next() {
		j, e := scanJob(rows)
		if e != nil {
			rows.Close()
			return e
		}
		jobs = append(jobs, j)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, j := range jobs {
		status, code := "failed", "cancelled"
		runAt := now
		if j.Status == "running" {
			code = "lease_expired"
			status = "dead"
			if !unsafeOnExpiry(j.Kind) && !j.CancelRequested && j.Attempts < j.MaxAttempts {
				status = "retrying"
				runAt = now + retryDelay(j.Attempts).Milliseconds()
			}
			if _, err = tx.ExecContext(ctx, `UPDATE job_attempts SET finished_at=?,outcome='expired',error_code=? WHERE owner_id=? AND job_id=? AND attempt=?`, now, code, j.OwnerID, j.ID, j.Attempts); err != nil {
				return err
			}
		}
		if status != "retrying" || j.Kind == "sync" {
			if err = settleResourceTx(ctx, tx, j, code, j.Status == "running" && unsafeOnExpiry(j.Kind)); err != nil {
				return err
			}
		}
		if _, err = tx.ExecContext(ctx, `UPDATE durable_jobs SET status=?,error_code=?,run_at=?,lease_token='',lease_until=0,worker_id='',updated_at=? WHERE owner_id=? AND id=?`, status, code, runAt, now, j.OwnerID, j.ID); err != nil {
			return err
		}
	}
	return nil
}

func (q *jobQueue) claim(ctx context.Context, worker string) (durableJob, error) {
	now := q.now().UnixMilli()
	// Fast read-only probe avoids opening BEGIN IMMEDIATE write locks when idle.
	var probe int
	probeErr := q.db.QueryRowContext(ctx, `SELECT 1 FROM durable_jobs j
		WHERE (?='' OR EXISTS(SELECT 1 FROM users u WHERE u.id=j.owner_id AND u.login=?))
		AND (
			(status='running' AND lease_until<=?)
			OR (status IN ('pending','retrying') AND (
				cancel_requested=1
				OR (session_hash<>'' AND NOT EXISTS(SELECT 1 FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=j.session_hash AND s.user_id=j.owner_id AND s.expires_at>? AND s.auth_version=u.auth_version))
				OR (run_at<=? AND attempts<max_attempts
					AND (account_id IS NULL OR NOT EXISTS(SELECT 1 FROM durable_jobs k WHERE k.owner_id=j.owner_id AND k.account_id=j.account_id AND k.status='running')))
			))
		) LIMIT 1`, q.ownerFilter, q.ownerFilter, now, now/1000, now).Scan(&probe)
	if errors.Is(probeErr, sql.ErrNoRows) {
		return durableJob{}, sql.ErrNoRows
	}
	if probeErr != nil {
		return durableJob{}, probeErr
	}
	tx, err := q.db.BeginTx(ctx, nil)
	if err != nil {
		return durableJob{}, err
	}
	defer tx.Rollback()
	now = q.now().UnixMilli()
	if err = q.recoverTx(ctx, tx, now); err != nil {
		return durableJob{}, err
	}
	j, err := scanJob(tx.QueryRowContext(ctx, `SELECT `+jobColumns+` FROM durable_jobs j
		WHERE status IN ('pending','retrying') AND run_at<=? AND cancel_requested=0 AND attempts<max_attempts
		AND (?='' OR EXISTS(SELECT 1 FROM users u WHERE u.id=j.owner_id AND u.login=?))
		AND (session_hash='' OR EXISTS(SELECT 1 FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=j.session_hash AND s.user_id=j.owner_id AND s.expires_at>? AND s.auth_version=u.auth_version))
		AND (account_id IS NULL OR NOT EXISTS(SELECT 1 FROM durable_jobs k WHERE k.owner_id=j.owner_id AND k.account_id=j.account_id AND k.status='running'))
		ORDER BY (SELECT count(*) FROM durable_jobs k WHERE k.owner_id=j.owner_id AND k.status='running'),priority DESC,run_at,id LIMIT 1`, now, q.ownerFilter, q.ownerFilter, now/1000))
	if errors.Is(err, sql.ErrNoRows) {
		if e := tx.Commit(); e != nil {
			return j, e
		}
		return j, err
	}
	if err != nil {
		return j, err
	}
	j, err = scanJob(tx.QueryRowContext(ctx, `UPDATE durable_jobs SET status='running',attempts=attempts+1,lease_until=?,lease_token=?,worker_id=?,updated_at=? WHERE owner_id=? AND id=? RETURNING `+jobColumns, now+q.lease.Milliseconds(), newLeaseToken(), worker, now, j.OwnerID, j.ID))
	if err != nil {
		return j, err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO job_attempts(owner_id,job_id,attempt,worker_id,started_at) VALUES(?,?,?,?,?)`, j.OwnerID, j.ID, j.Attempts, worker, now); err != nil {
		return j, err
	}
	return j, tx.Commit()
}

func (q *jobQueue) heartbeat(ctx context.Context, j durableJob) bool {
	now := q.now().UnixMilli()
	res, err := q.db.ExecContext(ctx, `UPDATE durable_jobs SET lease_until=?,updated_at=? WHERE owner_id=? AND id=? AND status='running' AND lease_token=? AND cancel_requested=0 AND lease_until>?`, now+q.lease.Milliseconds(), now, j.OwnerID, j.ID, j.LeaseToken, now)
	if err != nil {
		return false
	}
	n, _ := res.RowsAffected()
	return n == 1
}

type jobOutcome struct {
	code      string
	retry     bool
	uncertain bool
	result    string
	apply     func(context.Context, *sql.Tx) error
}

func (q *jobQueue) finish(ctx context.Context, j durableJob, out jobOutcome) error {
	tx, err := q.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	now := q.now().UnixMilli()
	var canceled bool
	err = tx.QueryRowContext(ctx, `SELECT cancel_requested FROM durable_jobs WHERE owner_id=? AND id=? AND status='running' AND lease_token=? AND lease_until>?`, j.OwnerID, j.ID, j.LeaseToken, now).Scan(&canceled)
	if errors.Is(err, sql.ErrNoRows) {
		return errJobLost
	}
	if err != nil {
		return err
	}
	if j.SessionHash != "" && !unsafeOnExpiry(j.Kind) {
		var valid int
		err = tx.QueryRowContext(ctx, `SELECT count(*) FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token_hash=? AND s.user_id=? AND s.expires_at>? AND s.auth_version=u.auth_version`, j.SessionHash, j.OwnerID, now/1000).Scan(&valid)
		if err != nil {
			return err
		}
		if valid == 0 {
			canceled = true
			out = jobOutcome{code: "session_revoked"}
		}
	}
	status := "completed"
	runAt := now
	if out.code != "" {
		status = "failed"
		if out.uncertain {
			status = "dead"
		}
		if out.retry && !canceled {
			if j.Attempts >= j.MaxAttempts {
				status = "dead"
			} else {
				status = "retrying"
				runAt += retryDelay(j.Attempts).Milliseconds()
			}
		}
	}
	if canceled && !out.uncertain && out.code == "" && !unsafeOnExpiry(j.Kind) {
		status = "failed"
		out.code = "cancelled"
		out.apply = nil
	}
	if out.apply != nil && status != "retrying" {
		if err = out.apply(ctx, tx); err != nil {
			if errors.Is(err, errJobConflict) && !unsafeOnExpiry(j.Kind) {
				status = "failed"
				out.code = "resource_changed"
			} else {
				return err
			}
		}
	}
	if status == "failed" || status == "dead" {
		if err = settleResourceTx(ctx, tx, j, out.code, out.uncertain); err != nil {
			return err
		}
	}
	if _, err = tx.ExecContext(ctx, `UPDATE job_attempts SET finished_at=?,outcome=?,error_code=? WHERE owner_id=? AND job_id=? AND attempt=?`, now, status, out.code, j.OwnerID, j.ID, j.Attempts); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `UPDATE durable_jobs SET status=?,run_at=?,lease_until=0,lease_token='',worker_id='',error_code=?,result=?,updated_at=? WHERE owner_id=? AND id=?`, status, runAt, out.code, out.result, now, j.OwnerID, j.ID); err != nil {
		return err
	}
	return tx.Commit()
}

func (q *jobQueue) get(ctx context.Context, owner, id int64) (durableJob, error) {
	return scanJob(q.db.QueryRowContext(ctx, "SELECT "+jobColumns+" FROM durable_jobs WHERE owner_id=? AND id=?", owner, id))
}

func (q *jobQueue) cancel(ctx context.Context, owner, id int64) error {
	tx, err := q.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	j, err := scanJob(tx.QueryRowContext(ctx, "SELECT "+jobColumns+" FROM durable_jobs WHERE owner_id=? AND id=?", owner, id))
	if err != nil {
		return err
	}
	if j.Status != "running" && j.Status != "retrying" && j.Status != "pending" {
		return errJobConflict
	}
	if j.Status == "running" {
		_, err = tx.ExecContext(ctx, `UPDATE durable_jobs SET cancel_requested=1,updated_at=? WHERE owner_id=? AND id=?`, q.now().UnixMilli(), owner, id)
	} else {
		if err = settleResourceTx(ctx, tx, j, "cancelled", false); err != nil {
			return err
		}
		_, err = tx.ExecContext(ctx, `UPDATE durable_jobs SET status='failed',cancel_requested=1,error_code='cancelled',updated_at=? WHERE owner_id=? AND id=?`, q.now().UnixMilli(), owner, id)
	}
	if err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	q.notifyCancel(id)
	return nil
}

func (q *jobQueue) wait(ctx context.Context, owner, id int64) (durableJob, error) {
	for {
		j, err := q.get(ctx, owner, id)
		if err != nil {
			return j, err
		}
		if j.Status == "completed" || j.Status == "failed" || j.Status == "dead" {
			return j, nil
		}
		if !waitPeriod(ctx, 50*time.Millisecond) {
			return j, ctx.Err()
		}
	}
}

var allowedJobStatuses = map[string]bool{
	"pending":   true,
	"running":   true,
	"retrying":  true,
	"completed": true,
	"failed":    true,
	"dead":      true,
}

func (q *jobQueue) monitor(w http.ResponseWriter, r *http.Request) {
	owner := currentUser(r).ID
	status := r.URL.Query().Get("status")
	if status != "" && !allowedJobStatuses[status] {
		writeError(w, http.StatusBadRequest, "invalid job status")
		return
	}
	rows, err := q.db.QueryContext(r.Context(), `SELECT `+jobColumns+` FROM durable_jobs WHERE owner_id=? AND (?='' OR status=?) ORDER BY id DESC LIMIT 200`, owner, status, status)
	if err != nil {
		writeActionError(w, err)
		return
	}
	jobs := []durableJob{}
	for rows.Next() {
		j, e := scanJob(rows)
		if e != nil {
			rows.Close()
			writeActionError(w, e)
			return
		}
		jobs = append(jobs, j)
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		writeActionError(w, err)
		return
	}
	counts := map[string]int{"pending": 0, "running": 0, "retrying": 0, "completed": 0, "failed": 0, "dead": 0}
	summary, err := q.db.QueryContext(r.Context(), `SELECT status,count(*) FROM durable_jobs WHERE owner_id=? GROUP BY status`, owner)
	if err != nil {
		writeActionError(w, err)
		return
	}
	for summary.Next() {
		var status string
		var count int
		if err = summary.Scan(&status, &count); err != nil {
			summary.Close()
			writeActionError(w, err)
			return
		}
		counts[status] = count
	}
	err = summary.Err()
	summary.Close()
	if err != nil {
		writeActionError(w, err)
		return
	}
	var retries, last int64
	if err = q.db.QueryRowContext(r.Context(), `SELECT coalesce(sum(max(attempts-1,0)),0) FROM durable_jobs WHERE owner_id=?`, owner).Scan(&retries); err != nil {
		writeActionError(w, err)
		return
	}
	if err = q.db.QueryRowContext(r.Context(), `SELECT coalesce(max(started_at),0) FROM job_attempts WHERE owner_id=?`, owner).Scan(&last); err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"jobs": jobs, "counts": counts, "retries": retries, "last_started_at_ms": last})
}

func (q *jobQueue) handleJob(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	j, err := q.get(r.Context(), currentUser(r).ID, id)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, 404, "job not found")
		return
	}
	if err != nil {
		writeActionError(w, err)
		return
	}
	rows, err := q.db.QueryContext(r.Context(), `SELECT attempt,worker_id,started_at,coalesce(finished_at,0),outcome,error_code FROM job_attempts WHERE owner_id=? AND job_id=? ORDER BY attempt`, j.OwnerID, j.ID)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer rows.Close()
	attempts := []map[string]any{}
	for rows.Next() {
		var a int
		var worker, outcome, code string
		var start, end int64
		if err = rows.Scan(&a, &worker, &start, &end, &outcome, &code); err != nil {
			writeActionError(w, err)
			return
		}
		attempts = append(attempts, map[string]any{"attempt": a, "worker_id": worker, "started_at_ms": start, "finished_at_ms": end, "outcome": outcome, "error_code": code})
	}
	if err = rows.Err(); err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"job": j, "attempts": attempts})
}

func (q *jobQueue) handleCancel(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	err := q.cancel(r.Context(), currentUser(r).ID, id)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		writeError(w, 404, "job not found")
	case errors.Is(err, errJobConflict):
		writeError(w, 409, err.Error())
	case err != nil:
		writeActionError(w, err)
	default:
		writeJSON(w, 202, map[string]any{"id": id})
	}
}

func jobKey(id, revision int64) string {
	return strconv.FormatInt(id, 10) + ":" + strconv.FormatInt(revision, 10)
}
func queueError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errQueueFull):
		w.Header().Set("Retry-After", "5")
		writeError(w, 429, err.Error())
	case errors.Is(err, errJobConflict):
		writeError(w, 409, err.Error())
	default:
		writeActionError(w, err)
	}
}

func (j durableJob) String() string { return fmt.Sprintf("job %d (%s)", j.ID, j.Kind) }

func (q *jobQueue) handleWorkers(w http.ResponseWriter, r *http.Request) {
	rows, err := q.db.QueryContext(r.Context(), `SELECT id,worker_id,lease_until,updated_at FROM durable_jobs WHERE owner_id=? AND status='running' ORDER BY id`, currentUser(r).ID)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer rows.Close()
	out := []map[string]any{}
	for rows.Next() {
		var id, lease, heartbeat int64
		var worker string
		if err = rows.Scan(&id, &worker, &lease, &heartbeat); err != nil {
			writeActionError(w, err)
			return
		}
		out = append(out, map[string]any{"job_id": id, "worker_id": worker, "lease_until_ms": lease, "heartbeat_at_ms": heartbeat, "expired": lease <= q.now().UnixMilli()})
	}
	if err = rows.Err(); err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, 200, map[string]any{"workers": out})
}
