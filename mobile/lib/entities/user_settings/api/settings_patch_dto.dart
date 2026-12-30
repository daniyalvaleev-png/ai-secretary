import '../model/settings_patch.dart';

/// Сервер хранит настройки по разделам; пустые разделы не отправляются.
Map<String, dynamic> settingsPatchToJson(SettingsPatch p) {
  final sections = <String, Map<String, dynamic>>{
    'profile': {'display_name': ?p.displayName},
    'appearance': {'theme_mode': ?p.themeMode},
    'sync': {'default_interval_seconds': ?p.defaultSyncIntervalSeconds},
    'ai': {
      'auto_analyze': ?p.autoAnalyze,
      'reply_tone': ?p.replyTone,
      'signature': ?p.signature,
    },
    'automation': {
      'auto_sync_enabled': ?p.autoSyncEnabled,
      'extract_meetings': ?p.extractMeetings,
    },
    'notifications': {
      'enabled': ?p.notificationsEnabled,
      'urgent_only': ?p.urgentOnly,
      'quiet_hours_enabled': ?p.quietHoursEnabled,
      'quiet_hours_start': ?p.quietHoursStart,
      'quiet_hours_end': ?p.quietHoursEnd,
    },
  };
  return {
    'language': ?p.language,
    'timezone': ?p.timezone,
    'onboarding_completed': ?p.onboardingCompleted,
    for (final section in sections.entries)
      if (section.value.isNotEmpty) section.key: section.value,
  };
}
