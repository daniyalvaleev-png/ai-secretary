import 'dart:async';
import 'dart:typed_data';

import '../../../entities/email/email.dart';
import '../../../shared/core/app_failure.dart';
import '../../../shared/core/controller.dart';
import '../../../shared/i18n/l10n.dart';
import 'email_prompt.dart';

/// Одно письмо: чтение, черновик ответа, отправка и сверка неясных исходов.
class EmailController extends Controller {
  EmailController({
    required this.uid,
    required this._emails,
    required this._drafts,
    required this._ask,
    required this._onNotice,
    required this._saveFile,
  });

  static const _pollDelay = Duration(seconds: 2);

  final int uid;
  final EmailRepository _emails;
  final LocalDrafts _drafts;
  final Future<bool> Function(EmailPrompt prompt) _ask;
  final void Function(Phrase notice) _onNotice;

  /// Возвращает путь к файлу или `null`, если сохранением занялся браузер.
  final Future<String?> Function(String name, Uint8List bytes) _saveFile;

  Email? _email;
  Phrase? _error;
  bool _working = false;
  bool _writingManually = false;
  bool _restoredDraft = false;
  String _draft = '';

  /// Версия письма, поверх которой начали править черновик.
  int? _editRevision;
  Phrase? _sentCheckNote;
  Phrase? _meetingCheckNote;
  int _request = 0;
  Timer? _poll;

  Email? get email => _email;
  Phrase? get error => _error;
  bool get working => _working;
  String get draft => _draft;

  /// Черновик, который поднят с устройства и ещё не ушёл на сервер.
  bool get restoredDraft => _restoredDraft;
  Phrase? get sentCheckNote => _sentCheckNote;
  Phrase? get meetingCheckNote => _meetingCheckNote;

  bool get draftEdited =>
      _email != null && _draft.trim() != _email!.draft.trim();

  bool get showsDraft {
    final email = _email;
    return email != null &&
        (email.draft.isNotEmpty ||
            email.status == 'draft_ready' ||
            _writingManually);
  }

  // --- Чтение ---

  Future<void> load() async {
    final request = ++_request;
    bool current() => !isDisposed && request == _request;
    try {
      final fetched = await _emails.get(uid);
      if (!current()) return;
      final local = _email == null
          ? await _findLocalDraft(fetched, current)
          : null;
      if (!current()) return;
      if (local != null) _editRevision = local.revision ?? fetched.revision;
      _apply(fetched, restored: local?.text);
    } on AppFailure catch (e) {
      if (current()) update(() => _error = Phrase.plain(e.message));
    } catch (_) {
      if (!current()) return;
      update(
        () => _error = const Phrase(
          'Не удалось прочитать защищённый черновик',
          'Could not read protected draft',
        ),
      );
    }
  }

  Future<LocalDraft?> _findLocalDraft(
    Email email,
    bool Function() current,
  ) async {
    final accountId = email.accountId;
    final saved = await _drafts.read(uid, accountId: accountId);
    if (saved != null || !current()) return saved;

    final legacy = await _drafts.readLegacy(uid, accountId: accountId);
    if (legacy == null || !current()) return null;
    if (!await _ask(const RestoreLegacyDraft()) || !current()) return null;
    await _drafts.adoptLegacy(uid, legacy, accountId: accountId);
    return LocalDraft(legacy);
  }

  void _apply(Email next, {bool replaceDraft = false, String? restored}) {
    final previous = _email;
    // Ответы приходят не по порядку: старая версия не должна затереть новую.
    if (isDisposed || (previous != null && next.revision < previous.revision)) {
      return;
    }
    final keepEdits =
        !replaceDraft &&
        draftEdited &&
        (next.status == 'draft_ready' || next.status == 'pending');
    final draftChanged = next.draft != previous?.draft;
    final outcome = _outcomeOf(previous?.status, next.status);
    if (outcome != null) _onNotice(outcome);

    update(() {
      _email = next;
      _error = null;
      if (next.status == 'sent' || next.status == 'sending') {
        _writingManually = false;
      }
      if (_isWorthRestoring(restored, next)) {
        _draft = restored!;
        _writingManually = true;
        _restoredDraft = true;
      } else if (replaceDraft || (draftChanged && !keepEdits)) {
        _draft = next.draft;
        _editRevision = null;
        _restoredDraft = false;
      }
    });

    _poll?.cancel();
    if (next.busy) _poll = Timer(_pollDelay, load);
  }

