import 'dart:async';

import '../../../entities/email/email.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';

/// Сколько писем ждут внимания — для значков в навигации и сводки дня.
typedef InboxCounts = ({int waiting, int urgent, int drafts});

/// Список писем: раздел, ящик, поиск и подгрузка страниц.
class InboxController extends Controller {
  InboxController(this._emails, {required this.onCounts});

  static const _searchDelay = Duration(milliseconds: 250);
  static const _eventDelay = Duration(milliseconds: 300);

  final EmailRepository _emails;
  final void Function(InboxCounts counts) onCounts;

  List<Email> _items = const [];
  EmailCounts? _counts;
  bool _filteredByServer = false;
  MailCategory _category = MailCategory.waiting;
  int? _accountId;
  String _text = '';
  String _cursor = '';
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _request = 0;
  Timer? _reload;

  MailCategory get category => _category;
  int? get accountId => _accountId;
  bool get searching => _text.trim().isNotEmpty;
  bool get hasMore => _hasMore;
  bool get loading => _loading;
  bool get loadingMore => _loadingMore;
  String? get error => _error;
  EmailCounts? get counts => _counts;

  /// Есть ли у пользователя письма вообще, пусть и в других разделах.
  bool get hasAnyEmails => _items.isNotEmpty || (_counts?.all ?? 0) > 0;

  int get waitingCount =>
      _counts?.waiting ?? _items.where((e) => e.needsDecision).length;
  int get draftsCount =>
      _counts?.drafts ?? _items.where((e) => e.hasDraft).length;
  int get urgentCount => _counts?.urgent ?? 0;

  List<Email> get visible =>
      _filteredByServer ? _items : _items.where(_matches).toList();

  // Старые серверы отдают список без отбора, и он выполняется здесь.
  bool _matches(Email email) {
    if (_accountId != null && email.accountId != _accountId) return false;
    if (!_category.contains(email)) return false;
    final query = _text.trim().toLowerCase();
    return query.isEmpty ||
        email.subject.toLowerCase().contains(query) ||
        email.from.toLowerCase().contains(query) ||
        email.body.toLowerCase().contains(query);
  }

  void search(String text) {
    update(() {
      _text = text;
      _forgetPages();
    });
    _reloadAfter(_searchDelay);
  }

  void selectCategory(MailCategory next) {
    if (_category == next) return;
    update(() => _category = next);
    load();
  }

  void selectAccount(int? accountId) {
    update(() => _accountId = accountId);
    load();
  }

  /// Раздел, который открыли с другого экрана. Вызывается во время перестройки
  /// интерфейса, поэтому о смене не сообщает: следом экран запросит письма.
  void openCategory(MailCategory next) => _category = next;

  /// Сбрасывает отбор по ящику, которого больше нет.
  void keepAccounts(Iterable<int> accountIds) {
    if (!accountIds.contains(_accountId)) _accountId = null;
  }

  /// События идут пачками, поэтому список перечитывается один раз после паузы.
  void reloadSoon() => _reloadAfter(_eventDelay);

  void _reloadAfter(Duration delay) {
    _reload?.cancel();
    _reload = Timer(delay, load);
  }

  void _forgetPages() {
    _request++;
    _cursor = '';
    _hasMore = false;
    _loadingMore = false;
  }

  EmailQuery _query({String cursor = ''}) => EmailQuery(
    category: _category,
    accountId: _accountId,
    text: _text.trim(),
    cursor: cursor,
  );

  Future<void> load() async {
    if (isDisposed) return;
    _forgetPages();
    final request = _request;
    try {
      final page = await _emails.page(_query());
      final counts = page.counts ?? await _emails.counts(accountId: _accountId);
      if (isDisposed || request != _request) return;
      onCounts(_countsOf(page.items, counts));
      update(() {
        _items = page.items;
        _filteredByServer = page.counts != null;
        _counts = counts;
        _cursor = page.nextCursor;
        _hasMore = page.hasMore;
        _error = null;
        _loading = false;
      });
    } on AppFailure catch (e) {
      if (request != _request) return;
      update(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  static InboxCounts _countsOf(List<Email> items, EmailCounts? counts) => (
    waiting: counts?.waiting ?? items.where((e) => e.needsDecision).length,
    urgent: counts?.urgent ?? items.where(MailCategory.urgent.contains).length,
    drafts: counts?.drafts ?? items.where((e) => e.hasDraft).length,
  );

  Future<void> loadMore() async {
    if (_loadingMore || !_hasMore || _cursor.isEmpty) return;
    final request = _request;
    update(() => _loadingMore = true);
    try {
      final page = await _emails.page(_query(cursor: _cursor));
      if (request != _request) return;
      // Пока листали, могли прийти новые письма, и страницы пересеклись.
      final seen = {for (final e in _items) e.uid};
      update(() {
        _items = [..._items, ...page.items.where((e) => seen.add(e.uid))];
        _counts = page.counts ?? _counts;
        _cursor = page.nextCursor;
        _hasMore = page.hasMore;
        _error = null;
        _loadingMore = false;
      });
    } on AppFailure catch (e) {
      if (request != _request) return;
      update(() {
        _error = e.message;
        _loadingMore = false;
      });
    }
  }

  @override
  void dispose() {
    _reload?.cancel();
    super.dispose();
  }
}
