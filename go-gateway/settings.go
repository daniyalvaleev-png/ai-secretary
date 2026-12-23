package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"regexp"
	"strings"
	"time"
	_ "time/tzdata"
	"unicode/utf8"
)

var (
	errInvalidSettings  = errors.New("некорректные настройки пользователя")
	errSettingsConflict = errors.New("настройки были изменены в другом запросе, обновите страницу")
)

var (
	langCodeRe = regexp.MustCompile(`^[a-z]{2}(-[A-Z]{2})?$`)
	hhmmRe     = regexp.MustCompile(`^([01][0-9]|2[0-3]):[0-5][0-9]$`)
)

type syncSettings struct {
	DefaultIntervalSeconds int `json:"default_interval_seconds"`
}

type notificationSettings struct {
	Enabled           bool   `json:"enabled"`
	UrgentOnly        bool   `json:"urgent_only"`
	QuietHoursEnabled bool   `json:"quiet_hours_enabled"`
	QuietHoursStart   string `json:"quiet_hours_start"`
	QuietHoursEnd     string `json:"quiet_hours_end"`
}

type aiSettings struct {
	AutoAnalyze bool   `json:"auto_analyze"`
	ReplyTone   string `json:"reply_tone"`
	Signature   string `json:"signature"`
}

type channelToggle struct {
	Enabled bool `json:"enabled"`
}

// channelSettings models independent interaction channels (Web/PWA, Android, Desktop, Telegram).
// Telegram is strictly optional and disabled by default; no channel secrets are stored here.
type channelSettings struct {
	Web      channelToggle `json:"web"`
	Android  channelToggle `json:"android"`
	Desktop  channelToggle `json:"desktop"`
	Telegram channelToggle `json:"telegram"`
}

type accountsSummary struct {
	Total   int `json:"total"`
	Enabled int `json:"enabled"`
}

type profileSettings struct {
	DisplayName string `json:"display_name"`
}

type appearanceSettings struct {
	ThemeMode string `json:"theme_mode"`
}

type automationSettings struct {
	AutoSyncEnabled         bool `json:"auto_sync_enabled"`
	ExtractMeetings         bool `json:"extract_meetings"`
	RequireSendConfirmation bool `json:"require_send_confirmation"`
}

type userSettings struct {
	Version             int64                `json:"version"`
	Profile             profileSettings      `json:"profile"`
	Appearance          appearanceSettings   `json:"appearance"`
	OnboardingCompleted bool                 `json:"onboarding_completed"`
	Language            string               `json:"language"`
	Timezone            string               `json:"timezone"`
	Sync                syncSettings         `json:"sync"`
	Notifications       notificationSettings `json:"notifications"`
	AI                  aiSettings           `json:"ai"`
	Automation          automationSettings   `json:"automation"`
	Channels            channelSettings      `json:"channels"`
	DefaultAccountID    *int64               `json:"default_account_id"`
	AccountsSummary     accountsSummary      `json:"accounts_summary"`
	UpdatedAt           string               `json:"updated_at,omitempty"`
}

func decodeJSONString(raw string, dst any) error {
	return json.Unmarshal([]byte(raw), dst)
}

func defaultUserSettings() userSettings {
	return userSettings{
		Version: 1,
		Profile: profileSettings{
			DisplayName: "",
		},
		Appearance: appearanceSettings{
			ThemeMode: "system",
		},
		OnboardingCompleted: false,
		Language:            "ru",
		Timezone:            "Europe/Moscow",
		Sync: syncSettings{
			DefaultIntervalSeconds: 120,
		},
		Notifications: notificationSettings{
			Enabled:           true,
			UrgentOnly:        false,
			QuietHoursEnabled: false,
			QuietHoursStart:   "22:00",
			QuietHoursEnd:     "08:00",
		},
		AI: aiSettings{
			AutoAnalyze: true,
			ReplyTone:   "neutral",
			Signature:   "",
		},
		Automation: automationSettings{
			AutoSyncEnabled:         true,
			ExtractMeetings:         true,
			RequireSendConfirmation: true,
		},
		Channels: channelSettings{
			Web:      channelToggle{Enabled: true},
			Android:  channelToggle{Enabled: true},
			Desktop:  channelToggle{Enabled: true},
			Telegram: channelToggle{Enabled: false},
		},
	}
}

var allowedThemeModes = map[string]bool{
	"system": true,
	"light":  true,
	"dark":   true,
}

var allowedReplyTones = map[string]bool{
	"formal":   true,
	"neutral":  true,
	"friendly": true,
	"concise":  true,
}

