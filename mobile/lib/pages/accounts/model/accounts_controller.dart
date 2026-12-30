import '../../../entities/email/email.dart';
import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';

/// Подключённые ящики и действия с ними.
class AccountsController extends Controller {
  AccountsController(
    this._accounts, {
    required this._drafts,
    required this.onChanged,
    required this.onNotice,
  });

  final MailAccountRepository _accounts;
  final LocalDrafts _drafts;

  /// Список рабочих ящиков, без архивных.
  final void Function(List<MailAccount> active) onChanged;
  final void Function(Phrase notice) onNotice;

  List<MailAccount>? _items;
  String? _error;
  int _request = 0;
  final Map<int, ConnectionTestResult> _tests = {};
  final Set<int> _busy = {};

  bool get loaded => _items != null;
  bool get isEmpty => _items?.isEmpty ?? true;
  List<MailAccount> get active =>
      _items?.where((a) => !a.archived).toList() ?? const [];
  List<MailAccount> get archived =>
      _items?.where((a) => a.archived).toList() ?? const [];
  String? get error => _error;

  bool isBusy(MailAccount account) => _busy.contains(account.id);
  ConnectionTestResult? testOf(MailAccount account) => _tests[account.id];

  Future<void> load() async {
    final request = ++_request;
    try {
      final items = await _accounts.list(includeArchived: true);
      if (isDisposed || request != _request) return;
      onChanged(items.where((a) => !a.archived).toList());
      update(() {
        _items = items;
        _error = null;
      });
    } on AppFailure catch (e) {
      if (request == _request) update(() => _error = e.message);
    }
  }

  Future<void> testConnection(MailAccount account) => _run(account, () async {
    final result = await _accounts.testConnection(account.id);
    _tests[account.id] = result;
    _notify(
      result.ok
          ? const Phrase('Соединение подтверждено', 'Connection verified')
          : const Phrase('Проверка выявила ошибку', 'Connection test failed'),
    );
  });

  Future<void> requestSync(MailAccount account) => _run(account, () async {
    await _accounts.requestSync(account.id);
    _notify(
      const Phrase(
        'Синхронизация поставлена в очередь',
        'Synchronization queued',
      ),
    );
    await load();
  });

  Future<void> setEnabled(MailAccount account, bool enabled) =>
      _run(account, () async {
        await _accounts.setEnabled(account.id, enabled: enabled);
        await load();
      });

  Future<void> makeDefault(MailAccount account) => _run(account, () async {
    await _accounts.makeDefault(account.id);
    _notify(
      const Phrase('Основной аккаунт обновлён', 'Default account updated'),
    );
    await load();
  });

  Future<void> archive(MailAccount account) => _run(account, () async {
    await _accounts.archive(account.id);
    _notify(
      const Phrase('Аккаунт архивирован, секреты удалены', 'Account archived'),
    );
    await load();
  });

  /// Вместе с ящиком удаляются и правки писем на этом устройстве.
  Future<void> purge(MailAccount account) => _run(account, () async {
    await _accounts.purge(account.id);
    await _drafts.clearAccount(account.id);
    _notify(const Phrase('Аккаунт удалён', 'Account deleted'));
    await load();
  });

  void _notify(Phrase notice) {
    if (!isDisposed) onNotice(notice);
  }

  Future<void> _run(MailAccount account, Future<void> Function() action) async {
    if (isBusy(account)) return;
    update(() => _busy.add(account.id));
    try {
      await action();
    } on AppFailure catch (e) {
      _notify(Phrase.plain(e.message));
    } finally {
      update(() => _busy.remove(account.id));
    }
  }
}
