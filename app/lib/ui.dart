import 'package:material_ui/material_ui.dart';

/// Unified AI Secretary v0.5.0 Design System.
/// Disciplined slate/obsidian surfaces, 1px hairline borders, clear typographic
/// hierarchy, and semantic status colors without noisy gradients.

const _accentLight = Color(0xFF4338CA); // refined indigo
const _accentDark = Color(0xFF818CF8);

ThemeData buildTheme(Brightness brightness) {
  final light = brightness == Brightness.light;
  final base = ColorScheme.fromSeed(
    seedColor: light ? _accentLight : _accentDark,
    brightness: brightness,
  );
  final scheme = light
      ? base.copyWith(
          primary: _accentLight,
          surface: const Color(0xFFF7F8FA),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFF9FAFB),
          surfaceContainer: Colors.white,
          surfaceContainerHigh: const Color(0xFFF1F3F6),
          surfaceContainerHighest: const Color(0xFFE9ECF2),
          outlineVariant: const Color(0xFFE2E6EE),
          onSurface: const Color(0xFF111827),
          onSurfaceVariant: const Color(0xFF5B6475),
        )
      : base.copyWith(
          primary: _accentDark,
          surface: const Color(0xFF0F1117),
          surfaceContainerLowest: const Color(0xFF141720),
          surfaceContainerLow: const Color(0xFF161A24),
          surfaceContainer: const Color(0xFF191D28),
          surfaceContainerHigh: const Color(0xFF212636),
          surfaceContainerHighest: const Color(0xFF2A3042),
          outlineVariant: const Color(0xFF293040),
          onSurface: const Color(0xFFF3F4F6),
          onSurfaceVariant: const Color(0xFF9CA3AF),
        );

  final radius = BorderRadius.circular(10);
  final panelRadius = BorderRadius.circular(12);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      color: scheme.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: panelRadius,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      indicatorColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.2),
      height: 62,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      indicatorColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.2),
      selectedIconTheme: IconThemeData(color: scheme.primary, size: 20),
      unselectedIconTheme: IconThemeData(
        color: scheme.onSurfaceVariant,
        size: 20,
      ),
      selectedLabelTextStyle: TextStyle(
        color: scheme.primary,
        fontWeight: FontWeight.w600,
        fontSize: 13,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: scheme.onSurfaceVariant,
        fontWeight: FontWeight.w500,
        fontSize: 13,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      side: BorderSide(color: scheme.outlineVariant),
      selectedColor: scheme.primary.withValues(alpha: light ? 0.12 : 0.22),
      backgroundColor: scheme.surfaceContainer,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: light ? Colors.white : scheme.surfaceContainerHigh,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: radius,
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: radius),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        side: BorderSide(color: scheme.outlineVariant),
        shape: RoundedRectangleBorder(borderRadius: radius),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 42),
        shape: RoundedRectangleBorder(borderRadius: radius),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: radius),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1),
  );
}

ThemeMode parseThemeMode(String raw) => switch (raw.toLowerCase()) {
  'light' => ThemeMode.light,
  'dark' => ThemeMode.dark,
  _ => ThemeMode.system,
};

// --- Status Labels & Colors ---

const _statusLabelsRu = {
  'pending': 'Ждёт решения',
  'drafting': 'Пишу черновик…',
  'draft_ready': 'Черновик готов',
  'draft_failed': 'Черновик не вышел',
  'sending': 'Отправляю…',
  'send_unknown': 'Требует проверки',
  'sent': 'Отправлено',
  'rejected': 'Отклонено',
  'skipped': 'Без ответа',
  'spam': 'Спам',
  'confirmed': 'Подтверждено',
  'done': 'Готово',
  'approved': 'Одобрено',
};

const _statusLabelsEn = {
  'pending': 'Needs decision',
  'drafting': 'Drafting…',
  'draft_ready': 'Draft ready',
  'draft_failed': 'Draft failed',
  'sending': 'Sending…',
  'send_unknown': 'Needs verification',
  'sent': 'Sent',
  'rejected': 'Rejected',
  'skipped': 'Skipped',
  'spam': 'Spam',
  'confirmed': 'Confirmed',
  'done': 'Done',
  'approved': 'Approved',
};

