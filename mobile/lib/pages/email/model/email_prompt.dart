import '../../../entities/email/email.dart';

/// Вопрос владельцу, без ответа на который действие не выполняется.
sealed class EmailPrompt {
  const EmailPrompt();
}

class RestoreLegacyDraft extends EmailPrompt {
  const RestoreLegacyDraft();
}

/// Черновик изменили на сервере, пока его правили здесь.
class OverwriteServerDraft extends EmailPrompt {
  const OverwriteServerDraft(this.serverText);

  final String serverText;
}

class SendReply extends EmailPrompt {
  const SendReply(this.preview);

  final MailPreview preview;
}

class DiscardEdits extends EmailPrompt {
  const DiscardEdits();
}

class ResolveSend extends EmailPrompt {
  const ResolveSend(this.resolution);

  final SendResolution resolution;
}

class DownloadAttachment extends EmailPrompt {
  const DownloadAttachment(this.attachment);

  final EmailAttachment attachment;
}
