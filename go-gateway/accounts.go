package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/http"
	"net/mail"
	"strings"
	"unicode/utf8"
)

var (
	errInvalidAccount  = errors.New("некорректные параметры почтового аккаунта")
	errAccountConflict = errors.New("конфликт состояния почтового аккаунта")
)

var allowedAccountProviders = map[string]bool{
	"imap":  true,
	"gmail": true,
}

type accountCredentials struct {
	IMAPPassword string
	SMTPPassword string
}

type connectionTestEndpoint struct {
	Tested  bool   `json:"tested"`
	OK      bool   `json:"ok"`
	Code    string `json:"code,omitempty"`
	Message string `json:"message,omitempty"`
}

type connectionTestResult struct {
	AccountID int64                  `json:"account_id"`
	OK        bool                   `json:"ok"`
	IMAP      connectionTestEndpoint `json:"imap"`
	SMTP      connectionTestEndpoint `json:"smtp"`
}

type AccountConnectionTester interface {
	TestIMAP(ctx context.Context, account mailAccount, password string) error
	TestSMTP(ctx context.Context, account mailAccount, password string) error
}

type createAccountInput struct {
	Provider            string `json:"provider"`
	AccountKey          string `json:"account_key"`
	DisplayName         string `json:"display_name"`
	Sender              string `json:"sender"`
	Enabled             *bool  `json:"enabled"`
	IsDefault           *bool  `json:"is_default"`
	IMAPHost            string `json:"imap_host"`
	IMAPPort            *int   `json:"imap_port"`
	IMAPUsername        string `json:"imap_username"`
	IMAPPassword        string `json:"imap_password"`
	SMTPHost            string `json:"smtp_host"`
	SMTPPort            *int   `json:"smtp_port"`
	SMTPUsername        string `json:"smtp_username"`
	SMTPPassword        string `json:"smtp_password"`
	Folder              string `json:"folder"`
	SyncIntervalSeconds *int   `json:"sync_interval_seconds"`
	MaxPerSync          *int   `json:"max_per_sync"`
}

type updateAccountInput struct {
	DisplayName         *string `json:"display_name"`
	Sender              *string `json:"sender"`
	Enabled             *bool   `json:"enabled"`
	IsDefault           *bool   `json:"is_default"`
	IMAPHost            *string `json:"imap_host"`
	IMAPPort            *int    `json:"imap_port"`
	IMAPUsername        *string `json:"imap_username"`
	IMAPPassword        *string `json:"imap_password"`
	ClearIMAPPassword   bool    `json:"clear_imap_password"`
	SMTPHost            *string `json:"smtp_host"`
	SMTPPort            *int    `json:"smtp_port"`
	SMTPUsername        *string `json:"smtp_username"`
	SMTPPassword        *string `json:"smtp_password"`
	ClearSMTPPassword   bool    `json:"clear_smtp_password"`
	Folder              *string `json:"folder"`
	SyncIntervalSeconds *int    `json:"sync_interval_seconds"`
	MaxPerSync          *int    `json:"max_per_sync"`
}

func normalizeFolder(raw string) (string, error) {
	folder := strings.TrimSpace(raw)
	if folder == "" {
		return "INBOX", nil
	}
	if utf8.RuneCountInString(folder) > 128 || strings.ContainsAny(folder, "\r\n\x00") {
		return "", fmt.Errorf("%w: некорректное имя папки", errInvalidAccount)
	}
	if strings.EqualFold(folder, "INBOX") {
		return "INBOX", nil
	}
	return folder, nil
}

func normalizeSenderAddress(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", fmt.Errorf("%w: требуется адрес отправителя sender", errInvalidAccount)
	}
	if strings.ContainsAny(trimmed, "\r\n\x00") || len(trimmed) > 254 {
		return "", fmt.Errorf("%w: некорректный адрес отправителя", errInvalidAccount)
	}
	parsed, err := mail.ParseAddress(trimmed)
	if err != nil || parsed.Address != trimmed {
		return "", fmt.Errorf("%w: sender должен быть чистым email-адресом", errInvalidAccount)
	}
	return strings.ToLower(parsed.Address), nil
}

func normalizeUsername(raw string) (string, error) {
	u := strings.TrimSpace(raw)
	if strings.ContainsAny(u, "\r\n\x00") || utf8.RuneCountInString(u) > 254 {
		return "", fmt.Errorf("%w: некорректное имя пользователя почтового сервера", errInvalidAccount)
	}
	return u, nil
}

