package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

// Telegram-кнопки идут через те же действия, а результат приходит сообщением
func TestBotButtons(t *testing.T) {
	app, _, _, _ := newTestApp(t)

	var tgLog strings.Builder
	var tgLogMu sync.Mutex
	telegramLog := func() string { tgLogMu.Lock(); defer tgLogMu.Unlock(); return tgLog.String() }
	tg := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		method := r.URL.Path[strings.LastIndex(r.URL.Path, "/")+1:]
		tgLogMu.Lock()
		tgLog.WriteString(method + " " + string(b) + "\n")
		tgLogMu.Unlock()
		io.WriteString(w, `{"ok":true,"result":true}`)
	}))
	defer tg.Close()
	previous := tgHTTP
	t.Cleanup(func() { tgHTTP = previous })
	tgHTTP = &http.Client{Transport: redirectTransport(tg.URL)}

	bot := &Bot{Token: "T", ChatID: "42", App: app}
	app.Notify = bot

	press := func(data string, chat int64) {
		cb := &tgCallback{ID: "cb", Data: data}
		cb.Message = &struct {
			MessageID int64  `json:"message_id"`
			Text      string `json:"text"`
			Chat      struct {
				ID   int64  `json:"id"`
				Type string `json:"type"`
			} `json:"chat"`
		}{MessageID: 7, Text: "📩 Письмо"}
		cb.Message.Chat.Type = "private"
		cb.Message.Chat.ID = chat
		bot.handleCallback(cb)
	}

	press("confirm:1", 666)
	if !strings.Contains(telegramLog(), "Нет доступа") || status(1) != "pending" {
		t.Fatal("чужой чат:", telegramLog())
	}

	press("confirm:1", 42)
	app.Wait()
	log := telegramLog()
	for _, want := range []string{"Пишу черновик", "editMessageText", "Черновик ответа", "черновик №1", "send:1", "redraft:1"} {
		if !strings.Contains(log, want) {
			t.Fatalf("нет %q в:\n%s", want, log)
		}
	}

	press("confirm:1", 42) // повторное нажатие
	if !strings.Contains(telegramLog(), "Уже обработано: draft_ready") {
		t.Fatal("повтор:", telegramLog())
	}

	press("show:1", 42)
	if !strings.Contains(telegramLog(), "го в парк") {
		t.Fatal("показать письмо:", telegramLog())
	}

	press("send:1", 42)
	app.Wait()
	if !strings.Contains(telegramLog(), "Ответ на «Парк» отправлен") || status(1) != "sent" {
		t.Fatal("отправка через кнопку:", telegramLog())
	}
}

type redirectTransport string

func (u redirectTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	nr, _ := http.NewRequest(req.Method, string(u)+req.URL.Path, req.Body)
	nr.Header = req.Header
	return http.DefaultTransport.RoundTrip(nr)
}
