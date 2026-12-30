import '../core/app_failure.dart';

/// Классификация ошибок клиента, чтобы отличать отзыв сессии (401) от временного сетевого сбоя.
enum ApiErrorKind {
  unauthorized,
  network,
  timeout,
  server,
  client,
  invalidResponse,
}

/// Ошибка обмена со шлюзом.
class ApiException implements AppFailure {
  ApiException(
    this.statusCode,
    this.message, {
    this.kind = ApiErrorKind.client,
    this.code = '',
  });

  final int statusCode;
  @override
  final String message;
  final ApiErrorKind kind;
  final String code;

  @override
  bool get isUnauthorized =>
      kind == ApiErrorKind.unauthorized || statusCode == 401;

  @override
  bool get isTransientNetwork =>
      kind == ApiErrorKind.network || kind == ApiErrorKind.timeout;

  @override
  bool get isConflict => statusCode == 409;

  @override
  bool get isSessionChanged => code == 'session_changed';

  bool get isNotFound => statusCode == 404;

  bool get isServerError => kind == ApiErrorKind.server || statusCode >= 500;

  @override
  String toString() => message;
}
