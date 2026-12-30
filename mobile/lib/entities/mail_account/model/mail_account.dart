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
    this.syncMode = 'all',
    this.initialBackfillDays = 30,
    this.sentFolder = '',
    this.trustedAuthHosts = '',
    this.syncIntervalSeconds = 120,
    this.maxPerSync = 20,
    this.configRevision = 1,
    AccountSyncState? sync,
  }) : sync = sync ?? AccountSyncState();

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
  final String syncMode;
  final int initialBackfillDays;
  final String sentFolder;
  final String trustedAuthHosts;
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

  final int accountId;
  final bool ok;
  final ConnectionEndpointResult imap;
  final ConnectionEndpointResult smtp;
}