String statusLabel(String status, {bool isEn = false}) =>
    (isEn ? _statusLabelsEn : _statusLabelsRu)[status] ?? status;

(Color bg, Color fg) statusColors(BuildContext context, String status) {
  final s = Theme.of(context).colorScheme;
  final light = Theme.of(context).brightness == Brightness.light;
  return switch (status) {
    'pending' || 'retrying' =>
      light
          ? (const Color(0xFFFEF3C7), const Color(0xFF92400E))
          : (const Color(0xFF3A2A08), const Color(0xFFFCD34D)),
    'draft_ready' || 'running' || 'syncing' =>
      light
          ? (const Color(0xFFE0E7FF), const Color(0xFF3730A3))
          : (const Color(0xFF1E2448), const Color(0xFFA5B4FC)),
    'draft_failed' || 'send_unknown' || 'failed' || 'dead' || 'error' =>
      light
          ? (const Color(0xFFFEE2E2), const Color(0xFF991B1B))
          : (const Color(0xFF3F1518), const Color(0xFFFCA5A5)),
    'drafting' || 'sending' => (s.secondaryContainer, s.onSecondaryContainer),
    'sent' || 'done' || 'approved' || 'confirmed' || 'completed' || 'delivered' || 'ok' || 'idle' =>
      light
          ? (const Color(0xFFD1FAE5), const Color(0xFF065F46))
          : (const Color(0xFF0E3426), const Color(0xFF6EE7B7)),
    _ => (s.surfaceContainerHighest, s.onSurfaceVariant),
  };
}

String humanJobKind(String kind, {bool isEn = false}) => switch (kind) {
  'sync' => isEn ? 'Mail sync' : 'Синхронизация почты',
  'analysis' => isEn ? 'AI analysis' : 'ИИ-анализ письма',
  'draft' => isEn ? 'Draft generation' : 'Подготовка черновика',
  'send' => isEn ? 'Send reply' : 'Отправка ответа',
  'calendar_message' =>
    isEn ? 'Add email to calendar' : 'Встреча из письма в календарь',
  'calendar_create' => isEn ? 'Create calendar event' : 'Создание события',
  'calendar_update' => isEn ? 'Update calendar event' : 'Изменение события',
  'calendar_delete' => isEn ? 'Delete calendar event' : 'Удаление события',
  _ => kind,
};

String humanJobStatus(String status, {bool isEn = false}) => switch (status) {
  'pending' => isEn ? 'Queued' : 'Ожидает',
  'running' => isEn ? 'Running' : 'Выполняется',
  'retrying' => isEn ? 'Retrying' : 'Повтор',
  'completed' => isEn ? 'Completed' : 'Завершено',
  'failed' => isEn ? 'Failed' : 'Ошибка',
  'dead' => isEn ? 'Dead letter' : 'DLQ (остановлено)',
  _ => status,
};

