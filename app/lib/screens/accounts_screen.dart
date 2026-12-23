import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../draft_store.dart';
import '../l10n.dart';
import '../models.dart';
import '../ui.dart';
import 'onboarding_screen.dart';

/// Менеджер нескольких почтовых аккаунтов: добавление, редактирование,
/// проверка соединения (IMAP/SMTP), включение/отключение, выбор основного,
/// интервалы синхронизации, ошибки, архивация и безопасное удаление.
class AccountsScreen extends StatefulWidget {
  const AccountsScreen({
    super.key,
    required this.api,
    required this.login,
    this.settings,
    this.onAccountsChanged,
  });

  final ApiClient api;
  final String login;
  final UserSettings? settings;
  final void Function(List<MailAccount> accounts)? onAccountsChanged;

  @override
  State<AccountsScreen> createState() => _AccountsScreenState();
}

class _AccountsScreenState extends State<AccountsScreen> {
  List<MailAccount>? _accounts;
  String? _error;
  final Map<int, ConnectionTestResult> _testResults = {};
  final Set<int> _busyIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  S get _s => S.fromLanguage(widget.settings?.language);

  Future<void> _load() async {
    try {
      final list = await widget.api.accounts(includeArchived: true);
      if (!mounted) return;
      widget.onAccountsChanged?.call(list.where((a) => !a.archived).toList());
      setState(() {
        _accounts = list;
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _withBusy(int id, Future<void> Function() action) async {
    setState(() => _busyIds.add(id));
    try {
      await action();
    } on ApiException catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _openEditor({MailAccount? existing}) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _AccountEditorDialog(
        api: widget.api,
        s: _s,
        defaultInterval: widget.settings?.defaultSyncIntervalSeconds ?? 120,
        existing: existing,
      ),
    );
    if (changed == true) _load();
  }

  Future<void> _testConnection(MailAccount acc) async {
    await _withBusy(acc.id, () async {
      final res = await widget.api.testAccount(acc.id);
      if (mounted) setState(() => _testResults[acc.id] = res);
      _toast(
        res.ok
            ? _s.t('Соединение подтверждено', 'Connection verified')
            : _s.t('Проверка выявила ошибку', 'Connection test failed'),
      );
    });
  }

  Future<void> _triggerSync(MailAccount acc) async {
    await _withBusy(acc.id, () async {
      await widget.api.triggerAccountSync(acc.id);
      _toast(
        _s.t('Синхронизация поставлена в очередь', 'Synchronization queued'),
      );
      await _load();
    });
  }

  Future<void> _toggleEnabled(MailAccount acc, bool enable) async {
    await _withBusy(acc.id, () async {
      if (enable) {
        await widget.api.enableAccount(acc.id);
      } else {
        await widget.api.disableAccount(acc.id);
      }
      await _load();
    });
  }

  Future<void> _setDefault(MailAccount acc) async {
    await _withBusy(acc.id, () async {
      await widget.api.setDefaultAccount(acc.id);
      _toast(_s.t('Основной аккаунт обновлён', 'Default account updated'));
      await _load();
    });
  }

  Future<void> _archive(MailAccount acc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_s.t('Архивировать аккаунт?', 'Archive account?')),
        content: Text(
          _s.t(
            'Пароли IMAP/SMTP для ${acc.sender} будут безвозвратно удалены, синхронизация остановится. История писем сохранится.',
            'IMAP/SMTP secrets for ${acc.sender} will be wiped and sync stopped. Existing email history is preserved.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_s.t('Архивировать', 'Archive')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _withBusy(acc.id, () async {
      await widget.api.archiveAccount(acc.id);
      _toast(_s.t('Аккаунт архивирован, секреты удалены', 'Account archived'));
      await _load();
    });
  }

  Future<void> _purge(MailAccount acc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          _s.t('Удалить аккаунт навсегда?', 'Permanently delete account?'),
        ),
        content: Text(
          _s.t(
            'Будут безвозвратно удалены архивный аккаунт ${acc.sender} и все его локальные письма/история синхронизации.',
            'Archived account ${acc.sender} and all its local messages/sync history will be permanently deleted.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_s.delete),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _withBusy(acc.id, () async {
      final server = widget.api.storageScope;
      await widget.api.purgeAccount(acc.id);
      await DraftStore.clearAccount(server, widget.login, acc.id);
      _toast(_s.t('Аккаунт удалён', 'Account deleted'));
      await _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final accounts = _accounts;
    final active = accounts?.where((a) => !a.archived).toList() ?? const [];
    final archived = accounts?.where((a) => a.archived).toList() ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: Text(_s.navAccounts),
        actions: [
          FilledButton.icon(
            onPressed: () => _openEditor(),
            icon: const Icon(Icons.add, size: 18),
            label: Text(_s.add),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: _s.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: accounts == null
          ? (_error != null
                ? Center(
                    child: EmptyState(
                      icon: Icons.cloud_off,
                      title: _error!,
                      action: TextButton(
                        onPressed: _load,
                        child: Text(_s.retry),
                      ),
                    ),
                  )
                : const SkeletonList(count: 3))
          : RefreshIndicator(
              onRefresh: _load,
              child: accounts.isEmpty
                  ? ListView(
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
                            onPressed: () => _openEditor(),
                            icon: const Icon(Icons.add, size: 18),
                            label: Text(
                              _s.t('Добавить аккаунт', 'Add mail account'),
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                      children: [
                        if (_error != null) ...[
                          InlineAlert(
                            message: _error!,
                            actionLabel: _s.retry,
                            onAction: _load,
                          ),
                          const SizedBox(height: 12),
                        ],
                        for (final acc in active) ...[
                          _buildAccountCard(acc),
                          const SizedBox(height: 12),
                        ],
                        if (archived.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                            child: Text(
                              _s.t('Архивные аккаунты', 'Archived accounts'),
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    fontWeight: FontWeight.w700,
                                  ),
                            ),
                          ),
                          for (final acc in archived) ...[
                            _buildAccountCard(acc),
                            const SizedBox(height: 10),
                          ],
                        ],
                      ],
                    ),
            ),
    );
  }

  Widget _buildAccountCard(MailAccount acc) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final busy = _busyIds.contains(acc.id);
    final test = _testResults[acc.id];
    final (syncBg, syncFg) = statusColors(context, acc.sync.status);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            acc.label,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (acc.isDefault)
                            Pill(
                              label: _s.t('Основной', 'Default'),
                              bg: s.primaryContainer,
                              fg: s.onPrimaryContainer,
                            ),
                          if (acc.archived)
                            Pill(
                              label: _s.t('В архиве', 'Archived'),
                              bg: s.surfaceContainerHighest,
                              fg: s.onSurfaceVariant,
                            )
                          else
                            Pill(
                              label: acc.sync.status,
                              bg: syncBg,
                              fg: syncFg,
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        acc.sender,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: s.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!acc.archived)
                  Switch(
                    value: acc.enabled,
                    onChanged: busy ? null : (v) => _toggleEnabled(acc, v),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                _metaChip(
                  Icons.download_outlined,
                  acc.imapHost.isEmpty
                      ? 'IMAP: —'
                      : 'IMAP: ${acc.imapHost}:${acc.imapPort} (${acc.hasImapPassword ? _s.t("пароль задан", "secret saved") : _s.t("без пароля", "no secret")})',
                ),
                _metaChip(
                  Icons.upload_outlined,
                  acc.smtpHost.isEmpty
                      ? 'SMTP: —'
                      : 'SMTP: ${acc.smtpHost}:${acc.smtpPort} (${acc.hasSmtpPassword ? _s.t("пароль задан", "secret saved") : _s.t("без пароля", "no secret")})',
                ),
                _metaChip(
                  Icons.schedule,
                  '${_s.t("Интервал", "Interval")}: ${acc.syncIntervalSeconds}s · ${acc.folder}',
                ),
                _metaChip(
                  Icons.mark_email_read_outlined,
                  '${_s.t("Писем", "Synced")}: ${acc.sync.syncedMessages} · AI: ${acc.sync.pendingAi}',
                ),
              ],
            ),
            if (acc.sync.lastError.isNotEmpty) ...[
              const SizedBox(height: 10),
              InlineAlert(
                title: _s.t(
                  'Последняя ошибка синхронизации (${acc.sync.lastErrorCode})',
                  'Last sync error (${acc.sync.lastErrorCode})',
                ),
                message: acc.sync.lastError,
              ),
            ],
            if (test != null) ...[
              const SizedBox(height: 10),
              InlineAlert(
                isError: !test.ok,
                title: test.ok
                    ? _s.t('Проверка подключения: ОК', 'Connection test: OK')
                    : _s.t(
                        'Проверка подключения: ошибка',
                        'Connection test: failed',
                      ),
                message: [
                  if (test.imap.tested)
                    'IMAP: ${test.imap.ok ? "OK" : test.imap.message}',
                  if (test.smtp.tested)
                    'SMTP: ${test.smtp.ok ? "OK" : test.smtp.message}',
                ].join('\n'),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!acc.archived) ...[
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _testConnection(acc),
                    icon: const Icon(Icons.network_check, size: 16),
                    label: Text(_s.t('Проверить', 'Test')),
                  ),
                  OutlinedButton.icon(
                    onPressed: (busy || !acc.enabled)
                        ? null
                        : () => _triggerSync(acc),
                    icon: const Icon(Icons.sync, size: 16),
                    label: Text(_s.t('Синхронизировать', 'Sync now')),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _openEditor(existing: acc),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: Text(_s.edit),
                  ),
                  if (!acc.isDefault)
                    TextButton(
                      onPressed: busy ? null : () => _setDefault(acc),
                      child: Text(_s.t('Сделать основным', 'Set default')),
                    ),
                  TextButton(
                    onPressed: busy ? null : () => _archive(acc),
                    child: Text(_s.t('Архивировать', 'Archive')),
                  ),
                ] else
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _purge(acc),
                    icon: const Icon(Icons.delete_forever_outlined, size: 16),
                    label: Text(_s.t('Удалить навсегда', 'Delete permanently')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _metaChip(IconData icon, String text) {
    final s = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: s.onSurfaceVariant),
        const SizedBox(width: 5),
        Text(text, style: TextStyle(fontSize: 12.5, color: s.onSurfaceVariant)),
      ],
    );
  }
}

