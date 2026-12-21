import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../l10n.dart';
import '../live.dart';
import '../models.dart';
import '../notifications.dart';
import 'accounts_screen.dart';
import 'calendar_screen.dart';
import 'emails_screen.dart';
import 'jobs_screen.dart';
import 'onboarding_screen.dart';
import 'settings_screen.dart';

/// Adaptive workspace shell:
/// - Desktop/Web (>= 840px): persistent left sidebar rail + spacious workspace
/// - Mobile/Compact (< 840px): clean bottom NavigationBar with 5 destinations
/// Coordinates shared LiveUpdates, Settings, MailAccounts, and Onboarding state.
class WorkspaceShell extends StatefulWidget {
  const WorkspaceShell({
    super.key,
    required this.api,
    required this.login,
    required this.settings,
    required this.onSettingsChanged,
    required this.onLogout,
    required this.onForceLocalLogout,
    required this.onTokenUpdated,
  });

  final ApiClient api;
  final String login;
  final UserSettings settings;
  final void Function(UserSettings settings) onSettingsChanged;
  final Future<String?> Function() onLogout;
  final Future<void> Function() onForceLocalLogout;
  final Future<void> Function(String newToken) onTokenUpdated;

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  int _tab = 0;
  int _waitingCount = 0;
  int _activeJobsCount = 0;
  int _deadJobsCount = 0;
  List<MailAccount> _accounts = const [];
  bool _showOnboarding = false;

  late final LiveUpdates _live = LiveUpdates(widget.api, login: widget.login);
  Timer? _refreshTimer;
  StreamSubscription<AppEvent>? _liveSub;
  final _notifications = SystemNotifications.instance;

  @override
  void initState() {
    super.initState();
    _liveSub = _live.stream.listen((_) {
      _refreshTimer ??= Timer(const Duration(milliseconds: 300), () {
        _refreshTimer = null;
        _refreshBadges();
      });
    });
    _live.start();
    _bootstrap();
    _notifications.init();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _liveSub?.cancel();
    _live.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    _refreshBadges();
    try {
      final list = await widget.api.accounts();
      if (!mounted) return;
      setState(() {
        _accounts = list;
        if (!widget.settings.onboardingCompleted &&
            list.isEmpty &&
            _waitingCount == 0) {
          _showOnboarding = true;
        }
      });
    } on ApiException {
      // AccountsScreen exposes the retry action. Do not infer a new workspace.
    }
  }

  Future<void> _refreshBadges() async {
    try {
      final snap = await widget.api.jobs();
      if (mounted) {
        setState(() {
          _activeJobsCount = snap.activeTotal;
          _deadJobsCount = snap.count('dead');
        });
      }
    } catch (_) {
      // Keep last known counters. JobsScreen displays the API failure.
    }
  }

