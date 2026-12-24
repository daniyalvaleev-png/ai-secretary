package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/base64"
	"errors"
	"fmt"
	"html"
	"io"
	"log"
	"mime"
	"mime/multipart"
	"mime/quotedprintable"
	"net"
	"net/http"
	"net/mail"
	"os"
	"os/signal"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/emersion/go-imap"
	"github.com/emersion/go-imap/client"
	"github.com/joho/godotenv"
)

type EmailDecision struct {
	Sender               string `json:"отправитель"`
	Urgency              string `json:"срочность"`
	RequiresConfirmation bool   `json:"требуется_подтверждение"`
	SuggestedAction      string `json:"предлагаемое_действие"`
	Suspicious           bool   `json:"-"`
	SuspicionReason      string `json:"-"` // заполняет код по результату проверки на мошенничество
}

type Config struct {
	Email       string
	Password    string
	Addr        string
	OllamaURL   string
	OllamaModel string
	TgToken     string
	TgChatID    string
	Interval    time.Duration
}

func loadConfig() Config {
	interval, err := time.ParseDuration(getenvDefault("CHECK_INTERVAL", "2m"))
	if err != nil {
		log.Printf("Invalid CHECK_INTERVAL")
		interval = 0
	}

	return Config{
		Email:       os.Getenv("BOT_EMAIL"),
		Password:    os.Getenv("BOT_APP_PASSWORD"),
		Addr:        fmt.Sprintf("%s:%s", os.Getenv("IMAP_SERVER"), os.Getenv("IMAP_PORT")),
		OllamaURL:   getenvDefault("OLLAMA_URL", "http://localhost:11434"),
		OllamaModel: getenvDefault("OLLAMA_MODEL", "granite4.2:3b"),
		TgToken:     os.Getenv("TELEGRAM_BOT_TOKEN"),
		TgChatID:    os.Getenv("TELEGRAM_CHAT_ID"),
		Interval:    interval,
	}
}

