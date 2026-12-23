package main

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
)

// Native Windows ACLs are installed by the instance manager. Linux services
// restrict pre-existing databases as well as new files created under umask 077.
func restrictRuntimeData(filename string) error {
	if runtime.GOOS != "linux" {
		return nil
	}
	if os.Getenv("SECRETARY_MANAGED") == "1" {
		parent := filepath.Dir(filename)
		info, err := os.Lstat(parent)
		if err != nil || !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
			return errors.New("invalid managed database directory")
		}
		if err = os.Chmod(parent, 0700); err != nil {
			return errors.New("cannot restrict database directory permissions")
		}
	}
	for _, path := range []string{filename, filename + "-wal", filename + "-shm", filename + "-journal"} {
		info, err := os.Lstat(path)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || !info.Mode().IsRegular() {
			return errors.New("invalid database or SQLite sidecar")
		}
		if err = os.Chmod(path, 0600); err != nil {
			return errors.New("cannot restrict database file permissions")
		}
	}
	return nil
}
