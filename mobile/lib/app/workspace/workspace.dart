import 'package:material_ui/material_ui.dart';

import '../../entities/app_event/app_event.dart';
import '../../entities/email/email.dart';
import '../../features/sign_out/sign_out.dart';
import '../../pages/accounts/accounts.dart';
import '../../pages/calendar/calendar.dart';
import '../../pages/email/email.dart';
import '../../pages/inbox/inbox.dart';
import '../../pages/jobs/jobs.dart';
import '../../pages/onboarding/onboarding.dart';
import '../../pages/settings/settings.dart';
import '../../shared/i18n/l10n.dart';
import '../../shared/ui/dialogs.dart';
import '../../widgets/today_summary/today_summary.dart';
import '../../widgets/workspace_navigation/workspace_navigation.dart';
import '../di/app_dependencies.dart';
import '../session/session_controller.dart';
import 'workspace_controller.dart';

/// Рабочее место после входа. Страницы не знают друг о друге: все переходы
/// между ними собраны здесь.
class Workspace extends StatefulWidget {
  const Workspace({
    super.key,
    required this.dependencies,
    required this.session,
    required this.login,
  });

  final AppDependencies dependencies;
  final SessionController session;
  final String login;

  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  late final _live = LiveUpdates(
    _deps.events,
    cursors: _deps.cursorsOf(widget.login),
  );
  late final _controller = WorkspaceController(
    accountsRepository: _deps.accounts,
    jobs: _deps.jobs,
    live: _live,
    onboardingCompleted: () => _session.settings.onboardingCompleted,
  );
  late final _drafts = _deps.draftsOf(widget.login);

  /// Страницы переживают смену раскладки, например поворот планшета.
  final _pagesKey = GlobalKey();
  bool _signingOut = false;

  AppDependencies get _deps => widget.dependencies;
  SessionController get _session => widget.session;
  S get _s => S.fromLanguage(_session.settings.language);

  @override
  void initState() {
    super.initState();
    _controller.start();
    _deps.notifier.init();
  }

  @override
  void dispose() {
    _controller.dispose();
    _live.dispose();
    super.dispose();
  }

  Future<void> _signOutOnce(Future<void> Function() action) async {
    if (_signingOut) return;
    _signingOut = true;
    try {
      await action();
    } finally {
      _signingOut = false;
    }
  }

  Future<void> _signOut() => _signOutOnce(
    () => confirmSignOut(
      context: context,
      s: _s,
      login: widget.login,
      onSignOut: _session.signOut,
      onClearLocally: _session.signOutLocally,
    ),
  );

  Future<void> _signOutEverywhere() => _signOutOnce(() async {
    if (!await confirmSignOutEverywhere(context: context, s: _s)) return;
    final error = await _session.signOutEverywhere();
    if (error != null && mounted) showToast(context, error);
  });

  Future<void> _openEmail(int uid) {
    final navigator = Navigator.of(context)..popUntil((r) => r.isFirst);
    return navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => EmailPage(
          uid: uid,
          emails: _deps.emails,
          drafts: _drafts,
          live: _live,
          s: _s,
          accountLabel: _accountLabel,
        ),
      ),
    );
  }

  String _accountLabel(int accountId) {
    for (final account in _controller.accounts) {
      if (account.id == accountId) return account.label;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final c = _controller;
      final settings = _session.settings;
      if (c.onboarding) return _onboarding();
      return AdaptiveWorkspaceScaffold(
        selectedIndex: c.tab.index,
        onSelectIndex: (i) => c.openTab(WorkspaceTab.values[i]),
        pages: [for (final tab in WorkspaceTab.values) _page(tab)],
        pagesKey: _pagesKey,
        s: _s,
        login: widget.login,
        settings: settings,
        waitingCount: c.inbox.waiting,
        activeJobsCount: c.activeJobs,
        deadJobsCount: c.deadJobs,
        onLogout: _signOut,
      );
    },
  );

  Widget _onboarding() => OnboardingPage(
    settingsRepository: _deps.settings,
    accounts: _deps.accounts,
    login: widget.login,
    initialSettings: _session.settings,
    onSettingsUpdated: _session.applySettings,
    onCompleted: () {
      _controller.closeOnboarding();
      _controller.load();
    },
    onClose: _session.settings.onboardingCompleted
        ? _controller.closeOnboarding
        : null,
  );

  Widget _page(WorkspaceTab tab) {
    final c = _controller;
    final settings = _session.settings;
    final isActive = c.tab == tab;
    return switch (tab) {
      WorkspaceTab.inbox => InboxPage(
        emails: _deps.emails,
        live: _live,
        notifier: _deps.notifier,
        s: _s,
        login: widget.login,
        accounts: c.accounts,
        isActive: isActive,
        categoryRequest: c.categoryRequest,
        onCounts: c.setInboxCounts,
        onOpenEmail: _openEmail,
        onOpenAccounts: () => c.openTab(WorkspaceTab.accounts),
        onOpenSettings: () => c.openTab(WorkspaceTab.settings),
        onSignOut: _signOut,
      ),
      WorkspaceTab.calendar => CalendarPage(
        calendar: _deps.calendar,
        live: _live,
        s: _s,
        timezone: settings.timezone,
        isActive: isActive,
        summaryBuilder: (todayEvents) => TodaySummaryCard(
          s: _s,
          todayEventsCount: todayEvents,
          waitingCount: c.inbox.waiting,
          urgentCount: c.inbox.urgent,
          draftsCount: c.inbox.drafts,
          onOpenInbox: () => c.openCategory(MailCategory.waiting),
          onOpenUrgent: () => c.openCategory(MailCategory.urgent),
          onOpenDrafts: () => c.openCategory(MailCategory.drafts),
        ),
      ),
      WorkspaceTab.accounts => AccountsPage(
        accounts: _deps.accounts,
        drafts: _drafts,
        s: _s,
        defaultInterval: settings.defaultSyncIntervalSeconds,
        isActive: isActive,
        onAccountsChanged: c.setAccounts,
      ),
      WorkspaceTab.jobs => JobsPage(
        jobs: _deps.jobs,
        live: _live,
        s: _s,
        isActive: isActive,
        onCounts: c.setJobCounts,
      ),
      WorkspaceTab.settings => SettingsPage(
        settingsRepository: _deps.settings,
        auth: _deps.auth,
        system: _deps.system,
        telegram: _deps.telegram,
        login: widget.login,
        settings: settings,
        accounts: c.accounts,
        isActive: isActive,
        onSettingsChanged: _session.applySettings,
        onOpenAccounts: () => c.openTab(WorkspaceTab.accounts),
        onOpenOnboarding: c.openOnboarding,
        onSignOut: _signOut,
        onSignOutEverywhere: _signOutEverywhere,
      ),
    };
  }
}
