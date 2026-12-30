import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../entities/app_event/app_event.dart';
import '../../../entities/email/email.dart';
import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/notifications/notifier.dart';
import '../../../shared/theme/app_tokens.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/search_field.dart';
import '../model/inbox_controller.dart';
import 'category_bar.dart';
import 'email_card.dart';
import 'inbox_empty.dart';

/// Просьба открыть раздел с другого экрана. Каждая просьба — новый объект,
/// поэтому один и тот же раздел можно попросить повторно.
class CategoryRequest {
  const CategoryRequest(this.category);

  final MailCategory category;
}

/// Входящие: разделы, отбор по ящику, поиск и живая лента.
class InboxPage extends StatefulWidget {
  const InboxPage({
    super.key,
    required this.emails,
    required this.live,
    required this.notifier,
    required this.s,
    required this.login,
    required this.accounts,
    required this.isActive,
    required this.categoryRequest,
    required this.onCounts,
    required this.onOpenEmail,
    required this.onOpenAccounts,
    required this.onOpenSettings,
    required this.onSignOut,
  });

  final EmailRepository emails;
  final LiveUpdates live;
  final Notifier notifier;
  final S s;
  final String login;

  /// Рабочие ящики, без архивных.
  final List<MailAccount> accounts;
  final bool isActive;
  final CategoryRequest? categoryRequest;
  final void Function(InboxCounts counts) onCounts;

  /// Завершается, когда письмо закрыли.
  final Future<void> Function(int uid) onOpenEmail;
  final VoidCallback onOpenAccounts;
  final VoidCallback onOpenSettings;
  final VoidCallback onSignOut;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  late final _controller = InboxController(
    widget.emails,
    onCounts: (counts) => widget.onCounts(counts),
  );
  final _search = TextEditingController();
  late final Timer _timer;
  late final StreamSubscription<AppEvent> _events;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  int? _openedUid;

  S get _s => widget.s;

