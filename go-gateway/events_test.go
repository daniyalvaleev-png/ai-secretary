package main

import (
	"context"
	"testing"
	"time"
)

func TestEventHubWait(t *testing.T) {
	h := NewEventHub(3)
	ctx := context.Background()

	// Пусто — ждём до таймаута и получаем ничего
	start := time.Now()
	if evs, last := h.Wait(ctx, 0, 50*time.Millisecond); len(evs) != 0 || last != 0 {
		t.Fatal("пустая лента:", evs, last)
	}
	if time.Since(start) < 40*time.Millisecond {
		t.Fatal("должен был подождать")
	}

	// Событие посреди ожидания будит сразу, а не через таймаут
	go func() {
		time.Sleep(20 * time.Millisecond)
		h.Publish(Event{Type: "new_email", UID: 7})
	}()
	start = time.Now()
	evs, last := h.Wait(ctx, 0, 5*time.Second)
	if len(evs) != 1 || evs[0].UID != 7 || last != 1 || time.Since(start) > time.Second {
		t.Fatal("разбудить при событии:", evs, last, time.Since(start))
	}

	// Хранятся только последние 3
	for i := 0; i < 5; i++ {
		h.Publish(Event{Type: "status", UID: uint32(i)})
	}
	if evs, last = h.Wait(ctx, 0, time.Millisecond); len(evs) != 3 || evs[0].ID != 4 || last != 6 {
		t.Fatal("буфер:", evs, last)
	}

	// Шлюз перезапустился (у клиента номер больше нашего) — отвечаем сразу, без ожидания
	start = time.Now()
	if evs, last = h.Wait(ctx, 100, 5*time.Second); len(evs) != 0 || last != 6 || time.Since(start) > time.Second {
		t.Fatal("после перезапуска:", evs, last)
	}
}

func TestGlobalEventsRouteClosed(t *testing.T) {
	srv := newTestAPI(t)
	_, token := login(t, srv, "daniyal", "correct-horse-1")
	if code, _, _ := call(t, srv, "GET", "/api/events", "", ""); code != 401 {
		t.Fatal(code)
	}
	if code, _, _ := call(t, srv, "GET", "/api/events", token, ""); code != 503 {
		t.Fatal(code)
	}
}
