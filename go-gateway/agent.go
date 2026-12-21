package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

// Модель на CPU думает до минуты, а граф может сделать до 3 попыток — даём с запасом
var agentHTTP = &http.Client{
	Timeout: 5 * time.Minute,
	CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

type draftRequest struct {
	UID             int64  `json:"uid"`
	Sender          string `json:"sender"`
	Subject         string `json:"subject"`
	Body            string `json:"body"`
	Timezone        string `json:"timezone,omitempty"`
	Language        string `json:"language,omitempty"`
	ReferenceTime   string `json:"reference_time,omitempty"`
	ReplyTone       string `json:"reply_tone,omitempty"`
	ExtractMeetings *bool  `json:"extract_meetings,omitempty"`
}

func applyOwnerSignature(draft, signature string) string {
	draft = strings.TrimSpace(draft)
	sig := strings.TrimSpace(signature)
	if sig == "" || draft == "" || strings.HasSuffix(draft, sig) {
		return draft
	}
	combined := draft + "\n\n" + sig
	if utf8.RuneCountInString(combined) > 5000 {
		return draft
	}
	return combined
}

type draftResponse struct {
	UID          int64         `json:"uid"`
	Draft        string        `json:"draft"`
	Attempts     int           `json:"attempts"`
	Problems     string        `json:"problems"`
	Meeting      *draftMeeting `json:"meeting"`       // nil — встречи в письме нет
	CalendarNote string        `json:"calendar_note"` // что агент узнал из календаря
}

// draftMeeting — встреча, которую агент нашёл в письме. Время — «2026-10-28 13:59» по поясу владельца.
type draftMeeting struct {
	Title string `json:"title"`
	Start string `json:"start"`
	End   string `json:"end"`
}

// requestDraft просит Python-агента (LangGraph) написать черновик ответа.
// apiKey — общий секрет AGENT_API_KEY: без него агент не отвечает никому, кроме шлюза.
func requestDraft(agentURL, apiKey string, e StoredEmail) (draftResponse, error) {
	return requestAgentDraft(context.Background(), agentURL, apiKey, "/draft", draftRequest{UID: int64(e.UID), Sender: e.From, Subject: e.Subject, Body: e.Body})
}

func requestScopedDraft(agentURL, apiKey string, message scopedMessage, settings userSettings) (draftResponse, error) {
	return requestScopedDraftCtx(context.Background(), agentURL, apiKey, message, settings)
}

func requestScopedDraftCtx(ctx context.Context, agentURL, apiKey string, message scopedMessage, settings userSettings) (draftResponse, error) {
	tz := settings.Timezone
	if tz == "" {
		tz = "Europe/Moscow"
	}
	loc, err := time.LoadLocation(tz)
	if err != nil {
		loc = time.UTC
		tz = "UTC"
	}
	lang := settings.Language
	if lang == "" {
		lang = "ru"
	}
	extractMeetings := settings.Automation.ExtractMeetings
	return requestAgentDraft(ctx, agentURL, apiKey, "/draft/scoped", draftRequest{
		UID:             message.ID,
		Sender:          message.From,
		Subject:         message.Subject,
		Body:            message.Body,
		Timezone:        tz,
		Language:        lang,
		ReferenceTime:   time.Now().In(loc).Format(time.RFC3339),
		ReplyTone:       settings.AI.ReplyTone,
		ExtractMeetings: &extractMeetings,
	})
}

func requestAgentDraft(ctx context.Context, agentURL, apiKey, path string, input draftRequest) (draftResponse, error) {
	body, err := json.Marshal(input)
	if err != nil {
		return draftResponse{}, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, agentURL+path, bytes.NewReader(body))
	if err != nil {
		return draftResponse{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

	resp, err := agentHTTP.Do(req)
	if err != nil {
		return draftResponse{}, fmt.Errorf("агент недоступен (запущен uvicorn?): %w", err)
	}
	defer resp.Body.Close()

	if resp.StatusCode == http.StatusUnauthorized {
		return draftResponse{}, fmt.Errorf("агент не пустил: AGENT_API_KEY в go-gateway/.env и agent/.env должны совпадать")
	}
	if resp.StatusCode != http.StatusOK {
		return draftResponse{}, fmt.Errorf("агент вернул HTTP %d", resp.StatusCode)
	}

	var out draftResponse
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		return draftResponse{}, fmt.Errorf("кривой ответ агента: %w", err)
	}

	return out, nil
}
