package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestLocalOwnerPolicy(t *testing.T) {
	previous := ownerLogin
	ownerLogin = "daniyal"
	t.Cleanup(func() { ownerLogin = previous })
	srv := newTestAPI(t)
	if err := createUser("second-person", "test-second-password"); err != nil {
		t.Fatal(err)
	}
	var userID int64
	if err := db.QueryRow("SELECT id FROM users WHERE login = ?", "second-person").Scan(&userID); err != nil {
		t.Fatal(err)
	}
	token, _, err := newSession(userID)
	if err != nil {
		t.Fatal(err)
	}
	if code, _, _ := call(t, srv, "GET", "/api/emails", token, ""); code != http.StatusUnauthorized {
		t.Fatalf("legacy session accepted: %d", code)
	}
	if code, _ := login(t, srv, "second-person", "test-second-password"); code != http.StatusUnauthorized {
		t.Fatalf("second user accepted: %d", code)
	}
	if code, _ := login(t, srv, "daniyal", "correct-horse-1"); code != http.StatusOK {
		t.Fatalf("owner not accepted: %d", code)
	}
}

func TestLocalBoundary(t *testing.T) {
	t.Setenv("AGENT_API_KEY", "test-key")
	t.Setenv("SECRETARY_CONTAINER", "")
	previous := ownerLogin
	ownerLogin = "local-owner"
	t.Cleanup(func() { ownerLogin = previous })
	cfg := Config{Interval: 1}
	if validateServiceConfig(cfg, "0.0.0.0:8080") == nil {
		t.Fatal("nonlocal bind accepted")
	}
	if err := validateServiceConfig(cfg, "127.0.0.1:8080"); err != nil {
		t.Fatal(err)
	}
	handler := operationalHandler(&App{}, nil, cfg)
	req := httptest.NewRequest("GET", "http://remote.example/livez", nil)
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, req)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("remote Host got %d", recorder.Code)
	}
}

func TestTelegramGroupRejected(t *testing.T) {
	bot := Bot{ChatID: "42"}
	message := &tgMessage{Text: "/pending"}
	message.Chat.ID = 42
	message.Chat.Type = "group"
	// A nil App also ensures dispatch cannot enter the command handlers.
	bot.handleCommand(message)
}
