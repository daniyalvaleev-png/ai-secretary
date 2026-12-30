/// Настройки ящика, готовые к отправке на сервер.
///
/// Пароли уходят только в одну сторону: сервер их хранит, но не возвращает,
/// поэтому пустой пароль означает «оставить прежний».
class MailAccountDraft {
  const MailAccountDraft({
    required this.sender,
    required this.displayName,
    required this.imapHost,
    required this.imapPort,
    required this.imapUsername,
    this.imapPassword = '',
    this.clearImapPassword = false,
    required this.smtpHost,
    required this.smtpPort,
    required this.smtpUsername,
    this.smtpPassword = '',
    this.clearSmtpPassword = false,
    required this.syncIntervalSeconds,
    this.folder,
    this.syncMode,
    this.initialBackfillDays,
    this.sentFolder,
    this.trustedAuthHosts,
    this.makeDefault = false,
  });

  /// Собирает настройки из полей формы и подставляет разумные значения
  /// вместо пустых и нечисловых.
  factory MailAccountDraft.fromForm({
    required String sender,
    required String displayName,
    required String imapHost,
    required String imapPort,
    String imapUsername = '',
    String imapPassword = '',
    bool clearImapPassword = false,
    required String smtpHost,
    required String smtpPort,
    String smtpUsername = '',
    String smtpPassword = '',
    bool clearSmtpPassword = false,
    required int syncIntervalSeconds,
    String? folder,
    String? syncMode,
    String? initialBackfillDays,
    String? sentFolder,
    String? trustedAuthHosts,
    bool makeDefault = false,
  }) {
    final address = sender.trim();
    return MailAccountDraft(
      sender: address,
      displayName: displayName.trim(),
      imapHost: imapHost.trim(),
      imapPort: int.tryParse(imapPort.trim()) ?? defaultImapPort,
      imapUsername: _orElse(imapUsername, address),
      imapPassword: imapPassword,
      clearImapPassword: clearImapPassword,
      smtpHost: smtpHost.trim(),
      smtpPort: int.tryParse(smtpPort.trim()) ?? defaultSmtpPort,
      smtpUsername: _orElse(smtpUsername, address),
      smtpPassword: smtpPassword,
      clearSmtpPassword: clearSmtpPassword,
      syncIntervalSeconds: syncIntervalSeconds,
      folder: folder == null ? null : _orElse(folder, 'INBOX'),
      syncMode: syncMode,
      initialBackfillDays: initialBackfillDays == null
          ? null
          : (int.tryParse(initialBackfillDays.trim()) ?? 30).clamp(1, 365),
      sentFolder: sentFolder?.trim(),
      trustedAuthHosts: trustedAuthHosts?.trim(),
      makeDefault: makeDefault,
    );
  }

  static const defaultImapPort = 993;
  static const defaultSmtpPort = 465;

  static String _orElse(String text, String fallback) {
    final trimmed = text.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  /// Проверка на опечатку, а не на соответствие стандарту: точный ответ даст
  /// только попытка подключиться.
  static bool isSenderValid(String sender) => sender.trim().contains('@');

  final String sender;
  final String displayName;
  final String imapHost;
  final int imapPort;
  final String imapUsername;
  final String imapPassword;
  final bool clearImapPassword;
  final String smtpHost;
  final int smtpPort;
  final String smtpUsername;
  final String smtpPassword;
  final bool clearSmtpPassword;
  final int syncIntervalSeconds;
  final String? folder;
  final String? syncMode;
  final int? initialBackfillDays;
  final String? sentFolder;
  final String? trustedAuthHosts;
  final bool makeDefault;
}
