import 'package:material_ui/material_ui.dart';

import '../pages/login/login.dart';
import '../pages/offline_session/offline_session.dart';
import '../shared/api/api_client.dart';
import '../shared/i18n/l10n.dart';
import '../shared/theme/app_theme.dart';
import 'demo/demo_banner.dart';
import 'demo/demo_dependencies.dart';
import 'di/app_dependencies.dart';
import 'session/session_controller.dart';
import 'workspace/workspace.dart';

/// Приложение целиком: настоящий сервер или показ на выдуманных данных.
class SecretaryApp extends StatefulWidget {
  const SecretaryApp({super.key, required this.api});

  final ApiClient api;

  @override
  State<SecretaryApp> createState() => _SecretaryAppState();
}

class _SecretaryAppState extends State<SecretaryApp> {
  late final _server = AppDependencies.http(widget.api);
  AppDependencies? _demo;

  @override
  Widget build(BuildContext context) {
    final demo = _demo;
    return demo == null
        ? _SessionRoot(
            key: const ValueKey('server'),
            dependencies: _server,
            onOpenDemo: () => setState(() => _demo = demoDependencies()),
          )
        : _SessionRoot(
            key: const ValueKey('demo'),
            dependencies: demo,
            onLeft: () => setState(() => _demo = null),
          );
  }
}

/// Показывает то, что соответствует состоянию сессии, с её языком и темой.
class _SessionRoot extends StatefulWidget {
  const _SessionRoot({
    super.key,
    required this.dependencies,
    this.onOpenDemo,
    this.onLeft,
  });

  final AppDependencies dependencies;
  final VoidCallback? onOpenDemo;

  /// Есть у показа: после выхода из него возвращается обычный вход.
  final VoidCallback? onLeft;

  @override
  State<_SessionRoot> createState() => _SessionRootState();
}

class _SessionRootState extends State<_SessionRoot> {
  final _navigator = GlobalKey<NavigatorState>();
  late final _session = SessionController(
    auth: widget.dependencies.auth,
    settingsRepository: widget.dependencies.settings,
    onSessionEnded: () {
      _navigator.currentState?.popUntil((route) => route.isFirst);
      widget.onLeft?.call();
    },
  );

  @override
  void initState() {
    super.initState();
    _session.restore();
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      final s = S.fromLanguage(_session.settings.language);
      return MaterialApp(
        title: s.appTitle,
        navigatorKey: _navigator,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: parseThemeMode(_session.settings.themeMode),
        locale: Locale(s.isEn ? 'en' : 'ru'),
        supportedLocales: const [Locale('ru'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: widget.dependencies.isDemo
            ? (_, child) => DemoBanner(s: s, child: child!)
            : null,
        home: _home(s),
      );
    },
  );

  Widget _home(S s) => switch (_session.state) {
    SessionRestoring() => const Scaffold(
      body: Center(child: CircularProgressIndicator()),
    ),
    SessionUnavailable(:final reason) => OfflineSessionPage(
      message: reason.of(s),
      onRetry: _session.restore,
      onSignOutLocally: _session.signOutLocally,
      isEn: s.isEn,
    ),
    SignedOut() => LoginPage(
      auth: widget.dependencies.auth,
      onSignedIn: _session.completeSignIn,
      onOpenDemo: widget.onOpenDemo,
    ),
    SignedIn(:final login) => Workspace(
      key: ValueKey(
        'workspace|${widget.dependencies.auth.serverAddress}|$login',
      ),
      dependencies: widget.dependencies,
      session: _session,
      login: login,
    ),
  };
}
