package main

import (
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
	_ "time/tzdata"
)

var (
	ErrInvalidTimezone      = errors.New("invalid IANA timezone")
	ErrInvalidDateTime      = errors.New("invalid date or time format")
	ErrNonexistentLocalTime = errors.New("nonexistent local time during DST transition")
	ErrAmbiguousLocalTime   = errors.New("ambiguous local time during DST transition; specify RFC3339 offset")
)

var (
	dateOnlyRe  = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})$`)
	localTimeRe = regexp.MustCompile(`^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?$`)
)

func loadValidLocation(tz string, fallback *time.Location) (*time.Location, error) {
	tz = strings.TrimSpace(tz)
	if tz == "" {
		if fallback != nil {
			return fallback, nil
		}
		return time.UTC, nil
	}
	if tz == "Local" || len(tz) > 64 {
		return nil, fmt.Errorf("%w: %q", ErrInvalidTimezone, tz)
	}
	loc, err := time.LoadLocation(tz)
	if err != nil {
		return nil, fmt.Errorf("%w: %q", ErrInvalidTimezone, tz)
	}
	return loc, nil
}

// parseStrictTime validates RFC3339, date-only (YYYY-MM-DD), and naive local datetime
// (YYYY-MM-DD HH:MM[:SS] or YYYY-MM-DDTHH:MM[:SS]) in the given IANA location.
//
// For naive local datetimes, it explicitly detects and rejects:
//   - nonexistent wall-clock times skipped by a spring-forward DST gap;
//   - ambiguous wall-clock times repeated by a fall-back DST fold (requiring RFC3339 with offset).
func parseStrictTime(raw string, loc *time.Location) (time.Time, bool, error) {
	if loc == nil {
		return time.Time{}, false, ErrInvalidTimezone
	}
	s := strings.TrimSpace(raw)
	if s == "" {
		return time.Time{}, false, fmt.Errorf("%w: empty value", ErrInvalidDateTime)
	}

	// Explicit RFC3339 with offset or Z unambiguously identifies an instant.
	if strings.ContainsAny(s, "Zz") || (len(s) > 19 && (strings.Contains(s[19:], "+") || strings.Contains(s[19:], "-"))) {
		tm, err := time.Parse(time.RFC3339, s)
		if err != nil {
			return time.Time{}, false, fmt.Errorf("%w: %q", ErrInvalidDateTime, s)
		}
		if tm.Year() < 1970 || tm.Year() > 2100 {
			return time.Time{}, false, fmt.Errorf("%w: year out of supported range (1970-2100): %q", ErrInvalidDateTime, s)
		}
		return tm.In(loc), false, nil
	}

	if m := localTimeRe.FindStringSubmatch(s); m != nil {
		y, _ := strconv.Atoi(m[1])
		mo, _ := strconv.Atoi(m[2])
		d, _ := strconv.Atoi(m[3])
		h, _ := strconv.Atoi(m[4])
		mi, _ := strconv.Atoi(m[5])
		sec := 0
		if m[6] != "" {
			sec, _ = strconv.Atoi(m[6])
		}
		if !validCalendarDate(y, mo, d) || h > 23 || mi > 59 || sec > 59 {
			return time.Time{}, false, fmt.Errorf("%w: %q", ErrInvalidDateTime, s)
		}
		tm := time.Date(y, time.Month(mo), d, h, mi, sec, 0, loc)
		// Gap check: if the wall clock doesn't match the requested fields, the time does not exist.
		if tm.Year() != y || int(tm.Month()) != mo || tm.Day() != d || tm.Hour() != h || tm.Minute() != mi || tm.Second() != sec {
			return time.Time{}, false, fmt.Errorf("%w: %s in %s", ErrNonexistentLocalTime, s, loc.String())
		}
		// Fold check: if shifting by typical DST deltas maps back to the same wall clock with a different Unix instant,
		// the local time is ambiguous.
		for _, delta := range []time.Duration{-90 * time.Minute, -60 * time.Minute, -30 * time.Minute, 30 * time.Minute, 60 * time.Minute, 90 * time.Minute} {
			alt := tm.Add(delta).In(loc)
			if alt.Unix() != tm.Unix() &&
				alt.Year() == y && int(alt.Month()) == mo && alt.Day() == d &&
				alt.Hour() == h && alt.Minute() == mi && alt.Second() == sec {
				return time.Time{}, false, fmt.Errorf("%w: %s in %s", ErrAmbiguousLocalTime, s, loc.String())
			}
		}
		return tm, false, nil
	}

	if m := dateOnlyRe.FindStringSubmatch(s); m != nil {
		y, _ := strconv.Atoi(m[1])
		mo, _ := strconv.Atoi(m[2])
		d, _ := strconv.Atoi(m[3])
		if !validCalendarDate(y, mo, d) {
			return time.Time{}, false, fmt.Errorf("%w: %q", ErrInvalidDateTime, s)
		}
		tm := time.Date(y, time.Month(mo), d, 0, 0, 0, 0, loc)
		return tm, true, nil
	}

	return time.Time{}, false, fmt.Errorf("%w: %q (expected YYYY-MM-DD, YYYY-MM-DD HH:MM, or RFC3339)", ErrInvalidDateTime, s)
}

func validCalendarDate(y, mo, d int) bool {
	if y < 1970 || y > 2100 || mo < 1 || mo > 12 || d < 1 || d > 31 {
		return false
	}
	check := time.Date(y, time.Month(mo), d, 0, 0, 0, 0, time.UTC)
	return check.Year() == y && int(check.Month()) == mo && check.Day() == d
}
