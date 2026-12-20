package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

const (
	calendarScopeRead   = "calendar:read"
	calendarScopeWrite  = "calendar:write"
	calendarScopeDelete = "calendar:delete"
)

// CalendarClient communicates with calendar-mcp using signed per-request inter-service
// HMAC-SHA256 assertions carrying trusted owner_id, least-privilege scopes, timezone,
// language, and replay-resistant nonces. Mail secrets are never sent to calendar-mcp.
type CalendarClient struct {
	URL        string
	APIKey     string
	HTTPClient *http.Client
}

type calendarCaller struct {
	OwnerID    int64
	SessionRef string
	Timezone   string
	Language   string
}

type calendarServiceClaims struct {
	Version    int      `json:"v"`
	Issuer     string   `json:"iss"`
	OwnerID    int64    `json:"sub"`
	Scopes     []string `json:"scopes"`
	IssuedAt   int64    `json:"iat"`
	ExpiresAt  int64    `json:"exp"`
	Nonce      string   `json:"jti"`
	SessionRef string   `json:"sid,omitempty"`
	Timezone   string   `json:"tz,omitempty"`
	Language   string   `json:"lang,omitempty"`
	Method     string   `json:"method"`
	Path       string   `json:"path"`
	BodySHA256 string   `json:"body_sha256"`
}

type calendarEvent struct {
	ID           string `json:"id"`
	Title        string `json:"title"`
	Start        string `json:"start"`
	End          string `json:"end"`
	StartRFC3339 string `json:"start_rfc3339,omitempty"`
	EndRFC3339   string `json:"end_rfc3339,omitempty"`
	Timezone     string `json:"timezone,omitempty"`
	Weekday      string `json:"weekday"`
	Description  string `json:"description,omitempty"`
	Free         bool   `json:"free,omitempty"`
	ExternalID   string `json:"external_id,omitempty"`
	Source       string `json:"source,omitempty"`
	SourceRef    string `json:"source_ref,omitempty"`
	Revision     int64  `json:"revision,omitempty"`
}

type calendarSlot struct {
	Start        string `json:"start"`
	End          string `json:"end"`
	StartRFC3339 string `json:"start_rfc3339,omitempty"`
	EndRFC3339   string `json:"end_rfc3339,omitempty"`
}

type createdEvent struct {
	Event     calendarEvent   `json:"event"`
	Conflicts []calendarEvent `json:"conflicts"`
}

type calendarFreeSlotsResult struct {
	Date     string         `json:"date"`
	Weekday  string         `json:"weekday"`
	Timezone string         `json:"timezone"`
	Slots    []calendarSlot `json:"slots"`
}

type calendarConflictsResult struct {
	HasConflicts bool            `json:"has_conflicts"`
	Conflicts    []calendarEvent `json:"conflicts"`
}

type calendarListResult struct {
	Timezone string          `json:"timezone"`
	Events   []calendarEvent `json:"events"`
}

type calendarCreateParams struct {
	Title            string
	Start            string
	End              string
	DurationMinutes  int
	Description      string
	Free             bool
	ExternalID       string
	Source           string
	SourceRef        string
	Timezone         string
	IdempotencyKey   string
	RejectOnConflict bool
}

type calendarUpdateParams struct {
	Title            *string
	Start            *string
	End              *string
	Description      *string
	Free             *bool
	Timezone         *string
	ExpectedRevision *int64
	RejectOnConflict bool
}

// ScopedCalendarService abstracts CalendarClient so Core API can be tested with
// real calendar-mcp HTTP servers as well as synthetic fault-injecting transports.
type ScopedCalendarService interface {
	ListScopedEvents(ctx context.Context, caller calendarCaller, from, to, timezone string) (calendarListResult, error)
	GetScopedEvent(ctx context.Context, caller calendarCaller, id, timezone string) (calendarEvent, error)
	SearchScopedEvents(ctx context.Context, caller calendarCaller, query, from, to, timezone string) (calendarListResult, error)
	CheckScopedConflicts(ctx context.Context, caller calendarCaller, start, end string, durationMin int, excludeID, timezone string) (calendarConflictsResult, error)
	FindScopedFreeSlots(ctx context.Context, caller calendarCaller, date string, durationMin int, workStart, workEnd *int, timezone string) (calendarFreeSlotsResult, error)
	CreateScopedEvent(ctx context.Context, caller calendarCaller, p calendarCreateParams) (createdEvent, error)
	UpdateScopedEvent(ctx context.Context, caller calendarCaller, id string, p calendarUpdateParams) (createdEvent, error)
	DeleteScopedEvent(ctx context.Context, caller calendarCaller, id string) error
}

