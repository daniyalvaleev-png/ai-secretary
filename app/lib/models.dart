/// Письмо — ровно то, что отдаёт GET /api/emails/{uid}
class Email {
  Email({
    required this.uid,
    this.accountId = 0,
    this.revision = 1,
    this.analysisStatus = 'done',
    required this.from,
    required this.subject,
    required this.body,
    required this.receivedAt,
    required this.urgency,
    required this.suggestedAction,
    required this.status,
    required this.draft,
    required this.suspicious,
    required this.suspicionReason,
    required this.meetingTitle,
    required this.meetingStart,
    required this.meetingEnd,
    required this.calendarNote,
    required this.calendarEventId,
    this.calendarStatus = '',
  });

  factory Email.fromJson(Map<String, dynamic> j) => Email(
    uid: (j['uid'] ?? j['id']) as int,
    accountId: (j['account_id'] as num?)?.toInt() ?? 0,
    revision: (j['revision'] as num?)?.toInt() ?? 1,
    analysisStatus: j['analysis_status'] as String? ?? 'done',
    from: j['from'] as String? ?? '',
    subject: j['subject'] as String? ?? '',
    body: j['body'] as String? ?? '',
    receivedAt: DateTime.tryParse(j['received_at'] as String? ?? '')?.toLocal(),
    urgency: j['urgency'] as String? ?? '',
    suggestedAction: j['suggested_action'] as String? ?? '',
    status: j['status'] as String? ?? '',
    draft: j['draft'] as String? ?? '',
    suspicious: j['suspicious'] as bool? ?? false,
    suspicionReason: j['suspicion_reason'] as String? ?? '',
    meetingTitle: j['meeting_title'] as String? ?? '',
    meetingStart: j['meeting_start'] as String? ?? '',
    meetingEnd: j['meeting_end'] as String? ?? '',
    calendarNote: j['calendar_note'] as String? ?? '',
    calendarEventId: j['calendar_event_id'] as String? ?? '',
    calendarStatus: j['calendar_status'] as String? ?? '',
  );

  final int uid;
  final int accountId;
  final int revision;
  final String analysisStatus;
  final String from;
  final String subject;
  final String body;
  final DateTime? receivedAt;
  final String urgency;
  final String suggestedAction;
  final String status;
  final String draft;
  final bool suspicious;
  final String suspicionReason;
  final String meetingTitle;
  final String meetingStart;
  final String meetingEnd;
  final String calendarNote;
  final String calendarEventId;
  final String calendarStatus;

  /// Ход за владельцем: письмо ждёт решения или черновик ждёт отправки
  bool get needsDecision =>
      const {'pending', 'draft_ready', 'draft_failed'}.contains(status);

  /// Сервер сейчас что-то делает — экран письма сам перечитывает его, пока статус не сменится
  bool get busy => status == 'drafting' || status == 'sending';

  bool get isUrgent {
    final u = urgency.toLowerCase().trim();
    return u == 'высокая' || u == 'high';
  }

  bool get hasDraft =>
      draft.trim().isNotEmpty || status == 'draft_ready' || status == 'drafting';

  bool get canAddToCalendar =>
      meetingStart.isNotEmpty && calendarEventId.isEmpty;
}

/// Подписанный сервером предпросмотр отправки из GET /api/emails/{id}/preview
class MailPreview {
  MailPreview({
    required this.messageId,
    required this.accountId,
    required this.revision,
    required this.from,
    required this.to,
    required this.subject,
    required this.draft,
    required this.previewToken,
  });

  factory MailPreview.fromJson(Map<String, dynamic> j) => MailPreview(
    messageId: (j['message_id'] as num).toInt(),
    accountId: (j['account_id'] as num? ?? 0).toInt(),
    revision: (j['revision'] as num? ?? 1).toInt(),
    from: j['from'] as String? ?? '',
    to: j['to'] as String? ?? '',
    subject: j['subject'] as String? ?? '',
    draft: j['draft'] as String? ?? '',
    previewToken: j['preview_token'] as String? ?? '',
  );

  final int messageId;
  final int accountId;
  final int revision;
  final String from;
  final String to;
  final String subject;
  final String draft;
  final String previewToken;
}