String humanErrorCode(String code, {bool isEn = false}) => switch (code) {
  '' => '',
  'ai_unavailable' =>
    isEn
        ? 'Local AI (Ollama) was unreachable. The task retries automatically once Ollama is back.'
        : 'Локальный ИИ (Ollama) недоступен. Задача повторится автоматически после восстановления Ollama.',
  'agent_unavailable' =>
    isEn
        ? 'Draft Agent did not respond in time. Retry or check Agent health in Settings.'
        : 'Сервис агента черновиков не ответил. Повторите попытку или проверьте статус в Настройках.',
  'calendar_unavailable' =>
    isEn
        ? 'Calendar MCP is unavailable. Verify the local calendar service is running.'
        : 'Сервис календаря недоступен. Проверьте, запущен ли локальный Calendar MCP.',
  'calendar_conflict' =>
    isEn
        ? 'Time slot conflicts with another event in your calendar.'
        : 'Выбранное время пересекается с другим событием в вашем календаре.',
  'calendar_outcome_unknown' =>
    isEn
        ? 'Calendar response was lost after sending the request. Check your calendar before retrying.'
        : 'Ответ календаря потерян после отправки запроса. Проверьте календарь перед повтором.',
  'send_unknown' =>
    isEn
        ? 'SMTP dispatch outcome is uncertain. Check your Sent folder before trying again to avoid duplicates.'
        : 'Результат отправки по SMTP неизвестен. Проверьте папку «Отправленные», чтобы не отправить письмо дважды.',
  'lease_expired' =>
    isEn
        ? 'Worker lease expired (e.g. Core restarted mid-task). Safe tasks retry automatically; external writes pause for verification.'
        : 'Истекла аренда воркера (например, при перезапуске Core). Безопасные задачи возобновляются сами; внешние отправки требуют проверки.',
  'cancelled' =>
    isEn ? 'Task was cancelled by user or account update.' : 'Задача отменена пользователем или обновлением аккаунта.',
  'session_revoked' =>
    isEn ? 'Session expired or was revoked during execution.' : 'Сессия истекла или была отозвана во время выполнения.',
  'account_changed' =>
    isEn
        ? 'Mail account configuration changed while the task was queued.'
        : 'Конфигурация почтового аккаунта изменилась во время выполнения задачи.',
  'resource_changed' =>
    isEn ? 'Email was modified or deleted before completion.' : 'Письмо было изменено или удалено до завершения задачи.',
  'draft_invalid' =>
    isEn
        ? 'Generated draft failed safety/quality checks. Try redrafting or write manually.'
        : 'Сгенерированный черновик не прошёл проверку безопасности. Попробуйте переписать или отредактируйте вручную.',
  'sync_disabled' =>
    isEn ? 'IMAP synchronization is disabled on Core.' : 'Синхронизация IMAP выключена в конфигурации Core.',
  'send_disabled' =>
    isEn ? 'SMTP sending is disabled on Core.' : 'Отправка SMTP выключена в конфигурации Core.',
  _ => code,
};

class StatusPill extends StatelessWidget {
  const StatusPill(this.status, {super.key, this.isEn = false});

  final String status;
  final bool isEn;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, status);
    final busy = status == 'drafting' || status == 'sending' || status == 'running';
    return Pill(
      label: statusLabel(status, isEn: isEn),
      bg: bg,
      fg: fg,
      leading: busy
          ? SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(strokeWidth: 1.5, color: fg),
            )
          : null,
    );
  }
}

class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    required this.bg,
    required this.fg,
    this.leading,
  });

  final String label;
  final Color bg;
  final Color fg;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 5)],
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}

class UrgentPill extends StatelessWidget {
  const UrgentPill({super.key, this.isEn = false});

  final bool isEn;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, 'error');
    return Pill(
      label: isEn ? 'Urgent' : 'Срочно',
      bg: bg,
      fg: fg,
      leading: Icon(Icons.bolt, size: 12, color: fg),
    );
  }
}

// --- Sender helpers ---

String senderName(String from) {
  final f = from.trim();
  final lt = f.indexOf('<');
  if (lt > 0) {
    final name = f.substring(0, lt).trim().replaceAll('"', '');
    if (name.isNotEmpty) return name;
  }
  final addr = senderAddress(f);
  final at = addr.indexOf('@');
  return at > 0 ? addr.substring(0, at) : addr;
}

String senderAddress(String from) {
  final m = RegExp(r'<([^>]+)>').firstMatch(from);
  return (m?[1] ?? from).trim();
}

const _avatarHues = [
  Color(0xFF4338CA),
  Color(0xFF0E7490),
  Color(0xFF047857),
  Color(0xFFB45309),
  Color(0xFFBE185D),
  Color(0xFF6D28D9),
  Color(0xFF1D4ED8),
  Color(0xFF4D7C0F),
];

class SenderAvatar extends StatelessWidget {
  const SenderAvatar({
    super.key,
    required this.from,
    this.suspicious = false,
    this.size = 40,
  });

