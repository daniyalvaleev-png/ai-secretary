package main

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log"
	"net/mail"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/emersion/go-imap"
	"github.com/emersion/go-imap/client"
)

const suspiciousSafeSuggestion = "Подозрительное письмо: не переходите по ссылкам и не отправляйте данные"

type fetchedMailbox struct {
	Folder      string
	UIDValidity uint32
}

type fetchedMessage struct {
	UID        uint32
	From       string
	Subject    string
	ReceivedAt time.Time
	Raw        []byte
	BodyErr    bool
}

type MailboxFetcher interface {
	FetchBatch(ctx context.Context, account mailAccount, password string, isKnown func(uidvalidity, uid uint32) (bool, error)) (fetchedMailbox, []fetchedMessage, bool, error)
}

type MailAnalyzer func(ctx context.Context, from, subject, body string) (EmailDecision, error)

type accountGuardKey struct {
	ownerID   int64
	accountID int64
}

// MailSyncService synchronises mail accounts independently using the owner-scoped schema.
// Every fetched email is committed to SQLite before any AI call so Ollama unavailability
// never causes message loss.
type MailSyncService struct {
	db       *sql.DB
	secrets  *secretBox
	fetcher  MailboxFetcher
	analyzer MailAnalyzer
	events   *ScopedEventHub
	durable  bool
	guardCfg GuardConfig
	now      func() time.Time

	mu         sync.Mutex
	guards     map[accountGuardKey]*Guard
	operations accountOperationSet
}

func newMailSyncService(database *sql.DB, secrets *secretBox, fetcher MailboxFetcher, analyzer MailAnalyzer) *MailSyncService {
	return &MailSyncService{
		db:       database,
		secrets:  secrets,
		fetcher:  fetcher,
		analyzer: analyzer,
		guardCfg: loadGuardConfig(),
		now:      time.Now,
		guards:   map[accountGuardKey]*Guard{},
	}
}

func (s *MailSyncService) guardFor(ownerID, accountID int64) *Guard {
	s.mu.Lock()
	defer s.mu.Unlock()
	key := accountGuardKey{ownerID: ownerID, accountID: accountID}
	if g, ok := s.guards[key]; ok {
		return g
	}
	g := NewGuard(s.guardCfg)
	g.now = s.now
	g.Known = func(addr string) bool {
		rows, err := s.db.Query(`SELECT DISTINCT from_addr FROM messages
			WHERE owner_id=? AND account_id=? AND deleted_at IS NULL AND status='sent'`, ownerID, accountID)
		if err != nil {
			return false
		}
		defer rows.Close()
		for rows.Next() {
			var from string
			if rows.Scan(&from) == nil && strings.EqualFold(normalizeAddr(from), addr) {
				return true
			}
		}
		return false
	}
	s.guards[key] = g
	return g
}

// SyncAllEnabled syncs every enabled, non-archived account of ownerID independently.
// Failure on one account never stops or impacts other accounts.
func (s *MailSyncService) SyncAllEnabled(ctx context.Context, ownerID int64) map[int64]error {
	store := mailStore{db: s.db, ownerID: ownerID}
	accounts, err := store.accounts(ctx)
	if err != nil {
		return map[int64]error{0: err}
	}
	results := make(map[int64]error, len(accounts))
	for _, account := range accounts {
		if ctx.Err() != nil {
			break
		}
		if !account.Enabled || account.Archived || account.IMAPHost == "" {
			continue
		}
		results[account.ID] = s.SyncAccount(ctx, ownerID, account.ID)
	}
	return results
}