func validateUserSettings(s *userSettings) error {
	s.Profile.DisplayName = strings.TrimSpace(cleanText(s.Profile.DisplayName))
	if utf8.RuneCountInString(s.Profile.DisplayName) > 120 {
		return fmt.Errorf("%w: имя профиля длиннее 120 символов", errInvalidSettings)
	}
	s.Appearance.ThemeMode = strings.ToLower(strings.TrimSpace(s.Appearance.ThemeMode))
	if s.Appearance.ThemeMode == "" {
		s.Appearance.ThemeMode = "system"
	}
	if !allowedThemeModes[s.Appearance.ThemeMode] {
		return fmt.Errorf("%w: тема должна быть system, light или dark", errInvalidSettings)
	}
	if !s.Automation.RequireSendConfirmation {
		return fmt.Errorf("%w: отправка писем всегда требует подтверждения пользователя", errInvalidSettings)
	}
	s.Language = strings.TrimSpace(s.Language)
	if !langCodeRe.MatchString(s.Language) {
		return fmt.Errorf("%w: некорректный код языка", errInvalidSettings)
	}
	s.Timezone = strings.TrimSpace(s.Timezone)
	if s.Timezone == "" || s.Timezone == "Local" || len(s.Timezone) > 64 {
		return fmt.Errorf("%w: некорректный часовой пояс", errInvalidSettings)
	}
	if _, err := time.LoadLocation(s.Timezone); err != nil {
		return fmt.Errorf("%w: неизвестный часовой пояс IANA", errInvalidSettings)
	}
	if s.Sync.DefaultIntervalSeconds < 30 || s.Sync.DefaultIntervalSeconds > 86400 {
		return fmt.Errorf("%w: интервал синхронизации должен быть от 30 до 86400 секунд", errInvalidSettings)
	}
	if !hhmmRe.MatchString(s.Notifications.QuietHoursStart) || !hhmmRe.MatchString(s.Notifications.QuietHoursEnd) {
		return fmt.Errorf("%w: тихие часы должны быть в формате ЧЧ:ММ", errInvalidSettings)
	}
	s.AI.ReplyTone = strings.ToLower(strings.TrimSpace(s.AI.ReplyTone))
	if !allowedReplyTones[s.AI.ReplyTone] {
		return fmt.Errorf("%w: тон ответа должен быть formal, neutral, friendly или concise", errInvalidSettings)
	}
	s.AI.Signature = strings.TrimSpace(cleanText(s.AI.Signature))
	if utf8.RuneCountInString(s.AI.Signature) > 500 {
		return fmt.Errorf("%w: подпись длиннее 500 символов", errInvalidSettings)
	}
	return nil
}

type settingsPatch struct {
	ExpectedVersion     *int64 `json:"expected_version"`
	OnboardingCompleted *bool  `json:"onboarding_completed"`
	Profile             *struct {
		DisplayName *string `json:"display_name"`
	} `json:"profile"`
	Appearance *struct {
		ThemeMode *string `json:"theme_mode"`
	} `json:"appearance"`
	Language *string `json:"language"`
	Timezone *string `json:"timezone"`
	Sync     *struct {
		DefaultIntervalSeconds *int `json:"default_interval_seconds"`
	} `json:"sync"`
	Notifications *struct {
		Enabled           *bool   `json:"enabled"`
		UrgentOnly        *bool   `json:"urgent_only"`
		QuietHoursEnabled *bool   `json:"quiet_hours_enabled"`
		QuietHoursStart   *string `json:"quiet_hours_start"`
		QuietHoursEnd     *string `json:"quiet_hours_end"`
	} `json:"notifications"`
	AI *struct {
		AutoAnalyze *bool   `json:"auto_analyze"`
		ReplyTone   *string `json:"reply_tone"`
		Signature   *string `json:"signature"`
	} `json:"ai"`
	Automation *struct {
		AutoSyncEnabled         *bool `json:"auto_sync_enabled"`
		ExtractMeetings         *bool `json:"extract_meetings"`
		RequireSendConfirmation *bool `json:"require_send_confirmation"`
	} `json:"automation"`
	Channels *struct {
		Web      *channelToggle `json:"web"`
		Android  *channelToggle `json:"android"`
		Desktop  *channelToggle `json:"desktop"`
		Telegram *channelToggle `json:"telegram"`
	} `json:"channels"`
}

