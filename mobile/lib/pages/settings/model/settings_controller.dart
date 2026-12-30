import '../../../entities/session/session.dart';
import '../../../entities/system/system.dart';
import '../../../entities/user_settings/user_settings.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';

/// Настройки пользователя и сведения о сессиях и сервере.
///
/// Сами настройки хранит приложение: от них зависят язык и тема. Экран получает
/// их через [_current] и сообщает о смене через [onSettingsChanged].
class SettingsController extends Controller {
  SettingsController({
    required this._settings,
    required this._auth,
    required this._system,
    required this._current,
    required this.onSettingsChanged,
    required this.onNotice,
  });

  final SettingsRepository _settings;
  final AuthRepository _auth;
  final SystemRepository _system;
  final UserSettings Function() _current;
  final void Function(UserSettings settings) onSettingsChanged;
  final void Function(Phrase notice) onNotice;

  List<SessionInfo> _sessions = const [];
  BackupStatus? _backup;
  Map<String, String> _systemStatus = const {};
  bool _saving = false;
  String? _error;
  Phrase? _loadError;
  int _request = 0;
  final Set<int> _revoking = {};

  List<SessionInfo> get sessions => _sessions;
  BackupStatus? get backup => _backup;
  Map<String, String> get systemStatus => _systemStatus;
  bool get saving => _saving;
  String? get error => _error;
  Phrase? get loadError => _loadError;
  bool isRevoking(SessionInfo session) => _revoking.contains(session.id);

  /// Разделы грузятся независимо: сбой одного не прячет остальные.
  Future<void> load() async {
    final request = ++_request;
    final failed = <Phrase>[];
    var sessionChanged = false;
    bool current() => !isDisposed && !sessionChanged && request == _request;

    Future<void> part<T>(
      Phrase name,
      Future<T> Function() fetch,
      void Function(T value) apply,
    ) async {
      try {
        final value = await fetch();
        if (current()) apply(value);
      } catch (e) {
        failed.add(name);
        if (e is AppFailure && e.isSessionChanged) sessionChanged = true;
      }
    }

    await Future.wait([
      part(
        const Phrase('настройки', 'settings'),
        _settings.load,
        onSettingsChanged,
      ),
      part(
        const Phrase('сессии', 'sessions'),
        _auth.sessions,
        (v) => update(() => _sessions = v),
      ),
      part(
        const Phrase('резервное копирование', 'backup'),
        _system.backup,
        (v) => update(() => _backup = v),
      ),
      part(
        const Phrase('состояние системы', 'status'),
        _system.status,
        (v) => update(() => _systemStatus = v),
      ),
    ]);
    if (!current()) return;
    update(
      () => _loadError = failed.isEmpty
          ? null
          : Phrase(
              'Не удалось обновить — ${failed.map((p) => p.ru).join(', ')}',
              'Failed to refresh — ${failed.map((p) => p.en).join(', ')}',
            ),
    );
  }

  Future<void> save(SettingsPatch patch, {Phrase? done}) => _exclusive(
    () async {
      _error = null;
      try {
        final updated = await _settings.save(
          patch,
          expectedVersion: _current().version,
        );
        if (isDisposed) return;
        onSettingsChanged(updated);
        if (done != null) _notify(done);
      } on AppFailure catch (e) {
        update(() => _error = e.message);
        // Настройки изменили на другом устройстве: показываем, что там сейчас.
        if (e.isConflict) await load();
        _notify(Phrase.plain(e.message));
      }
    },
  );

  Future<void> saveSyncInterval(String text) async {
    final seconds = parseSyncInterval(text);
    if (seconds == null) {
      _notify(
        const Phrase(
          'Укажите целое число от 30 до 86400 секунд',
          'Enter a whole number between 30 and 86400 seconds',
        ),
      );
      return;
    }
    await save(
      SettingsPatch(defaultSyncIntervalSeconds: seconds),
      done: const Phrase('Интервал сохранён', 'Sync interval saved'),
    );
  }

  Future<void> saveQuietHours(String start, String end) async {
    if (!isClockTime(start.trim()) || !isClockTime(end.trim())) {
      _notify(
        const Phrase(
          'Укажите время в формате ЧЧ:ММ (например, 22:00)',
          'Enter time in HH:MM format (e.g. 22:00)',
        ),
      );
      return;
    }
    await save(
      SettingsPatch(quietHoursStart: start.trim(), quietHoursEnd: end.trim()),
      done: const Phrase('Тихие часы сохранены', 'Quiet hours saved'),
    );
  }

  /// `true`, если пароль сменился и поля можно очистить.
  Future<bool> changePassword(String current, String next) async {
    if (_saving) return false;
    if (current.isEmpty || !isPasswordLongEnough(next)) {
      _notify(
        const Phrase(
          'Введите текущий пароль и новый пароль (минимум 10 символов)',
          'Enter current password and a new password (min 10 characters)',
        ),
      );
      return false;
    }
    var changed = false;
    await _exclusive(() async {
      try {
        await _auth.changePassword(current: current, next: next);
        changed = true;
        _notify(
          const Phrase(
            'Пароль обновлён. Остальные сессии отозваны.',
            'Password updated. Other sessions revoked.',
          ),
        );
        await load();
      } on AppFailure catch (e) {
        _notify(Phrase.plain(e.message));
      }
    });
    return changed;
  }

  Future<void> revoke(SessionInfo session) async {
    if (isRevoking(session)) return;
    update(() => _revoking.add(session.id));
    try {
      await _auth.revokeSession(session.id);
      _notify(const Phrase('Сессия отозвана', 'Session revoked'));
      if (!isDisposed) await load();
    } on AppFailure catch (e) {
      _notify(Phrase.plain(e.message));
    } finally {
      update(() => _revoking.remove(session.id));
    }
  }

  Future<Map<String, dynamic>?> exportMetadata() async {
    try {
      return await _system.exportMetadata();
    } on AppFailure catch (e) {
      _notify(Phrase.plain(e.message));
      return null;
    }
  }

  Future<void> _exclusive(Future<void> Function() action) async {
    if (_saving) return;
    update(() => _saving = true);
    try {
      await action();
    } finally {
      update(() => _saving = false);
    }
  }

  void _notify(Phrase notice) {
    if (!isDisposed) onNotice(notice);
  }
}
