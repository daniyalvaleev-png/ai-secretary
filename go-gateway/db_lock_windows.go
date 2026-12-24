//go:build windows

package main

import (
	"errors"
	"os"
	"syscall"
	"unsafe"
)

var (
	modkernel32      = syscall.NewLazyDLL("kernel32.dll")
	procLockFileEx   = modkernel32.NewProc("LockFileEx")
	procUnlockFileEx = modkernel32.NewProc("UnlockFileEx")
)

const (
	lockfileFailImmediately = 0x00000001
	lockfileExclusiveLock   = 0x00000002
)

type dbProcessLock struct {
	file *os.File
}

// acquireDBProcessLock takes a non-blocking exclusive OS file lock on <dbPath>.lock
// so Core and offline maintenance commands (e.g. rotate-credentials) cannot open the
// same database concurrently even without supervisor.pid.
func acquireDBProcessLock(dbPath string) (*dbProcessLock, error) {
	lockPath := dbPath + ".lock"
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	var ol syscall.Overlapped
	r1, _, _ := procLockFileEx.Call(
		f.Fd(),
		uintptr(lockfileExclusiveLock|lockfileFailImmediately),
		0,
		1,
		0,
		uintptr(unsafe.Pointer(&ol)),
	)
	if r1 == 0 {
		f.Close()
		return nil, errors.New("database is in use by another running Core process; stop Core first")
	}
	return &dbProcessLock{file: f}, nil
}

func (l *dbProcessLock) Release() {
	if l == nil || l.file == nil {
		return
	}
	var ol syscall.Overlapped
	_, _, _ = procUnlockFileEx.Call(l.file.Fd(), 0, 1, 0, uintptr(unsafe.Pointer(&ol)))
	_ = l.file.Close()
	l.file = nil
}
