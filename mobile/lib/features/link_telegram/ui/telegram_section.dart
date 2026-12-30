import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../entities/telegram/telegram.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import '../model/telegram_link_controller.dart';

/// Карточка Telegram: состояние бота, привязка чата и отсчёт срока кода.
class TelegramSection extends StatelessWidget {
  const TelegramSection({
    super.key,
    required this.s,
    required this.controller,
    required this.fallbackServiceStatus,
    required this.onRefresh,
  });

  final S s;
  final TelegramLinkController controller;

  /// Состояние сервиса из общей сводки сервера, пока нет ответа самого Telegram.
  final String? fallbackServiceStatus;
  final VoidCallback onRefresh;

  Future<void> _unlink(BuildContext context) async {
    final agreed = await askConfirmation(
      context,
      s: s,
      title: s.t('Отключить Telegram?', 'Disconnect Telegram?'),
      text: s.t(
        'Текущая привязка и незавершённые команды бота будут немедленно отозваны.',
        'Your current Telegram link and pending bot confirmations will be revoked immediately.',
      ),
      yes: s.t('Отключить', 'Disconnect'),
    );
    if (agreed) await controller.unlink();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _TelegramCard(
      s: s,
      telegram: controller.status,
      serviceStatus:
          controller.status?.serviceStatus ??
          fallbackServiceStatus ??
          'disabled',
      pendingToken: controller.pendingLink,
      error: controller.error,
      busy: controller.busy,
      onGenerateLink: controller.createLink,
      onUnlink: () => _unlink(context),
      onRefresh: onRefresh,
    ),
  );
}

class _TelegramCard extends StatefulWidget {
  const _TelegramCard({
    required this.s,
    required this.telegram,
    required this.serviceStatus,
    required this.pendingToken,
    required this.error,
    required this.busy,
    required this.onGenerateLink,
    required this.onUnlink,
    required this.onRefresh,
  });

  final S s;
  final TelegramStatus? telegram;
  final String serviceStatus;
  final TelegramLinkToken? pendingToken;
  final String? error;
  final bool busy;
  final VoidCallback onGenerateLink;
  final VoidCallback onUnlink;
  final VoidCallback onRefresh;

  @override
  State<_TelegramCard> createState() => _TelegramCardState();
}

class _TelegramCardState extends State<_TelegramCard> {
  Timer? _countdownTimer;
  DateTime? _expiresAt;

  @override
  void initState() {
    super.initState();
    _syncExpiry();
  }