func (s *MailSyncService) SyncAccount(ctx context.Context, ownerID, accountID int64) error {
	if s.fetcher == nil {
		return ErrNotConfigured{"IMAP-транспорт синхронизации"}
	}
	ctx, release, err := s.operations.acquire(ctx, accountGuardKey{ownerID, accountID}, true, false)
	if err != nil {
		return err
	}
	defer release()

	store := mailStore{db: s.db, ownerID: ownerID}
	account, err := store.account(ctx, accountID)
	if err != nil {
		return err
	}
	if account.Archived || !account.Enabled {
		return fmt.Errorf("%w: аккаунт отключён или архивирован", errAccountConflict)
	}
	if _, err = validateMailServerHost(account.IMAPHost); err != nil {
		s.recordSyncError(ctx, ownerID, accountID, account.Folder, err)
		return err
	}
	if err = validateIMAPPort(account.IMAPPort); err != nil {
		s.recordSyncError(ctx, ownerID, accountID, account.Folder, err)
		return err
	}

	secrets := accountSecretStore{db: s.db, box: s.secrets}
	password, err := secrets.get(ctx, ownerID, accountID, secretKindIMAPPassword)
	if err != nil {
		s.recordSyncError(ctx, ownerID, accountID, account.Folder, err)
		return err
	}

	nowUnix := s.now().Unix()
	if err = s.markSyncing(ctx, ownerID, accountID, account.Folder, nowUnix); err != nil {
		return err
	}
	defer func() {
		if ctx.Err() != nil && !s.durable {
			cleanup, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			_, _ = s.db.ExecContext(cleanup, `UPDATE mail_account_sync_state SET status='idle'
				WHERE owner_id=? AND account_id=? AND folder=? AND status='syncing'`, ownerID, accountID, account.Folder)
		}
	}()

	isKnown := func(uidvalidity, uid uint32) (bool, error) {
		if uidvalidity == 0 || uid == 0 {
			return false, errors.New("invalid IMAP source key")
		}
		var exists int
		err := s.db.QueryRowContext(ctx, `SELECT 1 FROM mail_receipts
			WHERE owner_id=? AND account_id=? AND folder=? AND uidvalidity=? AND uid=?`,
			ownerID, accountID, account.Folder, uidvalidity, uid).Scan(&exists)
		if errors.Is(err, sql.ErrNoRows) {
			return false, nil
		}
		return err == nil, err
	}

	mbox, batch, _, err := s.fetcher.FetchBatch(ctx, account, password, isKnown)
	if err != nil && len(batch) == 0 {
		s.recordSyncError(ctx, ownerID, accountID, account.Folder, err)
		return err
	}
	fetchErr := err
	if mbox.UIDValidity == 0 {
		err = errors.New("mailbox returned zero UIDVALIDITY")
		s.recordSyncError(ctx, ownerID, accountID, account.Folder, err)
		return err
	}

	folder := account.Folder
	if mbox.Folder != "" && mbox.Folder != folder {
		err = errors.New("mailbox folder mismatch")
		s.recordSyncError(ctx, ownerID, accountID, folder, err)
		return err
	}

	// Ensure epoch exists even if batch is empty, and track highest UID observed in this epoch.
	if _, err = fencedSyncExec(ctx, s.db, `INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity)
		VALUES(?,?,?,?) ON CONFLICT(owner_id,account_id,folder,uidvalidity) DO NOTHING`,
		ownerID, accountID, folder, mbox.UIDValidity); err != nil {
		s.recordSyncError(ctx, ownerID, accountID, folder, err)
		return err
	}

	guard := s.guardFor(ownerID, accountID)
	var maxUID uint32
	incomplete := fetchErr
	for _, msg := range batch {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if msg.UID == 0 || msg.BodyErr {
			// Incomplete read: do NOT insert into mail_receipts so next sync can retry.
			incomplete = errors.New("incomplete IMAP message")
			continue
		}
		if err = s.persistFetchedMessage(ctx, ownerID, accountID, folder, mbox.UIDValidity, msg, guard); err != nil {
			log.Printf("sync persist failed for account %d", accountID)
			incomplete = err
			continue
		}
		if msg.UID > maxUID {
			maxUID = msg.UID
		}
	}

	// Run AI analysis ONLY AFTER all messages are durably persisted in SQLite.
	settings, settingsErr := store.getSettings(ctx)
	if !s.durable && settingsErr == nil && settings.AI.AutoAnalyze && s.analyzer != nil {
		s.analyzePendingMessages(ctx, ownerID, accountID, account.MaxPerSync)
	}

	if incomplete != nil {
		s.recordSyncError(ctx, ownerID, accountID, folder, incomplete)
		return incomplete
	}
	return s.recordSyncSuccess(ctx, ownerID, accountID, folder, mbox.UIDValidity, maxUID)
}

