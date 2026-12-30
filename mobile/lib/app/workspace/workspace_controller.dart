import 'dart:async';

import '../../entities/app_event/app_event.dart';
import '../../entities/email/email.dart';
import '../../entities/job/job.dart';
import '../../entities/mail_account/mail_account.dart';
import '../../pages/inbox/inbox.dart';
import '../../shared/core/app_failure.dart';
import '../../shared/core/controller.dart';

enum WorkspaceTab { inbox, calendar, accounts, jobs, settings }

/// Общее для вкладок: какая открыта, счётчики в навигации, список ящиков и
/// показ мастера настройки.
class WorkspaceController extends Controller {
  WorkspaceController({
    required this._accountsRepository,
    required this._jobs,
    required this._live,
    required this._onboardingCompleted,
  });

  static const _eventDelay = Duration(milliseconds: 300);

  final MailAccountRepository _accountsRepository;
  final JobRepository _jobs;
  final LiveUpdates _live;
  final bool Function() _onboardingCompleted;

  WorkspaceTab _tab = WorkspaceTab.inbox;
  InboxCounts _inbox = (waiting: 0, urgent: 0, drafts: 0);
  int _activeJobs = 0;
  int _deadJobs = 0;
  List<MailAccount> _accounts = const [];
  CategoryRequest? _categoryRequest;
  bool _onboarding = false;
  StreamSubscription<AppEvent>? _events;
  Timer? _refresh;

  WorkspaceTab get tab => _tab;
  InboxCounts get inbox => _inbox;
  int get activeJobs => _activeJobs;
  int get deadJobs => _deadJobs;

  /// Рабочие ящики, без архивных.
  List<MailAccount> get accounts => _accounts;
  CategoryRequest? get categoryRequest => _categoryRequest;
  bool get onboarding => _onboarding;

  void start() {
    _events = _live.stream.listen((_) {
      _refresh ??= Timer(_eventDelay, () {
        _refresh = null;
        _loadJobCounts();
      });
    });
    _live.start();
    load();
  }

  Future<void> load() => Future.wait([_loadJobCounts(), _loadAccounts()]);

  Future<void> _loadAccounts() async {
    try {
      final accounts = await _accountsRepository.list();
      final isNew =
          !_onboardingCompleted() && accounts.isEmpty && _inbox.waiting == 0;
      update(() {
        _accounts = accounts;
        if (isNew) _onboarding = true;
      });
    } on AppFailure {
      // Без ответа сервера нельзя решить, что пользователь новый. Повторить
      // загрузку можно на вкладке ящиков.
    }
  }

  Future<void> _loadJobCounts() async {
    try {
      final snapshot = await _jobs.snapshot();
      setJobCounts(snapshot.activeTotal, snapshot.count('dead'));
    } catch (_) {
      // Остаются прежние числа, причину покажет вкладка задач.
    }
  }

  void openTab(WorkspaceTab tab) => update(() => _tab = tab);

  void openCategory(MailCategory category) => update(() {
    _categoryRequest = CategoryRequest(category);
    _tab = WorkspaceTab.inbox;
  });

  void openOnboarding() => update(() => _onboarding = true);

  void closeOnboarding() => update(() => _onboarding = false);

  void setInboxCounts(InboxCounts counts) {
    if (_inbox != counts) update(() => _inbox = counts);
  }

  void setJobCounts(int active, int dead) {
    if (_activeJobs == active && _deadJobs == dead) return;
    update(() {
      _activeJobs = active;
      _deadJobs = dead;
    });
  }

  void setAccounts(List<MailAccount> accounts) =>
      update(() => _accounts = accounts);

  @override
  void dispose() {
    _refresh?.cancel();
    _events?.cancel();
    super.dispose();
  }
}
