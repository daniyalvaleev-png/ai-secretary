class UserSettings {
  UserSettings({
    this.version = 1,
    this.displayName = '',
    this.themeMode = 'system',
    this.onboardingCompleted = false,
    this.language = 'ru',
    this.timezone = 'Europe/Moscow',
    this.defaultSyncIntervalSeconds = 120,
    this.notificationsEnabled = true,
    this.urgentOnly = false,
    this.quietHoursEnabled = false,
    this.quietHoursStart = '22:00',
    this.quietHoursEnd = '08:00',
    this.autoAnalyze = true,
    this.replyTone = 'neutral',
    this.signature = '',
    this.autoSyncEnabled = true,
    this.extractMeetings = true,
    this.requireSendConfirmation = true,
    this.webChannel = true,
    this.androidChannel = true,
    this.desktopChannel = true,
    this.telegramChannel = false,
    this.defaultAccountId,
    this.accountsTotal = 0,
    this.accountsEnabled = 0,
    this.updatedAt = '',
  });

  final int version;
  final String displayName;
  final String themeMode;
  final bool onboardingCompleted;
  final String language;
  final String timezone;
  final int defaultSyncIntervalSeconds;
  final bool notificationsEnabled;
  final bool urgentOnly;
  final bool quietHoursEnabled;
  final String quietHoursStart;
  final String quietHoursEnd;
  final bool autoAnalyze;
  final String replyTone;
  final String signature;
  final bool autoSyncEnabled;
  final bool extractMeetings;
  final bool requireSendConfirmation;
  final bool webChannel;
  final bool androidChannel;
  final bool desktopChannel;
  final bool telegramChannel;
  final int? defaultAccountId;
  final int accountsTotal;
  final int accountsEnabled;
  final String updatedAt;
}
