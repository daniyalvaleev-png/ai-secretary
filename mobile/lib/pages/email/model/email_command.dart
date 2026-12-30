import '../../../entities/email/email.dart';

/// Кнопки под письмом.
enum EmailCommand {
  generateDraft,
  writeManually,
  reject,
  send,
  redraft,
  retryDraft,
  skip,
  notSpam,
}

/// Что можно сделать с письмом сейчас. Первая команда — главная.
///
/// Для подозрительного письма черновик не предлагается: отвечать мошеннику по
/// одной кнопке нельзя.
List<EmailCommand> commandsFor(Email email) => switch (email.status) {
  'pending' when email.suspicious => const [
    EmailCommand.reject,
    EmailCommand.writeManually,
  ],
  'pending' => const [
    EmailCommand.generateDraft,
    EmailCommand.writeManually,
    EmailCommand.reject,
  ],
  'draft_ready' => const [
    EmailCommand.send,
    EmailCommand.redraft,
    EmailCommand.skip,
  ],
  'draft_failed' => const [
    EmailCommand.retryDraft,
    EmailCommand.writeManually,
    EmailCommand.skip,
  ],
  'spam' => const [EmailCommand.notSpam],
  _ => const [],
};
