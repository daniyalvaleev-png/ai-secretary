import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../l10n.dart';
import '../live.dart';
import '../models.dart';
import '../notifications.dart';
import '../ui.dart';
import 'calendar_screen.dart';
import 'email_screen.dart';

enum _MailCategory { waiting, all, drafts, urgent, sent, spam }

/// Входящие: категории, фильтр по аккаунту, поиск, индикаторы ИИ-анализа и живая лента.
class EmailsScreen extends StatefulWidget {
  const EmailsScreen({
    super.key,
    required this.api,
    required this.login,
    required this.onLogout,
    this.onForceLocalLogout,
    this.settings,
    this.accounts = const [],
    this.live,
    this.onWaitingChanged,
    this.onOpenCalendar,
    this.onOpenAccounts,
    this.onOpenSettings,
  });

  final ApiClient api;
  final String login;
  final Future<String?> Function() onLogout;
  final Future<void> Function()? onForceLocalLogout;
  final UserSettings? settings;
  final List<MailAccount> accounts;
  final LiveUpdates? live;
  final void Function(int waitingCount)? onWaitingChanged;
  final VoidCallback? onOpenCalendar;
  final VoidCallback? onOpenAccounts;
  final VoidCallback? onOpenSettings;

  @override
  State<EmailsScreen> createState() => _EmailsScreenState();
}

class _EmailsScreenState extends State<EmailsScreen> {
  final _search = TextEditingController();
  List<Email> _emails = [];
  _MailCategory _category = _MailCategory.waiting;
  int? _accountFilter;
  bool _loading = true;
  String? _error;
  Timer? _timer;
  Timer? _reloadSoon;

  late final LiveUpdates _ownedLive = LiveUpdates(
    widget.api,
    login: widget.login,
  );
  LiveUpdates get _live => widget.live ?? _ownedLive;
  StreamSubscription<AppEvent>? _events;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  int? _openedUid;

