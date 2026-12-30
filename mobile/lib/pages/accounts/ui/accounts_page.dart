import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../entities/mail_account/mail_account.dart';
import '../../../features/edit_mail_account/edit_mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_tokens.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/load_failure.dart';
import '../model/accounts_controller.dart';
import 'account_card.dart';

/// Почтовые ящики: подключение, проверка, синхронизация, архив и удаление.
class AccountsPage extends StatefulWidget {
  const AccountsPage({
    super.key,
    required this.accounts,
    required this.drafts,
    required this.s,
    required this.defaultInterval,
    required this.isActive,
    required this.onAccountsChanged,
  });

  final MailAccountRepository accounts;
  final LocalDrafts drafts;
  final S s;
  final int defaultInterval;
  final bool isActive;
  final void Function(List<MailAccount> accounts) onAccountsChanged;

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  late final _controller = AccountsController(
    widget.accounts,
    drafts: widget.drafts,
    onChanged: (accounts) => widget.onAccountsChanged(accounts),
    onNotice: (notice) {
      if (mounted) showToast(context, notice.of(_s));
    },
  );

  S get _s => widget.s;

  @override
  void initState() {
    super.initState();
    _controller.load();
  }

  @override
  void didUpdateWidget(covariant AccountsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _controller.load();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _edit([MailAccount? account]) async {
    final saved = await showAccountEditor(
      context,
      accounts: widget.accounts,
      s: _s,
      defaultInterval: widget.defaultInterval,
      existing: account,
    );
    if (saved) await _controller.load();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 400;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: compact ? 12 : 16,
        title: Text(_s.navAccounts, overflow: TextOverflow.ellipsis),
        actions: [
          if (compact)
            IconButton.filled(
              tooltip: _s.add,
              style: IconButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
              ),
              onPressed: _edit,
              icon: const Icon(Icons.add, size: 20),
            )
          else
            FilledButton.icon(
              onPressed: _edit,
              icon: const Icon(Icons.add, size: 18),
              label: Text(_s.add),
            ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: _s.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _controller.load,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: CenteredContent(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) => _content(context),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final error = _controller.error;
    if (!_controller.loaded) {
      return error == null
          ? const SkeletonList(count: 3)
          : LoadFailure(s: _s, message: error, onRetry: _controller.load);
    }
    return RefreshIndicator(
      onRefresh: _controller.load,
      child: _controller.isEmpty ? _empty() : _list(context, error),
    );
  }

  Widget _empty() => ListView(
    children: [
      EmptyState(
        icon: Icons.alternate_email,
        title: _s.t(
          'Почтовые аккаунты не подключены',
          'No mail accounts connected',
        ),
        subtitle: _s.t(
          'Добавьте один или несколько ящиков IMAP/SMTP с независимыми интервалами синхронизации',
          'Add one or more IMAP/SMTP mailboxes with independent sync schedules',
        ),
        action: FilledButton.icon(
          onPressed: _edit,
          icon: const Icon(Icons.add, size: 18),
          label: Text(_s.t('Добавить аккаунт', 'Add mail account')),
        ),
      ),
    ],
  );

  Widget _list(BuildContext context, String? error) {
    final theme = Theme.of(context);
    final archived = _controller.archived;
    return ListView(
      padding: AppSpacing.pagePadding(context),
      children: [
        if (error != null) ...[
          InlineAlert(
            message: error,
            actionLabel: _s.retry,
            onAction: _controller.load,
          ),
          const SizedBox(height: 12),
        ],
        for (final account in _controller.active) ...[
          _card(account),
          const SizedBox(height: 12),
        ],
        if (archived.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
            child: Text(
              _s.t('Архивные аккаунты', 'Archived accounts'),
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          for (final account in archived) ...[
            _card(account),
            const SizedBox(height: 10),
          ],
        ],
      ],
    );
  }

  Widget _card(MailAccount account) => AccountCard(
    s: _s,
    controller: _controller,
    account: account,
    onEdit: () => _edit(account),
  );
}