// CalendarToolError captures structured error codes returned by calendar-mcp.
type CalendarToolError struct {
	Code      string          `json:"code"`
	Message   string          `json:"message"`
	Conflicts []calendarEvent `json:"conflicts,omitempty"`
	Uncertain bool            `json:"-"`
}

func (e CalendarToolError) Error() string {
	if e.Message != "" {
		return e.Message
	}
	return e.Code
}

var (
	errCalendarUnavailable = errors.New("календарь временно недоступен")
	errCalendarAuthFailed  = errors.New("ошибка межсервисной авторизации календаря")
)

type signedCalendarTransport struct {
	base       http.RoundTripper
	apiKey     string
	caller     calendarCaller
	scopes     []string
	lastStatus *atomic.Int32
}

func (t signedCalendarTransport) RoundTrip(r *http.Request) (*http.Response, error) {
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
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	now := time.Now().Unix()
	path := r.URL.Path
	if path == "" {
		path = "/"
	}
	claims := calendarServiceClaims{
		Version:    1,
		Issuer:     "core",
		OwnerID:    t.caller.OwnerID,
		Scopes:     t.scopes,
		IssuedAt:   now,
		ExpiresAt:  now + 60,
		Nonce:      hex.EncodeToString(nonce),
		SessionRef: t.caller.SessionRef,
		Timezone:   t.caller.Timezone,
		Language:   t.caller.Language,
		Method:     r.Method,
		Path:       path,
		BodySHA256: hex.EncodeToString(sum[:]),
	}
	raw, err := json.Marshal(claims)
	if err != nil {
		return nil, err
	}
	payload := base64.RawURLEncoding.EncodeToString(raw)
	mac := hmac.New(sha256.New, []byte(t.apiKey))
	mac.Write([]byte("aisec-calendar-v1:"))
	mac.Write([]byte(payload))
	r.Header.Set("Authorization", "AISec-Service-V1 "+payload+"."+hex.EncodeToString(mac.Sum(nil)))

	rt := t.base
	if rt == nil {
		rt = http.DefaultTransport
	}
	resp, err := rt.RoundTrip(r)
	if resp != nil && t.lastStatus != nil {
		t.lastStatus.Store(int32(resp.StatusCode))
	}
	return resp, err
}

func (c *CalendarClient) callScopedTool(ctx context.Context, caller calendarCaller, scopes []string, name string, args map[string]any, out any, isWrite bool) error {
	if c == nil || strings.TrimSpace(c.URL) == "" || strings.TrimSpace(c.APIKey) == "" {
		return ErrNotConfigured{"сервис календаря"}
	}
	if caller.OwnerID <= 0 {
		return CalendarToolError{Code: "unauthorized", Message: "не определён владелец сессии"}
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	var baseRT http.RoundTripper
	if c.HTTPClient != nil {
		baseRT = c.HTTPClient.Transport
	}
	var lastStatus atomic.Int32
	httpClient := &http.Client{
		Transport: signedCalendarTransport{
			base:       baseRT,
			apiKey:     c.APIKey,
			caller:     caller,
			scopes:     scopes,
			lastStatus: &lastStatus,
		},
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}

	client := mcp.NewClient(&mcp.Implementation{Name: "go-gateway", Version: "v0.3.4"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint:   c.URL,
		HTTPClient: httpClient,
		MaxRetries: -1,
	}, nil)
	if err != nil {
		if st := lastStatus.Load(); st == http.StatusUnauthorized || st == http.StatusForbidden {
			return errCalendarAuthFailed
		}
		return fmt.Errorf("%w", errCalendarUnavailable)
	}
	defer session.Close()

	lastStatus.Store(0)
	res, err := session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		st := lastStatus.Load()
		if st == http.StatusUnauthorized || st == http.StatusForbidden {
			return errCalendarAuthFailed
		}
		// Once the MCP session is connected and a write call is in flight, any transport drop
		// (EOF, connection reset, forcibly closed, broken pipe, timeout, cancellation) or 5xx
		// other than pre-execution 503 leaves the calendar write outcome uncertain.
		if isWrite && (st == 0 || (st >= 500 && st != http.StatusServiceUnavailable) ||
			errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled)) {
			return CalendarToolError{Code: "calendar_outcome_unknown", Message: "исход операции календаря неизвестен", Uncertain: true}
		}
		return fmt.Errorf("%w", errCalendarUnavailable)
	}

	text := ""
	if len(res.Content) > 0 {
		if tc, ok := res.Content[0].(*mcp.TextContent); ok {
			text = tc.Text
		}
	}
	if res.IsError {
		var toolErr CalendarToolError
		if json.Unmarshal([]byte(text), &toolErr) == nil && toolErr.Code != "" {
			return toolErr
		}
		return CalendarToolError{Code: "calendar_error", Message: "ошибка сервиса календаря"}
	}

	if out != nil {
		if err := json.Unmarshal([]byte(text), out); err != nil {
			return CalendarToolError{Code: "calendar_bad_response", Message: "некорректный ответ сервиса календаря"}
		}
	}
	return nil
}