  @override
  void didUpdateWidget(covariant _TelegramCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pendingToken?.code != widget.pendingToken?.code ||
        oldWidget.telegram?.activeTokenExpiresAt !=
            widget.telegram?.activeTokenExpiresAt) {
      _syncExpiry();
    }
  }

  void _syncExpiry() {
    _countdownTimer?.cancel();
    final tok = widget.pendingToken;
    if (tok == null) {
      _expiresAt = null;
      return;
    }
    final fromStatus = widget.telegram?.activeTokenExpiresAt;
    _expiresAt =
        fromStatus ??
        DateTime.now().add(
          Duration(seconds: tok.ttlSeconds > 0 ? tok.ttlSeconds : 600),
        );
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final rem = _remainingSeconds();
      if (rem <= 0) _countdownTimer?.cancel();
      setState(() {});
    });
  }

  int _remainingSeconds() {
    final exp = _expiresAt;
    if (exp == null) return 0;
    final diff = exp.difference(DateTime.now()).inSeconds;
    return diff > 0 ? diff : 0;
  }

  String _formatRemaining(int sec) {
    final m = sec ~/ 60;
    final r = sec % 60;
    return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = widget.s;
    final tg = widget.telegram;
    final configured = tg?.configured ?? false;
    final linked = tg?.linked ?? false;
    final svc = widget.serviceStatus;
    final botName = (tg?.botUsername ?? '').isNotEmpty
        ? '@${tg!.botUsername}'
        : s.t('не задан', 'not set');
    final svcLabel = switch (svc) {
      'ok' => s.t('Сервис: активен', 'Service: active'),
      'unavailable' => s.t('Сервис: недоступен', 'Service: unavailable'),
      _ => s.t('Сервис: отключён', 'Service: disabled'),
    };
    final linkColors = statusColors(
      context,
      linked ? 'ok' : (configured ? 'warn' : 'neutral'),
    );
    final svcColors = statusColors(
      context,
      svc == 'ok' ? 'ok' : (svc == 'unavailable' ? 'error' : 'neutral'),
    );
    final pending = widget.pendingToken;
    final remaining = _remainingSeconds();

    return SectionCard(
      icon: Icons.send_outlined,
      title: 'Telegram',
      trailing: Pill(
        label: linked
            ? s.t('Подключён', 'Linked')
            : s.t('Не подключён', 'Not linked'),
        bg: linkColors.$1,
        fg: linkColors.$2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              Pill(label: svcLabel, bg: svcColors.$1, fg: svcColors.$2),
              Chip(
                avatar: const Icon(Icons.smart_toy_outlined, size: 16),
                label: Text('${s.t('Бот', 'Bot')}: $botName'),
              ),
            ],
          ),
          if (tg?.relinkRequired == true) ...[
            const SizedBox(height: 8),
            InlineAlert(
              title: s.t(
                'Требуется перепривязка Telegram',
                'Telegram re-link required',
              ),
              message: s.t(
                'Прежняя привязка отозвана после смены пароля или выхода со всех устройств.',
                'Previous binding was revoked after password change or sign-out everywhere.',
              ),
            ),
          ],
          if (widget.error != null) ...[
            const SizedBox(height: 8),
            InlineAlert(message: widget.error!),
          ],
          const SizedBox(height: 8),
          Text(
            configured
                ? s.t(
                    'Уведомления и команды в Telegram используют настройки выше (вкл/выкл, «Только срочные», тихие часы). Переписка с ботом не имеет сквозного шифрования — предпросмотр содержит адреса и текст ответа. Не включайте секреты в черновик. Прокси настраивается оператором на сервере.',
                    'Telegram notifications follow your settings above (enabled, urgent only, quiet hours). Bot chats are not E2E encrypted — previews include addresses and the reply text. Keep secrets out of drafts. Proxy is configured by the operator on the server.',
                  )
                : s.t(
                    'Telegram-микросервис не настроен на сервере. Основное приложение, почта и календарь работают полностью независимо от Telegram.',
                    'Telegram microservice is not configured on this server. Mail, calendar and this app work completely independently.',
                  ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (configured) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: widget.busy ? null : widget.onGenerateLink,
                  icon: widget.busy
                      ? const ButtonSpinner()
                      : const Icon(Icons.link, size: 18),
                  label: Text(
                    linked
                        ? s.t('Перепривязать Telegram', 'Re-link Telegram')
                        : s.t('Подключить Telegram', 'Connect Telegram'),
                  ),
                ),
                if (linked)
                  OutlinedButton.icon(
                    onPressed: widget.busy ? null : widget.onUnlink,
                    icon: const Icon(Icons.link_off, size: 18),
                    label: Text(s.t('Отключить', 'Disconnect')),
                  ),
                OutlinedButton.icon(
                  onPressed: widget.busy ? null : widget.onRefresh,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(s.t('Обновить статус', 'Refresh status')),
                ),
              ],
            ),
          ],
          if (pending != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        s.t(
                          'Одноразовый код привязки (не передавайте другим):',
                          'One-time link code (do not share):',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Pill(
                        label: remaining > 0
                            ? '${s.t("Осталось", "Expires in")} ${_formatRemaining(remaining)}'
                            : s.t('Срок истёк', 'Expired'),
                        bg: statusColors(
                          context,
                          remaining > 0 ? 'pending' : 'error',
                        ).$1,
                        fg: statusColors(
                          context,
                          remaining > 0 ? 'pending' : 'error',
                        ).$2,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    pending.deepLink.isNotEmpty
                        ? pending.deepLink
                        : '/start ${pending.code}',
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: remaining <= 0
                            ? null
                            : () {
                                final val = pending.deepLink.isNotEmpty
                                    ? pending.deepLink
                                    : '/start ${pending.code}';
                                Clipboard.setData(ClipboardData(text: val));
                                showToast(
                                  context,
                                  s.t(
                                    'Ссылка/код скопированы',
                                    'Link/code copied',
                                  ),
                                );
                              },
                        icon: const Icon(Icons.copy, size: 16),
                        label: Text(
                          pending.deepLink.isNotEmpty
                              ? s.t('Скопировать ссылку', 'Copy link')
                              : s.t('Скопировать команду', 'Copy command'),
                        ),
                      ),
                      if (remaining <= 0)
                        FilledButton.tonalIcon(
                          onPressed: widget.busy ? null : widget.onGenerateLink,
                          icon: const Icon(Icons.refresh, size: 16),
                          label: Text(
                            s.t('Получить новый код', 'Generate new code'),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
