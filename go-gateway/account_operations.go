package main

import (
	"context"
	"sync"
)

// Account operations are serialized in the single Core process. A configuration
// edit cancels a running sync and waits for it to release its account. A send
// already in progress must finish before the account can be edited.
type accountOperationSet struct {
	mu     sync.Mutex
	active map[accountGuardKey]accountOperation
}

type accountOperation struct {
	done       chan struct{}
	cancelSync context.CancelFunc
}

func (s *accountOperationSet) acquire(ctx context.Context, key accountGuardKey, syncing, changing bool) (context.Context, func(), error) {
	for {
		if err := ctx.Err(); err != nil {
			return ctx, nil, err
		}
		s.mu.Lock()
		if s.active == nil {
			s.active = make(map[accountGuardKey]accountOperation)
		}
		if active, ok := s.active[key]; ok {
			if !changing || active.cancelSync == nil {
				s.mu.Unlock()
				return ctx, nil, errAccountConflict
			}
			active.cancelSync()
			s.mu.Unlock()
			select {
			case <-active.done:
				continue
			case <-ctx.Done():
				return ctx, nil, ctx.Err()
			}
		}
		opCtx, cancel := context.WithCancel(ctx)
		op := accountOperation{done: make(chan struct{})}
		if syncing {
			op.cancelSync = cancel
		}
		s.active[key] = op
		s.mu.Unlock()
		return opCtx, func() {
			cancel()
			s.mu.Lock()
			delete(s.active, key)
			close(op.done)
			s.mu.Unlock()
		}, nil
	}
}

func (a *App) accountOperations() *accountOperationSet {
	if a.SyncService != nil {
		return &a.SyncService.operations
	}
	return &a.operations
}
