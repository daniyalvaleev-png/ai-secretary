import 'package:material_ui/material_ui.dart';

import '../../../entities/email/email.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/email_controller.dart';

/// Предупреждение о возможном мошенничестве.
class SuspiciousBanner extends StatelessWidget {
  const SuspiciousBanner({super.key, required this.s, required this.email});

  final S s;
  final Email email;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, 'error');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.gpp_maybe, color: fg),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  email.status == 'spam'
                      ? s.t('Приглушено как спам', 'Muted as spam')
                      : s.t(
                          'Похоже на мошенничество',
                          'Potential phishing / fraud',
                        ),
                  style: TextStyle(color: fg, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (email.suspicionReason.isNotEmpty) email.suspicionReason,
                    s.t(
                      'Не переходи по ссылкам и ничего не отправляй, пока не проверишь.',
                      'Do not follow links or send money/data until verified.',
                    ),
                  ].join('\n'),
                  style: TextStyle(color: fg),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Связь оборвалась во время отправки: владелец сам проверяет, ушло ли письмо.
class SendUnknownBanner extends StatelessWidget {
  const SendUnknownBanner({
    super.key,
    required this.s,
    required this.controller,
  });

  final S s;
  final EmailController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SectionCard(
      icon: Icons.warning_amber_rounded,
      title: s.t('Исход отправки не подтверждён', 'Send outcome uncertain'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t(
              'Соединение прервалось после передачи письма на SMTP. Чтобы не отправить дубликат, повторная отправка заблокирована. Проверьте папку «Отправленные» и выберите фактический статус:',
              'Connection dropped after SMTP dispatch. Auto-retry is blocked to prevent duplicate mail. Check your Sent folder and confirm the actual state:',
            ),
          ),
          if (c.sentCheckNote != null) ...[
            const SizedBox(height: 8),
            Text(
              c.sentCheckNote!.of(s),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: c.working ? null : c.checkSentFolder,
                icon: const Icon(Icons.search, size: 16),
                label: Text(
                  s.t('Проверить «Отправленные»', 'Check Sent folder'),
                ),
              ),
              FilledButton.tonal(
                onPressed: c.working
                    ? null
                    : () => c.resolveSend(SendResolution.sent),
                child: Text(s.t('Письмо ушло (Отправлено)', 'Already sent')),
              ),
              OutlinedButton(
                onPressed: c.working
                    ? null
                    : () => c.resolveSend(SendResolution.notSent),
                child: Text(
                  s.t(
                    'Не ушло (Вернуть черновик)',
                    'Not sent (Return to draft)',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Ответ календаря потерян: встреча могла создаться, а могла и нет.
class MeetingUnknownBanner extends StatelessWidget {
  const MeetingUnknownBanner({
    super.key,
    required this.s,
    required this.controller,
  });

  final S s;
  final EmailController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SectionCard(
      icon: Icons.event_busy_outlined,
      title: s.t(
        'Исход записи в календарь неизвестен',
        'Calendar operation outcome uncertain',
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.t(
              'Ответ от Calendar MCP был потерян во время создания встречи. Повторное создание заблокировано, чтобы избежать дубликата. Проверьте состояние в Calendar MCP или сбросьте статус:',
              'Response from Calendar MCP was lost while creating the event. Duplicate creation is blocked. Verify against Calendar MCP or reset status:',
            ),
          ),
          if (c.meetingCheckNote != null) ...[
            const SizedBox(height: 8),
            Text(
              c.meetingCheckNote!.of(s),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: c.working
                    ? null
                    : () => c.checkMeeting(MeetingCheck.verify),
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: Text(s.t('Проверить в календаре', 'Verify in Calendar')),
              ),
              OutlinedButton(
                onPressed: c.working
                    ? null
                    : () => c.checkMeeting(MeetingCheck.confirmAbsent),
                child: Text(
                  s.t('События нет (Сбросить)', 'Not created (Reset)'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