func normalizeDisplayName(raw string) (string, error) {
	name := strings.TrimSpace(cleanText(raw))
	if utf8.RuneCountInString(name) > 120 {
		return "", fmt.Errorf("%w: название аккаунта длиннее 120 символов", errInvalidAccount)
	}
	return name, nil
}

func normalizeAccountKey(raw, fallbackSender string) (string, error) {
	key := strings.TrimSpace(raw)
	if key == "" {
		key = fallbackSender
	}
	if key == "" || utf8.RuneCountInString(key) > 160 || strings.ContainsAny(key, "\r\n\x00") {
		return "", fmt.Errorf("%w: некорректный account_key", errInvalidAccount)
	}
	return strings.ToLower(key), nil
}

func boolToInt(v bool) int {
	if v {
		return 1
	}
	return 0
}

func (api *mailAPI) secretStore() accountSecretStore {
	return accountSecretStore{db: db, box: api.app.Secrets}
}

func (api *mailAPI) createAccount(w http.ResponseWriter, r *http.Request) {
	var in createAccountInput
	if !decodeMailInput(w, r, &in) {
		return
	}
	ctx := r.Context()
	store := requestStore(r)

	provider := strings.ToLower(strings.TrimSpace(in.Provider))
	if provider == "" {
		provider = "imap"
	}
	if !allowedAccountProviders[provider] {
		writeActionError(w, fmt.Errorf("%w: поддерживаются провайдеры imap и gmail", errInvalidAccount))
		return
	}
	sender, err := normalizeSenderAddress(in.Sender)
	if err != nil {
		writeActionError(w, err)
		return
	}
	accountKey, err := normalizeAccountKey(in.AccountKey, sender)
	if err != nil {
		writeActionError(w, err)
		return
	}
	displayName, err := normalizeDisplayName(in.DisplayName)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if displayName == "" {
		displayName = sender
	}
	folder, err := normalizeFolder(in.Folder)
	if err != nil {
		writeActionError(w, err)
		return
	}

	var imapHost, smtpHost string
	imapPort := 993
	if in.IMAPPort != nil {
		imapPort = *in.IMAPPort
	}
	if strings.TrimSpace(in.IMAPHost) != "" {
		imapHost, err = validateMailServerHost(in.IMAPHost)
		if err != nil {
			writeActionError(w, err)
			return
		}
		if err = validateIMAPPort(imapPort); err != nil {
			writeActionError(w, err)
			return
		}
	} else if in.IMAPPort != nil {
		if err = validateIMAPPort(imapPort); err != nil {
			writeActionError(w, err)
			return
		}
	}

	smtpPort := 587
	if in.SMTPPort != nil {
		smtpPort = *in.SMTPPort
	}
	if strings.TrimSpace(in.SMTPHost) != "" {
		smtpHost, err = validateMailServerHost(in.SMTPHost)
		if err != nil {
			writeActionError(w, err)
			return
		}
		if err = validateSMTPPort(smtpPort); err != nil {
			writeActionError(w, err)
			return
		}
	} else if in.SMTPPort != nil {
		if err = validateSMTPPort(smtpPort); err != nil {
			writeActionError(w, err)
			return
		}
	}

	imapUser, err := normalizeUsername(in.IMAPUsername)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if imapUser == "" && imapHost != "" {
		imapUser = sender
	}
	smtpUser, err := normalizeUsername(in.SMTPUsername)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if smtpUser == "" && smtpHost != "" {
		smtpUser = sender
	}

	settings, err := store.getSettings(ctx)
	if err != nil {
		writeActionError(w, err)
		return
	}
	syncInterval := settings.Sync.DefaultIntervalSeconds
	if in.SyncIntervalSeconds != nil {
		syncInterval = *in.SyncIntervalSeconds
	}
	if syncInterval < 30 || syncInterval > 86400 {
		writeActionError(w, fmt.Errorf("%w: sync_interval_seconds должен быть от 30 до 86400", errInvalidAccount))
		return
	}
	maxPerSync := 20
	if in.MaxPerSync != nil {
		maxPerSync = *in.MaxPerSync
	}
	if maxPerSync < 1 || maxPerSync > 200 {
		writeActionError(w, fmt.Errorf("%w: max_per_sync должен быть от 1 до 200", errInvalidAccount))
		return
	}

	enabled := true
	if in.Enabled != nil {
		enabled = *in.Enabled
	}

	if (in.IMAPPassword != "" || in.SMTPPassword != "") && api.app.Secrets == nil {
		writeActionError(w, ErrNotConfigured{"ключ шифрования учётных данных (MAIL_CREDENTIALS_KEY)"})
		return
	}

	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()

	var existingDefaults int
	if err = tx.QueryRowContext(ctx, `SELECT count(*) FROM mail_accounts
		WHERE owner_id=? AND is_default=1 AND archived_at IS NULL`, store.ownerID).Scan(&existingDefaults); err != nil {
		writeActionError(w, err)
		return
	}
	isDefault := existingDefaults == 0
	if in.IsDefault != nil {
		isDefault = *in.IsDefault
	}
	if isDefault {
		if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET is_default=0, updated_at=unixepoch()
			WHERE owner_id=? AND is_default=1 AND archived_at IS NULL`, store.ownerID); err != nil {
			writeActionError(w, err)
			return
		}
	}

	var accountID int64
	err = tx.QueryRowContext(ctx, `INSERT INTO mail_accounts(
		owner_id, provider, account_key, display_name, sender_address,
		enabled, is_default, imap_host, imap_port, imap_username,
		smtp_host, smtp_port, smtp_username, folder, sync_interval_seconds, max_per_sync, updated_at)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,unixepoch()) RETURNING id`,
		store.ownerID, provider, accountKey, displayName, sender,
		boolToInt(enabled), boolToInt(isDefault), imapHost, imapPort, imapUser,
		smtpHost, smtpPort, smtpUser, folder, syncInterval, maxPerSync).Scan(&accountID)
	if err != nil {
		if strings.Contains(err.Error(), "UNIQUE") {
			writeActionError(w, fmt.Errorf("%w: аккаунт с таким ключом уже существует", errAccountConflict))
			return
		}
		writeActionError(w, err)
		return
	}

	secrets := api.secretStore()
	hasSecrets := false
	if in.IMAPPassword != "" {
		if err = secrets.putTx(ctx, tx, store.ownerID, accountID, secretKindIMAPPassword, in.IMAPPassword); err != nil {
			writeActionError(w, err)
			return
		}
		hasSecrets = true
	}
	if in.SMTPPassword != "" {
		if err = secrets.putTx(ctx, tx, store.ownerID, accountID, secretKindSMTPPassword, in.SMTPPassword); err != nil {
			writeActionError(w, err)
			return
		}
		hasSecrets = true
	}
	if hasSecrets {
		secretRef := fmt.Sprintf("db-aesgcm-v%d:%d", api.app.Secrets.keyVersion, accountID)
		if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET secret_ref=? WHERE owner_id=? AND id=?`,
			secretRef, store.ownerID, accountID); err != nil {
			writeActionError(w, err)
			return
		}
	}

	syncStatus := "idle"
	if !enabled {
		syncStatus = "disabled"
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status)
		VALUES(?,?,?,?)`, store.ownerID, accountID, folder, syncStatus); err != nil {
		writeActionError(w, err)
		return
	}

	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	account, err := store.account(ctx, accountID)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, account)
}

func (api *mailAPI) listAccounts(w http.ResponseWriter, r *http.Request) {
	store := requestStore(r)
	includeArchived := r.URL.Query().Get("include_archived") == "1" || r.URL.Query().Get("include_archived") == "true"
	accounts, err := store.accountsWithArchived(r.Context(), includeArchived)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, accounts)
}

func (api *mailAPI) getAccount(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	account, err := requestStore(r).account(r.Context(), id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, account)
}

func (api *mailAPI) updateAccount(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	_, release, lockErr := api.app.accountOperations().acquire(ctx, accountGuardKey{store.ownerID, id}, false, true)
	if lockErr != nil {
		writeActionError(w, lockErr)
		return
	}
	defer release()
	if u, valid := userBySession(bearerToken(r)); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	// Resolve under session owner before validating payload so foreign IDs always return 404.
	current, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if current.Archived {
		writeActionError(w, fmt.Errorf("%w: архивированный аккаунт нельзя изменить", errAccountConflict))
		return
	}
	var in updateAccountInput
	if !decodeMailInput(w, r, &in) {
		return
	}

	next := current
	if in.DisplayName != nil {
		name, err := normalizeDisplayName(*in.DisplayName)
		if err != nil {
			writeActionError(w, err)
			return
		}
		next.DisplayName = name
	}
	if in.Sender != nil {
		sender, err := normalizeSenderAddress(*in.Sender)
		if err != nil {
			writeActionError(w, err)
			return
		}
		next.Sender = sender
	}
	if in.Enabled != nil {
		next.Enabled = *in.Enabled
	}
	if in.IMAPHost != nil {
		if strings.TrimSpace(*in.IMAPHost) == "" {
			next.IMAPHost = ""
		} else {
			host, err := validateMailServerHost(*in.IMAPHost)
			if err != nil {
				writeActionError(w, err)
				return
			}
			next.IMAPHost = host
		}
	}
	if in.IMAPPort != nil {
		if err = validateIMAPPort(*in.IMAPPort); err != nil {
			writeActionError(w, err)
			return
		}
		next.IMAPPort = *in.IMAPPort
	}
	if next.IMAPHost != "" {
		if err = validateIMAPPort(next.IMAPPort); err != nil {
			writeActionError(w, err)
			return
		}
	}
	if in.IMAPUsername != nil {
		u, err := normalizeUsername(*in.IMAPUsername)
		if err != nil {
			writeActionError(w, err)
			return
		}
		next.IMAPUsername = u
	}
	if in.SMTPHost != nil {
		if strings.TrimSpace(*in.SMTPHost) == "" {
			next.SMTPHost = ""
		} else {
			host, err := validateMailServerHost(*in.SMTPHost)
			if err != nil {
				writeActionError(w, err)
				return
			}
			next.SMTPHost = host
		}
	}
	if in.SMTPPort != nil {
		if err = validateSMTPPort(*in.SMTPPort); err != nil {
			writeActionError(w, err)
			return
		}
		next.SMTPPort = *in.SMTPPort
	}
	if next.SMTPHost != "" {
		if err = validateSMTPPort(next.SMTPPort); err != nil {
			writeActionError(w, err)
			return
		}
	}
	if in.SMTPUsername != nil {
		u, err := normalizeUsername(*in.SMTPUsername)
		if err != nil {
			writeActionError(w, err)
			return
		}
		next.SMTPUsername = u
	}
	if in.Folder != nil {
		folder, err := normalizeFolder(*in.Folder)
		if err != nil {
			writeActionError(w, err)
			return
		}
		next.Folder = folder
	}
	if in.SyncIntervalSeconds != nil {
		if *in.SyncIntervalSeconds < 30 || *in.SyncIntervalSeconds > 86400 {
			writeActionError(w, fmt.Errorf("%w: sync_interval_seconds должен быть от 30 до 86400", errInvalidAccount))
			return
		}
		next.SyncIntervalSeconds = *in.SyncIntervalSeconds
	}
	if in.MaxPerSync != nil {
		if *in.MaxPerSync < 1 || *in.MaxPerSync > 200 {
			writeActionError(w, fmt.Errorf("%w: max_per_sync должен быть от 1 до 200", errInvalidAccount))
			return
		}
		next.MaxPerSync = *in.MaxPerSync
	}

	wantsIMAPSecret := in.IMAPPassword != nil && *in.IMAPPassword != ""
	wantsSMTPSecret := in.SMTPPassword != nil && *in.SMTPPassword != ""
	if next.IMAPHost != "" && next.IMAPUsername == "" {
		next.IMAPUsername = next.Sender
	}
	if next.SMTPHost != "" && next.SMTPUsername == "" {
		next.SMTPUsername = next.Sender
	}
	imapChanged := current.IMAPHost != next.IMAPHost || current.IMAPPort != next.IMAPPort || current.IMAPUsername != next.IMAPUsername
	smtpChanged := current.SMTPHost != next.SMTPHost || current.SMTPPort != next.SMTPPort || current.SMTPUsername != next.SMTPUsername
	if imapChanged && current.HasIMAPPassword && !in.ClearIMAPPassword && !wantsIMAPSecret {
		writeActionError(w, fmt.Errorf("%w: при смене IMAP-сервера или логина задайте новый пароль или удалите старый", errAccountConflict))
		return
	}
	if smtpChanged && current.HasSMTPPassword && !in.ClearSMTPPassword && !wantsSMTPSecret {
		writeActionError(w, fmt.Errorf("%w: при смене SMTP-сервера или логина задайте новый пароль или удалите старый", errAccountConflict))
		return
	}
	if imapChanged && current.IMAPHost != "" {
		var epochs int
		if err = store.db.QueryRowContext(ctx, `SELECT count(*) FROM mailbox_epochs WHERE owner_id=? AND account_id=?`, store.ownerID, id).Scan(&epochs); err != nil {
			writeActionError(w, err)
			return
		}
		if epochs > 0 {
			writeActionError(w, fmt.Errorf("%w: для другого IMAP-ящика создайте новый аккаунт", errAccountConflict))
			return
		}
	}

	if (wantsIMAPSecret || wantsSMTPSecret) && api.app.Secrets == nil {
		writeActionError(w, ErrNotConfigured{"ключ шифрования учётных данных (MAIL_CREDENTIALS_KEY)"})
		return
	}

	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()

	if in.IsDefault != nil {
		next.IsDefault = *in.IsDefault
		if next.IsDefault {
			if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET is_default=0, updated_at=unixepoch()
				WHERE owner_id=? AND id<>? AND is_default=1 AND archived_at IS NULL`, store.ownerID, id); err != nil {
				writeActionError(w, err)
				return
			}
		}
	}

	res, err := tx.ExecContext(ctx, `UPDATE mail_accounts SET
		display_name=?, sender_address=?, enabled=?, is_default=CASE WHEN ?=1 THEN ? ELSE is_default END,
		imap_host=?, imap_port=?, imap_username=?,
		smtp_host=?, smtp_port=?, smtp_username=?,
		folder=?, sync_interval_seconds=?, max_per_sync=?, updated_at=unixepoch()
		WHERE owner_id=? AND id=? AND archived_at IS NULL`,
		next.DisplayName, next.Sender, boolToInt(next.Enabled), boolToInt(in.IsDefault != nil), boolToInt(next.IsDefault),
		next.IMAPHost, next.IMAPPort, next.IMAPUsername,
		next.SMTPHost, next.SMTPPort, next.SMTPUsername,
		next.Folder, next.SyncIntervalSeconds, next.MaxPerSync,
		store.ownerID, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if affected, _ := res.RowsAffected(); affected == 0 {
		writeActionError(w, errAccountNotFound)
		return
	}

	secrets := api.secretStore()
	if in.ClearIMAPPassword {
		if err = secrets.deleteTx(ctx, tx, store.ownerID, id, secretKindIMAPPassword); err != nil {
			writeActionError(w, err)
			return
		}
	} else if wantsIMAPSecret {
		if err = secrets.putTx(ctx, tx, store.ownerID, id, secretKindIMAPPassword, *in.IMAPPassword); err != nil {
			writeActionError(w, err)
			return
		}
	}
	if in.ClearSMTPPassword {
		if err = secrets.deleteTx(ctx, tx, store.ownerID, id, secretKindSMTPPassword); err != nil {
			writeActionError(w, err)
			return
		}
	} else if wantsSMTPSecret {
		if err = secrets.putTx(ctx, tx, store.ownerID, id, secretKindSMTPPassword, *in.SMTPPassword); err != nil {
			writeActionError(w, err)
			return
		}
	}

	var remainingSecrets, latestSecretVersion int
	if err = tx.QueryRowContext(ctx, `SELECT count(*),coalesce(max(key_version),0) FROM account_secrets WHERE owner_id=? AND account_id=?`,
		store.ownerID, id).Scan(&remainingSecrets, &latestSecretVersion); err != nil {
		writeActionError(w, err)
		return
	}
	secretRef := ""
	if remainingSecrets > 0 {
		secretRef = fmt.Sprintf("db-aesgcm-v%d:%d", latestSecretVersion, id)
	}
	if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET secret_ref=? WHERE owner_id=? AND id=?`,
		secretRef, store.ownerID, id); err != nil {
		writeActionError(w, err)
		return
	}

	targetSyncStatus := "idle"
	if !next.Enabled {
		targetSyncStatus = "disabled"
	}
	if _, err = tx.ExecContext(ctx, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status)
		VALUES(?,?,?,?)
		ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET
			status=CASE WHEN ?=0 THEN 'disabled' WHEN status IN ('disabled','syncing') THEN 'idle' ELSE status END`,
		store.ownerID, id, next.Folder, targetSyncStatus, boolToInt(next.Enabled)); err != nil {
		writeActionError(w, err)
		return
	}

	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	updated, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, updated)
}