  static bool _isWorthRestoring(String? draft, Email email) =>
      draft != null &&
      draft.trim().isNotEmpty &&
      draft.trim() != email.draft.trim() &&
      email.draftEditable;

  /// Чем закончилась работа, за которой следили с этого экрана.
  static Phrase? _outcomeOf(String? before, String after) =>
      switch ((before, after)) {
        ('sending', 'sent') => const Phrase('Ответ отправлен', 'Reply sent'),
        ('sending', 'send_unknown') => const Phrase(
          'Исход отправки неизвестен — проверь почту перед повтором',
          'Send outcome unknown — check Sent folder before retrying',
        ),
        ('sending', 'draft_ready') => const Phrase(
          'Не удалось отправить — попробуй ещё раз',
          'Failed to send — please try again',
        ),
        ('drafting', 'draft_failed') => const Phrase(
          'Черновик не получился — можно повторить',
          'Draft generation failed — you can retry',
        ),
        _ => null,
      };

  // --- Черновик ---

  void writeManually() => update(() => _writingManually = true);

  /// Каждая правка сразу ложится на устройство: письмо могут закрыть в любой
  /// момент, и текст не должен пропасть.
  void editDraft(String text) {
    final email = _email;
    if (email == null || text == _draft) return;
    update(() => _draft = text);
    if (!draftEdited) {
      _editRevision = null;
      unawaited(_forgetLocalDraft());
      return;
    }
    final revision = _editRevision ??= email.revision;
    unawaited(
      _drafts
          .write(
            uid,
            LocalDraft(text, revision: revision),
            accountId: email.accountId,
          )
          .catchError((Object _) {
            if (isDisposed) return;
            _onNotice(
              const Phrase(
                'Не удалось сохранить правки на устройстве',
                'Failed to save local edits',
              ),
            );
          }),
    );
  }

  Future<void> _forgetLocalDraft() async {
    try {
      await _drafts.clear(uid);
    } catch (_) {
      // Лишняя копия правки не мешает: при открытии она сверится с сервером.
    }
  }

  Future<bool> _mayOverwriteServerDraft(Email current) async {
    if (_editRevision == null || _editRevision == current.revision) return true;
    if (!await _ask(OverwriteServerDraft(current.draft)) || isDisposed) {
      return false;
    }
    _editRevision = current.revision;
    return true;
  }

  Future<void> _pushDraft(Email email) async {
    final saved = await _emails.saveDraft(
      uid,
      _draft,
      expectedRevision: _editRevision ?? email.revision,
    );
    await _forgetLocalDraft();
    _apply(saved, replaceDraft: true);
  }

  Future<void> saveDraft() async {
    final email = _email;
    if (_working || email == null || _draft.trim().isEmpty) return;
    if (!await _mayOverwriteServerDraft(email)) return;
    final saved = await _attempt(() => _pushDraft(email));
    if (saved) _onNotice(const Phrase('Черновик сохранён', 'Draft saved'));
  }

  Future<void> redraft() async {
    if (_working) return;
    if (draftEdited && !await _ask(const DiscardEdits())) return;
    if (await _act(EmailAction.redraft)) await _forgetLocalDraft();
  }

  // --- Отправка ---

  /// Отправляется ровно то, что владелец увидел в предпросмотре: его подпись
  /// выдаёт сервер, и без неё письмо не уйдёт.
  Future<void> send() async {
    final email = _email;
    if (_working || email == null) return;
    if (draftEdited && !await _mayOverwriteServerDraft(email)) return;

    MailPreview? preview;
    final prepared = await _attempt(() async {
      if (draftEdited) await _pushDraft(email);
      if (!isDisposed) preview = await _emails.preview(uid);
    });
    final ready = preview;
    if (!prepared || ready == null || isDisposed) return;
    if (ready.previewToken.isEmpty) {
      _onNotice(
        const Phrase(
          'Сервер не вернул токен предпросмотра',
          'Server did not return a preview token',
        ),
      );
      return;
    }

    if (!await _ask(SendReply(ready)) || isDisposed) return;
    await _attempt(() async {
      _apply(await _emails.send(uid, previewToken: ready.previewToken));
      await _forgetLocalDraft();
    });
  }

  // --- Действия ---

  Future<void> act(EmailAction action) => _act(action);

