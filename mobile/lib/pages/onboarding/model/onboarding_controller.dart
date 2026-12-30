import '../../../entities/mail_account/mail_account.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';

enum OnboardingStep { profile, region, account, sync, finish }

/// Пошаговая настройка после первого входа. Каждый шаг сохраняется сразу,
/// поэтому прерванную настройку можно продолжить.
class OnboardingController extends Controller {
  OnboardingController({
    required this._settingsRepository,
    required this._accounts,
    required UserSettings initial,
    required this.onSettingsUpdated,
    required this.onCompleted,
  }) : _settings = initial;

  final SettingsRepository _settingsRepository;
  final MailAccountRepository _accounts;
  final void Function(UserSettings settings) onSettingsUpdated;
  final void Function() onCompleted;

  UserSettings _settings;
  OnboardingStep _step = OnboardingStep.profile;
  bool _busy = false;
  Phrase? _error;
  MailAccount? _account;
  ConnectionTestResult? _test;
  Phrase? _syncNote;

  OnboardingStep get step => _step;
  bool get busy => _busy;
  Phrase? get error => _error;

  /// Ящик, подключённый на третьем шаге.
  MailAccount? get account => _account;
  ConnectionTestResult? get test => _test;
  Phrase? get syncNote => _syncNote;

  void back() {
    if (_busy || _step == OnboardingStep.values.first) return;
    _goTo(OnboardingStep.values[_step.index - 1]);
  }

  /// Сохраняет ответы текущего шага и открывает следующий.
  Future<void> next(SettingsPatch answers) async {
    if (_busy) return;
    if (_step == OnboardingStep.finish) return finish();
    // Ящик сохраняется своей кнопкой, и подключать его необязательно.
    if (_step != OnboardingStep.account && !await _save(answers)) return;
    if (isDisposed) return;
    _goTo(OnboardingStep.values[_step.index + 1]);
    if (_step == OnboardingStep.finish) await _startFirstSync();
  }

  Future<void> finish() async {
    if (_busy) return;
    final saved = await _save(const SettingsPatch(onboardingCompleted: true));
    if (saved && !isDisposed) onCompleted();
  }

  /// Закрывает мастер, не дожидаясь ответов. Если его уже прошли на другом
  /// устройстве, этого тоже достаточно.
  Future<void> skip() async {
    if (_busy) return;
    await _save(const SettingsPatch(onboardingCompleted: true));
    if (!isDisposed && _settings.onboardingCompleted) onCompleted();
  }

  void _goTo(OnboardingStep step) => update(() {
    _error = null;
    _step = step;
  });

  Future<bool> _save(SettingsPatch patch) async {
    var saved = false;
    await _run(() async {
      try {
        _remember(
          await _settingsRepository.save(
            patch,
            expectedVersion: _settings.version,
          ),
        );
        saved = true;
      } on AppFailure catch (e) {
        _error = Phrase.plain(e.message);
        if (e.isConflict) await _refreshSettings();
      }
    });
    return saved;
  }

  void _remember(UserSettings settings) {
    if (isDisposed) return;
    _settings = settings;
    onSettingsUpdated(settings);
  }

  Future<void> _refreshSettings() async {
    try {
      _remember(await _settingsRepository.load());
    } on AppFailure {
      // Ответы остаются на экране, повторить можно, когда сервер вернётся.
    }
  }

  Future<void> connectAccount(MailAccountDraft draft) async {
    if (_busy) return;
    if (!MailAccountDraft.isSenderValid(draft.sender)) {
      update(
        () => _error = const Phrase(
          'Укажите корректный email-адрес отправителя',
          'Enter a valid sender email address',
        ),
      );
      return;
    }
    await _run(() async {
      _test = null;
      try {
        final existing = _account;
        final account = existing == null
            ? await _accounts.create(draft)
            : await _accounts.update(existing.id, draft);
        update(() => _account = account);
        await _testConnection(account);
      } on AppFailure catch (e) {
        _error = Phrase.plain(e.message);
      }
    });
  }

  Future<void> _testConnection(MailAccount account) async {
    try {
      _test = await _accounts.testConnection(account.id);
    } on AppFailure catch (e) {
      _error = Phrase(
        'Аккаунт сохранён, но проверка подключения вернула: ${e.message}',
        'Account saved, but connection check returned: ${e.message}',
      );
    }
  }

  Future<void> _startFirstSync() async {
    final account = _account;
    if (account == null) return;
    await _run(() async {
      try {
        await _accounts.requestSync(account.id);
        _syncNote = const Phrase(
          'Синхронизация поставлена в очередь Durable Jobs. Письма и ИИ-анализ появятся во Входящих автоматически.',
          'Initial sync queued in Durable Jobs. Emails and AI analysis will appear in your Inbox automatically.',
        );
      } on AppFailure catch (e) {
        _syncNote = Phrase(
          'Синхронизация сейчас отключена на сервере (${e.message}). Вы можете запустить её позже в разделе «Аккаунты».',
          'Sync is currently disabled on Core (${e.message}). You can trigger it later from Accounts.',
        );
      }
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    update(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } finally {
      update(() => _busy = false);
    }
  }
}
