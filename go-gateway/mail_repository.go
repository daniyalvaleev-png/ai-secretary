package main

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

type mailAccount struct {
	ID       int64  `json:"id"`
	OwnerID  int64  `json:"-"`
	Provider string `json:"provider"`
	Key      string `json:"account_key"`
	Sender   string `json:"sender"`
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
}

const scopedMessageColumns = `id,account_id,uid,folder,uidvalidity,from_addr,subject,body,received_at,
 urgency,requires_confirmation,suggested_action,suspicious,suspicion_reason,status,draft,revision`

type mailStore struct {
	db      *sql.DB
	ownerID int64 // only supplied by the authenticated handler, never by request decoding
}

func scanScopedMessage(row interface{ Scan(...any) error }) (scopedMessage, error) {
	var message scopedMessage
	var unix int64
	err := row.Scan(&message.ID, &message.AccountID, &message.SourceUID, &message.Folder, &message.UIDValidity,
		&message.From, &message.Subject, &message.Body, &unix, &message.Urgency, &message.RequiresConfirmation,
		&message.SuggestedAction, &message.Suspicious, &message.SuspicionReason, &message.Status, &message.Draft, &message.Revision)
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
	rows, err := s.db.QueryContext(ctx, `SELECT `+scopedMessageColumns+` FROM messages
   WHERE owner_id=? AND deleted_at IS NULL AND (?=0 OR account_id=?) AND (?='' OR status=?)
    AND (?='' OR instr(lower(subject),lower(?))>0 OR instr(lower(from_addr),lower(?))>0 OR instr(lower(body),lower(?))>0)
   ORDER BY received_at DESC,id DESC LIMIT ?`, s.ownerID, accountID, accountID, status, status, query, query, query, query, limit)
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
		messages = append(messages, message)
	}
	return messages, rows.Err()
}

var errAccountNotFound = errors.New("почтовый аккаунт не найден")

func scanMailAccount(row interface{ Scan(...any) error }) (mailAccount, error) {
	var account mailAccount
	err := row.Scan(&account.ID, &account.OwnerID, &account.Provider, &account.Key, &account.Sender)
	return account, err
}

func (s mailStore) account(ctx context.Context, id int64) (mailAccount, error) {
	account, err := scanMailAccount(s.db.QueryRowContext(ctx, `SELECT id,owner_id,provider,account_key,sender_address
    FROM mail_accounts WHERE owner_id=? AND id=?`, s.ownerID, id))
	if errors.Is(err, sql.ErrNoRows) {
		return account, errAccountNotFound
	}
	return account, err
}

func (s mailStore) accounts(ctx context.Context) ([]mailAccount, error) {
	rows, err := s.db.QueryContext(ctx, `SELECT id,owner_id,provider,account_key,sender_address
    FROM mail_accounts WHERE owner_id=? ORDER BY id`, s.ownerID)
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
