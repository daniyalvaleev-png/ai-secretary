import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/onboarding_controller.dart';

/// Поля формы ящика. Ими владеет мастер, чтобы введённое не пропадало, когда
/// пользователь уходит на соседний шаг и возвращается.
class AccountFields {
  AccountFields({required String name})
    : name = TextEditingController(text: name) {
    applyPreset(0);
  }

  int presetIndex = 0;
  final TextEditingController name;
  final sender = TextEditingController();
  final imapHost = TextEditingController();
  final imapPort = TextEditingController();
  final username = TextEditingController();
  final imapPass = TextEditingController();
  final smtpHost = TextEditingController();
  final smtpPort = TextEditingController();
  final smtpPass = TextEditingController();

  void applyPreset(int index) {
    final preset = mailPresets[index];
    presetIndex = index;
    if (preset.imapHost.isNotEmpty) imapHost.text = preset.imapHost;
    imapPort.text = '${preset.imapPort}';
    if (preset.smtpHost.isNotEmpty) smtpHost.text = preset.smtpHost;
    smtpPort.text = '${preset.smtpPort}';
  }

  void clearPasswords() {
    imapPass.clear();
    smtpPass.clear();
  }

  MailAccountDraft toDraft({required int syncInterval}) =>
      MailAccountDraft.fromForm(
        sender: sender.text,
        displayName: name.text.trim().isEmpty ? sender.text : name.text,
        imapHost: imapHost.text,
        imapPort: imapPort.text,
        imapUsername: username.text,
        imapPassword: imapPass.text,
        smtpHost: smtpHost.text,
        smtpPort: smtpPort.text,
        smtpUsername: username.text,
        smtpPassword: smtpPass.text,
        syncIntervalSeconds: syncInterval,
        makeDefault: true,
      );

  void dispose() {
    for (final field in [
      name,
      sender,
      imapHost,
      imapPort,
      username,
      imapPass,
      smtpHost,
      smtpPort,
      smtpPass,
    ]) {
      field.dispose();
    }
  }
}

/// Подключение первого ящика с проверкой соединения.
class AccountStep extends StatefulWidget {
  const AccountStep({
    super.key,
    required this.s,
    required this.controller,
    required this.fields,
    required this.syncInterval,
  });

  final S s;
  final OnboardingController controller;
  final AccountFields fields;
  final int syncInterval;

  @override
  State<AccountStep> createState() => _AccountStepState();
}

class _AccountStepState extends State<AccountStep> {
  Future<void> _connect() async {
    final known = widget.controller.account;
    final draft = widget.fields.toDraft(syncInterval: widget.syncInterval);
    await widget.controller.connectAccount(draft);
    // Сервер принял пароли — на экране им больше делать нечего.
    if (mounted && widget.controller.account != known) {
      widget.fields.clearPasswords();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final controller = widget.controller;
    final fields = widget.fields;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final account = controller.account;
    final test = controller.test;
    final preset = mailPresets[fields.presetIndex];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.t(
            'Подключите почтовый ящик по IMAP/SMTP. Пароли шифруются AES-256-GCM на сервере и больше никогда не отображаются.',
            'Connect your mailbox via IMAP/SMTP. Passwords are encrypted with AES-256-GCM on Core and never shown again.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (var i = 0; i < mailPresets.length; i++)
              ChoiceChip(
                label: Text(mailPresets[i].name),
                selected: fields.presetIndex == i,
                onSelected: (_) => setState(() => fields.applyPreset(i)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          s.isEn ? preset.hintEn : preset.hintRu,
          style: theme.textTheme.bodySmall?.copyWith(color: colors.primary),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: fields.name,
          decoration: InputDecoration(
            labelText: s.t('Название аккаунта', 'Account label'),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fields.sender,
          decoration: InputDecoration(
            labelText: s.t('Email отправителя', 'Sender email'),
            hintText: 'you@example.com',
          ),
          keyboardType: TextInputType.emailAddress,
        ),
        const SizedBox(height: 10),
        ResponsiveFieldPair(
          firstFlex: 3,
          secondFlex: 1,
          first: TextField(
            controller: fields.imapHost,
            decoration: const InputDecoration(labelText: 'IMAP host'),
          ),
          second: TextField(
            controller: fields.imapPort,
            decoration: const InputDecoration(labelText: 'Port'),
            keyboardType: TextInputType.number,
          ),
        ),
        const SizedBox(height: 10),
        ResponsiveFieldPair(
          firstFlex: 3,
          secondFlex: 1,
          first: TextField(
            controller: fields.smtpHost,
            decoration: const InputDecoration(labelText: 'SMTP host'),
          ),
          second: TextField(
            controller: fields.smtpPort,
            decoration: const InputDecoration(labelText: 'Port'),
            keyboardType: TextInputType.number,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fields.username,
          decoration: InputDecoration(
            labelText: s.t(
              'Логин IMAP/SMTP (если отличается от email)',
              'IMAP/SMTP username (optional)',
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fields.imapPass,
          obscureText: true,
          decoration: InputDecoration(
            labelText: s.t('Пароль приложения IMAP', 'IMAP app password'),
            helperText: account?.hasImapPassword ?? false
                ? s.t(
                    'Пароль сохранён (не отображается)',
                    'Password saved (hidden)',
                  )
                : null,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: fields.smtpPass,
          obscureText: true,
          decoration: InputDecoration(
            labelText: s.t('Пароль приложения SMTP', 'SMTP app password'),
          ),
        ),
        const SizedBox(height: 14),
        Wrap(
          children: [
            FilledButton.tonalIcon(
              onPressed: controller.busy ? null : _connect,
              icon: const Icon(Icons.network_check, size: 18),
              label: Text(
                s.t(
                  'Сохранить и проверить соединение',
                  'Save & test connection',
                ),
              ),
            ),
            if (account != null) ...[
              const SizedBox(width: 10),
              Icon(Icons.check_circle, color: statusColors(context, 'ok').$2),
            ],
          ],
        ),
        if (test != null) ...[
          const SizedBox(height: 12),
          ConnectionReport(
            result: test,
            s: s,
            okTitle: const Phrase('Подключение успешно', 'Connection verified'),
            failedTitle: const Phrase(
              'Есть проблемы подключения',
              'Connection issues detected',
            ),
          ),
        ],
      ],
    );
  }
}
