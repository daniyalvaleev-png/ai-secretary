package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

type signedTransport struct {
	key        string
	issuer     string
	ownerID    int64
	scopes     []string
	timezone   string
	language   string
	sessionRef string
	now        func() time.Time
}

func (s signedTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	var bodyBytes []byte
	if r.Body != nil {
		var err error
		bodyBytes, err = io.ReadAll(r.Body)
		if err != nil {
			return nil, err
		}
		r.Body = io.NopCloser(bytes.NewReader(bodyBytes))
	}
	sum := sha256.Sum256(bodyBytes)
	nonceRaw := make([]byte, 16)
	_, _ = rand.Read(nonceRaw)
	nowFn := s.now
	if nowFn == nil {
		nowFn = time.Now
	}
	now := nowFn().Unix()
	issuer := s.issuer
	if issuer == "" {
		issuer = "core"
	}
	header, err := signServiceClaims(s.key, ServiceClaims{
		Version:    serviceTokenVersion,
		Issuer:     issuer,
		OwnerID:    s.ownerID,
		Scopes:     s.scopes,
		IssuedAt:   now,
		ExpiresAt:  now + 60,
		Nonce:      hex.EncodeToString(nonceRaw),
		SessionRef: s.sessionRef,
		Timezone:   s.timezone,
		Language:   s.language,
		Method:     r.Method,
		Path:       canonicalRequestPath(r.URL.Path),
		BodySHA256: hex.EncodeToString(sum[:]),
	})
	if err != nil {
		return nil, err
	}
	r.Header.Set("Authorization", header)
	return http.DefaultTransport.RoundTrip(r)
}

// Полный цикл, как у Core: HTTP-сервер с подписанной межсервисной авторизацией → MCP-клиент → вызовы инструментов
func TestMCPOverHTTP(t *testing.T) {
	cal, loc := newTestCalendar(t)
	testMCPOverHTTP(t, cal, cal.NonceStore(), loc)
}

// Те же инструменты поверх Google: tools.go ничего не знает о том, какой календарь внутри
func TestMCPOverGoogle(t *testing.T) {
	cal, _ := newFakeGoogle(t)
	testMCPOverHTTP(t, &singleOwnerAdapter{cal: cal, ownerID: 1}, NewMemoryNonceStore(), cal.Loc)
}

func testMCPOverHTTP(t *testing.T, cal ScopedCalendar, nonces NonceStore, loc *time.Location) {
	ctx := context.Background()

	server := newMCPServer(cal, loc)
	handler := mcp.NewStreamableHTTPHandler(func(*http.Request) *mcp.Server { return server }, nil)
	auth := &ServiceAuthenticator{
		CoreKey:    "secret",
		DefaultLoc: loc,
		Nonces:     nonces,
	}
	srv := httptest.NewServer(auth.Middleware(handler))
	defer srv.Close()

	// Без подписи или со статическим Bearer — 401
	resp, _ := http.Post(srv.URL, "application/json", strings.NewReader(`{}`))
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatal("без ключа ожидали 401, получили", resp.StatusCode)
	}
	req, _ := http.NewRequest(http.MethodPost, srv.URL, strings.NewReader(`{}`))
	req.Header.Set("Authorization", "Bearer secret")
	resp, _ = http.DefaultClient.Do(req)
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatal("статический Bearer должен отклоняться с 401, получили", resp.StatusCode)
	}

	client := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "v0"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint: srv.URL,
		HTTPClient: &http.Client{Transport: signedTransport{
			key:      "secret",
			ownerID:  1,
			scopes:   []string{ScopeCalendarRead, ScopeCalendarWrite, ScopeCalendarDelete},
			timezone: loc.String(),
			language: "ru",
		}},
	}, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer session.Close()

	list, err := session.ListTools(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tool := range list.Tools {
		names = append(names, tool.Name)
	}
	t.Log("инструменты:", names)
	if len(names) != 9 {
		t.Fatalf("ожидали 9 инструментов, получили %d: %v", len(names), names)
	}

	call := func(name string, args map[string]any) (map[string]any, bool) {
		t.Helper()
		res, err := session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
		if err != nil {
			t.Fatal(name, err)
		}
		text := res.Content[0].(*mcp.TextContent).Text
		var out map[string]any
		_ = json.Unmarshal([]byte(text), &out)
		t.Logf("%s(%v) → isError=%v %s", name, args, res.IsError, text)
		return out, res.IsError
	}

	now, _ := call("now", nil)
	if !strings.Contains(now["tomorrow"].(string), "(") {
		t.Fatal(now)
	}

	created, isErr := call("create_event", map[string]any{"title": "Встреча с Васей в парке", "start": "2026-10-28 13:59", "description": "у вокзала"})
	if isErr {
		t.Fatal("create_event упал")
	}
	ev := created["event"].(map[string]any)
	if ev["end"] != "2026-10-28 14:59" || ev["weekday"] != "среда" {
		t.Fatal("по умолчанию час, 28.10.2026 — среда:", ev)
	}

	conflict, _ := call("create_event", map[string]any{"title": "Созвон", "start": "2026-10-28T14:30", "end": "2026-10-28 15:00"})
	if len(conflict["conflicts"].([]any)) != 1 {
		t.Fatal("ожидали конфликт с парком")
	}

	slots, _ := call("find_free_slots", map[string]any{"date": "2026-10-28", "duration_minutes": 60})
	if len(slots["slots"].([]any)) != 2 {
		t.Fatal("ожидали окна до и после встречи:", slots)
	}

	events, _ := call("list_events", map[string]any{"from": "2026-10-28", "to": "2026-10-28"})
	if len(events["events"].([]any)) != 2 {
		t.Fatal("to-датой должен включаться весь день:", events)
	}

	// Ошибки валидации должны возвращаться как isError, а не ронять сервер
	if _, isErr := call("create_event", map[string]any{"title": "x", "start": "послезавтра в 2"}); !isErr {
		t.Fatal("кривое время должно быть isError")
	}
	if _, isErr := call("create_event", map[string]any{"title": "x", "start": "2026-10-28"}); !isErr {
		t.Fatal("дата без времени должна быть isError")
	}
	if _, isErr := call("delete_event", map[string]any{"id": "nope"}); !isErr {
		t.Fatal("удаление несуществующего должно быть isError")
	}
	if _, isErr := call("delete_event", map[string]any{"id": ev["id"]}); isErr {
		t.Fatal("удаление существующего упало")
	}
}
