import '../model/user_settings.dart';

UserSettings userSettingsFromJson(Map<String, dynamic> j) {
  final profile = j['profile'] as Map<String, dynamic>? ?? const {};
  final appearance = j['appearance'] as Map<String, dynamic>? ?? const {};
  final sync = j['sync'] as Map<String, dynamic>? ?? const {};
  final notif = j['notifications'] as Map<String, dynamic>? ?? const {};
  final ai = j['ai'] as Map<String, dynamic>? ?? const {};
  final auto = j['automation'] as Map<String, dynamic>? ?? const {};
  final channels = j['channels'] as Map<String, dynamic>? ?? const {};
  final summary = j['accounts_summary'] as Map<String, dynamic>? ?? const {};
  bool ch(String k, bool fallback) {
    final v = channels[k];
    if (v is Map<String, dynamic>) return v['enabled'] as bool? ?? fallback;
    return fallback;
  }

  return UserSettings(
    version: (j['version'] as num?)?.toInt() ?? 1,
    displayName: profile['display_name'] as String? ?? '',
    themeMode: appearance['theme_mode'] as String? ?? 'system',
    onboardingCompleted: j['onboarding_completed'] as bool? ?? false,
    language: j['language'] as String? ?? 'ru',
    timezone: j['timezone'] as String? ?? 'Europe/Moscow',
    defaultSyncIntervalSeconds:
        (sync['default_interval_seconds'] as num?)?.toInt() ?? 120,
    notificationsEnabled: notif['enabled'] as bool? ?? true,
    urgentOnly: notif['urgent_only'] as bool? ?? false,
    quietHoursEnabled: notif['quiet_hours_enabled'] as bool? ?? false,
    quietHoursStart: notif['quiet_hours_start'] as String? ?? '22:00',
    quietHoursEnd: notif['quiet_hours_end'] as String? ?? '08:00',
    autoAnalyze: ai['auto_analyze'] as bool? ?? true,
    replyTone: ai['reply_tone'] as String? ?? 'neutral',
    signature: ai['signature'] as String? ?? '',
    autoSyncEnabled: auto['auto_sync_enabled'] as bool? ?? true,
    extractMeetings: auto['extract_meetings'] as bool? ?? true,
    requireSendConfirmation: auto['require_send_confirmation'] as bool? ?? true,
    webChannel: ch('web', true),
    androidChannel: ch('android', true),
    desktopChannel: ch('desktop', true),
    telegramChannel: ch('telegram', false),
    defaultAccountId: (j['default_account_id'] as num?)?.toInt(),
    accountsTotal: (summary['total'] as num?)?.toInt() ?? 0,
    accountsEnabled: (summary['enabled'] as num?)?.toInt() ?? 0,
    updatedAt: j['updated_at'] as String? ?? '',
  );
}
