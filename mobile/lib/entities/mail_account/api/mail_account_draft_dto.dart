import '../model/mail_account_draft.dart';

Map<String, dynamic> mailAccountDraftToJson(
  MailAccountDraft d, {
  required bool isNew,
}) => {
  if (isNew) 'provider': 'imap',
  'display_name': d.displayName,
  'sender': d.sender,
  'imap_host': d.imapHost,
  'imap_port': d.imapPort,
  'imap_username': d.imapUsername,
  if (d.imapPassword.isNotEmpty) 'imap_password': d.imapPassword,
  if (!isNew && d.clearImapPassword) 'clear_imap_password': true,
  'smtp_host': d.smtpHost,
  'smtp_port': d.smtpPort,
  'smtp_username': d.smtpUsername,
  if (d.smtpPassword.isNotEmpty) 'smtp_password': d.smtpPassword,
  if (!isNew && d.clearSmtpPassword) 'clear_smtp_password': true,
  'folder': ?d.folder,
  'sync_mode': ?d.syncMode,
  'initial_backfill_days': ?d.initialBackfillDays,
  'sent_folder': ?d.sentFolder,
  'trusted_auth_hosts': ?d.trustedAuthHosts,
  'sync_interval_seconds': d.syncIntervalSeconds,
  if (d.makeDefault) 'is_default': true,
};