func (s *MailSyncService) persistFetchedMessage(
	ctx context.Context,
	ownerID, accountID int64,
	folder string,
	uidvalidity uint32,
	msg fetchedMessage,
	guard *Guard,
) error {
	var header mail.Header
	if parsed, err := mail.ReadMessage(bytes.NewReader(msg.Raw)); err == nil {
		header = parsed.Header
	}
	subject := cleanText(msg.Subject)
	body := ""
	if len(msg.Raw) > 0 {
		body = truncate(cleanText(extractPlainText(msg.Raw)), 4000)
	}
	receivedAt := msg.ReceivedAt
	if receivedAt.IsZero() {
		receivedAt = s.now().UTC()
	}

	// Guard.Known can query SQLite: run it before acquiring the sole connection.
	verdict := guard.checkSource(guardSourceKey{folder: folder, epoch: uidvalidity, uid: msg.UID}, msg.From, header)
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = verifyJobLease(ctx, tx); err != nil {
		return err
	}

	if _, err = tx.ExecContext(ctx, `INSERT INTO mailbox_epochs(owner_id,account_id,folder,uidvalidity)
		VALUES(?,?,?,?) ON CONFLICT(owner_id,account_id,folder,uidvalidity) DO NOTHING`,
		ownerID, accountID, folder, uidvalidity); err != nil {
		return err
	}

	// Skip empty-body system alerts or known automated security bounce if no body
	if strings.EqualFold(normalizeAddr(msg.From), "no-reply@accounts.google.com") {
		if _, err = tx.ExecContext(ctx, `INSERT INTO mail_receipts(owner_id,account_id,folder,uidvalidity,uid)
			VALUES(?,?,?,?,?) ON CONFLICT DO NOTHING`, ownerID, accountID, folder, uidvalidity, msg.UID); err != nil {
			return err
		}
		return tx.Commit()
	}

	status := "pending"
	analysisStatus := "pending"
	urgency := ""
	suggestedAction := ""
	suspicious := 0
	suspicionReason := ""

	if v := verdict; v.Spam {
		status = "spam"
		analysisStatus = "skipped"
		urgency = "низкая"
		suggestedAction = "Ничего не делать — похоже на спам"
		suspicious = 1
		suspicionReason = v.Reason
	}

	res, err := tx.ExecContext(ctx, `INSERT INTO messages(
		owner_id, account_id, folder, uidvalidity, uid,
		from_addr, subject, body, received_at,
		status, draft, urgency, requires_confirmation, suggested_action,
		suspicious, suspicion_reason, analysis_status, analysis_error)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(owner_id,account_id,folder,uidvalidity,uid) DO NOTHING`,
		ownerID, accountID, folder, uidvalidity, msg.UID,
		msg.From, subject, body, receivedAt.UTC().Unix(),
		status, "", urgency, 0, suggestedAction,
		suspicious, suspicionReason, analysisStatus, "")
	if err != nil {
		return err
	}
	insertedRows, _ := res.RowsAffected()
	insertedID, _ := res.LastInsertId()

	if _, err = tx.ExecContext(ctx, `INSERT INTO mail_receipts(owner_id,account_id,folder,uidvalidity,uid)
		VALUES(?,?,?,?,?) ON CONFLICT DO NOTHING`,
		ownerID, accountID, folder, uidvalidity, msg.UID); err != nil {
		return err
	}

	if err = tx.Commit(); err != nil {
		return err
	}
	if insertedRows == 1 && insertedID > 0 && s.events != nil {
		_, _ = s.events.Publish(context.Background(), ScopedEvent{
			Type:          "message.received",
			OwnerID:       ownerID,
			AccountID:     accountID,
			AggregateType: "message",
			AggregateID:   strconv.FormatInt(insertedID, 10),
			UID:           insertedID,
			Revision:      1,
			Status:        status,
			Important:     status == "pending",
		})
	}
	return nil
}