func (s mailStore) getSettings(ctx context.Context) (userSettings, error) {
	result := defaultUserSettings()
	var notifRaw, aiRaw, chanRaw, autoRaw string
	var onboarding int
	var updatedAt int64
	err := s.db.QueryRowContext(ctx, `SELECT version, display_name, theme_mode, onboarding_completed, language, timezone, default_sync_interval_seconds,
		notifications_json, ai_json, automation_json, channels_json, updated_at
		FROM user_settings WHERE owner_id=?`, s.ownerID).Scan(
		&result.Version, &result.Profile.DisplayName, &result.Appearance.ThemeMode, &onboarding,
		&result.Language, &result.Timezone, &result.Sync.DefaultIntervalSeconds,
		&notifRaw, &aiRaw, &autoRaw, &chanRaw, &updatedAt,
	)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return result, err
	}
	if err == nil {
		result.OnboardingCompleted = onboarding != 0
		if notifRaw != "" && notifRaw != "{}" {
			_ = json.Unmarshal([]byte(notifRaw), &result.Notifications)
		}
		if aiRaw != "" && aiRaw != "{}" {
			_ = json.Unmarshal([]byte(aiRaw), &result.AI)
		}
		if autoRaw != "" && autoRaw != "{}" {
			_ = json.Unmarshal([]byte(autoRaw), &result.Automation)
			result.Automation.RequireSendConfirmation = true
		}
		if chanRaw != "" && chanRaw != "{}" {
			_ = json.Unmarshal([]byte(chanRaw), &result.Channels)
		}
		result.UpdatedAt = formatUnixOptional(updatedAt)
	}
	var defaultID sql.NullInt64
	if err = s.db.QueryRowContext(ctx, `SELECT
		COUNT(*),
		COALESCE(SUM(CASE WHEN enabled=1 THEN 1 ELSE 0 END), 0),
		MAX(CASE WHEN is_default=1 THEN id ELSE NULL END)
		FROM mail_accounts WHERE owner_id=? AND archived_at IS NULL`, s.ownerID).
		Scan(&result.AccountsSummary.Total, &result.AccountsSummary.Enabled, &defaultID); err != nil {
		return result, err
	}
	if defaultID.Valid {
		id := defaultID.Int64
		result.DefaultAccountID = &id
	}
	return result, nil
}

