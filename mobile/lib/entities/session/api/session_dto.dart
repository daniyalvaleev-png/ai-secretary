import '../model/session.dart';

SessionInfo sessionInfoFromJson(Map<String, dynamic> j) => SessionInfo(
  id: (j['id'] as num).toInt(),
  deviceLabel: j['device_label'] as String? ?? 'Web / Client',
  createdAt: DateTime.tryParse(j['created_at'] as String? ?? '')?.toLocal(),
  expiresAt: DateTime.tryParse(j['expires_at'] as String? ?? '')?.toLocal(),
  current: j['current'] as bool? ?? false,
);

SetupStatus setupStatusFromJson(Map<String, dynamic> j) => SetupStatus(
  initialized: j['initialized'] as bool? ?? true,
  multiUserEnabled: j['multi_user_enabled'] as bool? ?? false,
  version: j['version'] as String? ?? '0.5.0',
);