  @override
  void initState() {
    super.initState();
    _controller.load();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (widget.isActive) _controller.load();
    });
    _events = widget.live.stream.listen(_onEvent);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        final returned = !_foreground && state == AppLifecycleState.resumed;
        _foreground = state == AppLifecycleState.resumed;
        if (returned && widget.isActive) _controller.load();
      },
    );
    widget.notifier.onTap = _open;
  }

  @override
  void didUpdateWidget(covariant InboxPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    var reload = !oldWidget.isActive && widget.isActive;
    final request = widget.categoryRequest;
    if (request != null &&
        request != oldWidget.categoryRequest &&
        request.category != _controller.category) {
      _controller.openCategory(request.category);
      reload = true;
    }
    if (oldWidget.accounts != widget.accounts) {
      _controller.keepAccounts(widget.accounts.map((a) => a.id));
      reload = true;
    }
    if (reload) _controller.load();
  }

  @override
  void dispose() {
    _timer.cancel();
    _events.cancel();
    _lifecycle.dispose();
    widget.notifier.onTap = null;
    _controller.dispose();
    _search.dispose();
    super.dispose();
  }

  /// Свёрнутое приложение показывает системное уведомление, открытое — плашку.
  void _onEvent(AppEvent event) {
    _controller.reloadSoon();
    if (event.text.isEmpty) return;
    if (!_foreground) {
      if (event.important) _notify(event);
      return;
    }
    if (event.uid == _openedUid) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            [
              event.text,
              if (event.subject.isNotEmpty) '«${event.subject}»',
            ].join('\n'),
          ),
          duration: const Duration(seconds: 5),
          action: event.uid == 0 || _openedUid != null
              ? null
              : SnackBarAction(
                  label: _s.t('Открыть', 'Open'),
                  onPressed: () => _open(event.uid),
                ),
        ),
      );
  }

  void _notify(AppEvent event) => widget.notifier.show(
    id: event.uid,
    title: event.text,
    body: [
      if (event.from.isNotEmpty) senderName(event.from),
      if (event.subject.isNotEmpty) event.subject,
    ].join(' — '),
  );

  Future<void> _open(int uid) async {
    if (!mounted) return;
    _openedUid = uid;
    await widget.onOpenEmail(uid);
    if (_openedUid == uid) _openedUid = null;
    await _controller.load();
  }

  void _clearSearch() {
    _search.clear();
    _controller.search('');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: Text(_s.inboxTitle), actions: _actions(context)),
      body: CenteredContent(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: SearchField(
                s: _s,
                controller: _search,
                hint: _s.t('Поиск по письмам', 'Search emails'),
                onChanged: _controller.search,
              ),
            ),
            CategoryBar(s: _s, controller: _controller),
            if (_controller.error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: InlineAlert(
                  message: _controller.error!,
                  actionLabel: _s.retry,
                  onAction: _controller.load,
                ),
              ),
            Expanded(
              child: _controller.loading
                  ? const SkeletonList()
                  : RefreshIndicator(
                      onRefresh: _controller.load,
                      child: _list(),
                    ),
            ),
          ],
        ),
      ),
    ),
  );

  List<Widget> _actions(BuildContext context) {
    final hasRail = MediaQuery.sizeOf(context).width >= AppBreakpoints.medium;
    final filtered = _controller.accountId != null;
    return [
      if (widget.accounts.length > 1)
        PopupMenuButton<int?>(
          tooltip: _s.t('Фильтр по аккаунту', 'Filter by account'),
          icon: Icon(
            filtered ? Icons.filter_list_alt : Icons.filter_list,
            color: filtered ? Theme.of(context).colorScheme.primary : null,
          ),
          onSelected: (id) =>
              _controller.selectAccount(id == _allAccounts ? null : id),
          itemBuilder: (_) => [
            PopupMenuItem<int?>(
              value: _allAccounts,
              child: Text(_s.t('Все аккаунты', 'All accounts')),
            ),
            for (final account in widget.accounts)
              PopupMenuItem<int?>(
                value: account.id,
                child: Text(account.label),
              ),
          ],
        ),
      if (widget.notifier.needsPermission)
        IconButton(
          tooltip: _s.t('Включить уведомления', 'Enable notifications'),
          icon: const Icon(Icons.notifications_active_outlined),
          onPressed: () async {
            await widget.notifier.askPermission();
            if (mounted) setState(() {});
          },
        ),
      if (!hasRail)
        IconButton(
          tooltip: '${_s.logout} (${widget.login})',
          icon: const Icon(Icons.logout),
          onPressed: widget.onSignOut,
        ),
      const SizedBox(width: 4),
    ];
  }

  /// `null` меню понимает как «закрыли без выбора», поэтому «все» — это ноль.
  static const _allAccounts = 0;

  Widget _list() {
    final emails = _controller.visible;
    if (emails.isEmpty) {
      return ListView(
        children: [
          InboxEmpty(
            s: _s,
            controller: _controller,
            hasAccounts: widget.accounts.isNotEmpty,
            onClearSearch: _clearSearch,
            onOpenAccounts: widget.onOpenAccounts,
            onOpenSettings: widget.onOpenSettings,
          ),
        ],
      );
    }
    final labels = {
      if (widget.accounts.length > 1)
        for (final account in widget.accounts) account.id: account.label,
    };
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: emails.length + (_controller.hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, i) {
        if (i == emails.length) return _loadMore();
        final email = emails[i];
        return EmailCard(
          s: _s,
          email: email,
          accountLabel: labels[email.accountId] ?? '',
          onTap: () => _open(email.uid),
        );
      },
    );
  }

  Widget _loadMore() => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: OutlinedButton.icon(
        onPressed: _controller.loadingMore ? null : _controller.loadMore,
        icon: _controller.loadingMore
            ? const ButtonSpinner(size: 14)
            : const Icon(Icons.expand_more),
        label: Text(_s.t('Загрузить ещё', 'Load more')),
      ),
    ),
  );
}