func (s mailStore) updateSettings(ctx context.Context, patch settingsPatch) (userSettings, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return userSettings{}, err
	}
	defer tx.Rollback()

	current := defaultUserSettings()
	var exists bool
	var notifRaw, aiRaw, autoRaw, chanRaw string
	var onboarding int
	err = tx.QueryRowContext(ctx, `SELECT version, display_name, theme_mode, onboarding_completed, language, timezone, default_sync_interval_seconds,
		notifications_json, ai_json, automation_json, channels_json
		FROM user_settings WHERE owner_id=?`, s.ownerID).Scan(
		&current.Version, &current.Profile.DisplayName, &current.Appearance.ThemeMode, &onboarding,
		&current.Language, &current.Timezone, &current.Sync.DefaultIntervalSeconds,
		&notifRaw, &aiRaw, &autoRaw, &chanRaw,
	)
	switch {
	case err == nil:
		exists = true
		current.OnboardingCompleted = onboarding != 0
		if notifRaw != "" && notifRaw != "{}" {
			_ = json.Unmarshal([]byte(notifRaw), &current.Notifications)
		}
		if aiRaw != "" && aiRaw != "{}" {
			_ = json.Unmarshal([]byte(aiRaw), &current.AI)
		}
		if autoRaw != "" && autoRaw != "{}" {
			_ = json.Unmarshal([]byte(autoRaw), &current.Automation)
			current.Automation.RequireSendConfirmation = true
		}
		if chanRaw != "" && chanRaw != "{}" {
			_ = json.Unmarshal([]byte(chanRaw), &current.Channels)
		}
	case errors.Is(err, sql.ErrNoRows):
		exists = false
	default:
		return userSettings{}, err
	}

	if patch.ExpectedVersion != nil && *patch.ExpectedVersion != current.Version {
		return userSettings{}, errSettingsConflict
	}

	if patch.OnboardingCompleted != nil {
		current.OnboardingCompleted = *patch.OnboardingCompleted
	}
	if patch.Profile != nil && patch.Profile.DisplayName != nil {
		current.Profile.DisplayName = *patch.Profile.DisplayName
	}
	if patch.Appearance != nil && patch.Appearance.ThemeMode != nil {
		current.Appearance.ThemeMode = *patch.Appearance.ThemeMode
	}
	if patch.Language != nil {
		current.Language = *patch.Language
	}
	if patch.Timezone != nil {
		current.Timezone = *patch.Timezone
	}
	if patch.Sync != nil && patch.Sync.DefaultIntervalSeconds != nil {
		current.Sync.DefaultIntervalSeconds = *patch.Sync.DefaultIntervalSeconds
	}
	if patch.Notifications != nil {
		if patch.Notifications.Enabled != nil {
			current.Notifications.Enabled = *patch.Notifications.Enabled
		}
		if patch.Notifications.UrgentOnly != nil {
			current.Notifications.UrgentOnly = *patch.Notifications.UrgentOnly
		}
		if patch.Notifications.QuietHoursEnabled != nil {
			current.Notifications.QuietHoursEnabled = *patch.Notifications.QuietHoursEnabled
		}
		if patch.Notifications.QuietHoursStart != nil {
			current.Notifications.QuietHoursStart = *patch.Notifications.QuietHoursStart
		}
		if patch.Notifications.QuietHoursEnd != nil {
			current.Notifications.QuietHoursEnd = *patch.Notifications.QuietHoursEnd
		}
	}
	if patch.AI != nil {
		if patch.AI.AutoAnalyze != nil {
			current.AI.AutoAnalyze = *patch.AI.AutoAnalyze
		}
		if patch.AI.ReplyTone != nil {
			current.AI.ReplyTone = *patch.AI.ReplyTone
		}
		if patch.AI.Signature != nil {
			current.AI.Signature = *patch.AI.Signature
		}
	}
	if patch.Automation != nil {
		if patch.Automation.AutoSyncEnabled != nil {
			current.Automation.AutoSyncEnabled = *patch.Automation.AutoSyncEnabled
		}
		if patch.Automation.ExtractMeetings != nil {
			current.Automation.ExtractMeetings = *patch.Automation.ExtractMeetings
		}
		if patch.Automation.RequireSendConfirmation != nil {
			current.Automation.RequireSendConfirmation = *patch.Automation.RequireSendConfirmation
		}
	}
	if patch.Channels != nil {
		if patch.Channels.Web != nil {
			current.Channels.Web = *patch.Channels.Web
		}
		if patch.Channels.Android != nil {
			current.Channels.Android = *patch.Channels.Android
		}
		if patch.Channels.Desktop != nil {
			current.Channels.Desktop = *patch.Channels.Desktop
		}
		if patch.Channels.Telegram != nil {
			current.Channels.Telegram = *patch.Channels.Telegram
		}
	}

	if err = validateUserSettings(&current); err != nil {
		return userSettings{}, err
	}
	notifBytes, err := json.Marshal(current.Notifications)
	if err != nil {
		return userSettings{}, err
	}
	aiBytes, err := json.Marshal(current.AI)
	if err != nil {
		return userSettings{}, err
	}
	autoBytes, err := json.Marshal(current.Automation)
	if err != nil {
		return userSettings{}, err
	}
	chanBytes, err := json.Marshal(current.Channels)
	if err != nil {
		return userSettings{}, err
	}

	if !exists {
		_, err = tx.ExecContext(ctx, `INSERT INTO user_settings(
			owner_id, version, display_name, theme_mode, onboarding_completed, language, timezone, default_sync_interval_seconds,
			notifications_json, ai_json, automation_json, channels_json, updated_at)
			VALUES(?, 2, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, unixepoch())`,
			s.ownerID, current.Profile.DisplayName, current.Appearance.ThemeMode, boolToInt(current.OnboardingCompleted),
			current.Language, current.Timezone, current.Sync.DefaultIntervalSeconds,
			string(notifBytes), string(aiBytes), string(autoBytes), string(chanBytes))
	} else {
		_, err = tx.ExecContext(ctx, `UPDATE user_settings SET
			version=version+1, display_name=?, theme_mode=?, onboarding_completed=?, language=?, timezone=?, default_sync_interval_seconds=?,
			notifications_json=?, ai_json=?, automation_json=?, channels_json=?, updated_at=unixepoch()
			WHERE owner_id=? AND version=?`,
			current.Profile.DisplayName, current.Appearance.ThemeMode, boolToInt(current.OnboardingCompleted),
			current.Language, current.Timezone, current.Sync.DefaultIntervalSeconds,
			string(notifBytes), string(aiBytes), string(autoBytes), string(chanBytes), s.ownerID, current.Version)
	}
	if err != nil {
		return userSettings{}, err
	}
	if err = tx.Commit(); err != nil {
		return userSettings{}, err
	}
	return s.getSettings(ctx)
}

func handleGetSettings(w http.ResponseWriter, r *http.Request) {
	store := requestStore(r)
	settings, err := store.getSettings(r.Context())
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, settings)
}

func handleUpdateSettings(w http.ResponseWriter, r *http.Request) {
	var patch settingsPatch
	if !decodeMailInput(w, r, &patch) {
		return
	}
	if patch.ExpectedVersion == nil {
		writeError(w, 400, "expected_version is required")
		return
	}
	store := requestStore(r)
	updated, err := store.updateSettings(r.Context(), patch)
	if err != nil {
		writeActionError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, updated)
}