func (api *mailAPI) setAccountEnabled(enabled bool) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := parseID(w, r.PathValue("id"))
		if !ok {
			return
		}
		ctx := r.Context()
		store := requestStore(r)
		_, release, lockErr := api.app.accountOperations().acquire(ctx, accountGuardKey{store.ownerID, id}, false, true)
		if lockErr != nil {
			writeActionError(w, lockErr)
			return
		}
		defer release()
		if u, valid := userBySession(bearerToken(r)); !valid || u.ID != store.ownerID {
			writeError(w, http.StatusUnauthorized, "сессия недействительна")
			return
		}

		current, err := store.account(ctx, id)
		if err != nil {
			writeActionError(w, err)
			return
		}
		if current.Archived {
			writeActionError(w, fmt.Errorf("%w: архивированный аккаунт нельзя переключить", errAccountConflict))
			return
		}
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			writeActionError(w, err)
			return
		}
		defer tx.Rollback()
		if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET enabled=?, updated_at=unixepoch()
			WHERE owner_id=? AND id=? AND archived_at IS NULL`, boolToInt(enabled), store.ownerID, id); err != nil {
			writeActionError(w, err)
			return
		}
		nextStatus := "idle"
		if !enabled {
			nextStatus = "disabled"
		}
		if _, err = tx.ExecContext(ctx, `INSERT INTO mail_account_sync_state(owner_id,account_id,folder,status)
			VALUES(?,?,?,?)
			ON CONFLICT(owner_id,account_id,folder) DO UPDATE SET
				status=CASE WHEN ?=0 THEN 'disabled' WHEN status IN ('disabled','syncing') THEN 'idle' ELSE status END`,
			store.ownerID, id, current.Folder, nextStatus, boolToInt(enabled)); err != nil {
			writeActionError(w, err)
			return
		}
		if err = tx.Commit(); err != nil {
			writeActionError(w, err)
			return
		}
		updated, err := store.account(ctx, id)
		if err != nil {
			writeActionError(w, err)
			return
		}
		writeJSON(w, http.StatusOK, updated)
	}
}

func (api *mailAPI) setDefaultAccount(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	current, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if current.Archived {
		writeActionError(w, fmt.Errorf("%w: архивированный аккаунт нельзя сделать основным", errAccountConflict))
		return
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET is_default=0, updated_at=unixepoch()
		WHERE owner_id=? AND is_default=1 AND archived_at IS NULL`, store.ownerID); err != nil {
		writeActionError(w, err)
		return
	}
	result, err := tx.ExecContext(ctx, `UPDATE mail_accounts SET is_default=1, updated_at=unixepoch()
		WHERE owner_id=? AND id=? AND archived_at IS NULL`, store.ownerID, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if n, err := result.RowsAffected(); err != nil || n != 1 {
		writeActionError(w, errAccountConflict)
		return
	}
	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	updated, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, updated)
}