/// Событие календаря из GET /api/calendar или /api/calendar/events
class CalendarEvent {
  CalendarEvent({
    this.id = '',
    required this.title,
    required this.start,
    required this.end,
    required this.weekday,
    this.description = '',
    this.timezone = '',
    this.source = '',
    this.sourceRef = '',
    this.revision = 1,
    this.free = false,
  });

  factory CalendarEvent.fromJson(Map<String, dynamic> j) => CalendarEvent(
    id: j['id'] as String? ?? '',
    title: j['title'] as String? ?? '',
    start: j['start'] as String? ?? '',
    end: j['end'] as String? ?? '',
    weekday: j['weekday'] as String? ?? '',
    description: j['description'] as String? ?? '',
    timezone: j['timezone'] as String? ?? '',
    source: j['source'] as String? ?? '',
    sourceRef: j['source_ref'] as String? ?? '',
    revision: (j['revision'] as num?)?.toInt() ?? 1,
    free: j['free'] as bool? ?? false,
  );

  final String id;
  final String title;
  final String start;
  final String end;
  final String weekday;
  final String description;
  final String timezone;
  final String source;
  final String sourceRef;
  final int revision;
  final bool free;
}

class CalendarConflictResult {
  CalendarConflictResult({required this.hasConflicts, required this.conflicts});

