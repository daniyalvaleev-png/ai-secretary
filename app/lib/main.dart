import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'client_storage.dart';
import 'models.dart';
import 'screens/login_screen.dart';
import 'screens/workspace_shell.dart';
import 'ui.dart';

void main() => runApp(SecretaryApp(api: ApiClient()));

const _serverKey = 'server_url';

/// Корень приложения: управляет сессией, живой темой/локалью из серверных настроек,
/// сохраняет локальную сессию при временной недоступности Core и различает 401 от сети.
class SecretaryApp extends StatefulWidget {
  const SecretaryApp({super.key, required this.api});

  final ApiClient api;

  @override
  State<SecretaryApp> createState() => _SecretaryAppState();
}

class _SecretaryAppState extends State<SecretaryApp> {
  final _navigator = GlobalKey<NavigatorState>();
  String? _login;
  UserSettings _settings = UserSettings();
  bool _restoring = true;
  String? _connectionError;

  @override
  void initState() {
    super.initState();
    widget.api.onUnauthorized = _onSessionLost;
    _restoreSession();
  }

  Future<void> _restoreSession() async {
    if (mounted) {
      setState(() {
        _restoring = true;
        _connectionError = null;
      });
    }
    final prefs = await SharedPreferences.getInstance();
    final server = prefs.getString(_serverKey);
    if (server != null &&
        server.isNotEmpty &&
        !(kIsWeb && Uri.base.scheme == 'https')) {
      widget.api.baseUrl = server;
    }

    String? stored;
    try {
      stored = await ClientStorage.readSession(server: widget.api.baseUrl);
      await ClientStorage.migrateDrafts();
    } catch (_) {
      if (mounted) {
        setState(() {
          _restoring = false;
          _connectionError = 'Protected storage unavailable. Retry / Защищённое хранилище недоступно.';
        });
      }
      return;
    }
    final saved = kIsWeb ? widget.api.token : stored;
    String? login;
    String? connectionError;
    var loadedSettings = UserSettings();
    if (saved != null || widget.api.cookieMode) {
      widget.api.token = saved;
      try {
        login = await widget.api.me(notifyUnauthorized: false);
        loadedSettings = await widget.api.settings();
      } on ApiException catch (e) {
        if (e.isUnauthorized) {
          login = null;
          await ClientStorage.writeSession(null);
          widget.api.token = null;
        } else {
          connectionError = e.message;
        }
      } catch (_) {
        connectionError = 'Сервер временно недоступен (${widget.api.baseUrl})';
      }
    }
    if (!mounted) return;
    setState(() {
      _login = login;
      _settings = loadedSettings;
      _connectionError = connectionError;
      _restoring = false;
    });
  }

  Future<void> _onLoggedIn(String login) async {
    final prefs = await SharedPreferences.getInstance();
    final token = widget.api.token;
    if (token == null) return;
    await ClientStorage.writeSession(null);
    await prefs.setString(_serverKey, widget.api.baseUrl);
    await ClientStorage.writeSession(token, server: widget.api.baseUrl);
    try {
      await widget.api.me();
      final loadedSettings = await widget.api.settings();
      if (!mounted || widget.api.token != token) return;
      setState(() {
        _login = login;
        _settings = loadedSettings;
        _connectionError = null;
      });
    } catch (_) {
      if (mounted && widget.api.token == token) {
        setState(() => _connectionError = 'Не удалось загрузить настройки');
      }
    }
  }

  Future<void> _onTokenUpdated(String newToken) async {
    if (!kIsWeb && widget.api.token == newToken) {
      await ClientStorage.writeSession(newToken, server: widget.api.baseUrl);
    }
  }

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

  Future<void> _forceLocalSignOut() async {
    if (widget.api.cookieMode) {
      final error = await _logout();
      if (error != null && mounted) setState(() => _connectionError = error);
      return;
    }
    widget.api.token = null;
    await _forgetSession();
  }

  void _onSessionLost() {
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _forgetSession();
  }

  Future<void> _forgetSession() async {
    widget.api.token = null;
    widget.api.instanceScope = null;
    ClientStorage.lockWebDrafts();
    _navigator.currentState?.popUntil((route) => route.isFirst);
    if (mounted) {
      setState(() {
        _login = null;
        _settings = UserSettings();
        _connectionError = null;
      });
    }
    try {
      await ClientStorage.writeSession(null);
    } catch (_) {
      if (mounted) {
        setState(
          () => _connectionError = 'Could not clear protected session / Не удалось очистить защищённую сессию',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final loginAtBuild = _login;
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
      home = WorkspaceShell(
        key: ValueKey('workspace|${widget.api.baseUrl}|$_login'),
        api: widget.api,
        login: _login!,
        settings: _settings,
        onSettingsChanged: (updated) {
          if (mounted &&
              _login == loginAtBuild &&
              updated.version >= _settings.version) {
            setState(() => _settings = updated);
          }
        },
        onLogout: _logout,
        onForceLocalLogout: _forceLocalSignOut,
        onTokenUpdated: _onTokenUpdated,
      );
    }

    final isEn = _settings.language.toLowerCase().startsWith('en');

    return MaterialApp(
      title: isEn ? 'AI Secretary' : 'ИИ-секретарь',
      navigatorKey: _navigator,
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: parseThemeMode(_settings.themeMode),
      locale: Locale(isEn ? 'en' : 'ru'),
      supportedLocales: const [Locale('ru'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1280),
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
            child: EmptyState(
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
          ),
        ),
      ),
    );
  }
}