func (api *mailAPI) archiveAccount(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	_, release, lockErr := api.app.accountOperations().acquire(ctx, accountGuardKey{store.ownerID, id}, false, true)
	if lockErr != nil {
		writeActionError(w, lockErr)
		return
	}
	defer release()
	if u, valid := userBySession(bearerToken(r)); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	current, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if current.Archived {
		writeJSON(w, http.StatusOK, current)
		return
	}

	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		writeActionError(w, err)
		return
	}
	defer tx.Rollback()

	var pendingSends int
	if err = tx.QueryRowContext(ctx, `SELECT count(*) FROM messages
		WHERE owner_id=? AND account_id=? AND deleted_at IS NULL AND status IN ('sending','send_unknown')`,
		store.ownerID, id).Scan(&pendingSends); err != nil {
		writeActionError(w, err)
		return
	}
	if pendingSends > 0 {
		writeActionError(w, fmt.Errorf("%w: нельзя архивировать аккаунт с незавершёнными отправками", errAccountConflict))
		return
	}

	if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts
		SET archived_at=unixepoch(), enabled=0, is_default=0, secret_ref='', updated_at=unixepoch()
		WHERE owner_id=? AND id=? AND archived_at IS NULL`, store.ownerID, id); err != nil {
		writeActionError(w, err)
		return
	}
	if err = api.secretStore().deleteAllTx(ctx, tx, store.ownerID, id); err != nil {
		writeActionError(w, err)
		return
	}
	if _, err = tx.ExecContext(ctx, `UPDATE mail_account_sync_state SET status='disabled'
		WHERE owner_id=? AND account_id=?`, store.ownerID, id); err != nil {
		writeActionError(w, err)
		return
	}
	// If this was the default account, promote another active account of the same owner.
	if current.IsDefault {
		var replacement int64
		err = tx.QueryRowContext(ctx, `SELECT id FROM mail_accounts
			WHERE owner_id=? AND archived_at IS NULL
			ORDER BY enabled DESC, id ASC LIMIT 1`, store.ownerID).Scan(&replacement)
		if err == nil {
			if _, err = tx.ExecContext(ctx, `UPDATE mail_accounts SET is_default=1, updated_at=unixepoch()
				WHERE owner_id=? AND id=?`, store.ownerID, replacement); err != nil {
				writeActionError(w, err)
				return
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			writeActionError(w, err)
			return
		}
	}

	if err = tx.Commit(); err != nil {
		writeActionError(w, err)
		return
	}
	archived, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, archived)
}

func (api *mailAPI) getAccountSync(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	account, err := requestStore(r).account(r.Context(), id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, account.Sync)
}

func (api *mailAPI) loadAccountCredentials(ctx context.Context, ownerID, accountID int64) (accountCredentials, error) {
	secrets := api.secretStore()
	var creds accountCredentials
	if p, err := secrets.get(ctx, ownerID, accountID, secretKindIMAPPassword); err == nil {
		creds.IMAPPassword = p
	} else if !errors.Is(err, errSecretNotFound) {
		return creds, err
	}
	if p, err := secrets.get(ctx, ownerID, accountID, secretKindSMTPPassword); err == nil {
		creds.SMTPPassword = p
	} else if !errors.Is(err, errSecretNotFound) {
		return creds, err
	}
	return creds, nil
}

func (api *mailAPI) testAccountConnection(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	_, release, lockErr := api.app.accountOperations().acquire(ctx, accountGuardKey{store.ownerID, id}, false, false)
	if lockErr != nil {
		writeActionError(w, lockErr)
		return
	}
	defer release()
	if u, valid := userBySession(bearerToken(r)); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}

	account, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if account.Archived {
		writeActionError(w, fmt.Errorf("%w: архивированный аккаунт нельзя проверить", errAccountConflict))
		return
	}
	if account.IMAPHost != "" {
		if _, err = validateMailServerHost(account.IMAPHost); err != nil {
			writeActionError(w, err)
			return
		}
		if err = validateIMAPPort(account.IMAPPort); err != nil {
			writeActionError(w, err)
			return
		}
	}
	if account.SMTPHost != "" {
		if _, err = validateMailServerHost(account.SMTPHost); err != nil {
			writeActionError(w, err)
			return
		}
		if err = validateSMTPPort(account.SMTPPort); err != nil {
			writeActionError(w, err)
			return
		}
	}
	if api.app.ConnectionTester == nil {
		writeActionError(w, ErrNotConfigured{"проверка внешних почтовых подключений"})
		return
	}
	if account.IMAPHost == "" && account.SMTPHost == "" {
		writeActionError(w, fmt.Errorf("%w: не указаны параметры IMAP или SMTP", errInvalidAccount))
		return
	}
	token := bearerToken(r)
	opCtx, cancelSession := sessionOperationContext(ctx, token, store.ownerID)
	defer cancelSession()
	if opCtx.Err() != nil {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	creds, err := api.loadAccountCredentials(opCtx, store.ownerID, account.ID)
	if err != nil {
		if opCtx.Err() != nil && r.Context().Err() == nil {
			writeError(w, http.StatusUnauthorized, "сессия недействительна")
			return
		}
		writeActionError(w, err)
		return
	}
	res := connectionTestResult{AccountID: account.ID, OK: true}
	if account.IMAPHost != "" {
		res.IMAP.Tested = true
		if creds.IMAPPassword == "" {
			res.IMAP.OK = false
			res.IMAP.Code = "missing_credentials"
			res.IMAP.Message = "не задан пароль IMAP"
			res.OK = false
		} else if err := api.app.ConnectionTester.TestIMAP(opCtx, account, creds.IMAPPassword); err != nil {
			if opCtx.Err() != nil && r.Context().Err() == nil {
				writeError(w, http.StatusUnauthorized, "сессия недействительна")
				return
			}
			code, msg := classifySafeMailError(err)
			res.IMAP.OK = false
			res.IMAP.Code = code
			res.IMAP.Message = msg
			res.OK = false
		} else {
			res.IMAP.OK = true
			res.IMAP.Message = "подключение IMAP подтверждено"
		}
	}
	if account.SMTPHost != "" {
		res.SMTP.Tested = true
		smtpPass := creds.SMTPPassword

		if smtpPass == "" {
			res.SMTP.OK = false
			res.SMTP.Code = "missing_credentials"
			res.SMTP.Message = "не задан пароль SMTP"
			res.OK = false
		} else if err := api.app.ConnectionTester.TestSMTP(opCtx, account, smtpPass); err != nil {
			if opCtx.Err() != nil && r.Context().Err() == nil {
				writeError(w, http.StatusUnauthorized, "сессия недействительна")
				return
			}
			code, msg := classifySafeMailError(err)
			res.SMTP.OK = false
			res.SMTP.Code = code
			res.SMTP.Message = msg
			res.OK = false
		} else {
			res.SMTP.OK = true
			res.SMTP.Message = "подключение SMTP подтверждено"
		}
	}
	if u, valid := userBySession(token); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (api *mailAPI) triggerAccountSync(w http.ResponseWriter, r *http.Request) {
	id, ok := parseID(w, r.PathValue("id"))
	if !ok {
		return
	}
	ctx := r.Context()
	store := requestStore(r)
	account, err := store.account(ctx, id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	if account.Archived || !account.Enabled {
		writeActionError(w, fmt.Errorf("%w: синхронизация отключённого или архивированного аккаунта невозможна", errAccountConflict))
		return
	}
	if api.app.SyncService == nil {
		writeActionError(w, ErrNotConfigured{"синхронизация почтовых аккаунтов"})
		return
	}
	token := bearerToken(r)
	if api.app.Jobs != nil {
		j, err := api.app.Jobs.enqueue(ctx, durableJob{OwnerID: store.ownerID, AccountID: account.ID, Kind: "sync", Key: newLeaseToken(), Priority: 8, MaxAttempts: 4, SessionHash: hashToken(token), ConfigRevision: account.ConfigRevision})
		if err != nil {
			queueError(w, err)
			return
		}
		writeJSON(w, 202, j)
		return
	}
	opCtx, cancelSession := sessionOperationContext(ctx, token, store.ownerID)
	defer cancelSession()
	if opCtx.Err() != nil {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	if err = api.app.SyncService.SyncAccount(opCtx, store.ownerID, account.ID); err != nil {
		if opCtx.Err() != nil && r.Context().Err() == nil {
			writeError(w, http.StatusUnauthorized, "сессия недействительна")
			return
		}
		if errors.Is(err, errBlockedMailHost) || errors.Is(err, errInvalidMailHost) || errors.Is(err, errAccountConflict) {
			writeActionError(w, err)
			return
		}
		var disabled ErrNotConfigured
		if errors.As(err, &disabled) {
			writeActionError(w, err)
			return
		}
		// SyncAccount already records safe error status in mail_account_sync_state.
		updated, loadErr := store.account(r.Context(), id)
		if loadErr != nil {
			writeActionError(w, loadErr)
			return
		}
		writeJSON(w, http.StatusOK, updated.Sync)
		return
	}
	if u, valid := userBySession(token); !valid || u.ID != store.ownerID {
		writeError(w, http.StatusUnauthorized, "сессия недействительна")
		return
	}
	updated, err := store.account(r.Context(), id)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, updated.Sync)
}

// classifySafeMailError maps raw network/protocol errors into safe diagnostic codes
// without ever leaking passwords, tokens, raw server greetings, or message contents.
func classifySafeMailError(err error) (code, message string) {
	switch {
	case err == nil:
		return "", ""
	case errors.Is(err, errBlockedMailHost):
		return "blocked_address", "адрес сервера запрещён политикой безопасности"
	case errors.Is(err, errInvalidMailHost):
		return "invalid_address", "некорректный адрес или порт сервера"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout", "превышено время ожидания сервера"
	case errors.Is(err, errSecretNotFound):
		return "missing_credentials", "учётные данные аккаунта не заданы"
	}
	lower := strings.ToLower(err.Error())
	switch {
	case strings.Contains(lower, "auth") || strings.Contains(lower, "login") || strings.Contains(lower, "credentials") || strings.Contains(lower, "password") || strings.Contains(lower, "535"):
		return "auth_failed", "ошибка авторизации на почтовом сервере"
	case strings.Contains(lower, "tls") || strings.Contains(lower, "x509") || strings.Contains(lower, "certificate"):
		return "tls_error", "ошибка TLS-соединения с сервером"
	case strings.Contains(lower, "select") || strings.Contains(lower, "mailbox") || strings.Contains(lower, "folder"):
		return "folder_error", "не удалось открыть указанную папку"
	case strings.Contains(lower, "timeout") || strings.Contains(lower, "deadline"):
		return "timeout", "превышено время ожидания сервера"
	default:
		return "connection_failed", "почтовый сервер временно недоступен"
	}
}
