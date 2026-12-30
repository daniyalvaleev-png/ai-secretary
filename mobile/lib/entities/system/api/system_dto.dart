import '../model/system.dart';

BackupStatus backupStatusFromJson(Map<String, dynamic> j) => BackupStatus(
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
