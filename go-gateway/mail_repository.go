package main

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

type accountSyncState struct {
	Folder            string `json:"folder"`
	Status            string `json:"status"`
	LastUIDValidity   uint32 `json:"last_uidvalidity"`
	LastUID           uint32 `json:"last_uid"`
	LastAttemptAt     string `json:"last_attempt_at,omitempty"`
	LastSuccessAt     string `json:"last_success_at,omitempty"`
	LastErrorCode     string `json:"last_error_code,omitempty"`
	LastError         string `json:"last_error,omitempty"`
	ConsecutiveErrors int    `json:"consecutive_errors"`
	SyncedMessages    int    `json:"synced_messages"`
	PendingAI         int    `json:"pending_ai"`
}

type mailAccount struct {
	ID                  int64            `json:"id"`
	OwnerID             int64            `json:"-"`
	Provider            string           `json:"provider"`
	Key                 string           `json:"account_key"`
	DisplayName         string           `json:"display_name"`
	Sender              string           `json:"sender"`
	Enabled             bool             `json:"enabled"`
	IsDefault           bool             `json:"is_default"`
	Archived            bool             `json:"archived"`
	ArchivedAt          string           `json:"archived_at,omitempty"`
	IMAPHost            string           `json:"imap_host,omitempty"`
	IMAPPort            int              `json:"imap_port"`
	IMAPUsername        string           `json:"imap_username,omitempty"`
	HasIMAPPassword     bool             `json:"has_imap_password"`
	SMTPHost            string           `json:"smtp_host,omitempty"`
	SMTPPort            int              `json:"smtp_port"`
	SMTPUsername        string           `json:"smtp_username,omitempty"`
	HasSMTPPassword     bool             `json:"has_smtp_password"`
	Folder              string           `json:"folder"`
	SyncIntervalSeconds int              `json:"sync_interval_seconds"`
	MaxPerSync          int              `json:"max_per_sync"`
	ConfigRevision      int64            `json:"-"`
	SecretRef           string           `json:"-"`
	CreatedAt           string           `json:"created_at,omitempty"`
	UpdatedAt           string           `json:"updated_at,omitempty"`
	Sync                accountSyncState `json:"sync"`
}

type scopedMessage struct {
	ID                   int64     `json:"id"`
	ClientID             int64     `json:"uid"` // Flutter's legacy field now carries the stable message ID.
	AccountID            int64     `json:"account_id"`
	SourceUID            uint32    `json:"source_uid"`
	Folder               string    `json:"folder"`
	UIDValidity          uint32    `json:"uidvalidity"`
	From                 string    `json:"from"`
	Subject              string    `json:"subject"`
	Body                 string    `json:"body"`
	ReceivedAt           time.Time `json:"received_at"`
	Urgency              string    `json:"urgency"`
	RequiresConfirmation bool      `json:"requires_confirmation"`
	SuggestedAction      string    `json:"suggested_action"`
	Suspicious           bool      `json:"suspicious"`
	SuspicionReason      string    `json:"suspicion_reason"`
	Status               string    `json:"status"`
	Draft                string    `json:"draft"`
	Revision             int64     `json:"revision"`
	AnalysisStatus       string    `json:"analysis_status"`
	MeetingTitle         string    `json:"meeting_title"`
	MeetingStart         string    `json:"meeting_start"`
	MeetingEnd           string    `json:"meeting_end"`
	CalendarNote         string    `json:"calendar_note"`
	CalendarEventID      string    `json:"calendar_event_id"`
	CalendarStatus       string    `json:"calendar_status,omitempty"`
}

const scopedMessageColumns = `id,account_id,uid,folder,uidvalidity,from_addr,subject,body,received_at,
 urgency,requires_confirmation,suggested_action,suspicious,suspicion_reason,status,draft,revision,analysis_status,
 meeting_title,meeting_start,meeting_end,calendar_note,calendar_event_id,calendar_status`