  Future<void> _confirmLogout() async {
    final s = S.fromLanguage(widget.settings.language);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('Выйти?', 'Sign out?')),
        content: Text(
          s.t('Ты вошёл как ${widget.login}.', 'Signed in as ${widget.login}.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s.logout),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _performLogout();
  }

  Future<void> _performLogout() async {
    final s = S.fromLanguage(widget.settings.language);
    final err = await widget.onLogout();
    if (err == null || !mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          s.t(
            'Выход не подтверждён сервером',
            'Logout not confirmed by server',
          ),
        ),
        content: Text(
          s.t(
            'Не удалось отозвать сессию на сервере: $err\n\nСессия на сервере может оставаться активной.',
            'Failed to revoke session on server: $err\n\nYour server session may still remain active.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: Text(s.t('Остаться', 'Stay')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'local'),
            child: Text(s.t('Очистить только здесь', 'Clear locally only')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'retry'),
            child: Text(s.t('Повторить выход', 'Retry logout')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'retry') {
      await _performLogout();
    } else if (choice == 'local') {
      await widget.onForceLocalLogout();
    }
  }

  void _openOnboarding() => setState(() => _showOnboarding = true);

  @override
  Widget build(BuildContext context) {
    if (_showOnboarding) {
      return OnboardingScreen(
        api: widget.api,
        login: widget.login,
        initialSettings: widget.settings,
        onSettingsUpdated: widget.onSettingsChanged,
        onCompleted: () {
          setState(() => _showOnboarding = false);
          _bootstrap();
          _refreshBadges();
        },
      );
    }

    final s = S.fromLanguage(widget.settings.language);
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final scheme = Theme.of(context).colorScheme;

    final pages = [
      EmailsScreen(
        api: widget.api,
        login: widget.login,
        settings: widget.settings,
        accounts: _accounts,
        live: _live,
        onWaitingChanged: (n) {
          if (mounted && _waitingCount != n) setState(() => _waitingCount = n);
        },
        onLogout: widget.onLogout,
        onForceLocalLogout: widget.onForceLocalLogout,
        onOpenCalendar: () => setState(() => _tab = 1),
        onOpenAccounts: () => setState(() => _tab = 2),
        onOpenSettings: () => setState(() => _tab = 4),
      ),
      CalendarScreen(api: widget.api, settings: widget.settings, live: _live),
      AccountsScreen(
        login: widget.login,
        api: widget.api,
        settings: widget.settings,
        onAccountsChanged: (list) {
          if (mounted) setState(() => _accounts = list);
        },
      ),
      JobsScreen(
        api: widget.api,
        settings: widget.settings,
        live: _live,
        onCountsChanged: (active, dead) {
          if (mounted &&
              (_activeJobsCount != active || _deadJobsCount != dead)) {
            setState(() {
              _activeJobsCount = active;
              _deadJobsCount = dead;
            });
          }
        },
      ),
      SettingsScreen(
        api: widget.api,
        login: widget.login,
        settings: widget.settings,
        accounts: _accounts,
        onSettingsChanged: widget.onSettingsChanged,
        onOpenAccounts: () => setState(() => _tab = 2),
        onOpenOnboarding: _openOnboarding,
        onLogout: _confirmLogout,
        onLogoutAll: () async {
          try {
            await widget.api.logoutAll();
            await widget.onForceLocalLogout();
          } on ApiException catch (e) {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(e.message)));
          }
        },
        onTokenUpdated: widget.onTokenUpdated,
      ),
    ];

    Widget badgeIcon(IconData icon, int count, {bool error = false}) {
      if (count <= 0) return Icon(icon);
      return Badge.count(
        count: count,
        backgroundColor: error ? scheme.error : scheme.primary,
        child: Icon(icon),
      );
    }

    if (wide) {
      return Scaffold(
        body: Row(
          children: [
            Container(
              width: 220,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(right: BorderSide(color: scheme.outlineVariant)),
              ),
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                      child: Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: scheme.primary,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Icon(
                              Icons.auto_awesome,
                              size: 16,
                              color: scheme.onPrimary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              s.appTitle,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w800),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: NavigationRail(
                        extended: true,
                        selectedIndex: _tab,
                        onDestinationSelected: (i) => setState(() => _tab = i),
                        destinations: [
                          NavigationRailDestination(
                            icon: badgeIcon(
                              Icons.inbox_outlined,
                              _waitingCount,
                            ),
                            selectedIcon: badgeIcon(Icons.inbox, _waitingCount),
                            label: Text(s.navInbox),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.calendar_month_outlined),
                            selectedIcon: const Icon(Icons.calendar_month),
                            label: Text(s.navCalendar),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.alternate_email),
                            selectedIcon: const Icon(Icons.alternate_email),
                            label: Text(s.navAccounts),
                          ),
                          NavigationRailDestination(
                            icon: badgeIcon(
                              Icons.work_history_outlined,
                              _deadJobsCount > 0
                                  ? _deadJobsCount
                                  : _activeJobsCount,
                              error: _deadJobsCount > 0,
                            ),
                            selectedIcon: badgeIcon(
                              Icons.work_history,
                              _deadJobsCount > 0
                                  ? _deadJobsCount
                                  : _activeJobsCount,
                              error: _deadJobsCount > 0,
                            ),
                            label: Text(s.navJobs),
                          ),
                          NavigationRailDestination(
                            icon: const Icon(Icons.settings_outlined),
                            selectedIcon: const Icon(Icons.settings),
                            label: Text(s.navSettings),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 16,
                            backgroundColor: scheme.primary.withValues(
                              alpha: 0.14,
                            ),
                            child: Text(
                              (widget.settings.displayName.isNotEmpty
                                      ? widget.settings.displayName
                                      : widget.login)
                                  .characters
                                  .first
                                  .toUpperCase(),
                              style: TextStyle(
                                color: scheme.primary,
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.settings.displayName.isNotEmpty
                                      ? widget.settings.displayName
                                      : widget.login,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  widget.settings.timezone,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '${s.logout} (${widget.login})',
                            icon: const Icon(Icons.logout, size: 18),
                            onPressed: _confirmLogout,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: IndexedStack(index: _tab, children: pages),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      body: IndexedStack(index: _tab, children: pages),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: [
            NavigationDestination(
              icon: badgeIcon(Icons.inbox_outlined, _waitingCount),
              selectedIcon: badgeIcon(Icons.inbox, _waitingCount),
              label: s.navInbox,
            ),
            NavigationDestination(
              icon: const Icon(Icons.calendar_month_outlined),
              selectedIcon: const Icon(Icons.calendar_month),
              label: s.navCalendar,
            ),
            NavigationDestination(
              icon: const Icon(Icons.alternate_email),
              label: s.navAccounts,
            ),
            NavigationDestination(
              icon: badgeIcon(
                Icons.work_history_outlined,
                _deadJobsCount > 0 ? _deadJobsCount : _activeJobsCount,
                error: _deadJobsCount > 0,
              ),
              selectedIcon: badgeIcon(
                Icons.work_history,
                _deadJobsCount > 0 ? _deadJobsCount : _activeJobsCount,
                error: _deadJobsCount > 0,
              ),
              label: s.navJobs,
            ),
            NavigationDestination(
              icon: const Icon(Icons.settings_outlined),
              selectedIcon: const Icon(Icons.settings),
              label: s.navSettings,
            ),
          ],
        ),
      ),
    );
  }
}