  final _notifications = SystemNotifications.instance;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _load());
    _events = _live.stream.listen(_onEvent);
    if (widget.live == null) {
      _ownedLive.start();
    }

    _lifecycle = AppLifecycleListener(
      onStateChange: (s) {
        final was = _foreground;
        _foreground = s == AppLifecycleState.resumed;
        if (_foreground && !was) _load();
      },
    );

    _notifications.onTap = _openUid;
    _notifications.init().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _reloadSoon?.cancel();
    _events?.cancel();
    if (widget.live == null) {
      _ownedLive.dispose();
    }
    _lifecycle.dispose();
    _notifications.onTap = null;
    _search.dispose();
    super.dispose();
  }

  S get _s => S.fromLanguage(widget.settings?.language);

  void _onEvent(AppEvent e) {
    _reloadSoon?.cancel();
    _reloadSoon = Timer(const Duration(milliseconds: 300), _load);

    if (e.text.isEmpty) return;
    if (!_foreground) {
      if (e.important) _notifications.show(e);
      return;
    }
    if (e.uid == _openedUid) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          [e.text, if (e.subject.isNotEmpty) '«${e.subject}»'].join('\n'),
        ),
        duration: const Duration(seconds: 5),
        action: e.uid == 0 || _openedUid != null
            ? null
            : SnackBarAction(
                label: _s.t('Открыть', 'Open'),
                onPressed: () => _openUid(e.uid),
              ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant EmailsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.accounts == widget.accounts) return;
    if (_accountFilter != null &&
        !widget.accounts.any((a) => a.id == _accountFilter)) {
      _accountFilter = null;
    }
    _load();
  }

  int _request = 0;
  void _searchChanged(String value) {
    setState(() => _request++);
    _reloadSoon?.cancel();
    _reloadSoon = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    if (!mounted) return;
    final request = ++_request;
    try {
      final emails = await widget.api.emails(
        accountId: _accountFilter,
        query: _search.text.trim(),
      );
      if (!mounted || request != _request) return;
      final waiting = emails.where((e) => e.needsDecision).length;
      widget.onWaitingChanged?.call(waiting);
      setState(() {
        _emails = emails;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted && request == _request) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _accountLabel(int accountId) {
    if (accountId <= 0) return '';
    for (final a in widget.accounts) {
      if (a.id == accountId) return a.label;
    }
    return '';
  }

  void _open(Email e) => _openUid(e.uid);

  Future<void> _openUid(int uid) async {
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst);
    _openedUid = uid;
    await nav.push(
      MaterialPageRoute(
        builder: (_) => EmailScreen(
          api: widget.api,
          uid: uid,
          login: widget.login,
          live: _live,
          settings: widget.settings,
          accounts: widget.accounts,
        ),
      ),
    );
    if (_openedUid == uid) _openedUid = null;
    _load();
  }

  Future<void> _confirmLogout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_s.t('Выйти?', 'Sign out?')),
        content: Text(
          _s.t(
            'Ты вошёл как ${widget.login}.',
            'Signed in as ${widget.login}.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_s.logout),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _performLogout();
  }

  Future<void> _performLogout() async {
    final err = await widget.onLogout();
    if (err == null || !mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          _s.t(
            'Выход не подтверждён сервером',
            'Logout not confirmed by server',
          ),
        ),
        content: Text(
          _s.t(
            'Не удалось отозвать сессию на сервере: $err\n\nСессия на сервере может оставаться активной.',
            'Failed to revoke session on server: $err\n\nYour server session may still remain active.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: Text(_s.t('Остаться', 'Stay')),
          ),
          if (widget.onForceLocalLogout != null)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'local'),
              child: Text(_s.t('Очистить только здесь', 'Clear locally only')),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'retry'),
            child: Text(_s.t('Повторить выход', 'Retry logout')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'retry') {
      await _performLogout();
    } else if (choice == 'local') {
      await widget.onForceLocalLogout?.call();
    }
  }

  List<Email> get _shown {
    final q = _search.text.trim().toLowerCase();
    return _emails.where((e) {
      if (_accountFilter != null && e.accountId != _accountFilter) return false;
      final catMatch = switch (_category) {
        _MailCategory.waiting => e.needsDecision,
        _MailCategory.all => true,
        _MailCategory.drafts => e.hasDraft,
        _MailCategory.urgent => e.isUrgent && e.status != 'spam',
        _MailCategory.sent => e.status == 'sent' || e.status == 'send_unknown',
        _MailCategory.spam => e.status == 'spam' || e.suspicious,
      };
      if (!catMatch) return false;
      if (q.isEmpty) return true;
      return e.subject.toLowerCase().contains(q) ||
          e.from.toLowerCase().contains(q) ||
          e.body.toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final waiting = _emails.where((e) => e.needsDecision).length;
    final drafts = _emails.where((e) => e.hasDraft).length;
    final shown = _shown;
    final activeAccounts = widget.accounts.where((a) => !a.archived).toList();
    final wide = MediaQuery.sizeOf(context).width >= 840;

    return Scaffold(
      appBar: AppBar(
        title: Text(_s.inboxTitle),
        actions: [
          if (activeAccounts.length > 1)
            PopupMenuButton<int?>(
              tooltip: _s.t('Фильтр по аккаунту', 'Filter by account'),
              icon: Icon(
                _accountFilter == null
                    ? Icons.filter_list
                    : Icons.filter_list_alt,
                color: _accountFilter == null
                    ? null
                    : Theme.of(context).colorScheme.primary,
              ),
              onSelected: (v) {
                setState(() => _accountFilter = v);
                _load();
              },
              itemBuilder: (_) => [
                PopupMenuItem<int?>(
                  value: null,
                  child: Text(_s.t('Все аккаунты', 'All accounts')),
                ),
                for (final acc in activeAccounts)
                  PopupMenuItem<int?>(value: acc.id, child: Text(acc.label)),
              ],
            ),
          if (_notifications.needsPermission)
            IconButton(
              tooltip: _s.t('Включить уведомления', 'Enable notifications'),
              icon: const Icon(Icons.notifications_active_outlined),
              onPressed: () async {
                await _notifications.askPermission();
                if (mounted) setState(() {});
              },
            ),
          if (widget.onOpenCalendar == null)
            IconButton(
              tooltip: _s.navCalendar,
              icon: const Icon(Icons.calendar_month_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => CalendarScreen(
                    api: widget.api,
                    settings: widget.settings,
                    live: _live,
                  ),
                ),
              ),
            ),
          if (!wide)
            IconButton(
              tooltip: '${_s.logout} (${widget.login})',
              icon: const Icon(Icons.logout),
              onPressed: _confirmLogout,
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: _searchChanged,
              decoration: InputDecoration(
                hintText: _s.t('Поиск по письмам', 'Search emails'),
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: _s.t('Очистить', 'Clear'),
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () {
                          _search.clear();
                          _searchChanged('');
                        },
                      ),
              ),
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              children: [
                ChoiceChip(
                  label: Text('${_s.t("Ждут решения", "Waiting")} ($waiting)'),
                  selected: _category == _MailCategory.waiting,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.waiting),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(_s.t('Все', 'All')),
                  selected: _category == _MailCategory.all,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.all),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(
                    drafts > 0
                        ? '${_s.t("Черновики", "Drafts")} ($drafts)'
                        : _s.t('Черновики', 'Drafts'),
                  ),
                  selected: _category == _MailCategory.drafts,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.drafts),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(_s.t('Срочные', 'Urgent')),
                  selected: _category == _MailCategory.urgent,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.urgent),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(_s.t('Отправленные', 'Sent')),
                  selected: _category == _MailCategory.sent,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.sent),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(_s.t('Спам', 'Spam')),
                  selected: _category == _MailCategory.spam,
                  onSelected: (_) =>
                      setState(() => _category = _MailCategory.spam),
                ),
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: InlineAlert(
                message: _error!,
                actionLabel: _s.retry,
                onAction: _load,
              ),
            ),
          Expanded(
            child: _loading
                ? const SkeletonList()
                : RefreshIndicator(
                    onRefresh: _load,
                    child: shown.isEmpty
                        ? ListView(children: [_empty()])
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                            itemCount: shown.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (_, i) => _EmailCard(
                              email: shown[i],
                              accountLabel: activeAccounts.length > 1
                                  ? _accountLabel(shown[i].accountId)
                                  : '',
                              isEn: _s.isEn,
                              onTap: () => _open(shown[i]),
                            ),
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _empty() {
    if (_search.text.trim().isNotEmpty) {
      return EmptyState(
        icon: Icons.search_off,
        title: _s.t('Ничего не нашлось', 'No matching emails'),
        subtitle: _s.t('Попробуйте другой запрос', 'Try a different query'),
      );
    }
    if (_category == _MailCategory.waiting) {
      return EmptyState(
        icon: Icons.task_alt,
        title: _s.t('Ничего не висит, всё разобрано', 'All caught up'),
        subtitle: _s.t(
          'Новые письма появятся здесь сами',
          'Incoming emails will appear here automatically',
        ),
        action: _emails.isEmpty
            ? (widget.onOpenAccounts != null && widget.accounts.isEmpty
                  ? FilledButton.tonalIcon(
                      onPressed: widget.onOpenAccounts,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(
                        _s.t(
                          'Подключить почтовый аккаунт',
                          'Connect mail account',
                        ),
                      ),
                    )
                  : null)
            : TextButton(
                onPressed: () => setState(() => _category = _MailCategory.all),
                child: Text(_s.t('Показать все письма', 'Show all emails')),
              ),
      );
    }
    return EmptyState(
      icon: Icons.inbox_outlined,
      title: _s.t('Писем пока нет', 'No emails yet'),
      subtitle: _s.t(
        'Как только секретарь прочитает почту, они будут здесь',
        'Synced emails from your connected accounts will appear here',
      ),
    );
  }
}

class _EmailCard extends StatelessWidget {
  const _EmailCard({
    required this.email,
    required this.accountLabel,
    required this.isEn,
    required this.onTap,
  });

  final Email email;
  final String accountLabel;
  final bool isEn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final e = email;
    final unread = e.needsDecision;
    final preview = e.body.replaceAll(RegExp(r'\s+'), ' ').trim();

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SenderAvatar(from: e.from, suspicious: e.suspicious),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            senderName(e.from),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: unread
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          shortDate(e.receivedAt),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: s.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      e.subject.isEmpty
                          ? (isEn ? '(no subject)' : '(без темы)')
                          : e.subject,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: unread
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                    if (preview.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        preview,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: s.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        StatusPill(e.status, isEn: isEn),
                        if (e.isUrgent) UrgentPill(isEn: isEn),
                        if (e.analysisStatus == 'pending')
                          Pill(
                            label: isEn ? 'AI analyzing…' : 'Анализ ИИ…',
                            bg: s.secondaryContainer,
                            fg: s.onSecondaryContainer,
                          ),
                        if (e.meetingStart.isNotEmpty)
                          Pill(
                            label: isEn ? 'Meeting' : 'Встреча',
                            bg: s.primaryContainer.withValues(alpha: 0.7),
                            fg: s.onPrimaryContainer,
                            leading: Icon(
                              Icons.event,
                              size: 11,
                              color: s.onPrimaryContainer,
                            ),
                          ),
                        if (accountLabel.isNotEmpty)
                          Pill(
                            label: accountLabel,
                            bg: s.surfaceContainerHighest,
                            fg: s.onSurfaceVariant,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