const mailAccountSelectSQL = `SELECT
 a.id, a.owner_id, a.provider, a.account_key, a.display_name, a.sender_address,
 a.enabled, a.is_default, a.archived_at,
 a.imap_host, a.imap_port, a.imap_username,
 a.smtp_host, a.smtp_port, a.smtp_username,
 a.folder, a.sync_interval_seconds, a.max_per_sync, a.secret_ref,
 a.created_at, a.updated_at, a.config_revision,
 EXISTS(SELECT 1 FROM account_secrets s WHERE s.owner_id=a.owner_id AND s.account_id=a.id AND s.kind='imap_password'),
 EXISTS(SELECT 1 FROM account_secrets s WHERE s.owner_id=a.owner_id AND s.account_id=a.id AND s.kind='smtp_password'),
 COALESCE(st.status, CASE WHEN a.enabled=1 AND a.archived_at IS NULL THEN 'idle' ELSE 'disabled' END),
 COALESCE(st.last_uidvalidity, 0),
 COALESCE(st.last_uid, 0),
 COALESCE(st.last_attempt_at, 0),
 COALESCE(st.last_success_at, 0),
 COALESCE(st.last_error_code, ''),
 COALESCE(st.last_error, ''),
 COALESCE(st.consecutive_errors, 0),
 COALESCE(st.synced_messages, 0),
 COALESCE(st.pending_ai, 0)
 FROM mail_accounts a
 LEFT JOIN mail_account_sync_state st
   ON st.owner_id=a.owner_id AND st.account_id=a.id AND st.folder=a.folder`

type mailStore struct {
	db      *sql.DB
	ownerID int64 // only supplied by the authenticated handler, never by request decoding
}

func formatUnixOptional(ts int64) string {
	if ts <= 0 {
		return ""
	}
	return time.Unix(ts, 0).UTC().Format(time.RFC3339)
}

func scanScopedMessage(row interface{ Scan(...any) error }) (scopedMessage, error) {
	var message scopedMessage
	var unix int64
	err := row.Scan(&message.ID, &message.AccountID, &message.SourceUID, &message.Folder, &message.UIDValidity,
		&message.From, &message.Subject, &message.Body, &unix, &message.Urgency, &message.RequiresConfirmation,
		&message.SuggestedAction, &message.Suspicious, &message.SuspicionReason, &message.Status, &message.Draft,
		&message.Revision, &message.AnalysisStatus,
		&message.MeetingTitle, &message.MeetingStart, &message.MeetingEnd,
		&message.CalendarNote, &message.CalendarEventID, &message.CalendarStatus)
	message.ClientID = message.ID
	message.ReceivedAt = time.Unix(unix, 0).UTC()
	return message, err
}

func (s mailStore) get(ctx context.Context, id int64) (scopedMessage, error) {
	message, err := scanScopedMessage(s.db.QueryRowContext(ctx, `SELECT `+scopedMessageColumns+
		` FROM messages WHERE owner_id=? AND id=? AND deleted_at IS NULL`, s.ownerID, id))
	if errors.Is(err, sql.ErrNoRows) {
		return message, ErrEmailNotFound
	}
	return message, err
}