func (c *CalendarClient) ListScopedEvents(ctx context.Context, caller calendarCaller, from, to, timezone string) (calendarListResult, error) {
	args := map[string]any{"from": from, "to": to}
	if timezone != "" {
		args["timezone"] = timezone
	}
	var out calendarListResult
	err := c.callScopedTool(ctx, caller, []string{calendarScopeRead}, "list_events", args, &out, false)
	if out.Events == nil {
		out.Events = []calendarEvent{}
	}
	return out, err
}

func (c *CalendarClient) GetScopedEvent(ctx context.Context, caller calendarCaller, id, timezone string) (calendarEvent, error) {
	args := map[string]any{"id": id}
	if timezone != "" {
		args["timezone"] = timezone
	}
	var out struct {
		Event calendarEvent `json:"event"`
	}
	err := c.callScopedTool(ctx, caller, []string{calendarScopeRead}, "get_event", args, &out, false)
	return out.Event, err
}

func (c *CalendarClient) SearchScopedEvents(ctx context.Context, caller calendarCaller, query, from, to, timezone string) (calendarListResult, error) {
	args := map[string]any{"q": query}
	if from != "" {
		args["from"] = from
	}
	if to != "" {
		args["to"] = to
	}
	if timezone != "" {
		args["timezone"] = timezone
	}
	var out calendarListResult
	err := c.callScopedTool(ctx, caller, []string{calendarScopeRead}, "search_events", args, &out, false)
	if out.Events == nil {
		out.Events = []calendarEvent{}
	}
	return out, err
}

func (c *CalendarClient) CheckScopedConflicts(ctx context.Context, caller calendarCaller, start, end string, durationMin int, excludeID, timezone string) (calendarConflictsResult, error) {
	args := map[string]any{"start": start}
	if end != "" {
		args["end"] = end
	}
	if durationMin > 0 {
		args["duration_minutes"] = durationMin
	}
	if excludeID != "" {
		args["exclude_event_id"] = excludeID
	}
	if timezone != "" {
		args["timezone"] = timezone
	}
	var out calendarConflictsResult
	err := c.callScopedTool(ctx, caller, []string{calendarScopeRead}, "check_conflicts", args, &out, false)
	if out.Conflicts == nil {
		out.Conflicts = []calendarEvent{}
	}
	return out, err
}

func (c *CalendarClient) FindScopedFreeSlots(ctx context.Context, caller calendarCaller, date string, durationMin int, workStart, workEnd *int, timezone string) (calendarFreeSlotsResult, error) {
	args := map[string]any{"date": date}
	if durationMin > 0 {
		args["duration_minutes"] = durationMin
	}
	if workStart != nil {
		args["work_start_hour"] = *workStart
	}
	if workEnd != nil {
		args["work_end_hour"] = *workEnd
	}
	if timezone != "" {
		args["timezone"] = timezone
	}
	var out calendarFreeSlotsResult
	err := c.callScopedTool(ctx, caller, []string{calendarScopeRead}, "find_free_slots", args, &out, false)
	if out.Slots == nil {
		out.Slots = []calendarSlot{}
	}
	return out, err
}

