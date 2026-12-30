import '../../../shared/core/cancel_token.dart';
import 'app_event.dart';

/// Порция ленты событий.
class EventBatch {
  const EventBatch({
    this.events = const [],
    required this.lastId,
    this.resyncRequired = false,
    this.durable = false,
  });

  final List<AppEvent> events;
  final int lastId;

  /// Сервер уже забыл часть событий: экранам нужно перечитать данные.
  final bool resyncRequired;

  /// Сервер помнит, что доставлено, и ждёт подтверждений.
  final bool durable;
}

/// Источник событий. Запрос «что нового» ждёт на сервере до появления события.
abstract interface class EventFeed {
  /// Текущий конец ленты, без самих событий.
  Future<EventBatch> tail({CancelToken? cancelToken});

  Future<EventBatch> after(int lastId, {CancelToken? cancelToken});

  Future<void> acknowledge(int lastId);
}

/// Место, где лента была прочитана в прошлый раз.
abstract interface class EventCursorStore {
  Future<int?> readCursor();
  Future<int?> readPendingAck();
  Future<void> saveCursor(int lastId);
  Future<void> savePendingAck(int? lastId);
}
