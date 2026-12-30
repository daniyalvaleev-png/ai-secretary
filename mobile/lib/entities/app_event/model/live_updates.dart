import 'dart:async';

import '../../../shared/core/app_failure.dart';
import '../../../shared/core/cancel_token.dart';
import 'app_event.dart';
import 'event_feed.dart';

/// Слушает ленту событий и раздаёт их экранам через [stream].
///
/// Цикл такой: «что нового после N?» → сервер отвечает сразу или через ≤25 секунд →
/// раздаём события → спрашиваем снова. Если шлюз недоступен — пробуем раз в 5 секунд.
class LiveUpdates {
  LiveUpdates(this._feed, {this._cursors});

  final EventFeed _feed;

  /// Без хранилища лента каждый раз начинается с текущего момента.
  final EventCursorStore? _cursors;
  int? _ackPending;

  final _controller = StreamController<AppEvent>.broadcast();
  bool _running = false;
  int? _last;
  Timer? _pause;
  Completer<void>? _pauseDone;
  CancelToken? _pollCancel;

  Stream<AppEvent> get stream => _controller.stream;

  void start() {
    if (_running) return;
    _running = true;
    _loop();
  }

  void stop() {
    _running = false;
    _pollCancel?.cancel();
    _pollCancel = null;
    _pause?.cancel();
    if (_pauseDone?.isCompleted == false) _pauseDone!.complete();
  }

  void dispose() {
    stop();
    _controller.close();
  }

  /// Пауза, которую можно прервать из stop() — чтобы не висели таймеры после выхода
  Future<void> _sleep(Duration d) {
    if (!_running) return Future<void>.value();
    final done = _pauseDone = Completer<void>();
    _pause = Timer(d, () {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  Future<void> _loop() async {
    while (_running) {
      try {
        if (_last == null) {
          await _findStart();
        } else {
          await _pollOnce();
        }
      } on AppFailure catch (e) {
        // Сессия отозвана/истекла или цикл остановлен — не планируем новых таймеров
        if (!_running || e.isUnauthorized) break;
        await _sleep(const Duration(seconds: 5));
      } catch (_) {
        if (!_running) break;
        await _sleep(const Duration(seconds: 5));
      }
    }
    _running = false;
  }

  /// Старые события не нужны: начинаем с сохранённого места или с текущего момента.
  Future<void> _findStart() async {
    final batch = await _feed.tail(cancelToken: _pollCancel = CancelToken());
    if (!_running) return;
    final cursors = batch.durable ? _cursors : null;
    final saved = await cursors?.readCursor();
    _ackPending = await cursors?.readPendingAck();
    _last = saved ?? batch.lastId;
  }

  Future<void> _pollOnce() async {
    final previous = _last!;
    final batch = await _feed.after(
      previous,
      cancelToken: _pollCancel = CancelToken(),
    );
    if (!_running) return;

    // Нумерация пошла сначала или буфер переполнился — перечитаем снимок
    final restarted = batch.resyncRequired || batch.lastId < previous;
    if (restarted) _controller.add(AppEvent.resync());
    _last = batch.lastId;
    for (final event in batch.events) {
      if (restarted || event.id > previous) _controller.add(event);
    }
    if (batch.durable) await _remember(batch);
    // Пустой ответ пришёл — небольшая пауза, чтобы не долбить сервер,
    // если он вдруг отвечает сразу, а не ждёт
    if (batch.events.isEmpty) await _sleep(const Duration(seconds: 1));
  }

  /// Сначала запоминаем место у себя, потом подтверждаем серверу: после сбоя
  /// событие лучше получить дважды, чем потерять.
  Future<void> _remember(EventBatch batch) async {
    final cursors = _cursors;
    if (cursors == null) return;
    await cursors.saveCursor(batch.lastId);
    if (batch.events.isNotEmpty) {
      _ackPending = batch.lastId;
      await cursors.savePendingAck(batch.lastId);
    }
    final ack = _ackPending;
    if (ack == null || !_running) return;
    try {
      await _feed.acknowledge(ack);
      _ackPending = null;
      await cursors.savePendingAck(null);
    } on AppFailure catch (e) {
      if (e.isUnauthorized) rethrow;
    }
  }
}