func main() {
	if len(os.Args) > 1 && os.Args[1] == "migrate-db" {
		if len(os.Args) != 3 {
			log.Fatal("usage: migrate-db <existing SQLite file>")
		}
		if err := migrateGatewayCopy(os.Args[2]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if len(os.Args) > 1 && os.Args[1] == "adopt-legacy" {
		if err := runLegacyAdoption(os.Args[2:]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if os.Getenv("SECRETARY_MANAGED") != "1" {
		if err := godotenv.Load(); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Fatal("invalid local .env")
		}
	}
	ownerLogin = strings.ToLower(strings.TrimSpace(os.Getenv("OWNER_LOGIN")))
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "rotate-credentials":
			if err := rotateCredentials(os.Args[2:]); err != nil {
				log.Fatal(err)
			}
			return
		case "serve-proxy":
			if err := runTLSProxy(); err != nil {
				log.Fatal(err)
			}
			return
		case "gmail-auth":
			if err := runGmailAuth(); err != nil {
				log.Fatal(err)
			}
			return
		case "create-user", "reset-password":
			if err := runUserCommand(os.Args[1], os.Args[2:]); err != nil {
				log.Fatal(err)
			}
			return
		default:
			log.Fatal("unknown command")
		}
	}
	if err := run(); err != nil {
		log.Fatal(err)
	}
}

func run() error {
	cfg := loadConfig()
	addr := getenvDefault("API_ADDR", "127.0.0.1:8080")
	if err := validateServiceConfig(cfg, addr); err != nil {
		return err
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	watchStopFile(ctx, cancel)
	listener, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	defer listener.Close()
	if err := restrictRuntimeData(dbFile); err != nil {
		return err
	}
	dbLock, err := acquireDBProcessLock(dbFile)
	if err != nil {
		return err
	}
	defer dbLock.Release()
	if err := initDB(); err != nil {
		return err
	}
	defer db.Close()
	// Binding an existing data directory must be an explicit operator decision.
	if !confirmedOwner(ctx) && !canSetup(ctx) {
		return errors.New("OWNER_LOGIN does not match an existing user; service will not assign existing data")
	}
	if os.Getenv("MULTI_USER_ENABLED") == "1" {
		ownerLogin = ""
	}
	secrets, err := newSecretBoxFromEnv()
	if err != nil {
		return err
	}
	if err := checkOrRotateSecrets(ctx, db, secrets, false); err != nil {
		return err
	}
	if err := recoverScopedMail(ctx, db, ownerLogin); err != nil {
		return err
	}
	cleanupSessions()

	state := &integrationState{states: map[string]string{"imap": "blocked", "smtp": "blocked", "gmail": "blocked", "telegram": "blocked"}}
	app := &App{
		RuntimeContext: ctx,
		AgentURL:       getenvDefault("AGENT_URL", "http://127.0.0.1:8090"),
		AgentKey:       os.Getenv("AGENT_API_KEY"),
		Secrets:        secrets,
		ScopedEvents:   NewScopedEventHub(200, DefaultResourceOwnerVerifier(db)),
	}
	app.Analyzer = func(ctx context.Context, from, subject, body string) (EmailDecision, error) {
		return analyzeEmailContext(ctx, cfg.OllamaURL, cfg.OllamaModel, from, subject, body)
	}
	app.Jobs = newJobQueue(db)
	app.outboxStore = &durableOutbox{db: db}
	app.Outbox = app.outboxStore
	if calURL, calKey := strings.TrimSpace(os.Getenv("CALENDAR_URL")), strings.TrimSpace(os.Getenv("CALENDAR_API_KEY")); calURL != "" && calKey != "" {
		app.Calendar = &CalendarClient{URL: calURL, APIKey: calKey}
		app.ScopedCalendar = app.Calendar
	}
	// Legacy transports operate on global UID state or credentials. No runtime flag can start them.
	// Scoped multi-account external transports remain off by default until explicitly opted in.
	if os.Getenv("MAIL_SYNC_ENABLED") == "1" {
		dialer := newSafeMailDialer(10 * time.Second)
		app.SyncService = newMailSyncService(db, secrets, realIMAPFetcher{dialer: dialer}, app.Analyzer)
		app.SyncService.durable = true
		app.ConnectionTester = newRealConnectionTester()
		state.set("imap", "enabled")

	}
	if os.Getenv("MAIL_SEND_ENABLED") == "1" {
		dialer := newSafeMailDialer(10 * time.Second)
		router := newAccountSenderRouter(db, secrets, map[string]AccountMailTransport{
			"imap": realSMTPTransport{dialer: dialer},
		})
		app.SendOwnedMail = router.SendOwnedMail
		if app.ConnectionTester == nil {
			app.ConnectionTester = newRealConnectionTester()
		}
		state.set("smtp", "enabled")
	}

	app.startDurableWorkers(ctx)
	srv := &http.Server{Handler: operationalHandler(app, state, cfg), ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout: 30 * time.Second, WriteTimeout: 30 * time.Second, IdleTimeout: 2 * time.Minute, MaxHeaderBytes: 64 << 10, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12}}
	serveErr := make(chan error, 1)
	go func() {
		if os.Getenv("TLS_CERT_FILE") != "" {
			serveErr <- srv.ServeTLS(listener, os.Getenv("TLS_CERT_FILE"), os.Getenv("TLS_KEY_FILE"))
		} else {
			serveErr <- srv.Serve(listener)
		}
	}()
	log.Printf("Core listening on %s", addr)
	select {
	case err = <-serveErr:
	case <-ctx.Done():
	}
	cancel()
	stopServer(srv)
	done := make(chan struct{})
	go func() { app.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		return errors.New("background work did not drain within shutdown deadline")
	}
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

// Сколько письма скачиваем: первые 512 КБ хватает на текст. Вложения на 25 МБ не тянем целиком
const fetchBodyLimit = 512 << 10

var fetchBodyItem = imap.FetchItem(fmt.Sprintf("BODY.PEEK[]<0.%d>", fetchBodyLimit))

// checkMail забирает новые письма (не больше maxPerCheck за раз) и отдаёт их в приёмную.
// more = true — в ящике остались ещё необработанные.
func checkMail(ctx context.Context, cfg Config, intake *Intake, maxPerCheck int) (more bool, err error) {
	c, err := client.DialWithDialerTLS(&net.Dialer{Timeout: 10 * time.Second}, cfg.Addr, nil)
	if err != nil {
		return false, fmt.Errorf("подключение к %s: %w", cfg.Addr, err)
	}
	defer c.Logout()
	c.Timeout = 20 * time.Second

	if err := c.Login(cfg.Email, cfg.Password); err != nil {
		return false, fmt.Errorf("авторизация (проверь .env): %w", err)
	}

	if _, err := c.Select("INBOX", false); err != nil {
		return false, fmt.Errorf("не открылся INBOX: %w", err)
	}

	criteria := imap.NewSearchCriteria()
	criteria.WithoutFlags = []string{imap.SeenFlag}

	uids, err := c.UidSearch(criteria)
	if err != nil {
		return false, fmt.Errorf("поиск писем: %w", err)
	}

	// Отсекаем уже обработанные ДО скачивания
	var fresh []uint32
	for _, uid := range uids {
		if !isProcessed(uid) {
			fresh = append(fresh, uid)
		}
	}

	if len(fresh) == 0 {
		log.Println("📭 Новых писем нет")
		return false, nil
	}

	// Старые — первыми. И не больше maxPerCheck за раз: при бомбере тысяча писем не займёт шлюз на часы,
	// а остаток заберём следующей пачкой
	slices.Sort(fresh)
	if len(fresh) > maxPerCheck {
		log.Printf("🔥 Новых писем: %d — беру первые %d, остальные следующей пачкой", len(fresh), maxPerCheck)
		fresh = fresh[:maxPerCheck]
		more = true
	} else {
		log.Printf("🔥 Новых писем: %d", len(fresh))
	}

	uidset := new(imap.SeqSet)
	uidset.AddNum(fresh...)

	items := []imap.FetchItem{imap.FetchUid, imap.FetchEnvelope, fetchBodyItem}

	messages := make(chan *imap.Message, 10)
	done := make(chan error, 1)

	go func() {
		done <- c.UidFetch(uidset, items, messages)
	}()

	// Сначала забираем всё с сервера, потом думаем — чтобы IMAP не висел, пока Ollama тупит
	var msgs []*imap.Message
	for msg := range messages {
		msgs = append(msgs, msg)
	}

	if err := <-done; err != nil {
		return more, fmt.Errorf("fetch: %w", err)
	}

	for _, msg := range msgs {
		if ctx.Err() != nil {
			return more, ctx.Err()
		}
		if m, ok := toIncoming(msg); ok {
			intake.Handle(m)
		}
	}

	return more, nil
}

// toIncoming достаёт из ответа IMAP отправителя, тему и само письмо
func toIncoming(msg *imap.Message) (incoming, bool) {
	if msg.Uid == 0 || msg.Envelope == nil {
		return incoming{}, false
	}

	m := incoming{UID: msg.Uid, Subject: decodeHeader(msg.Envelope.Subject)}
	if len(msg.Envelope.From) > 0 {
		m.From = msg.Envelope.From[0].Address()
	}

	for _, lit := range msg.Body {
		if lit == nil {
			continue
		}
		b, err := io.ReadAll(lit)
		if err != nil {
			log.Printf("⚠️ Не удалось прочитать тело письма UID %d: %v", msg.Uid, err)
			continue
		}
		m.Raw = b
		break
	}
	return m, true
}

// getenvInt — число из .env; нет или кривое — значение по умолчанию
func getenvInt(key string, def int) int {
	if n, err := strconv.Atoi(os.Getenv(key)); err == nil && n > 0 {
		return n
	}
	return def
}

func getenvDefault(key, defaultValue string) string {
	value := os.Getenv(key)
	if value == "" {
		return defaultValue
	}
	return value
}

func decodeHeader(s string) string {
	decoder := &mime.WordDecoder{}
	decoded, err := decoder.DecodeHeader(s)
	if err != nil {
		return s
	}
	return decoded
}

func truncate(s string, maxRunes int) string {
	runes := []rune(s)
	if len(runes) <= maxRunes {
		return s
	}
	return string(runes[:maxRunes]) + "\n[обрезано]"
}

func decodeBody(r io.Reader, transferEncoding string) ([]byte, error) {
	enc := strings.ToLower(strings.TrimSpace(transferEncoding))

	switch enc {
	case "base64":
		return io.ReadAll(base64.NewDecoder(base64.StdEncoding, r))
	case "quoted-printable":
		return io.ReadAll(quotedprintable.NewReader(r))
	default:
		return io.ReadAll(r)
	}
}

func extractPlainText(raw []byte) string {
	msg, err := mail.ReadMessage(bytes.NewReader(raw))
	if err != nil {
		return string(raw)
	}

	body, err := decodeBody(msg.Body, msg.Header.Get("Content-Transfer-Encoding"))
	if err != nil {
		return ""
	}

	contentType := msg.Header.Get("Content-Type")
	if contentType == "" {
		contentType = "text/plain"
	}

	mediaType, params, err := mime.ParseMediaType(contentType)
	if err != nil {
		return string(body)
	}

	if strings.HasPrefix(mediaType, "multipart/") {
		var plainBuilder strings.Builder
		var htmlBuilder strings.Builder

		reader := multipart.NewReader(bytes.NewReader(body), params["boundary"])

		for {
			part, err := reader.NextPart()
			if err == io.EOF {
				break
			}
			if err != nil {
				break
			}

			partContentType := part.Header.Get("Content-Type")
			partMediaType, _, _ := mime.ParseMediaType(partContentType)

			partBody, err := decodeBody(part, part.Header.Get("Content-Transfer-Encoding"))
			if err != nil {
				continue
			}

			if partMediaType == "text/plain" {
				plainBuilder.Write(partBody)
				plainBuilder.WriteString("\n")
			}

			if partMediaType == "text/html" {
				htmlBuilder.Write(partBody)
				htmlBuilder.WriteString("\n")
			}
		}

		if plainBuilder.Len() > 0 {
			return plainBuilder.String()
		}

		if htmlBuilder.Len() > 0 {
			return stripHTML(htmlBuilder.String())
		}

		return "[Нет текстовой части]"
	}

	if mediaType == "text/plain" {
		return string(body)
	}

	if mediaType == "text/html" {
		return stripHTML(string(body))
	}

	return fmt.Sprintf("[Пока поддерживается только text/plain или text/html. Тип письма: %s]", mediaType)
}

var (
	scriptRegex = regexp.MustCompile(`(?is)<script.*?</script>`)
	styleRegex  = regexp.MustCompile(`(?is)<style.*?</style>`)
	tagRegex    = regexp.MustCompile(`(?is)<[^>]+>`)
	spacesRegex = regexp.MustCompile(`\s+`)
)

func stripHTML(s string) string {
	s = scriptRegex.ReplaceAllString(s, " ")
	s = styleRegex.ReplaceAllString(s, " ")
	s = tagRegex.ReplaceAllString(s, " ")
	s = html.UnescapeString(s)
	s = spacesRegex.ReplaceAllString(s, " ")
	return strings.TrimSpace(s)
}

// newReplySender выбирает способ отправки по MAIL_SENDER из .env
func newReplySender(cfg Config) (ReplySender, error) {
	switch mode := getenvDefault("MAIL_SENDER", "smtp"); mode {
	case "gmail_api":
		sender, err := newGmailAPISender(cfg.Email)
		if err != nil {
			return nil, err
		}
		log.Println("📮 Почту отправляю через Gmail API")
		return sender, nil

	case "smtp":
		log.Println("📮 Почту отправляю через SMTP")
		return Mailer{
			Host:     getenvDefault("SMTP_SERVER", "smtp.gmail.com"),
			Port:     getenvDefault("SMTP_PORT", "587"),
			User:     cfg.Email,
			Password: cfg.Password,
		}, nil

	default:
		return nil, fmt.Errorf("MAIL_SENDER=%q, а надо smtp или gmail_api", mode)
	}
}
