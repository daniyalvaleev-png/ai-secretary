import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/account_editor_controller.dart';

/// Открывает настройки ящика. `true`, если они сохранены.
Future<bool> showAccountEditor(
  BuildContext context, {
  required MailAccountRepository accounts,
  required S s,
  required int defaultInterval,
  MailAccount? existing,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _AccountEditorDialog(
      accounts: accounts,
      s: s,
      defaultInterval: defaultInterval,
      existing: existing,
    ),
  );
  return saved == true;
}

class _AccountEditorDialog extends StatefulWidget {
  const _AccountEditorDialog({
    required this.accounts,
    required this.s,
    required this.defaultInterval,
    this.existing,
  });

  final MailAccountRepository accounts;
  final S s;
  final int defaultInterval;
  final MailAccount? existing;

  @override
  State<_AccountEditorDialog> createState() => _AccountEditorDialogState();
}

class _AccountEditorDialogState extends State<_AccountEditorDialog> {
  late final _controller = AccountEditorController(
    widget.accounts,
    existing: widget.existing,
  );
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
  late final _sentFolder = TextEditingController(
    text: widget.existing?.sentFolder ?? '',
  );
  late final _backfillDays = TextEditingController(
    text: (widget.existing?.initialBackfillDays ?? 30).toString(),
  );
  late final _trustedAuthHosts = TextEditingController(
    text: widget.existing?.trustedAuthHosts ?? '',
  );
  late String _syncMode = widget.existing?.syncMode ?? 'all';
  late final _interval = TextEditingController(
    text: (widget.existing?.syncIntervalSeconds ?? widget.defaultInterval)
        .toString(),
  );
  bool _clearImapPass = false;
  bool _clearSmtpPass = false;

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
    _sentFolder.dispose();
    _backfillDays.dispose();
    _trustedAuthHosts.dispose();
    _interval.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _applyPreset(MailProviderPreset preset) {
    if (preset.imapHost.isNotEmpty) _imapHost.text = preset.imapHost;
    _imapPort.text = preset.imapPort.toString();
    if (preset.smtpHost.isNotEmpty) _smtpHost.text = preset.smtpHost;
    _smtpPort.text = preset.smtpPort.toString();
  }

  Future<void> _submit() async {
    final saved = await _controller.submit(
      MailAccountDraft.fromForm(
        sender: _sender.text,
        displayName: _displayName.text,
        imapHost: _imapHost.text,
        imapPort: _imapPort.text,
        imapUsername: _imapUser.text,
        imapPassword: _imapPass.text,
        clearImapPassword: _clearImapPass,
        smtpHost: _smtpHost.text,
        smtpPort: _smtpPort.text,
        smtpUsername: _smtpUser.text,
        smtpPassword: _smtpPass.text,
        clearSmtpPassword: _clearSmtpPass,
        syncIntervalSeconds:
            int.tryParse(_interval.text.trim()) ?? widget.defaultInterval,
        folder: _folder.text,
        syncMode: _syncMode,
        initialBackfillDays: _backfillDays.text,
        sentFolder: _sentFolder.text,
        trustedAuthHosts: _trustedAuthHosts.text,
      ),
    );
    if (saved && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final c = _controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => AlertDialog(
        title: Text(
          widget.existing == null
              ? s.t('Новый почтовый аккаунт', 'Add Mail Account')
              : s.t('Настройки аккаунта', 'Edit Mail Account'),
        ),
        content: ResponsiveDialogContent(
          maxWidth: 460,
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
                        onPressed: () => _applyPreset(p),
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
              ResponsiveFieldPair(
                firstFlex: 3,
                secondFlex: 1,
                first: TextField(
                  controller: _imapHost,
                  decoration: const InputDecoration(labelText: 'IMAP host'),
                ),
                second: TextField(
                  controller: _imapPort,
                  decoration: const InputDecoration(labelText: 'Port'),
                  keyboardType: TextInputType.number,
                ),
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
              ResponsiveFieldPair(
                firstFlex: 3,
                secondFlex: 1,
                first: TextField(
                  controller: _smtpHost,
                  decoration: const InputDecoration(labelText: 'SMTP host'),
                ),
                second: TextField(
                  controller: _smtpPort,
                  decoration: const InputDecoration(labelText: 'Port'),
                  keyboardType: TextInputType.number,
                ),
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
              ResponsiveFieldPair(
                first: TextField(
                  controller: _folder,
                  decoration: InputDecoration(
                    labelText: s.t('Папка IMAP', 'IMAP folder'),
                  ),
                ),
                second: TextField(
                  controller: _interval,
                  decoration: InputDecoration(
                    labelText: s.t('Интервал (сек)', 'Interval (sec)'),
                  ),
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(height: 10),
              ResponsiveFieldPair(
                firstFlex: 2,
                secondFlex: 1,
                first: DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _syncMode == 'unseen' ? 'unseen' : 'all',
                  decoration: InputDecoration(
                    labelText: s.t('Режим синхронизации', 'Sync mode'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'all',
                      child: Text(
                        s.t('История + инкремент', 'History + incremental'),
                      ),
                    ),
                    DropdownMenuItem(
                      value: 'unseen',
                      child: Text(s.t('Только непрочитанные', 'Unseen only')),
                    ),
                  ],
                  onChanged: (v) => setState(() => _syncMode = v ?? 'all'),
                ),
                second: TextField(
                  controller: _backfillDays,
                  decoration: InputDecoration(
                    labelText: s.t('Глубина (дн)', 'Backfill (d)'),
                  ),
                  keyboardType: TextInputType.number,
                ),
              ),
              const SizedBox(height: 10),
              ResponsiveFieldPair(
                first: TextField(
                  controller: _sentFolder,
                  decoration: InputDecoration(
                    labelText: s.t(
                      'Папка «Отправленные»',
                      'Sent folder (optional)',
                    ),
                    hintText: 'Sent',
                  ),
                ),
                second: TextField(
                  controller: _trustedAuthHosts,
                  decoration: InputDecoration(
                    labelText: s.t(
                      'MX для разбора заголовков',
                      'MX for header parsing',
                    ),
                    hintText: 'mx.example.com',
                  ),
                ),
              ),
              if (c.error != null) ...[
                const SizedBox(height: 12),
                InlineAlert(message: c.error!.of(s)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: c.saving ? null : () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: c.saving ? null : _submit,
            child: c.saving ? const ButtonSpinner() : Text(s.save),
          ),
        ],
      ),
    );
  }
}
