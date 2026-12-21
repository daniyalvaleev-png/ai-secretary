import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'draft_store.dart';
import 'models.dart';
import 'screens/login_screen.dart';
import 'screens/workspace_shell.dart';
import 'ui.dart';

void main() => runApp(SecretaryApp(api: ApiClient()));

const _tokenKey = 'session_token';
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

  Future<UserSettings> _fetchSettingsOrDefault() async {
    try {
      return await widget.api.settings();
    } catch (_) {
      // Minimal test gateways may not serve /api/settings; keep safe defaults.
      return UserSettings();
    }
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
    if (server != null && server.isNotEmpty) widget.api.baseUrl = server;

    final saved = prefs.getString(_tokenKey);
    String? login;
    String? connectionError;
    var loadedSettings = UserSettings();
    if (saved != null) {
      widget.api.token = saved;
      try {
        login = await widget.api.me(notifyUnauthorized: false);
        loadedSettings = await _fetchSettingsOrDefault();
      } on ApiException catch (e) {
        if (e.isUnauthorized) {
          await prefs.remove(_tokenKey);
          widget.api.token = null;
        } else {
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
      _settings = loadedSettings;
      _connectionError = connectionError;
      _restoring = false;
    });
  }

  Future<void> _onLoggedIn(String login) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, widget.api.token!);
    await prefs.setString(_serverKey, widget.api.baseUrl);
    final loadedSettings = await _fetchSettingsOrDefault();
    if (!mounted) return;
    setState(() {
      _login = login;
      _settings = loadedSettings;
      _connectionError = null;
    });
  }

  Future<void> _onTokenUpdated(String newToken) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, newToken);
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
    widget.api.token = null;
    await _forgetSession();
  }

  void _onSessionLost() {
    _navigator.currentState?.popUntil((route) => route.isFirst);
    _forgetSession();
  }

  Future<void> _forgetSession() async {
    final prevLogin = _login;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    if (prevLogin != null) {
      await DraftStore.clearForUser(widget.api.baseUrl, prevLogin);
    }
    if (mounted) {
      setState(() {
        _login = null;
        _settings = UserSettings();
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
      home = WorkspaceShell(
        key: ValueKey('workspace|${widget.api.baseUrl}|$_login'),
        api: widget.api,
        login: _login!,
        settings: _settings,
        onSettingsChanged: (updated) {
          if (mounted) setState(() => _settings = updated);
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