  factory CalendarConflictResult.fromJson(Map<String, dynamic> j) =>
      CalendarConflictResult(
        hasConflicts: j['has_conflicts'] as bool? ?? false,
        conflicts: ((j['conflicts'] as List?) ?? const [])
            .map((e) => CalendarEvent.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  final bool hasConflicts;
  final List<CalendarEvent> conflicts;
}

class FreeSlot {
  FreeSlot({required this.start, required this.end});

  factory FreeSlot.fromJson(Map<String, dynamic> j) => FreeSlot(
    start: j['start'] as String? ?? '',
    end: j['end'] as String? ?? '',
  );

  final String start;
  final String end;
}

/// Событие из ленты GET /api/events
class AppEvent {
  AppEvent({
    required this.id,
    required this.type,
    required this.uid,
    this.accountId = 0,
    this.from = '',
    this.subject = '',
    this.status = '',
    this.text = '',
    this.important = false,
  });

  AppEvent.resync() : this(id: 0, type: 'resync', uid: 0);

  factory AppEvent.fromJson(Map<String, dynamic> j) => AppEvent(
    id: (j['id'] as num).toInt(),
    type: j['type'] as String? ?? '',
    uid: (j['uid'] as num? ?? 0).toInt(),
    accountId: (j['account_id'] as num? ?? 0).toInt(),
    from: j['from'] as String? ?? '',
    subject: j['subject'] as String? ?? '',
    status: j['status'] as String? ?? '',
    text: j['text'] as String? ?? '',
    important: j['important'] as bool? ?? false,
  );

  final int id;
  final String type;
  final int uid;
  final int accountId;
  final String from;
  final String subject;
  final String status;
  final String text;
  final bool important;
}

// --- Settings ---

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

  factory UserSettings.fromJson(Map<String, dynamic> j) {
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
      requireSendConfirmation:
          auto['require_send_confirmation'] as bool? ?? true,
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

// --- Mail Accounts ---

class AccountSyncState {
  AccountSyncState({
    this.status = 'idle',
    this.lastAttemptAt = '',
    this.lastSuccessAt = '',
    this.lastErrorCode = '',
    this.lastError = '',
    this.consecutiveErrors = 0,
    this.syncedMessages = 0,
    this.pendingAi = 0,
  });

  factory AccountSyncState.fromJson(Map<String, dynamic> j) => AccountSyncState(
    status: j['status'] as String? ?? 'idle',
    lastAttemptAt: j['last_attempt_at'] as String? ?? '',
    lastSuccessAt: j['last_success_at'] as String? ?? '',
    lastErrorCode: j['last_error_code'] as String? ?? '',
    lastError: j['last_error'] as String? ?? '',
    consecutiveErrors: (j['consecutive_errors'] as num?)?.toInt() ?? 0,
    syncedMessages: (j['synced_messages'] as num?)?.toInt() ?? 0,
    pendingAi: (j['pending_ai'] as num?)?.toInt() ?? 0,
  );

  final String status;
  final String lastAttemptAt;
  final String lastSuccessAt;
  final String lastErrorCode;
  final String lastError;
  final int consecutiveErrors;
  final int syncedMessages;
  final int pendingAi;
}

class MailAccount {
  MailAccount({
    required this.id,
    required this.provider,
    required this.displayName,
    required this.sender,
    this.enabled = true,
    this.isDefault = false,
    this.archived = false,
    this.imapHost = '',
    this.imapPort = 993,
    this.imapUsername = '',
    this.hasImapPassword = false,
    this.smtpHost = '',
    this.smtpPort = 465,
    this.smtpUsername = '',
    this.hasSmtpPassword = false,
    this.folder = 'INBOX',
    this.syncIntervalSeconds = 120,
    this.maxPerSync = 20,
    this.configRevision = 1,
    AccountSyncState? sync,
  }) : sync = sync ?? AccountSyncState();

  factory MailAccount.fromJson(Map<String, dynamic> j) => MailAccount(
    id: (j['id'] as num).toInt(),
    provider: j['provider'] as String? ?? 'imap',
    displayName: j['display_name'] as String? ?? '',
    sender: j['sender'] as String? ?? '',
    enabled: j['enabled'] as bool? ?? true,
    isDefault: j['is_default'] as bool? ?? false,
    archived: j['archived'] as bool? ?? false,
    imapHost: j['imap_host'] as String? ?? '',
    imapPort: (j['imap_port'] as num?)?.toInt() ?? 993,
    imapUsername: j['imap_username'] as String? ?? '',
    hasImapPassword: j['has_imap_password'] as bool? ?? false,
    smtpHost: j['smtp_host'] as String? ?? '',
    smtpPort: (j['smtp_port'] as num?)?.toInt() ?? 465,
    smtpUsername: j['smtp_username'] as String? ?? '',
    hasSmtpPassword: j['has_smtp_password'] as bool? ?? false,
    folder: j['folder'] as String? ?? 'INBOX',
    syncIntervalSeconds: (j['sync_interval_seconds'] as num?)?.toInt() ?? 120,
    maxPerSync: (j['max_per_sync'] as num?)?.toInt() ?? 20,
    configRevision: (j['config_revision'] as num?)?.toInt() ?? 1,
    sync: j['sync'] is Map<String, dynamic>
        ? AccountSyncState.fromJson(j['sync'] as Map<String, dynamic>)
        : AccountSyncState(),
  );

  final int id;
  final String provider;
  final String displayName;
  final String sender;
  final bool enabled;
  final bool isDefault;
  final bool archived;
  final String imapHost;
  final int imapPort;
  final String imapUsername;
  final bool hasImapPassword;
  final String smtpHost;
  final int smtpPort;
  final String smtpUsername;
  final bool hasSmtpPassword;
  final String folder;
  final int syncIntervalSeconds;
  final int maxPerSync;
  final int configRevision;
  final AccountSyncState sync;

  String get label => displayName.isNotEmpty ? displayName : sender;
}

class ConnectionEndpointResult {
  ConnectionEndpointResult({
    this.tested = false,
    this.ok = false,
    this.code = '',
    this.message = '',
  });

  factory ConnectionEndpointResult.fromJson(Map<String, dynamic> j) =>
      ConnectionEndpointResult(
        tested: j['tested'] as bool? ?? false,
        ok: j['ok'] as bool? ?? false,
        code: j['code'] as String? ?? '',
        message: j['message'] as String? ?? '',
      );

  final bool tested;
  final bool ok;
  final String code;
  final String message;
}

class ConnectionTestResult {
  ConnectionTestResult({
    required this.accountId,
    required this.ok,
    required this.imap,
    required this.smtp,
  });

  factory ConnectionTestResult.fromJson(Map<String, dynamic> j) =>
      ConnectionTestResult(
        accountId: (j['account_id'] as num?)?.toInt() ?? 0,
        ok: j['ok'] as bool? ?? false,
        imap: ConnectionEndpointResult.fromJson(
          j['imap'] as Map<String, dynamic>? ?? const {},
        ),
        smtp: ConnectionEndpointResult.fromJson(
          j['smtp'] as Map<String, dynamic>? ?? const {},
        ),
      );

  final int accountId;
  final bool ok;
  final ConnectionEndpointResult imap;
  final ConnectionEndpointResult smtp;
}

// --- Durable Jobs & Outbox Monitoring ---

class DurableJob {
  DurableJob({
    required this.id,
    this.accountId = 0,
    this.messageId = 0,
    required this.kind,
    this.priority = 0,
    required this.status,
    this.attempts = 0,
    this.maxAttempts = 1,
    this.runAtMs = 0,
    this.leaseUntilMs = 0,
    this.workerId = '',
    this.cancelRequested = false,
    this.errorCode = '',
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  factory DurableJob.fromJson(Map<String, dynamic> j) => DurableJob(
    id: (j['id'] as num).toInt(),
    accountId: (j['account_id'] as num?)?.toInt() ?? 0,
    messageId: (j['message_id'] as num?)?.toInt() ?? 0,
    kind: j['kind'] as String? ?? '',
    priority: (j['priority'] as num?)?.toInt() ?? 0,
    status: j['status'] as String? ?? '',
    attempts: (j['attempts'] as num?)?.toInt() ?? 0,
    maxAttempts: (j['max_attempts'] as num?)?.toInt() ?? 1,
    runAtMs: (j['run_at_ms'] as num?)?.toInt() ?? 0,
    leaseUntilMs: (j['lease_until_ms'] as num?)?.toInt() ?? 0,
    workerId: j['worker_id'] as String? ?? '',
    cancelRequested: j['cancel_requested'] as bool? ?? false,
    errorCode: j['error_code'] as String? ?? '',
    createdAtMs: (j['created_at_ms'] as num?)?.toInt() ?? 0,
    updatedAtMs: (j['updated_at_ms'] as num?)?.toInt() ?? 0,
  );

  final int id;
  final int accountId;
  final int messageId;
  final String kind;
  final int priority;
  final String status;
  final int attempts;
  final int maxAttempts;
  final int runAtMs;
  final int leaseUntilMs;
  final String workerId;
  final bool cancelRequested;
  final String errorCode;
  final int createdAtMs;
  final int updatedAtMs;

  bool get canCancel =>
      !cancelRequested &&
      const {'pending', 'running', 'retrying'}.contains(status);
}

class JobAttempt {
  JobAttempt({
    required this.attempt,
    required this.workerId,
    required this.startedAtMs,
    required this.finishedAtMs,
    required this.outcome,
    required this.errorCode,
  });

  factory JobAttempt.fromJson(Map<String, dynamic> j) => JobAttempt(
    attempt: (j['attempt'] as num?)?.toInt() ?? 1,
    workerId: j['worker_id'] as String? ?? '',
    startedAtMs: (j['started_at_ms'] as num?)?.toInt() ?? 0,
    finishedAtMs: (j['finished_at_ms'] as num?)?.toInt() ?? 0,
    outcome: j['outcome'] as String? ?? '',
    errorCode: j['error_code'] as String? ?? '',
  );

  final int attempt;
  final String workerId;
  final int startedAtMs;
  final int finishedAtMs;
  final String outcome;
  final String errorCode;
}

class WorkerInfo {
  WorkerInfo({
    required this.jobId,
    required this.workerId,
    required this.leaseUntilMs,
    required this.heartbeatAtMs,
    required this.expired,
  });

  factory WorkerInfo.fromJson(Map<String, dynamic> j) => WorkerInfo(
    jobId: (j['job_id'] as num?)?.toInt() ?? 0,
    workerId: j['worker_id'] as String? ?? '',
    leaseUntilMs: (j['lease_until_ms'] as num?)?.toInt() ?? 0,
    heartbeatAtMs: (j['heartbeat_at_ms'] as num?)?.toInt() ?? 0,
    expired: j['expired'] as bool? ?? false,
  );

  final int jobId;
  final String workerId;
  final int leaseUntilMs;
  final int heartbeatAtMs;
  final bool expired;
}

class JobsSnapshot {
  JobsSnapshot({
    required this.jobs,
    required this.counts,
    required this.retries,
    required this.lastStartedAtMs,
  });

  factory JobsSnapshot.fromJson(Map<String, dynamic> j) {
    final rawCounts = j['counts'] as Map<String, dynamic>? ?? const {};
    final counts = <String, int>{
      for (final e in rawCounts.entries) e.key: (e.value as num).toInt(),
    };
    return JobsSnapshot(
      jobs: ((j['jobs'] as List?) ?? const [])
          .map((e) => DurableJob.fromJson(e as Map<String, dynamic>))
          .toList(),
      counts: counts,
      retries: (j['retries'] as num?)?.toInt() ?? 0,
      lastStartedAtMs: (j['last_started_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final List<DurableJob> jobs;
  final Map<String, int> counts;
  final int retries;
  final int lastStartedAtMs;

  int count(String status) => counts[status] ?? 0;
  int get activeTotal => count('running') + count('pending') + count('retrying');
}

class OutboxDelivery {
  OutboxDelivery({
    required this.eventId,
    required this.status,
    required this.attempts,
    required this.lastAttemptAt,
    required this.ackedAt,
  });

  factory OutboxDelivery.fromJson(Map<String, dynamic> j) => OutboxDelivery(
    eventId: (j['event_id'] as num?)?.toInt() ?? 0,
    status: j['status'] as String? ?? '',
    attempts: (j['attempts'] as num?)?.toInt() ?? 0,
    lastAttemptAt: (j['last_attempt_at'] as num?)?.toInt() ?? 0,
    ackedAt: (j['acked_at'] as num?)?.toInt() ?? 0,
  );

  final int eventId;
  final String status;
  final int attempts;
  final int lastAttemptAt;
  final int ackedAt;
}

// --- Sessions, Setup & Backup ---

class SessionInfo {
  SessionInfo({
    required this.id,
    required this.deviceLabel,
    required this.createdAt,
    required this.expiresAt,
    required this.current,
  });

  factory SessionInfo.fromJson(Map<String, dynamic> j) => SessionInfo(
    id: (j['id'] as num).toInt(),
    deviceLabel: j['device_label'] as String? ?? 'Web / Client',
    createdAt: DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal(),
    expiresAt: DateTime.tryParse(j['expires_at'] as String? ?? '')?.toLocal(),
    current: j['current'] as bool? ?? false,
  );

  final int id;
  final String deviceLabel;
  final DateTime? createdAt;
  final DateTime? expiresAt;
  final bool current;
}

class SetupStatus {
  SetupStatus({
    required this.initialized,
    required this.multiUserEnabled,
    required this.version,
  });

  factory SetupStatus.fromJson(Map<String, dynamic> j) => SetupStatus(
    initialized: j['initialized'] as bool? ?? true,
    multiUserEnabled: j['multi_user_enabled'] as bool? ?? false,
    version: j['version'] as String? ?? '0.5.0',
  );

  final bool initialized;
  final bool multiUserEnabled;
  final String version;
}

class BackupStatus {
  BackupStatus({
    required this.version,
    required this.schemaVersion,
    required this.accountsActive,
    required this.accountsArchived,
    required this.messagesCount,
    required this.outboxEvents,
    required this.activeJobs,
    required this.deadJobs,
    required this.backupCommand,
    required this.restoreCommand,
  });

  factory BackupStatus.fromJson(Map<String, dynamic> j) => BackupStatus(
    version: j['version'] as String? ?? '0.5.0',
    schemaVersion: (j['schema_version'] as num?)?.toInt() ?? 0,
    accountsActive: (j['accounts_active'] as num?)?.toInt() ?? 0,
    accountsArchived: (j['accounts_archived'] as num?)?.toInt() ?? 0,
    messagesCount: (j['messages_count'] as num?)?.toInt() ?? 0,
    outboxEvents: (j['outbox_events'] as num?)?.toInt() ?? 0,
    activeJobs: (j['active_jobs'] as num?)?.toInt() ?? 0,
    deadJobs: (j['dead_jobs'] as num?)?.toInt() ?? 0,
    backupCommand: j['backup_command'] as String? ?? './secretary.ps1 backup',
    restoreCommand:
        j['restore_command'] as String? ?? './secretary.ps1 restore <dir>',
  );

  final String version;
  final int schemaVersion;
  final int accountsActive;
  final int accountsArchived;
  final int messagesCount;
  final int outboxEvents;
  final int activeJobs;
  final int deadJobs;
  final String backupCommand;
  final String restoreCommand;
}
