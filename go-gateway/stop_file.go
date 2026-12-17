package main

import (
	"context"
	"os"
	"time"
)

// The native supervisor uses a private instance directory for cooperative Windows shutdown.
func watchStopFile(ctx context.Context, cancel context.CancelFunc) {
	path := os.Getenv("SECRETARY_STOP_FILE")
	if path == "" || os.Getenv("SECRETARY_MANAGED") != "1" {
		return
	}
	go func() {
		ticker := time.NewTicker(250 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				if _, err := os.Stat(path); err == nil {
					cancel()
					return
				}
			}
		}
	}()
}
