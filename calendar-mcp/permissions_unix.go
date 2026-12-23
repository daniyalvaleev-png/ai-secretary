//go:build linux

package main

import "syscall"

func init() { syscall.Umask(0077) }
