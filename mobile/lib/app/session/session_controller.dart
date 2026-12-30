import '../../entities/session/session.dart';
import '../../entities/user_settings/user_settings.dart';
import '../../shared/core/app_failure.dart';
import '../../shared/core/controller.dart';
import '../../shared/i18n/l10n.dart';

sealed class SessionState {
  const SessionState();
}

/// Приложение только открылось и ищет сохранённую сессию.
class SessionRestoring extends SessionState {
  const SessionRestoring();
}

class SignedOut extends SessionState {
  const SignedOut();
}

class SignedIn extends SessionState {
  const SignedIn(this.login);

  final String login;
}

/// Сессия цела, но работать с ней сейчас нельзя.
class SessionUnavailable extends SessionState {
  const SessionUnavailable(this.reason);

  final Phrase reason;
}

/// Жизнь сессии от запуска приложения до выхода.
///
/// Главное правило: сбой сети не равен выходу. Сессию стирает только ответ 401
/// или сам пользователь.
class SessionController extends Controller {
  SessionController({
    required this._auth,
    required this._settingsRepository,
    required this._onSessionEnded,
  }) {
    _auth.onSessionLost = _forget;
  }

  final AuthRepository _auth;
  final SettingsRepository _settingsRepository;

  /// Вызывается до смены состояния: пора закрыть открытые поверх окна.
  final void Function() _onSessionEnded;

  SessionState _state = const SessionRestoring();
  UserSettings _settings = UserSettings();

  /// Меняется при каждом входе и выходе. Ответ, начатый в прошлой сессии,
  /// к новой не относится.
  int _epoch = 0;

  SessionState get state => _state;
  UserSettings get settings => _settings;

  Future<void> restore() async {
    final epoch = ++_epoch;
    update(() => _state = const SessionRestoring());
    SessionState next;
    var settings = UserSettings();
    try {
      final login = await _auth.restore();
      if (login == null) {
        next = const SignedOut();
      } else {
        settings = await _settingsRepository.load();
        next = SignedIn(login);
      }
    } on SessionStorageFailure {
      next = const SessionUnavailable(
        Phrase(
          'Защищённое хранилище недоступно. Повторите попытку.',
          'Protected storage unavailable. Retry.',
        ),
      );
    } on AppFailure catch (e) {
      next = e.isUnauthorized
          ? const SignedOut()
          : SessionUnavailable(Phrase.plain(e.message));
    } catch (_) {
      next = SessionUnavailable(_serverUnavailable);
    }
    if (epoch != _epoch) return;
    update(() {
      _state = next;
      _settings = settings;
    });
  }

  Phrase get _serverUnavailable => Phrase(
    'Сервер временно недоступен (${_auth.serverAddress})',
    'Server temporarily unavailable (${_auth.serverAddress})',
  );

  /// Завершает вход. Ошибка хранилища выбрасывается: её покажет форма входа.
  Future<void> completeSignIn(String login) async {
    final epoch = ++_epoch;
    await _auth.remember();
    try {
      await _auth.identify();
      final settings = await _settingsRepository.load();
      if (epoch != _epoch) return;
      update(() {
        _state = SignedIn(login);
        _settings = settings;
      });
    } catch (_) {
      if (epoch != _epoch) return;
      update(
        () => _state = const SessionUnavailable(
          Phrase('Не удалось загрузить настройки', 'Could not load settings'),
        ),
      );
    }
  }

  /// Ответы на запросы приходят не по порядку: старая версия настроек не должна
  /// вытеснить новую.
  void applySettings(UserSettings updated) {
    if (_state is! SignedIn || updated.version < _settings.version) return;
    update(() => _settings = updated);
  }

  /// `null` — вышли. Иначе причина, по которой сервер не подтвердил выход.
  Future<String?> signOut() => _signOutWith(_auth.signOut);

  Future<String?> signOutEverywhere() => _signOutWith(_auth.signOutEverywhere);

  Future<String?> _signOutWith(Future<void> Function() request) async {
    try {
      await request();
    } on AppFailure catch (e) {
      return e.message;
    } catch (_) {
      return _serverUnavailable.ru;
    }
    await _forget();
    return null;
  }

  /// Стирает сессию только на этом устройстве, без ответа сервера.
  Future<void> signOutLocally() async {
    if (!_auth.sessionBelongsToServer) return _forget();
    final error = await signOut();
    if (error != null) {
      update(() => _state = SessionUnavailable(Phrase.plain(error)));
    }
  }

  Future<void> _forget() async {
    _epoch++;
    final clearing = _auth.forget();
    _onSessionEnded();
    update(() {
      _state = const SignedOut();
      _settings = UserSettings();
    });
    try {
      await clearing;
    } on SessionStorageFailure {
      update(
        () => _state = const SessionUnavailable(
          Phrase(
            'Не удалось очистить защищённую сессию',
            'Could not clear protected session',
          ),
        ),
      );
    }
  }
}