  final String from;
  final bool suspicious;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (errBg, errFg) = statusColors(context, 'error');
    if (suspicious) {
      return CircleAvatar(
        radius: size / 2,
        backgroundColor: errBg,
        child: Icon(Icons.gpp_maybe, color: errFg, size: size * 0.52),
      );
    }
    final addr = senderAddress(from).toLowerCase();
    final hue =
        _avatarHues[addr.codeUnits.fold(0, (a, b) => a + b) %
            _avatarHues.length];
    final name = senderName(from);
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: hue.withValues(alpha: 0.14),
      child: Text(
        name.isEmpty ? '?' : name.characters.first.toUpperCase(),
        style: TextStyle(
          color: hue,
          fontWeight: FontWeight.w700,
          fontSize: size * 0.38,
        ),
      ),
    );
  }
}

// --- Date helpers ---

const _monthsShort = [
  'янв',
  'февр',
  'марта',
  'апр',
  'мая',
  'июня',
  'июля',
  'авг',
  'сент',
  'окт',
  'нояб',
  'дек',
];
const _months = [
  'января',
  'февраля',
  'марта',
  'апреля',
  'мая',
  'июня',
  'июля',
  'августа',
  'сентября',
  'октября',
  'ноября',
  'декабря',
];
const _weekdays = [
  'Понедельник',
  'Вторник',
  'Среда',
  'Четверг',
  'Пятница',
  'Суббота',
  'Воскресенье',
];

String _two(int n) => n.toString().padLeft(2, '0');
String hhmm(DateTime d) => '${_two(d.hour)}:${_two(d.minute)}';
bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String shortDate(DateTime? d, {DateTime? now}) {
  if (d == null) return '';
  final n = now ?? DateTime.now();
  final diff = n.difference(d);
  if (!diff.isNegative && diff.inMinutes < 60) {
    return diff.inMinutes <= 0 ? 'только что' : '${diff.inMinutes} мин';
  }
  if (_sameDay(d, n)) return hhmm(d);
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) return 'вчера';
  if (d.year == n.year) return '${d.day} ${_monthsShort[d.month - 1]}';
  return '${_two(d.day)}.${_two(d.month)}.${d.year}';
}

String fullDate(DateTime? d, {DateTime? now}) {
  if (d == null) return '';
  final n = now ?? DateTime.now();
  if (_sameDay(d, n)) return 'сегодня в ${hhmm(d)}';
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return 'вчера в ${hhmm(d)}';
  }
  return '${d.day} ${_months[d.month - 1]} в ${hhmm(d)}';
}

String dayTitle(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  if (_sameDay(d, n)) return 'Сегодня, ${d.day} ${_months[d.month - 1]}';
  if (_sameDay(d, n.add(const Duration(days: 1)))) {
    return 'Завтра, ${d.day} ${_months[d.month - 1]}';
  }
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return 'Вчера, ${d.day} ${_months[d.month - 1]}';
  }
  return '${_weekdays[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]}';
}

DateTime? parseLocal(String s) => DateTime.tryParse(s.replaceFirst(' ', 'T'));

String formatEpochMs(int ms) {
  if (ms <= 0) return '—';
  final dt = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  return fullDate(dt);
}

// --- Shared Panels, Skeletons & Alerts ---

class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 17, color: s.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.1,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class InlineAlert extends StatelessWidget {
  const InlineAlert({
    super.key,
    required this.message,
    this.title,
    this.isError = true,
    this.icon,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final String? title;
  final bool isError;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, isError ? 'error' : 'pending');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            icon ?? (isError ? Icons.error_outline : Icons.info_outline),
            color: fg,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Text(
                    title!,
                    style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                Text(message, style: TextStyle(color: fg, fontSize: 13)),
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(foregroundColor: fg),
              child: Text(actionLabel!),
            ),
        ],
      ),
    );
  }
}

class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.count = 4});

  final int count;

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).colorScheme.surfaceContainerHighest;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      itemCount: count,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, _) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: base, shape: BoxShape.circle),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: 12,
                      width: 140,
                      decoration: BoxDecoration(
                        color: base,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 14,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: base,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      height: 11,
                      width: 210,
                      decoration: BoxDecoration(
                        color: base.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: s.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: s.outlineVariant),
            ),
            child: Icon(icon, size: 28, color: s.onSurfaceVariant),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: s.onSurfaceVariant,
              ),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 18), action!],
        ],
      ),
    );
  }
}
