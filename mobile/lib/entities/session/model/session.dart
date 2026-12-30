class SessionInfo {
  SessionInfo({
    required this.id,
    required this.deviceLabel,
    required this.createdAt,
    required this.expiresAt,
    required this.current,
  });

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

  final bool initialized;
  final bool multiUserEnabled;
  final String version;
}
