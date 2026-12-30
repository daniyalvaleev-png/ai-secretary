class TelegramStatus {
  TelegramStatus({
    this.configured = false,
    this.serviceStatus = 'disabled',
    this.botUsername = '',
    this.linked = false,
    this.relinkRequired = false,
    this.bindingId = '',
    this.linkedAt,
    this.lastSeenAt,
    this.activeTokenExpiresAt,
  });

  final bool configured;
  final String serviceStatus;
  final String botUsername;
  final bool linked;
  final bool relinkRequired;
  final String bindingId;
  final DateTime? linkedAt;
  final DateTime? lastSeenAt;
  final DateTime? activeTokenExpiresAt;
}

class TelegramLinkToken {
  TelegramLinkToken({
    required this.code,
    this.deepLink = '',
    this.botUsername = '',
    this.expiresAt,
    this.ttlSeconds = 600,
  });

  final String code;
  final String deepLink;
  final String botUsername;
  final DateTime? expiresAt;
  final int ttlSeconds;
}
