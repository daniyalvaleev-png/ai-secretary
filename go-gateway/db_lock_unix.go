//go:build !windows

package main

import (
	"errors"
	"os"
	"syscall"
)

type dbProcessLock struct {
	file *os.File
}

// acquireDBProcessLock takes a non-blocking exclusive OS flock on <dbPath>.lock
// so Core and offline maintenance commands (e.g. rotate-credentials) cannot open
// the same database concurrently (including inside containers without supervisor.pid).
func acquireDBProcessLock(dbPath string) (*dbProcessLock, error) {
	lockPath := dbPath + ".lock"
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, errors.New("database is in use by another running Core process; stop Core first")
	}
	return &dbProcessLock{file: f}, nil
}

func (l *dbProcessLock) Release() {
	if l == nil || l.file == nil {
		return
	}
	_ = syscall.Flock(int(l.file.Fd()), syscall.LOCK_UN)
	_ = l.file.Close()
	l.file = nil
}