  Future<bool> _act(EmailAction action) =>
      _attempt(() async => _apply(await _emails.act(uid, action)));

  Future<void> addToCalendar() async {
    if (!await _act(EmailAction.addToCalendar)) return;
    final email = _email!;
    _onNotice(
      email.calendarUnknown
          ? const Phrase(
              'Исход записи в календарь не подтверждён — выполните сверку',
              'Calendar write outcome unconfirmed — please verify',
            )
          : email.calendarEventId.isNotEmpty
          ? const Phrase('Добавлено в календарь', 'Added to calendar')
          : const Phrase(
              'Запрос на добавление в календарь поставлен в очередь',
              'Calendar request queued',
            ),
    );
  }

  Future<void> download(EmailAttachment attachment) async {
    if (_working || !await _ask(DownloadAttachment(attachment)) || isDisposed) {
      return;
    }
    update(() => _working = true);
    try {
      final bytes = await _emails.downloadAttachment(uid, attachment);
      if (isDisposed) return;
      final path = await _saveFile(attachment.filename, bytes);
      if (isDisposed) return;
      _onNotice(
        path == null
            ? const Phrase('Скачивание начато', 'Download started')
            : Phrase.plain(path),
      );
    } catch (_) {
      if (isDisposed) return;
      _onNotice(
        const Phrase(
          'Не удалось сохранить вложение',
          'Could not save attachment',
        ),
      );
    } finally {
      update(() => _working = false);
    }
  }

  // --- Сверка ---

  Future<void> checkSentFolder() => _check((email) async {
    update(() => _sentCheckNote = null);
    final result = await _emails.checkSentFolder(uid, revision: email.revision);
    _sentCheckNote = result.detail.isNotEmpty
        ? Phrase.plain(result.detail)
        : result.found
        ? const Phrase(
            'Письмо найдено в папке «Отправленные». Можно безопасно подтвердить статус «Отправлено».',
            'Message found in Sent folder. Safe to mark as Sent.',
          )
        : const Phrase(
            'Письмо не найдено в папке «Отправленные». Проверьте ящик перед повторной отправкой.',
            'Not found in Sent folder. Verify mailbox before retrying.',
          );
  });

  Future<void> resolveSend(SendResolution resolution) async {
    final email = _email;
    if (_working || email == null) return;
    if (!await _ask(ResolveSend(resolution)) || isDisposed) return;
    await _attempt(
      () async => _apply(
        await _emails.resolveSend(uid, resolution, revision: email.revision),
      ),
    );
  }

  Future<void> checkMeeting(MeetingCheck check) => _check((email) async {
    update(() => _meetingCheckNote = null);
    final result = await _emails.checkMeeting(
      uid,
      check,
      revision: email.revision,
    );
    if (result.message != null) _apply(result.message!);
    if (result.resolved) {
      if (isDisposed) return;
      _onNotice(
        check == MeetingCheck.confirmAbsent
            ? const Phrase(
                'Неопределённый статус календаря сброшен',
                'Calendar status reset',
              )
            : const Phrase(
                'Событие календаря подтверждено',
                'Calendar event confirmed',
              ),
      );
      return;
    }
    _meetingCheckNote = result.nextHint.isNotEmpty
        ? Phrase.plain(result.nextHint)
        : result.found
        ? const Phrase('Событие найдено в календаре', 'Event found in calendar')
        : const Phrase(
            'Событие не найдено в Calendar MCP',
            'Event not found in Calendar MCP',
          );
  });

  /// Сверка только спрашивает сервер, поэтому после неудачи письмо не
  /// перечитывается.
  Future<void> _check(Future<void> Function(Email email) check) async {
    final email = _email;
    if (email == null) return;
    await _attempt(() => check(email), reloadOnFailure: false);
  }

  /// Выполняет одно действие за раз. После отказа сервера перечитывает письмо:
  /// скорее всего, оно успело измениться.
  Future<bool> _attempt(
    Future<void> Function() action, {
    bool reloadOnFailure = true,
  }) async {
    if (_working) return false;
    update(() => _working = true);
    try {
      await action();
      return !isDisposed;
    } on AppFailure catch (e) {
      if (!isDisposed) {
        _onNotice(Phrase.plain(e.message));
        if (reloadOnFailure) unawaited(load());
      }
      return false;
    } finally {
      update(() => _working = false);
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }
}
