package main

import (
	"context"
	"crypto/tls"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"net/mail"
	"net/smtp"
	"strings"
	"time"
)

type AccountMailTransport interface {
	Send(ctx context.Context, account mailAccount, creds accountCredentials, preview mailPreview) error
}

// accountSenderRouter resolves per-account credentials and selects the transport strictly
// for the target (owner_id, account_id). It never falls back to legacy process-wide mailers.
type accountSenderRouter struct {
	db         *sql.DB
	secrets    *secretBox
	transports map[string]AccountMailTransport
}

func newAccountSenderRouter(database *sql.DB, secrets *secretBox, transports map[string]AccountMailTransport) *accountSenderRouter {
	if transports == nil {
		transports = map[string]AccountMailTransport{}
	}
	return &accountSenderRouter{
		db:         database,
		secrets:    secrets,
		transports: transports,
	}
}

func (r *accountSenderRouter) SendOwnedMail(ctx context.Context, account mailAccount, preview mailPreview) error {
	if account.OwnerID <= 0 || account.ID <= 0 {
		return errors.New("invalid mail account scope")
	}
	if preview.AccountID != account.ID {
		return errors.New("preview account mismatch")
	}
	if account.Archived || !account.Enabled {
		return fmt.Errorf("%w: почтовый аккаунт отключён или архивирован", errAccountConflict)
	}
	senderAddr, err := mail.ParseAddress(account.Sender)
	if err != nil || !strings.EqualFold(senderAddr.Address, preview.From) {
		return errors.New("preview sender does not match account sender")
	}

	transport, ok := r.transports[account.Provider]
	if !ok || transport == nil {
		return ErrNotConfigured{"транспорт отправки для провайдера " + account.Provider}
	}

	var creds accountCredentials
	if r.secrets != nil {
		secretStore := accountSecretStore{db: r.db, box: r.secrets}
		if p, err := secretStore.get(ctx, account.OwnerID, account.ID, secretKindSMTPPassword); err == nil {
			creds.SMTPPassword = p
		} else if !errors.Is(err, errSecretNotFound) {
			return err
		}
		if p, err := secretStore.get(ctx, account.OwnerID, account.ID, secretKindIMAPPassword); err == nil {
			creds.IMAPPassword = p
		} else if !errors.Is(err, errSecretNotFound) {
			return err
		}
	}

	return transport.Send(ctx, account, creds, preview)
}

func effectiveSMTPPassword(account mailAccount, creds accountCredentials) string {
	if creds.SMTPPassword != "" {
		return creds.SMTPPassword
	}
	if creds.IMAPPassword != "" && (account.SMTPUsername == "" || strings.EqualFold(account.SMTPUsername, account.IMAPUsername)) {
		return creds.IMAPPassword
	}
	return ""
}

func effectiveSMTPUsername(account mailAccount) string {
	if account.SMTPUsername != "" {
		return account.SMTPUsername
	}
	if account.IMAPUsername != "" {
		return account.IMAPUsername
	}
	return account.Sender
}

// realSMTPTransport sends mail or tests SMTP authentication strictly over TLS (465) or
// mandatory STARTTLS (587) using safeMailDialer to block SSRF to internal networks.
type realSMTPTransport struct {
	dialer *safeMailDialer
}

func (t realSMTPTransport) connectAndAuth(ctx context.Context, account mailAccount, password string) (*smtp.Client, error) {
	host, err := validateMailServerHost(account.SMTPHost)
	if err != nil {
		return nil, err
	}
	if err = validateSMTPPort(account.SMTPPort); err != nil {
		return nil, err
	}
	username := effectiveSMTPUsername(account)
	if username == "" || password == "" {
		return nil, errSecretNotFound
	}
	dialer := t.dialer
	if dialer == nil {
		dialer = newSafeMailDialer(10 * time.Second)
	}
	var conn net.Conn
	if account.SMTPPort == 465 {
		conn, err = dialer.dialTLS(ctx, host, account.SMTPPort)
	} else {
		conn, err = dialer.dialTCP(ctx, host, account.SMTPPort)
	}
	if err != nil {
		return nil, err
	}
	if deadline, ok := ctx.Deadline(); ok {
		_ = conn.SetDeadline(deadline)
	}
	client, err := smtp.NewClient(conn, host)
	if err != nil {
		conn.Close()
		return nil, err
	}
	if account.SMTPPort == 587 {
		ok, _ := client.Extension("STARTTLS")
		if !ok {
			client.Close()
			return nil, errors.New("smtp server does not support STARTTLS")
		}
		if err = client.StartTLS(&tls.Config{ServerName: host, MinVersion: tls.VersionTLS12}); err != nil {
			client.Close()
			return nil, fmt.Errorf("smtp tls failed: %w", err)
		}
	}
	auth := smtp.PlainAuth("", username, password, host)
	if err = client.Auth(auth); err != nil {
		client.Close()
		return nil, fmt.Errorf("smtp auth failed: %w", err)
	}
	return client, nil
}

func (t realSMTPTransport) TestSMTP(ctx context.Context, account mailAccount, password string) error {
	c, err := t.connectAndAuth(ctx, account, password)
	if err != nil {
		return err
	}
	_ = c.Quit()
	return nil
}

func (t realSMTPTransport) Send(ctx context.Context, account mailAccount, creds accountCredentials, preview mailPreview) error {
	password := effectiveSMTPPassword(account, creds)
	if password == "" {
		return errSecretNotFound
	}
	c, err := t.connectAndAuth(ctx, account, password)
	if err != nil {
		return err
	}
	defer c.Close()

	raw := buildMessage(preview.From, preview.To, preview.Subject, preview.Draft)
	if err = c.Mail(preview.From); err != nil {
		return err
	}
	if err = c.Rcpt(preview.To); err != nil {
		return err
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	if _, err = w.Write(raw); err != nil {
		_ = w.Close()
		return err
	}
	if err = w.Close(); err != nil {
		return err
	}
	return c.Quit()
}

type realConnectionTester struct {
	imap realIMAPFetcher
	smtp realSMTPTransport
}

func newRealConnectionTester() AccountConnectionTester {
	dialer := newSafeMailDialer(10 * time.Second)
	return realConnectionTester{
		imap: realIMAPFetcher{dialer: dialer},
		smtp: realSMTPTransport{dialer: dialer},
	}
}

func (t realConnectionTester) TestIMAP(ctx context.Context, account mailAccount, password string) error {
	return t.imap.TestIMAP(ctx, account, password)
}

func (t realConnectionTester) TestSMTP(ctx context.Context, account mailAccount, password string) error {
	return t.smtp.TestSMTP(ctx, account, password)
}
