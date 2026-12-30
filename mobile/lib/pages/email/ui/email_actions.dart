import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../model/email_command.dart';
import '../model/email_controller.dart';

/// Панель кнопок под письмом. Пока сервер занят, вместо кнопок — его статус.
class EmailActions extends StatelessWidget {
  const EmailActions({
    super.key,
    required this.s,
    required this.controller,
    required this.email,
  });

  final S s;
  final EmailController controller;
  final Email email;

  @override
  Widget build(BuildContext context) {
    if (email.busy) {
      return _bar(context, [
        Row(
          children: [
            const ButtonSpinner(size: 18),
            const SizedBox(width: 12),
            Text(statusLabel(email.status, isEn: s.isEn)),
          ],
        ),
      ]);
    }
    final commands = commandsFor(email);
    if (commands.isEmpty) return const SizedBox.shrink();
    return _bar(context, [for (final command in commands) _button(command)]);
  }

  Widget _bar(BuildContext context, List<Widget> buttons) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: SafeArea(
        top: false,
        child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
      ),
    );
  }

  Widget _button(EmailCommand command) {
    final c = controller;
    VoidCallback? unlessBusy(VoidCallback action) => c.working ? null : action;
    return switch (command) {
      EmailCommand.generateDraft => FilledButton.icon(
        onPressed: unlessBusy(() => c.act(EmailAction.confirm)),
        icon: const Icon(Icons.auto_awesome, size: 18),
        label: Text(s.t('Подтвердить', 'Generate draft')),
      ),
      EmailCommand.writeManually => OutlinedButton(
        onPressed: unlessBusy(c.writeManually),
        child: Text(s.t('Написать вручную', 'Write manually')),
      ),
      // У подозрительного письма отказ — главное действие.
      EmailCommand.reject when email.suspicious => FilledButton.icon(
        onPressed: unlessBusy(() => c.act(EmailAction.reject)),
        icon: const Icon(Icons.block, size: 18),
        label: Text(s.t('Отклонить', 'Reject')),
      ),
      EmailCommand.reject => TextButton(
        onPressed: unlessBusy(() => c.act(EmailAction.reject)),
        child: Text(s.t('Отклонить', 'Reject')),
      ),
      EmailCommand.send => FilledButton.icon(
        onPressed: unlessBusy(c.send),
        icon: const Icon(Icons.send, size: 18),
        label: Text(s.t('Отправить', 'Send')),
      ),
      EmailCommand.redraft => OutlinedButton.icon(
        onPressed: unlessBusy(c.redraft),
        icon: const Icon(Icons.refresh, size: 18),
        label: Text(s.t('Переписать', 'Redraft')),
      ),
      EmailCommand.retryDraft => FilledButton.icon(
        onPressed: unlessBusy(c.redraft),
        icon: const Icon(Icons.refresh, size: 18),
        label: Text(s.t('Повторить черновик', 'Retry draft')),
      ),
      EmailCommand.skip => TextButton(
        onPressed: unlessBusy(() => c.act(EmailAction.skip)),
        child: Text(s.t('Без ответа', 'Skip')),
      ),
      EmailCommand.notSpam => FilledButton.tonal(
        onPressed: unlessBusy(() => c.act(EmailAction.notSpam)),
        child: Text(s.t('Не спам', 'Not spam')),
      ),
    };
  }
}