func (s mailStore) list(ctx context.Context, accountID int64, status, query string, limit int) ([]scopedMessage, error) {
	qLower := strings.ToLower(strings.TrimSpace(query))
	sqlQuery := `SELECT ` + scopedMessageColumns + ` FROM messages
   WHERE owner_id=? AND deleted_at IS NULL AND (?=0 OR account_id=?) AND (?='' OR status=?)
   ORDER BY received_at DESC,id DESC`
	args := []any{s.ownerID, accountID, accountID, status, status}
	if qLower == "" {
		sqlQuery += ` LIMIT ?`
		args = append(args, limit)
	}
	rows, err := s.db.QueryContext(ctx, sqlQuery, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	messages := []scopedMessage{}
	for rows.Next() {
		message, err := scanScopedMessage(rows)
		if err != nil {
			return nil, err
		}
		// SQLite lower() is ASCII-only; apply Unicode case-insensitive search in Go.
		if qLower != "" &&
			!strings.Contains(strings.ToLower(message.Subject), qLower) &&
			!strings.Contains(strings.ToLower(message.From), qLower) &&
			!strings.Contains(strings.ToLower(message.Body), qLower) {
			continue
		}
		messages = append(messages, message)
		if len(messages) >= limit {
			break
		}
	}
	return messages, rows.Err()
}

var errAccountNotFound = errors.New("почтовый аккаунт не найден")

func scanMailAccount(row interface{ Scan(...any) error }) (mailAccount, error) {
	var account mailAccount
	var enabledInt, defaultInt, hasIMAP, hasSMTP int
	var archivedAt sql.NullInt64
	var createdAt, updatedAt int64
	var lastAttempt, lastSuccess int64
	err := row.Scan(
		&account.ID, &account.OwnerID, &account.Provider, &account.Key, &account.DisplayName, &account.Sender,
		&enabledInt, &defaultInt, &archivedAt,
		&account.IMAPHost, &account.IMAPPort, &account.IMAPUsername,
		&account.SMTPHost, &account.SMTPPort, &account.SMTPUsername,
		&account.Folder, &account.SyncIntervalSeconds, &account.MaxPerSync, &account.SecretRef,
		&createdAt, &updatedAt, &account.ConfigRevision,
		&hasIMAP, &hasSMTP,
		&account.Sync.Status, &account.Sync.LastUIDValidity, &account.Sync.LastUID,
		&lastAttempt, &lastSuccess, &account.Sync.LastErrorCode, &account.Sync.LastError,
		&account.Sync.ConsecutiveErrors, &account.Sync.SyncedMessages, &account.Sync.PendingAI,
	)
	if err != nil {
		return account, err
	}
	account.Enabled = enabledInt != 0
	account.IsDefault = defaultInt != 0
	account.HasIMAPPassword = hasIMAP != 0
	account.HasSMTPPassword = hasSMTP != 0
	if archivedAt.Valid {
		account.Archived = true
		account.ArchivedAt = formatUnixOptional(archivedAt.Int64)
	}
	account.CreatedAt = formatUnixOptional(createdAt)
	account.UpdatedAt = formatUnixOptional(updatedAt)
	account.Sync.Folder = account.Folder
	account.Sync.LastAttemptAt = formatUnixOptional(lastAttempt)
	account.Sync.LastSuccessAt = formatUnixOptional(lastSuccess)
	return account, nil
}

func (s mailStore) account(ctx context.Context, id int64) (mailAccount, error) {
	account, err := scanMailAccount(s.db.QueryRowContext(ctx, mailAccountSelectSQL+
		` WHERE a.owner_id=? AND a.id=?`, s.ownerID, id))
	if errors.Is(err, sql.ErrNoRows) {
		return account, errAccountNotFound
	}
	return account, err
}

func (s mailStore) accounts(ctx context.Context) ([]mailAccount, error) {
	return s.accountsWithArchived(ctx, false)
}

func (s mailStore) accountsWithArchived(ctx context.Context, includeArchived bool) ([]mailAccount, error) {
	query := mailAccountSelectSQL + ` WHERE a.owner_id=?`
	if !includeArchived {
		query += ` AND a.archived_at IS NULL`
	}
	query += ` ORDER BY a.archived_at IS NOT NULL, a.is_default DESC, a.id ASC`
	rows, err := s.db.QueryContext(ctx, query, s.ownerID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	accounts := []mailAccount{}
	for rows.Next() {
		account, err := scanMailAccount(rows)
		if err != nil {
			return nil, err
		}
		accounts = append(accounts, account)
	}
	return accounts, rows.Err()
}

// update applies each permitted state change atomically within the same owner.
func (s mailStore) update(ctx context.Context, id, revision int64, set string, values []any, from ...string) (scopedMessage, error) {
	args := append(append([]any{}, values...), s.ownerID, id, revision, revision)
	marks := make([]string, len(from))
	for i, state := range from {
		marks[i] = "?"
		args = append(args, state)
	}
	message, err := scanScopedMessage(s.db.QueryRowContext(ctx, `UPDATE messages SET `+set+`, revision=revision+1
   WHERE owner_id=? AND id=? AND deleted_at IS NULL AND (?=0 OR revision=?)
     AND status IN (`+strings.Join(marks, ",")+`) RETURNING `+scopedMessageColumns, args...))
	if !errors.Is(err, sql.ErrNoRows) {
		return message, err
	}
	current, err := s.get(ctx, id)
	if err != nil {
		return current, err
	}
	if revision != 0 && current.Revision != revision {
		return current, errStalePreview
	}
	return current, ErrWrongStatus{current.Status}
}
