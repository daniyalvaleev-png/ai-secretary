/// Изменение настроек: заданы только те поля, которые меняются.
class SettingsPatch {
  const SettingsPatch({
    this.displayName,
    this.themeMode,
    this.language,
    this.timezone,
    this.onboardingCompleted,
    this.defaultSyncIntervalSeconds,
    this.autoAnalyze,
    this.replyTone,
    this.signature,
    this.autoSyncEnabled,
    this.extractMeetings,
    this.notificationsEnabled,
    this.urgentOnly,
    this.quietHoursEnabled,
    this.quietHoursStart,
    this.quietHoursEnd,
  });

  final String? displayName;
  final String? themeMode;
  final String? language;
  final String? timezone;
  final bool? onboardingCompleted;
  final int? defaultSyncIntervalSeconds;
  final bool? autoAnalyze;
  final String? replyTone;
  final String? signature;
  final bool? autoSyncEnabled;
  final bool? extractMeetings;
  final bool? notificationsEnabled;
  final bool? urgentOnly;
  final bool? quietHoursEnabled;
  final String? quietHoursStart;
  final String? quietHoursEnd;
}
