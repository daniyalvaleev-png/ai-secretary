import '../../../entities/telegram/telegram.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';

/// Привязка чата в Telegram к аккаунту.
class TelegramLinkController extends Controller {
  TelegramLinkController(this._telegram, {required this.onNotice});

  final TelegramRepository _telegram;
  final void Function(Phrase notice) onNotice;

  TelegramStatus? _status;
  TelegramLinkToken? _pendingLink;
  String? _error;
  bool _busy = false;
  int _request = 0;

  TelegramStatus? get status => _status;

  /// Выданный, но ещё не использованный код.
  TelegramLinkToken? get pendingLink => _pendingLink;
  String? get error => _error;
  bool get busy => _busy;

  Future<void> load() async {
    final request = ++_request;
    try {
      final status = await _telegram.status();
      if (request != _request) return;
      update(() {
        _status = status;
        if (status?.activeTokenExpiresAt == null) _pendingLink = null;
        _error = null;
      });
    } on AppFailure catch (e) {
      if (request != _request || e.isSessionChanged) return;
      update(() => _error = e.message);
    } catch (_) {
      // Telegram необязателен: непонятный ответ не должен ломать настройки.
    }
  }

  Future<void> createLink() => _change(() async {
    final link = await _telegram.createLink();
    final status = await _telegram.status();
    _pendingLink = link;
    _status = status ?? _status;
    return const Phrase(
      'Одноразовый код привязки создан (действует 10 мин)',
      'One-time link code generated (valid 10 min)',
    );
  });

  Future<void> unlink() => _change(() async {
    await _telegram.unlink();
    final status = await _telegram.status();
    _pendingLink = null;
    _status = status ?? _status;
    return const Phrase('Telegram отключён', 'Telegram disconnected');
  });

  Future<void> _change(Future<Phrase> Function() action) async {
    if (_busy) return;
    _request++;
    update(() {
      _busy = true;
      _error = null;
    });
    try {
      final notice = await action();
      if (!isDisposed) onNotice(notice);
    } on AppFailure catch (e) {
      _error = e.message;
    } finally {
      update(() => _busy = false);
    }
  }
}
