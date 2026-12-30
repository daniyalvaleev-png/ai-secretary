import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../entities/app_event/app_event.dart';
import '../../../entities/email/email.dart';
import '../../../shared/files/save_file.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/load_failure.dart';
import '../model/email_controller.dart';
import 'advice_card.dart';
import 'attachments_card.dart';
import 'draft_card.dart';
import 'email_actions.dart';
import 'email_banners.dart';
import 'email_header.dart';
import 'email_prompt_dialog.dart';
import 'meeting_card.dart';
import 'sender_checks_card.dart';

/// Экран одного письма.
class EmailPage extends StatefulWidget {
  const EmailPage({
    super.key,
    required this.uid,
    required this.emails,
    required this.drafts,
    required this.live,
    required this.s,
    required this.accountLabel,
  });

  final int uid;
  final EmailRepository emails;
  final LocalDrafts drafts;
  final LiveUpdates live;
  final S s;

  /// Название ящика по его номеру, пустое — если ящик неизвестен.
  final String Function(int accountId) accountLabel;

  @override
  State<EmailPage> createState() => _EmailPageState();
}

class _EmailPageState extends State<EmailPage> {
  late final EmailController _controller;
  late final StreamSubscription<AppEvent> _events;
  final _draft = TextEditingController();

  S get _s => widget.s;

  @override
  void initState() {
    super.initState();
    _controller = EmailController(
      uid: widget.uid,
      emails: widget.emails,
      drafts: widget.drafts,
      ask: (prompt) async =>
          mounted && await askEmailPrompt(context, _s, prompt),
      onNotice: (notice) {
        if (mounted) showToast(context, notice.of(_s));
      },
      saveFile: saveFile,
    )..addListener(_showDraft);
    _draft.addListener(() => _controller.editDraft(_draft.text));
    _controller.load();
    _events = widget.live.stream.listen((event) {
      if (event.uid == widget.uid || event.type == 'resync') _controller.load();
    });
  }

  /// Подставляет в поле черновик, который сменился не вводом, а сервером.
  void _showDraft() {
    if (_draft.text != _controller.draft) _draft.text = _controller.draft;
  }

  @override
  void dispose() {
    _events.cancel();
    _controller.dispose();
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _controller,
    builder: (context, _) {
      final email = _controller.email;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            _s.t('Письмо', 'Message'),
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            if (email != null)
              IconButton(
                tooltip: _s.refresh,
                icon: const Icon(Icons.refresh, size: 20),
                onPressed: _controller.working ? null : _controller.load,
              ),
          ],
        ),
        body: email == null
            ? _placeholder()
            : CenteredContent(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 28),
                  children: _sections(context, email),
                ),
              ),
        bottomNavigationBar: email == null
            ? null
            : EmailActions(s: _s, controller: _controller, email: email),
      );
    },
  );

  Widget _placeholder() {
    final error = _controller.error;
    if (error == null) return const Center(child: CircularProgressIndicator());
    return LoadFailure(s: _s, message: error.of(_s), onRetry: _controller.load);
  }

  List<Widget> _sections(BuildContext context, Email email) {
    final c = _controller;
    final checks = email.authResults;
    final sections = [
      if (email.suspicious) SuspiciousBanner(s: _s, email: email),
      if (email.status == 'send_unknown')
        SendUnknownBanner(s: _s, controller: c),
      if (email.calendarUnknown) MeetingUnknownBanner(s: _s, controller: c),
      _body(context, email),
      if (email.attachments.isNotEmpty)
        AttachmentsCard(s: _s, controller: c, items: email.attachments),
      if (checks != null && checks.source != 'none')
        SenderChecksCard(s: _s, auth: checks),
      if (AdviceCard.isUseful(email)) AdviceCard(s: _s, email: email),
      if (email.calendarNote.isNotEmpty || email.meetingStart.isNotEmpty)
        MeetingCard(s: _s, controller: c, email: email),
      if (c.showsDraft)
        DraftCard(s: _s, controller: c, email: email, field: _draft),
    ];
    return [
      EmailHeader(
        s: _s,
        email: email,
        accountLabel: widget.accountLabel(email.accountId),
      ),
      for (final section in sections) ...[const SizedBox(height: 12), section],
    ];
  }

  Widget _body(BuildContext context, Email email) {
    final text = email.body.trim();
    return SectionCard(
      icon: Icons.mail_outline,
      title: _s.t('Письмо', 'Message'),
      child: SelectableText(
        text.isEmpty ? _s.t('(пустое письмо)', '(empty message)') : text,
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.45),
      ),
    );
  }
}