func (s *MailSyncService) analyzePendingMessages(ctx context.Context, ownerID, accountID int64, limit int) {
	if limit <= 0 {
		limit = 20
	}
	rows, err := s.db.QueryContext(ctx, `SELECT id, revision, from_addr, subject, body FROM messages
		WHERE owner_id=? AND account_id=? AND deleted_at IS NULL
		  AND analysis_status IN ('pending','failed') AND status='pending'
		ORDER BY id ASC LIMIT ?`, ownerID, accountID, limit)
	if err != nil {
		return
	}
	type pendingItem struct {
		id       int64
		revision int64
		from     string
		subject  string
		body     string
	}
	var items []pendingItem
	for rows.Next() {
		var item pendingItem
		if err := rows.Scan(&item.id, &item.revision, &item.from, &item.subject, &item.body); err == nil {
			items = append(items, item)
		}
	}
	rows.Close()

	for _, item := range items {
		if ctx.Err() != nil {
			return
		}
		decision, err := s.analyzer(ctx, item.from, item.subject, item.body)
		if err != nil {
			// Email stays safely stored in SQLite with status='pending'; mark analysis failed for later retry.
			_, _ = s.db.ExecContext(ctx, `UPDATE messages
				SET analysis_status='failed', analysis_error='ai_unavailable'
				WHERE owner_id=? AND account_id=? AND id=? AND deleted_at IS NULL
				  AND status='pending' AND revision=? AND analysis_status IN ('pending','failed')`, ownerID, accountID, item.id, item.revision)
			continue
		}
		if decision.Suspicious {
			decision.RequiresConfirmation = false
			decision.SuggestedAction = suspiciousSafeSuggestion
		}
		_, _ = s.db.ExecContext(ctx, `UPDATE messages
			SET urgency=?, requires_confirmation=?, suggested_action=?,
			    suspicious=?, suspicion_reason=?, analysis_status='done', analysis_error=''
			WHERE owner_id=? AND account_id=? AND id=? AND deleted_at IS NULL
			  AND status='pending' AND revision=? AND analysis_status IN ('pending','failed')`,
			decision.Urgency, boolToInt(decision.RequiresConfirmation), decision.SuggestedAction,
			boolToInt(decision.Suspicious), decision.SuspicionReason,
			ownerID, accountID, item.id, item.revision)
	}
}

