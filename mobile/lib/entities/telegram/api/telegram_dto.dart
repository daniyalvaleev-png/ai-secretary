import '../model/telegram.dart';

TelegramStatus telegramStatusFromJson(Map<String, dynamic> j) => TelegramStatus(
  configured: j['configured'] as bool? ?? false,
  serviceStatus: j['service_status'] as String? ?? 'disabled',
  botUsername: j['bot_username'] as String? ?? '',
  linked: j['linked'] as bool? ?? false,
  relinkRequired: j['relink_required'] as bool? ?? false,
  bindingId: j['binding_id'] as String? ?? '',
  linkedAt: DateTime.tryParse(j['linked_at'] as String? ?? '')?.toLocal(),
  lastSeenAt: DateTime.tryParse(j['last_seen_at'] as String? ?? '')?.toLocal(),
  activeTokenExpiresAt: DateTime.tryParse(
    j['active_token_expires_at'] as String? ?? '',
  )?.toLocal(),
);

TelegramLinkToken telegramLinkTokenFromJson(Map<String, dynamic> j) =>
    TelegramLinkToken(
      code: j['code'] as String? ?? '',
      deepLink: j['deep_link'] as String? ?? '',
      botUsername: j['bot_username'] as String? ?? '',
      expiresAt: DateTime.tryParse(j['expires_at'] as String? ?? '')?.toLocal(),
      ttlSeconds: (j['ttl_seconds'] as num?)?.toInt() ?? 600,
    );
