package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/mail"
	"os"
	"strings"
)

type adoptionManifest struct {
	OwnerLogin string           `json:"owner_login"`
	Provider   string           `json:"provider"`
	AccountKey string           `json:"account_key"`
	Sender     string           `json:"sender"`
	Evidence   string           `json:"evidence"`
	Confirm    bool             `json:"confirm"`
	Records    []adoptionRecord `json:"records"`
}

type adoptionRecord struct {
	LegacyUID   uint32 `json:"legacy_uid"`
	Folder      string `json:"folder"`
	UIDValidity uint32 `json:"uidvalidity"`
}

func runLegacyAdoption(args []string) error {
	if len(args) != 2 {
		return errors.New("usage: adopt-legacy <existing Core SQLite file> <manifest.json>")
	}
	file, err := os.Open(args[1])
	if err != nil {
		return err
	}
	defer file.Close()
	var manifest adoptionManifest
	decoder := json.NewDecoder(io.LimitReader(file, 1<<20))
	decoder.DisallowUnknownFields()
	if err = decoder.Decode(&manifest); err != nil {
		return errors.New("invalid adoption manifest")
	}
	var extra json.RawMessage
	if err = decoder.Decode(&extra); err != io.EOF {
		return errors.New("expected one adoption manifest")
	}
	if err = validateAdoption(manifest); err != nil {
		return err
	}

	ctx := context.Background()
	database, err := openGatewayDatabase(ctx, args[0], true)
	if err != nil {
		return err
	}
	defer database.Close()
	added, err := adoptLegacy(ctx, database, manifest)
	if err != nil {
		return err
	}
	fmt.Printf("historical records imported=%d already confirmed=%d\n", added, len(manifest.Records)-added)
	return nil
}

func validateAdoption(m adoptionManifest) error {
	if !m.Confirm || !loginRe.MatchString(m.OwnerLogin) || strings.TrimSpace(m.Provider) == "" ||
		strings.TrimSpace(m.AccountKey) == "" || strings.TrimSpace(m.Evidence) == "" || len(m.Records) == 0 {
		return errors.New("explicit confirmation, existing owner, verified account, evidence and records are required")
	}
	if m.Sender != "" {
		address, err := mail.ParseAddress(m.Sender)
		if err != nil || address.Address != m.Sender {
			return errors.New("sender must be a verified plain email address")
		}
	}
	seen := make(map[uint32]bool, len(m.Records))
	for _, r := range m.Records {
		if r.LegacyUID == 0 || r.UIDValidity == 0 || r.Folder == "" || (strings.EqualFold(r.Folder, "INBOX") && r.Folder != "INBOX") || seen[r.LegacyUID] {
			return errors.New("each record requires a distinct legacy UID, exact folder and verified UIDVALIDITY")
		}
		seen[r.LegacyUID] = true
	}
	return nil
}

func adoptLegacy(ctx context.Context, database *sql.DB, m adoptionManifest) (int, error) {
	if err := validateAdoption(m); err != nil {
		return 0, err
	}
	tx, err := database.BeginTx(ctx, nil)
	if err != nil {
		return 0, err
	}
	defer tx.Rollback()
	var owner, account int64
	if err = tx.QueryRowContext(ctx, `SELECT id FROM users WHERE login=?`, m.OwnerLogin).Scan(&owner); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return 0, errors.New("confirmed owner does not exist")
		}
		return 0, err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO mail_accounts(owner_id,provider,account_key,sender_address) VALUES(?,?,?,?)
  ON CONFLICT(owner_id,provider,account_key) DO NOTHING`, owner, m.Provider, m.AccountKey, m.Sender); err != nil {
		return 0, err
	}
	var sender string
	if err = tx.QueryRowContext(ctx, `SELECT id,sender_address FROM mail_accounts
  WHERE owner_id=? AND provider=? AND account_key=?`, owner, m.Provider, m.AccountKey).Scan(&account, &sender); err != nil {
		return 0, err
	}
	if sender != m.Sender {
		return 0, errors.New("manifest disagrees with the account's sender")
	}
	added := 0
	for _, record := range m.Records {
		imported, err := adoptLegacyRecord(ctx, tx, owner, account, m.Evidence, record)
		if err != nil {
			return 0, fmt.Errorf("legacy UID %d: %w", record.LegacyUID, err)
		}
		if imported {
			added++
		}
	}
	return added, tx.Commit()
}

func adoptLegacyRecord(ctx context.Context, tx *sql.Tx, owner, account int64, evidence string, record adoptionRecord) (bool, error) {
	var priorOwner, priorAccount int64
	var priorFolder string
	var priorEpoch uint32
	err := tx.QueryRowContext(ctx, `SELECT m.owner_id,m.account_id,m.folder,m.uidvalidity
  FROM legacy_mail_adoptions a JOIN messages m ON m.id=a.message_id WHERE a.legacy_uid=?`, record.LegacyUID).
		Scan(&priorOwner, &priorAccount, &priorFolder, &priorEpoch)
	if err == nil {
		if priorOwner != owner || priorAccount != account || priorFolder != record.Folder || priorEpoch != record.UIDValidity {
			return false, errors.New("record was already confirmed for a different source")
		}
		return false, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	legacy, err := scanEmail(tx.QueryRowContext(ctx, `SELECT `+emailColumns+` FROM emails WHERE uid=?`, record.LegacyUID))
	if errors.Is(err, sql.ErrNoRows) {
		return false, errors.New("legacy message not found")
	}
	if err != nil {
		return false, err
	}

	if _, err = tx.ExecContext(ctx, `INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity) VALUES(?,?,?,?)
  ON CONFLICT(owner_id,account_id,folder,uidvalidity) DO NOTHING`, owner, account, record.Folder, record.UIDValidity); err != nil {
		return false, err
	}
	status := legacy.Status
	switch status {
	case "drafting", "draft_ready":
		status = "draft_failed"
	case "sending":
		status = "send_unknown"
	default:
		if !allowedStatuses[status] {
			status = "pending"
		}
	}
	var messageID int64
	// An already occupied source key is ambiguous. Reject it, leaving both originals intact.
	err = tx.QueryRowContext(ctx, `INSERT INTO messages(owner_id,account_id,folder,uidvalidity,uid,
  from_addr,subject,body,received_at,status,draft,urgency,requires_confirmation,suggested_action,suspicious,suspicion_reason)
  VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) RETURNING id`, owner, account, record.Folder, record.UIDValidity, record.LegacyUID,
		legacy.From, legacy.Subject, legacy.Body, legacy.ReceivedAt.Unix(), status, "", legacy.Urgency,
		legacy.RequiresConfirmation, "", legacy.Suspicious, legacy.SuspicionReason).Scan(&messageID)
	if err != nil {
		return false, err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO legacy_mail_adoptions(legacy_uid,message_id,evidence) VALUES(?,?,?)`,
		record.LegacyUID, messageID, evidence)
	return err == nil, err
}
