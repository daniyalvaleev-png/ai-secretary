package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
)

func importLegacyJSON(ctx context.Context, tx *sql.Tx, directory string) error {
	for _, query := range []string{
		`CREATE TABLE legacy_json_sources (
   name TEXT PRIMARY KEY,
   sha256 TEXT NOT NULL,
   record_count INTEGER NOT NULL CHECK(record_count >= 0)
  ) STRICT`,
		`CREATE TABLE legacy_json_records (
   source TEXT NOT NULL REFERENCES legacy_json_sources(name),
   uid INTEGER NOT NULL CHECK(uid BETWEEN 1 AND 4294967295),
   record TEXT NOT NULL,
   inserted INTEGER NOT NULL CHECK(inserted IN (0,1)),
   PRIMARY KEY(source,uid)
  ) STRICT, WITHOUT ROWID`,
	} {
		if _, err := tx.ExecContext(ctx, query); err != nil {
			return err
		}
	}
	for _, name := range []string{"emails.json", "processed_uids.json"} {
		if err := importLegacyFile(ctx, tx, directory, name); err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
	}
	return nil
}

func importLegacyFile(ctx context.Context, tx *sql.Tx, directory, name string) error {
	data, err := os.ReadFile(filepath.Join(directory, name))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO legacy_json_sources(name,sha256,record_count) VALUES(?,?,0)`,
		name, fmt.Sprintf("%x", sha256.Sum256(data))); err != nil {
		return err
	}

	decoder := json.NewDecoder(bytes.NewReader(data))
	if token, err := decoder.Token(); err != nil || token != json.Delim('{') {
		return errors.New("expected JSON object keyed by UID")
	}
	count := 0
	for decoder.More() {
		token, err := decoder.Token()
		if err != nil {
			return err
		}
		key, ok := token.(string)
		uid, err := strconv.ParseUint(key, 10, 32)
		if !ok || err != nil || uid == 0 || strconv.FormatUint(uid, 10) != key {
			return errors.New("invalid JSON UID")
		}
		var record json.RawMessage
		if err = decoder.Decode(&record); err != nil {
			return err
		}
		inserted, err := appendLegacyRecord(ctx, tx, name, uint32(uid), record)
		if err != nil {
			return err
		}
		// A duplicate key aborts the full transaction, including any previous inserts.
		if _, err = tx.ExecContext(ctx, `INSERT INTO legacy_json_records(source,uid,record,inserted) VALUES(?,?,?,?)`,
			name, uid, string(record), inserted); err != nil {
			return err
		}
		count++
	}
	if token, err := decoder.Token(); err != nil || token != json.Delim('}') {
		return errors.New("incomplete JSON object")
	}
	var extra json.RawMessage
	if err = decoder.Decode(&extra); err != io.EOF {
		return errors.New("unexpected content after JSON object")
	}
	_, err = tx.ExecContext(ctx, `UPDATE legacy_json_sources SET record_count=? WHERE name=?`, count, name)
	return err
}

func appendLegacyRecord(ctx context.Context, tx *sql.Tx, name string, uid uint32, record json.RawMessage) (bool, error) {
	var result sql.Result
	var err error
	if name == "emails.json" {
		var email *StoredEmail
		if err = json.Unmarshal(record, &email); err != nil {
			return false, errors.New("invalid email record")
		}
		if email == nil || (email.UID != 0 && email.UID != uid) {
			return false, errors.New("email record disagrees with its UID key")
		}
		if email.Status == "" {
			email.Status = "pending"
		}
		result, err = tx.ExecContext(ctx, `INSERT INTO emails (`+emailColumns+`) VALUES (`+placeholders(emailColumns)+`)
   ON CONFLICT(uid) DO NOTHING`, uid, email.From, email.Subject, email.Body, email.ReceivedAt, email.Urgency,
			email.RequiresConfirmation, email.SuggestedAction, email.Status, email.Draft, email.Suspicious, email.SuspicionReason,
			email.MeetingTitle, email.MeetingStart, email.MeetingEnd, email.CalendarNote, email.CalendarEventID)
	} else {
		var processed *bool
		if err = json.Unmarshal(record, &processed); err != nil {
			return false, err
		}
		if processed == nil {
			return false, errors.New("invalid processed UID record")
		}
		// The legacy reader treated membership of this map as the processed marker.
		result, err = tx.ExecContext(ctx, `INSERT INTO processed_uids(uid) VALUES(?) ON CONFLICT(uid) DO NOTHING`, uid)
	}
	if err != nil {
		return false, err
	}
	n, err := result.RowsAffected()
	return n == 1, err
}
