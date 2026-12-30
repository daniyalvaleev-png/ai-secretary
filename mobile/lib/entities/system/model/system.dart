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