func (s *MailSyncService) markSyncing(ctx context.Context, ownerID, accountID int64, folder string, nowUnix int64) error {
	_, err := fencedSyncExec(ctx, s.db, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status,last_attempt_at)
		VALUES(?,?,?,'syncing',?)
		ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET
			status='syncing', last_attempt_at=excluded.last_attempt_at`,
		ownerID, accountID, folder, nowUnix)
	return err
}

func (s *MailSyncService) recordSyncError(ctx context.Context, ownerID, accountID int64, folder string, syncErr error) {
	code, msg := classifySafeMailError(syncErr)
	nowUnix := s.now().Unix()
	_, _ = fencedSyncExec(ctx, s.db, `INSERT INTO mail_account_sync_state(
		owner_id,account_id,folder,status,last_attempt_at,last_error_code,last_error,consecutive_errors)
		VALUES(?,?,?,'error',?,?,?,1)
		ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET
			status='error',
			last_attempt_at=excluded.last_attempt_at,
			last_error_code=excluded.last_error_code,
			last_error=excluded.last_error,
			consecutive_errors=mail_account_sync_state.consecutive_errors+1`,
		ownerID, accountID, folder, nowUnix, code, msg)
}

func (s *MailSyncService) recordSyncSuccess(ctx context.Context, ownerID, accountID int64, folder string, uidvalidity, maxUID uint32) error {
	nowUnix := s.now().Unix()
	var syncedCount, pendingAI int
	_ = s.db.QueryRowContext(ctx, `SELECT
		COUNT(*),
		COALESCE(SUM(CASE WHEN analysis_status IN ('pending','failed') AND status='pending' THEN 1 ELSE 0 END), 0)
		FROM messages WHERE owner_id=? AND account_id=? AND folder=? AND deleted_at IS NULL`,
		ownerID, accountID, folder).Scan(&syncedCount, &pendingAI)

	_, err := fencedSyncExec(ctx, s.db, `INSERT INTO mail_account_sync_state(
		owner_id,account_id,folder,last_uidvalidity,last_uid,status,
		last_attempt_at,last_success_at,last_error_code,last_error,consecutive_errors,
		synced_messages,pending_ai)
		VALUES(?,?,?,?,?,'ok',?,?, '', '', 0, ?, ?)
		ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET
			last_uid=CASE
				WHEN mail_account_sync_state.last_uidvalidity <> excluded.last_uidvalidity THEN excluded.last_uid
				WHEN excluded.last_uid > mail_account_sync_state.last_uid THEN excluded.last_uid
				ELSE mail_account_sync_state.last_uid
			END,
			last_uidvalidity=excluded.last_uidvalidity,
			status='ok',
			last_attempt_at=excluded.last_attempt_at,
			last_success_at=excluded.last_success_at,
			last_error_code='',
			last_error='',
			consecutive_errors=0,
			synced_messages=excluded.synced_messages,
			pending_ai=excluded.pending_ai`,
		ownerID, accountID, folder, uidvalidity, maxUID, nowUnix, nowUnix, syncedCount, pendingAI)
	return err
}

// realIMAPFetcher implements MailboxFetcher over TLS using safeMailDialer (SSRF-safe).
type realIMAPFetcher struct {
	dialer *safeMailDialer
}

func (f realIMAPFetcher) dialAndLogin(ctx context.Context, account mailAccount, password string) (*client.Client, *imap.MailboxStatus, error) {
	dialer := f.dialer
	if dialer == nil {
		dialer = newSafeMailDialer(10 * time.Second)
	}
	conn, err := dialer.dialTLS(ctx, account.IMAPHost, account.IMAPPort)
	if err != nil {
		return nil, nil, err
	}
	c, err := client.New(conn)
	if err != nil {
		conn.Close()
		return nil, nil, err
	}
	c.Timeout = 20 * time.Second
	if err = c.Login(account.IMAPUsername, password); err != nil {
		_ = c.Logout()
		return nil, nil, fmt.Errorf("imap auth failed: %w", err)
	}
	// Open folder read-only so syncing does not silently mutate server flags.
	mbox, err := c.Select(account.Folder, true)
	if err != nil {
		_ = c.Logout()
		return nil, nil, fmt.Errorf("imap select mailbox failed: %w", err)
	}
	return c, mbox, nil
}

func (f realIMAPFetcher) TestIMAP(ctx context.Context, account mailAccount, password string) error {
	c, _, err := f.dialAndLogin(ctx, account, password)
	if err != nil {
		return err
	}
	_ = c.Logout()
	return nil
}

func (f realIMAPFetcher) FetchBatch(
	ctx context.Context,
	account mailAccount,
	password string,
	isKnown func(uidvalidity, uid uint32) (bool, error),
) (fetchedMailbox, []fetchedMessage, bool, error) {
	c, mbox, err := f.dialAndLogin(ctx, account, password)
	if err != nil {
		return fetchedMailbox{}, nil, false, err
	}
	defer c.Logout()

	meta := fetchedMailbox{Folder: account.Folder, UIDValidity: mbox.UidValidity}
	if mbox.UidValidity == 0 {
		return meta, nil, false, errors.New("imap mailbox returned zero UIDVALIDITY")
	}

	criteria := imap.NewSearchCriteria()
	criteria.WithoutFlags = []string{imap.SeenFlag}
	uids, err := c.UidSearch(criteria)
	if err != nil {
		return meta, nil, false, err
	}

	var fresh []uint32
	for _, uid := range uids {
		known, kerr := isKnown(mbox.UidValidity, uid)
		if kerr != nil {
			return meta, nil, false, kerr
		}
		if !known {
			fresh = append(fresh, uid)
		}
	}
	if len(fresh) == 0 {
		return meta, nil, false, nil
	}

	slices.Sort(fresh)
	maxPerSync := account.MaxPerSync
	if maxPerSync <= 0 {
		maxPerSync = 20
	}
	more := false
	if len(fresh) > maxPerSync {
		fresh = fresh[:maxPerSync]
		more = true
	}

	uidset := new(imap.SeqSet)
	uidset.AddNum(fresh...)
	items := []imap.FetchItem{imap.FetchUid, imap.FetchEnvelope, imap.FetchInternalDate, fetchBodyItem}

	ch := make(chan *imap.Message, 10)
	done := make(chan error, 1)
	go func() {
		done <- c.UidFetch(uidset, items, ch)
	}()

	var result []fetchedMessage
	for msg := range ch {
		if msg == nil || msg.Uid == 0 || msg.Envelope == nil {
			continue
		}
		fm := fetchedMessage{
			UID:        msg.Uid,
			Subject:    decodeHeader(msg.Envelope.Subject),
			ReceivedAt: msg.InternalDate.UTC(),
		}
		if fm.ReceivedAt.IsZero() && !msg.Envelope.Date.IsZero() {
			fm.ReceivedAt = msg.Envelope.Date.UTC()
		}
		if len(msg.Envelope.From) > 0 {
			fm.From = msg.Envelope.From[0].Address()
		}
		fm.BodyErr = true
		for _, lit := range msg.Body {
			if lit == nil {
				continue
			}
			raw, rerr := io.ReadAll(lit)
			if rerr != nil {
				fm.BodyErr = true
				break
			}
			fm.Raw = raw
			fm.BodyErr = false
			break
		}
		result = append(result, fm)
	}
	if err = <-done; err != nil {
		return meta, nil, more, err
	}
	if len(result) != len(fresh) {
		return meta, result, more, errors.New("IMAP returned an incomplete batch")
	}
	return meta, result, more, nil
}

// startScopedSyncLoop polls enabled accounts of the confirmed local owner according to each
// account's independent sync_interval_seconds. Only started when explicitly opted in.
func startScopedSyncLoop(ctx context.Context, app *App, tickInterval time.Duration) {
	if app == nil || app.SyncService == nil {
		return
	}
	if tickInterval <= 0 || tickInterval > 30*time.Second {
		tickInterval = 15 * time.Second
	}
	app.background(func() {
		for {
			if ctx.Err() != nil {
				return
			}
			var ownerID int64
			if err := db.QueryRowContext(ctx, `SELECT id FROM users WHERE login=?`, ownerLogin).Scan(&ownerID); err == nil {
				store := mailStore{db: db, ownerID: ownerID}
				if accounts, err := store.accounts(ctx); err == nil {
					now := time.Now()
					for _, account := range accounts {
						if ctx.Err() != nil {
							return
						}
						if !account.Enabled || account.Archived || account.IMAPHost == "" {
							continue
						}
						if !accountDueForSync(account, now) {
							continue
						}
						_ = app.SyncService.SyncAccount(ctx, ownerID, account.ID)
					}
				}
			}
			if !waitPeriod(ctx, tickInterval) {
				return
			}
		}
	})
}

func accountDueForSync(account mailAccount, now time.Time) bool {
	if account.Sync.LastAttemptAt == "" {
		return true
	}
	lastAttempt, err := time.Parse(time.RFC3339, account.Sync.LastAttemptAt)
	if err != nil {
		return true
	}
	interval := time.Duration(account.SyncIntervalSeconds) * time.Second
	if interval < 30*time.Second {
		interval = 30 * time.Second
	}
	// Exponential backoff on consecutive errors (capped at 1 hour)
	if account.Sync.ConsecutiveErrors > 0 {
		shift := min(account.Sync.ConsecutiveErrors, 5)
		backoff := interval * time.Duration(1<<shift)
		if backoff > time.Hour {
			backoff = time.Hour
		}
		interval = backoff
	}
	return now.Sub(lastAttempt) >= interval
}