func (c *CalendarClient) CreateScopedEvent(ctx context.Context, caller calendarCaller, p calendarCreateParams) (createdEvent, error) {
	args := map[string]any{
		"title":              p.Title,
		"start":              p.Start,
		"reject_on_conflict": p.RejectOnConflict,
	}
	if p.End != "" {
		args["end"] = p.End
	}
	if p.DurationMinutes > 0 {
		args["duration_minutes"] = p.DurationMinutes
	}
	if p.Description != "" {
		args["description"] = p.Description
	}
	if p.Free {
		args["free"] = true
	}
	if p.ExternalID != "" {
		args["external_id"] = p.ExternalID
	}
	if p.Source != "" {
		args["source"] = p.Source
	}
	if p.SourceRef != "" {
		args["source_ref"] = p.SourceRef
	}
	if p.Timezone != "" {
		args["timezone"] = p.Timezone
	}
	if p.IdempotencyKey != "" {
		args["idempotency_key"] = p.IdempotencyKey
	}
	var out createdEvent
	err := c.callScopedTool(ctx, caller, []string{calendarScopeWrite}, "create_event", args, &out, true)
	if out.Conflicts == nil {
		out.Conflicts = []calendarEvent{}
	}
	return out, err
}

func (c *CalendarClient) UpdateScopedEvent(ctx context.Context, caller calendarCaller, id string, p calendarUpdateParams) (createdEvent, error) {
	args := map[string]any{
		"id":                 id,
		"reject_on_conflict": p.RejectOnConflict,
	}
	if p.Title != nil {
		args["title"] = *p.Title
	}
	if p.Start != nil {
		args["start"] = *p.Start
	}
	if p.End != nil {
		args["end"] = *p.End
	}
	if p.Description != nil {
		args["description"] = *p.Description
	}
	if p.Free != nil {
		args["free"] = *p.Free
	}
	if p.Timezone != nil {
		args["timezone"] = *p.Timezone
	}
	if p.ExpectedRevision != nil {
		args["expected_revision"] = *p.ExpectedRevision
	}
	var out createdEvent
	err := c.callScopedTool(ctx, caller, []string{calendarScopeWrite}, "update_event", args, &out, true)
	if out.Conflicts == nil {
		out.Conflicts = []calendarEvent{}
	}
	return out, err
}

func (c *CalendarClient) DeleteScopedEvent(ctx context.Context, caller calendarCaller, id string) error {
	var out struct {
		Deleted bool `json:"deleted"`
	}
	return c.callScopedTool(ctx, caller, []string{calendarScopeDelete}, "delete_event", map[string]any{"id": id}, &out, true)
}

// bearerTransport is kept solely for legacy unit test compatibility (actions_test.go);
// all real HTTP routes use ScopedCalendarService with signed AISec-Service-V1 assertions.
type bearerTransport struct{ key string }

func (b bearerTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("Authorization", "Bearer "+b.key)
	return http.DefaultTransport.RoundTrip(r)
}

func (c *CalendarClient) callLegacyTool(ctx context.Context, name string, args map[string]any, out any) error {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	client := mcp.NewClient(&mcp.Implementation{Name: "go-gateway", Version: "v0.1.0"}, nil)
	session, err := client.Connect(ctx, &mcp.StreamableClientTransport{
		Endpoint:   c.URL,
		HTTPClient: &http.Client{Transport: bearerTransport{c.APIKey}},
		MaxRetries: -1,
	}, nil)
	if err != nil {
		return fmt.Errorf("календарь недоступен (запущен calendar-mcp?): %w", err)
	}
	defer session.Close()
	res, err := session.CallTool(ctx, &mcp.CallToolParams{Name: name, Arguments: args})
	if err != nil {
		return err
	}
	text := ""
	if len(res.Content) > 0 {
		if tc, ok := res.Content[0].(*mcp.TextContent); ok {
			text = tc.Text
		}
	}
	if res.IsError {
		return fmt.Errorf("календарь: %s", text)
	}
	if err := json.Unmarshal([]byte(text), out); err != nil {
		return fmt.Errorf("кривой ответ календаря: %w", err)
	}
	return nil
}

// Legacy compatibility methods kept only for legacy unit tests; legacy HTTP routes are never wired.
func (c *CalendarClient) CreateEvent(ctx context.Context, title, start, end, description string) (createdEvent, error) {
	var out createdEvent
	err := c.callLegacyTool(ctx, "create_event", map[string]any{
		"title":       title,
		"start":       start,
		"end":         end,
		"description": description,
	}, &out)
	return out, err
}

func (c *CalendarClient) ListEvents(ctx context.Context, from, to string) ([]calendarEvent, error) {
	var out struct {
		Events []calendarEvent `json:"events"`
	}
	err := c.callLegacyTool(ctx, "list_events", map[string]any{"from": from, "to": to}, &out)
	return out.Events, err
}
