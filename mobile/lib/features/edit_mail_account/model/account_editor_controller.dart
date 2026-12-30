import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';

/// Добавление ящика и правка его настроек.
class AccountEditorController extends Controller {
  AccountEditorController(this._accounts, {this.existing});

  final MailAccountRepository _accounts;

  /// `null` — добавляем новый ящик.
  final MailAccount? existing;

  bool _saving = false;
  Phrase? _error;

  bool get saving => _saving;
  Phrase? get error => _error;

  /// `true`, если настройки сохранены.
  Future<bool> submit(MailAccountDraft draft) async {
    if (_saving) return false;
    if (!MailAccountDraft.isSenderValid(draft.sender)) {
      update(
        () => _error = const Phrase(
          'Укажите корректный email отправителя',
          'Enter a valid sender email',
        ),
      );
      return false;
    }
    update(() {
      _saving = true;
      _error = null;
    });
    final account = existing;
    try {
      if (account == null) {
        await _accounts.create(draft);
      } else {
        await _accounts.update(account.id, draft);
      }
      return true;
    } on AppFailure catch (e) {
      _error = Phrase.plain(e.message);
      return false;
    } finally {
      update(() => _saving = false);
    }
  }
}
