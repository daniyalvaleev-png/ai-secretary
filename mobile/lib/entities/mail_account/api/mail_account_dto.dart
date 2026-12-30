import '../model/mail_account.dart';

AccountSyncState accountSyncStateFromJson(Map<String, dynamic> j) =>
    AccountSyncState(
      status: j['status'] as String? ?? 'idle',
      lastAttemptAt: j['last_attempt_at'] as String? ?? '',
      lastSuccessAt: j['last_success_at'] as String? ?? '',
      lastErrorCode: j['last_error_code'] as String? ?? '',
      lastError: j['last_error'] as String? ?? '',
      consecutiveErrors: (j['consecutive_errors'] as num?)?.toInt() ?? 0,
      syncedMessages: (j['synced_messages'] as num?)?.toInt() ?? 0,
      pendingAi: (j['pending_ai'] as num?)?.toInt() ?? 0,
    );

MailAccount mailAccountFromJson(Map<String, dynamic> j) => MailAccount(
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
  syncMode: j['sync_mode'] as String? ?? 'all',
  initialBackfillDays: (j['initial_backfill_days'] as num?)?.toInt() ?? 30,
  sentFolder: j['sent_folder'] as String? ?? '',
  trustedAuthHosts: j['trusted_auth_hosts'] as String? ?? '',
  syncIntervalSeconds: (j['sync_interval_seconds'] as num?)?.toInt() ?? 120,
  maxPerSync: (j['max_per_sync'] as num?)?.toInt() ?? 20,
  configRevision: (j['config_revision'] as num?)?.toInt() ?? 1,
  sync: j['sync'] is Map<String, dynamic>
      ? accountSyncStateFromJson(j['sync'] as Map<String, dynamic>)
      : AccountSyncState(),
);

ConnectionEndpointResult connectionEndpointResultFromJson(
  Map<String, dynamic> j,
) => ConnectionEndpointResult(
  tested: j['tested'] as bool? ?? false,
  ok: j['ok'] as bool? ?? false,
  code: j['code'] as String? ?? '',
  message: j['message'] as String? ?? '',
);

ConnectionTestResult connectionTestResultFromJson(Map<String, dynamic> j) =>
    ConnectionTestResult(
      accountId: (j['account_id'] as num?)?.toInt() ?? 0,
      ok: j['ok'] as bool? ?? false,
      imap: connectionEndpointResultFromJson(
        j['imap'] as Map<String, dynamic>? ?? const {},
      ),
      smtp: connectionEndpointResultFromJson(
        j['smtp'] as Map<String, dynamic>? ?? const {},
      ),
    );
