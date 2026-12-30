import '../../../entities/session/session.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';

/// Вход и создание владельца при первом запуске сервера.
class LoginController extends Controller {
  LoginController(this._auth, {required this._onSignedIn});

  static const _storageUnavailable = Phrase(
    'Не удалось открыть защищённое хранилище',
    'Protected storage unavailable',
  );

  final AuthRepository _auth;
  final Future<void> Function(String login) _onSignedIn;

  bool _loading = false;
  bool _registering = false;
  bool _canRegister = false;
  Phrase? _error;

  bool get loading => _loading;

  /// Форма создания владельца вместо формы входа.
  bool get registering => _registering;

  /// Сервер подтвердил, что владельца ещё нет.
  bool get canRegister => _canRegister;
  Phrase? get error => _error;
  String get serverAddress => _auth.serverAddress;

  Future<void> startRegistration({required String server}) => _run(() async {
    _auth.useServer(server);
    final status = await _auth.setupStatus();
    if (status.initialized) {
      _error = const Phrase(
        'Владелец уже создан на этом сервере — выполните вход',
        'An owner already exists. Sign in.',
      );
      return;
    }
    _canRegister = true;
    _registering = true;
  });

  void cancelRegistration() {
    if (_loading) return;
    update(() {
      _registering = false;
      _error = null;
    });
  }

  Future<void> submit({
    required String login,
    required String password,
    required String server,
    String repeatedPassword = '',
    String setupCode = '',
  }) async {
    if (_loading) return;
    final name = login.trim();
    final mistake = _mistakeIn(name, password, repeatedPassword);
    if (mistake != null) {
      update(() => _error = mistake);
      return;
    }
    await _run(() async {
      _auth.useServer(server);
      final owner = _registering
          ? await _auth.createOwner(
              login: name,
              password: password,
              setupCode: setupCode.trim(),
            )
          : await _auth.signIn(login: name, password: password);
      if (!isDisposed) await _onSignedIn(owner);
    });
  }

  Phrase? _mistakeIn(String login, String password, String repeated) {
    if (login.isEmpty || password.isEmpty) {
      return const Phrase('Введи логин и пароль', 'Enter login and password');
    }
    if (!_registering) return null;
    if (!isPasswordLongEnough(password)) {
      return const Phrase(
        'Пароль должен быть не короче 10 символов',
        'Use at least 10 characters',
      );
    }
    if (password != repeated) {
      return const Phrase('Пароли не совпадают', 'Passwords do not match');
    }
    return null;
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_loading) return;
    update(() {
      _loading = true;
      _error = null;
    });
    try {
      await action();
    } on AppFailure catch (e) {
      _error = Phrase.plain(e.message);
    } catch (_) {
      _error = _storageUnavailable;
    } finally {
      update(() => _loading = false);
    }
  }
}
