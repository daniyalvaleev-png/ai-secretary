import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'screens/emails_screen.dart';
import 'screens/login_screen.dart';
import 'ui.dart';

void main() => runApp(SecretaryApp(api: ApiClient()));

const _tokenKey = 'session_token';
const _serverKey = 'server_url';

/// Корень приложения: помнит, вошёл ли пользователь, сохраняет локальную сессию
/// при временной недоступности Core и различает ошибку авторизации (401) от сетевого отказа.
class SecretaryApp extends StatefulWidget {
  const SecretaryApp({super.key, required this.api});

  final ApiClient api;

  @override
  State<SecretaryApp> createState() => _SecretaryAppState();
}

class _SecretaryAppState extends State<SecretaryApp> {
  final _navigator = GlobalKey<NavigatorState>();
  String? _login;
  bool _restoring = true;
  String? _connectionError;

  @override
  void initState() {
    super.initState();
    widget.api.onUnauthorized = _onSessionLost;
    _restoreSession();
  }

  /// Токен и адрес сервера хранятся между запусками (в вебе — в localStorage браузера).
  /// Локальная сессия удаляется ТОЛЬКО при подтверждённом 401, но не при временном сетевом сбое.
  Future<void> _restoreSession() async {
    if (mounted) {
      setState(() {
        _restoring = true;
        _connectionError = null;
      });
    }
    final prefs = await SharedPreferences.getInstance();
    final server = prefs.getString(_serverKey);
    if (server != null && server.isNotEmpty) widget.api.baseUrl = server;

    final saved = prefs.getString(_tokenKey);
    String? login;
    String? connectionError;
    if (saved != null) {
      widget.api.token = saved;
      try {
        login = await widget.api.me(notifyUnauthorized: false);
      } on ApiException catch (e) {
        if (e.isUnauthorized) {
          // Сервер подтвердил, что сессия недействительна или отозвана.
          await prefs.remove(_tokenKey);
          widget.api.token = null;
        } else {
          // Временная недоступность Core, таймаут или 5xx: локальную сессию сохраняем.
          connectionError = e.message;
        }
      } catch (_) {
        connectionError =
            'Сервер временно недоступен (${widget.api.baseUrl})';
      }
    }
    if (!mounted) return;
    setState(() {
      _login = login;
      _connectionError = connectionError;
      _restoring = false;
    });
  }

  Future<void> _onLoggedIn(String login) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, widget.api.token!);
    await prefs.setString(_serverKey, widget.api.baseUrl);
    setState(() {
      _login = login;
      _connectionError = null;
    });
  }

  /// Пытается подтвердить отзыв сессии на сервере.
  /// Возвращает null при подтверждённом выходе или текст ошибки, если сервер не подтвердил logout.
  Future<String?> _logout() async {
    try {
      await widget.api.logout();
    } on ApiException catch (e) {
      return e.message;
    } catch (_) {
      return 'Сервер временно недоступен (${widget.api.baseUrl})';
    }
    await _forgetSession();
    return null;
  }

  /// Принудительная очистка только на текущем устройстве по явному выбору пользователя.
  Future<void> _forceLocalSignOut() async {
    widget.api.token = null;
    await _forgetSession();
  }

  /// Сервер ответил 401 посреди работы — закрываем все экраны и показываем вход
  void _onSessionLost() {
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _forgetSession();
  }

  Future<void> _forgetSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    if (mounted) {
      setState(() {
        _login = null;
        _connectionError = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget home;
    if (_restoring) {
      home = const Scaffold(body: Center(child: CircularProgressIndicator()));
    } else if (_connectionError != null) {
      home = _OfflineSessionScreen(
        message: _connectionError!,
        onRetry: _restoreSession,
        onSignOutLocally: _forceLocalSignOut,
      );
    } else if (_login == null) {
      home = LoginScreen(api: widget.api, onLoggedIn: _onLoggedIn);
    } else {
      home = EmailsScreen(
        api: widget.api,
        login: _login!,
        onLogout: _logout,
        onForceLocalLogout: _forceLocalSignOut,
      );
    }

    return MaterialApp(
      title: 'ИИ-секретарь',
      navigatorKey: _navigator,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode:
          ThemeMode.system, // тёмная тема — если она включена на телефоне/компе
      // Системные надписи (Копировать, Вставить, Назад…) — по-русски
      locale: const Locale('ru'),
      supportedLocales: const [Locale('ru')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // На широком экране (браузер на компе) не растягиваем всё на всю ширину
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: child,
          ),
        ),
      ),
      home: home,
    );
  }
}

class _OfflineSessionScreen extends StatelessWidget {
  const _OfflineSessionScreen({
    required this.message,
    required this.onRetry,
    required this.onSignOutLocally,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onSignOutLocally;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                EmptyState(
                  icon: Icons.cloud_off,
                  title: 'Сервер временно недоступен',
                  subtitle:
                      '$message\n\nЛокальная сессия сохранена. Повторите подключение, когда Core снова станет доступен.',
                  action: Column(
                    children: [
                      FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Повторить подключение'),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: onSignOutLocally,
                        child: const Text('Сменить сервер / Войти заново'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