class _AccountEditorDialog extends StatefulWidget {
  const _AccountEditorDialog({
    required this.api,
    required this.s,
    required this.defaultInterval,
    this.existing,
  });

  final ApiClient api;
  final S s;
  final int defaultInterval;
  final MailAccount? existing;

  @override
  State<_AccountEditorDialog> createState() => _AccountEditorDialogState();
}

class _AccountEditorDialogState extends State<_AccountEditorDialog> {
  late final _displayName = TextEditingController(
    text: widget.existing?.displayName ?? '',
  );
  late final _sender = TextEditingController(
    text: widget.existing?.sender ?? '',
  );
  late final _imapHost = TextEditingController(
    text: widget.existing?.imapHost ?? mailPresets[0].imapHost,
  );
  late final _imapPort = TextEditingController(
    text: (widget.existing?.imapPort ?? 993).toString(),
  );
  late final _imapUser = TextEditingController(
    text: widget.existing?.imapUsername ?? '',
  );
  final _imapPass = TextEditingController();
  late final _smtpHost = TextEditingController(
    text: widget.existing?.smtpHost ?? mailPresets[0].smtpHost,
  );
  late final _smtpPort = TextEditingController(
    text: (widget.existing?.smtpPort ?? 465).toString(),
  );
  late final _smtpUser = TextEditingController(
    text: widget.existing?.smtpUsername ?? '',
  );
  final _smtpPass = TextEditingController();
  late final _folder = TextEditingController(
    text: widget.existing?.folder ?? 'INBOX',
  );
  late final _interval = TextEditingController(
    text: (widget.existing?.syncIntervalSeconds ?? widget.defaultInterval)
        .toString(),
  );
  bool _clearImapPass = false;
  bool _clearSmtpPass = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _displayName.dispose();
    _sender.dispose();
    _imapHost.dispose();
    _imapPort.dispose();
    _imapUser.dispose();
    _imapPass.dispose();
    _smtpHost.dispose();
    _smtpPort.dispose();
    _smtpUser.dispose();
    _smtpPass.dispose();
    _folder.dispose();
    _interval.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final sender = _sender.text.trim();
    if (sender.isEmpty || !sender.contains('@')) {
      setState(
        () => _error = widget.s.t(
          'Укажите корректный email отправителя',
          'Enter a valid sender email',
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final imapPort = int.tryParse(_imapPort.text.trim()) ?? 993;
      final smtpPort = int.tryParse(_smtpPort.text.trim()) ?? 465;
      final interval =
          int.tryParse(_interval.text.trim()) ?? widget.defaultInterval;
      final payload = <String, dynamic>{
        if (widget.existing == null) 'provider': 'imap',
        'display_name': _displayName.text.trim(),
        'sender': sender,
        'imap_host': _imapHost.text.trim(),
        'imap_port': imapPort,
        'imap_username': _imapUser.text.trim().isEmpty
            ? sender
            : _imapUser.text.trim(),
        if (_imapPass.text.isNotEmpty) 'imap_password': _imapPass.text,
        if (widget.existing != null && _clearImapPass)
          'clear_imap_password': true,
        'smtp_host': _smtpHost.text.trim(),
        'smtp_port': smtpPort,
        'smtp_username': _smtpUser.text.trim().isEmpty
            ? sender
            : _smtpUser.text.trim(),
        if (_smtpPass.text.isNotEmpty) 'smtp_password': _smtpPass.text,
        if (widget.existing != null && _clearSmtpPass)
          'clear_smtp_password': true,
        'folder': _folder.text.trim().isEmpty ? 'INBOX' : _folder.text.trim(),
        'sync_interval_seconds': interval,
      };
      if (widget.existing == null) {
        await widget.api.createAccount(payload);
      } else {
        await widget.api.updateAccount(widget.existing!.id, payload);
      }
      if (mounted) Navigator.pop(context, true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    return AlertDialog(
      title: Text(
        widget.existing == null
            ? s.t('Новый почтовый аккаунт', 'Add Mail Account')
            : s.t('Настройки аккаунта', 'Edit Mail Account'),
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.existing == null) ...[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in mailPresets)
                      ActionChip(
                        label: Text(p.name),
                        onPressed: () => setState(() {
                          if (p.imapHost.isNotEmpty) {
                            _imapHost.text = p.imapHost;
                          }
                          _imapPort.text = p.imapPort.toString();
                          if (p.smtpHost.isNotEmpty) {
                            _smtpHost.text = p.smtpHost;
                          }
                          _smtpPort.text = p.smtpPort.toString();
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: _displayName,
                decoration: InputDecoration(
                  labelText: s.t('Название', 'Display name'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _sender,
                decoration: InputDecoration(
                  labelText: s.t('Email отправителя', 'Sender address'),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _imapHost,
                      decoration: const InputDecoration(labelText: 'IMAP host'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _imapPort,
                      decoration: const InputDecoration(labelText: 'Port'),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _imapUser,
                decoration: InputDecoration(
                  labelText: s.t('Логин IMAP', 'IMAP username'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _imapPass,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: s.t(
                    'Пароль IMAP (только запись)',
                    'IMAP password (write-only)',
                  ),
                  helperText: widget.existing?.hasImapPassword == true
                      ? s.t(
                          'Сохранён в зашифрованном виде — оставьте пустым, чтобы не менять',
                          'Encrypted secret saved — leave blank to keep current',
                        )
                      : null,
                ),
              ),
              if (widget.existing?.hasImapPassword == true)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _clearImapPass,
                  onChanged: (v) => setState(() => _clearImapPass = v ?? false),
                  title: Text(
                    s.t(
                      'Удалить сохранённый пароль IMAP',
                      'Clear saved IMAP secret',
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      controller: _smtpHost,
                      decoration: const InputDecoration(labelText: 'SMTP host'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _smtpPort,
                      decoration: const InputDecoration(labelText: 'Port'),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _smtpUser,
                decoration: InputDecoration(
                  labelText: s.t('Логин SMTP', 'SMTP username'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _smtpPass,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: s.t(
                    'Пароль SMTP (только запись)',
                    'SMTP password (write-only)',
                  ),
                  helperText: widget.existing?.hasSmtpPassword == true
                      ? s.t(
                          'Сохранён в зашифрованном виде — оставьте пустым, чтобы не менять',
                          'Encrypted secret saved — leave blank to keep current',
                        )
                      : null,
                ),
              ),
              if (widget.existing?.hasSmtpPassword == true)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: _clearSmtpPass,
                  onChanged: (v) => setState(() => _clearSmtpPass = v ?? false),
                  title: Text(
                    s.t(
                      'Удалить сохранённый пароль SMTP',
                      'Clear saved SMTP secret',
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _folder,
                      decoration: InputDecoration(
                        labelText: s.t('Папка IMAP', 'IMAP folder'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _interval,
                      decoration: InputDecoration(
                        labelText: s.t('Интервал (сек)', 'Interval (sec)'),
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ),
                ],
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                InlineAlert(message: _error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(s.save),
        ),
      ],
    );
  }
}
