// calendar-mcp — микросервис календаря. Отдаёт агенту инструменты по протоколу MCP (Streamable HTTP).
package main

import (
	"context"
	"crypto/subtle"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
	_ "time/tzdata" // база часовых поясов внутри бинарника — на Windows своей у Go может не быть

	"github.com/joho/godotenv"
	"github.com/modelcontextprotocol/go-sdk/mcp"
)

func main() {
	if len(os.Args) > 1 && os.Args[1] == "migrate-db" {
		if len(os.Args) != 3 {
			log.Fatal("usage: migrate-db <existing SQLite file>")
		}
		if err := migrateCalendarCopy(os.Args[2]); err != nil {
			log.Fatal(err)
		}
		return
	}
	// Разовая команда: go run . google-auth — вход в Google и сохранение google_token.json
	if len(os.Args) > 1 && os.Args[1] == "google-auth" {
		if err := runGoogleAuth(); err != nil {
			log.Fatalf("❌ %v", err)
		}
		return
	}
	if os.Getenv("SECRETARY_MANAGED") != "1" {
		if err := godotenv.Load(); err != nil && !errors.Is(err, os.ErrNotExist) {
			log.Fatal("invalid local .env")
		}
	} // .env необязателен — можно задать переменные окружения напрямую

	addr := getenvDefault("CALENDAR_ADDR", "127.0.0.1:8095")
	host, _, err := net.SplitHostPort(addr)
	if err != nil || (host != "127.0.0.1" && host != "::1" && !(host == "0.0.0.0" && os.Getenv("SECRETARY_CONTAINER") == "1")) {
		log.Fatal("CALENDAR_ADDR must bind to loopback outside the Compose network")
	}
	apiKey := os.Getenv("CALENDAR_API_KEY")
	if strings.TrimSpace(apiKey) == "" {
		log.Fatal("❌ Задай CALENDAR_API_KEY в .env — без ключа календарь не запускаю")
	}

	loc, err := time.LoadLocation(getenvDefault("CALENDAR_TZ", "Europe/Moscow"))
	if err != nil {
		log.Fatalf("❌ Кривой CALENDAR_TZ: %v", err)
	}

	cal, err := newCalendar(loc)
	if err != nil {
		log.Fatalf("❌ Календарь не поднялся: %v", err)
	}

	if local, ok := cal.(*SQLiteCalendar); ok {
		defer local.Close()
	}
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	watchStopFile(ctx, cancel)
	server := newMCPServer(cal, loc)
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, nil)

	log.Printf("📅 Календарь (MCP) слушает http://%s/mcp, часовой пояс %s", addr, loc)

	mux := http.NewServeMux()
	mux.HandleFunc("GET /livez", func(w http.ResponseWriter, r *http.Request) { w.Write([]byte("ok")) })
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		if local, ok := cal.(*SQLiteCalendar); ok {
			ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
			defer cancel()
			var value int
			if local.db.QueryRowContext(ctx, "SELECT 1 FROM sqlite_schema LIMIT 1").Scan(&value) != nil {
				http.Error(w, "unavailable", http.StatusServiceUnavailable)
				return
			}
		}
		w.Write([]byte("ok"))
	})
	mux.Handle("/mcp", requireAPIKey(apiKey, handler))
	srv := &http.Server{
		Addr:    addr,
		Handler: mux,
		// Таймауты — чтобы медленный или зависший клиент не держал соединения вечно.
		// WriteTimeout не ставим: MCP может держать поток ответа открытым
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    64 << 10,
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		<-ctx.Done()
		deadline, release := context.WithTimeout(context.Background(), 10*time.Second)
		defer release()
		if srv.Shutdown(deadline) != nil {
			_ = srv.Close()
		}
	}()
	err = srv.ListenAndServe()
	cancel()
	<-done
	if err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatal(err)
	}
}

// newCalendar выбирает реализацию по CALENDAR_BACKEND из .env — это единственное место, которое про неё знает
func newCalendar(loc *time.Location) (Calendar, error) {
	switch backend := getenvDefault("CALENDAR_BACKEND", "sqlite"); backend {
	case "google":
		log.Println("📅 Календарь: Google Calendar")
		return newGoogleCalendar(getenvDefault("CALENDAR_GOOGLE_ID", "primary"), loc)
	case "sqlite":
		log.Println("📅 Календарь: локальный SQLite")
		return NewSQLiteCalendar(getenvDefault("CALENDAR_DB", "calendar.db"), loc)
	default:
		return nil, fmt.Errorf("CALENDAR_BACKEND=%q, а надо sqlite или google", backend)
	}
}

// requireAPIKey пускает только запросы с заголовком Authorization: Bearer <CALENDAR_API_KEY>
func requireAPIKey(apiKey string, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if subtle.ConstantTimeCompare([]byte(got), []byte(apiKey)) != 1 {
			http.Error(w, "нужен заголовок Authorization: Bearer <CALENDAR_API_KEY>", http.StatusUnauthorized)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func getenvDefault(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}
