import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../model/email_prompt.dart';

/// Показывает вопрос владельцу и возвращает его ответ.
Future<bool> askEmailPrompt(BuildContext context, S s, EmailPrompt prompt) {
  final (title, text, yes) = _wording(s, prompt);
  return askConfirmation(context, s: s, title: title, text: text, yes: yes);
}

(String title, String text, String yes) _wording(
  S s,
  EmailPrompt prompt,
) => switch (prompt) {
  RestoreLegacyDraft() => (
    s.t('Восстановить старый черновик?', 'Recover previous draft?'),
    s.t(
      'Подтвердите, что это тот же сервер, ящик и письмо. Старые данные не содержат идентификатор экземпляра.',
      'Confirm this is the same server, mailbox and message. Older drafts lack an instance ID.',
    ),
    s.t('Восстановить', 'Recover'),
  ),
  OverwriteServerDraft(:final serverText) => (
    s.t('Черновик изменён на сервере', 'Draft changed on server'),
    '${s.t('Текущий текст на сервере:', 'Current server draft:')}\n\n$serverText',
    s.t('Использовать мои правки', 'Use my edits'),
  ),
  SendReply(:final preview) => (
    s.t('Отправить ответ?', 'Send reply?'),
    [
      if (preview.from.isNotEmpty) '${s.t('От', 'From')}: ${preview.from}',
      '${s.t('Кому', 'To')}: ${preview.to}',
      if (preview.subject.isNotEmpty)
        '${s.t('Тема', 'Subject')}: ${preview.subject}',
      '',
      preview.draft,
    ].join('\n'),
    s.t('Отправить', 'Send'),
  ),
  DiscardEdits() => (
    s.t('Переписать черновик?', 'Regenerate draft?'),
    s.t(
      'Твои правки пропадут — агент напишет новый вариант.',
      'Your local edits will be replaced with a new AI draft.',
    ),
    s.t('Переписать', 'Regenerate'),
  ),
  ResolveSend(resolution: SendResolution.sent) => (
    s.t('Подтвердить, что письмо ушло?', 'Mark as sent?'),
    s.t(
      'Выберите этот вариант, только если вы проверили папку «Отправленные» и письмо действительно отправлено.',
      'Only confirm this after verifying in your Sent folder that the message was delivered.',
    ),
    s.t('Подтвердить', 'Confirm'),
  ),
  ResolveSend(resolution: SendResolution.notSent) => (
    s.t('Вернуть к черновику?', 'Return to draft?'),
    s.t(
      'Письмо вернётся в статус «Черновик готов», и вы сможете отправить его заново.',
      'Message will return to Draft Ready so you can review and send again.',
    ),
    s.t('Подтвердить', 'Confirm'),
  ),
  DownloadAttachment(:final attachment) => (
    s.t('Скачать вложение?', 'Download attachment?'),
    '${attachment.filename}\n${s.t('Содержимое не проверено антивирусом. Открывайте только знакомые файлы.', 'Content has not been scanned. Open only files you recognize.')}',
    s.t('Скачать', 'Download'),
  ),
};
