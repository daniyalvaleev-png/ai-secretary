import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../entities/app_event/app_event.dart';
import '../../../entities/calendar_event/calendar_event.dart';
import '../../../features/edit_calendar_event/edit_calendar_event.dart';
import '../../../shared/i18n/dates.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/load_failure.dart';
import '../../../shared/ui/search_field.dart';
import '../model/calendar_controller.dart';
import 'event_card.dart';
import 'unknown_operations_card.dart';

/// Календарь: сводка дня, события по дням, правка и проверка пересечений.
class CalendarPage extends StatefulWidget {
  const CalendarPage({
    super.key,
    required this.calendar,
    required this.live,
    required this.s,
    required this.timezone,
    required this.isActive,
    required this.summaryBuilder,
  });

  final CalendarRepository calendar;
  final LiveUpdates live;
  final S s;
  final String timezone;
  final bool isActive;

  /// Сводка дня. Кроме встреч в ней письма, поэтому собирает её приложение.
  final Widget Function(int todayEvents) summaryBuilder;

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  late final _controller = CalendarController(
    widget.calendar,
    onNotice: (notice) {
      if (mounted) showToast(context, notice.of(_s));
    },
  );
  final _search = TextEditingController();
  late final StreamSubscription<AppEvent> _events;

  S get _s => widget.s;

  @override
  void initState() {
    super.initState();
    _controller.load();
    _events = widget.live.stream.listen((event) {
      if (event.type.startsWith('calendar.') || event.type == 'resync') {
        _controller.load();
      }
    });
  }

  @override
  void didUpdateWidget(covariant CalendarPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _controller.load();
  }

  @override
  void dispose() {
    _events.cancel();
    _controller.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _edit([CalendarEvent? event]) async {
    final saved = await showEventEditor(
      context,
      calendar: widget.calendar,
      s: _s,
      timezone: widget.timezone,
      existing: event,
    );
    if (saved) await _controller.load();
  }

  Future<void> _delete(CalendarEvent event) async {
    final agreed = await askConfirmation(
      context,
      s: _s,
      title: _s.t('Удалить событие?', 'Delete event?'),
      text: event.title,
      yes: _s.delete,
    );
    if (agreed) await _controller.delete(event);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(_s.navCalendar),
      actions: [
        IconButton(
          tooltip: _s.t('Новое событие', 'New event'),
          onPressed: _edit,
          icon: const Icon(Icons.add),
        ),
        IconButton(
          tooltip: _s.refresh,
          onPressed: _controller.load,
          icon: const Icon(Icons.refresh),
        ),
        const SizedBox(width: 4),
      ],
    ),
    body: ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final events = _controller.visible;
        if (events != null) return _content(context, events);
        final error = _controller.error;
        return error == null
            ? const SkeletonList(count: 3)
            : LoadFailure(s: _s, message: error, onRetry: _controller.load);
      },
    ),
  );

  Widget _content(BuildContext context, List<CalendarEvent> events) =>
      CenteredContent(
        child: Column(
          children: [
            _padded(_toolbar(), top: 4, bottom: 8),
            _padded(_timezone(context)),
            _padded(widget.summaryBuilder(_controller.todayCount), top: 2),
            if (_controller.error != null)
              _padded(
                InlineAlert(
                  icon: Icons.cloud_off,
                  message: _controller.error!,
                  actionLabel: _s.retry,
                  onAction: _controller.load,
                ),
                top: 4,
              ),
            if (_controller.unknownOperations.isNotEmpty)
              _padded(
                UnknownOperationsCard(s: _s, controller: _controller),
                top: 4,
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _controller.load,
                child: events.isEmpty ? _empty() : _days(context, events),
              ),
            ),
          ],
        ),
      );

  static Widget _padded(Widget child, {double top = 0, double bottom = 6}) =>
      Padding(padding: EdgeInsets.fromLTRB(16, top, 16, bottom), child: child);

  Widget _toolbar() => LayoutBuilder(
    builder: (context, constraints) {
      final search = SearchField(
        s: _s,
        controller: _search,
        hint: _s.t('Поиск событий', 'Search events'),
        onChanged: _controller.search,
      );
      if (constraints.maxWidth < 540) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [search, const SizedBox(height: 8), _range()],
        );
      }
      return Row(
        children: [
          Expanded(child: search),
          const SizedBox(width: 8),
          _range(),
        ],
      );
    },
  );

  Widget _range() => SegmentedButton<int>(
    showSelectedIcon: false,
    style: const ButtonStyle(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    segments: [
      for (final days in CalendarController.ranges)
        ButtonSegment(
          value: days,
          label: Text(
            days == 1 ? _s.t('Сегодня', 'Today') : _s.t('$daysд', '${days}d'),
          ),
        ),
    ],
    selected: {_controller.rangeDays},
    onSelectionChanged: (v) => _controller.selectRange(v.first),
  );

  Widget _timezone(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      children: [
        Icon(Icons.public, size: 14, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '${_s.t('Часовой пояс', 'Timezone')}: ${widget.timezone}',
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: color),
          ),
        ),
      ],
    );
  }

  Widget _empty() => ListView(
    children: [
      EmptyState(
        icon: Icons.event_available,
        title: _s.t(
          'На выбранный период событий нет',
          'No events in selected range',
        ),
        subtitle: _s.t(
          'Создайте событие вручную или подтвердите встречу из письма',
          'Create an event manually or add a meeting from an email',
        ),
        action: FilledButton.icon(
          onPressed: _edit,
          icon: const Icon(Icons.add, size: 18),
          label: Text(_s.t('Новое событие', 'New event')),
        ),
      ),
    ],
  );

  Widget _days(BuildContext context, List<CalendarEvent> events) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 80),
    children: [
      for (final MapEntry(key: day, value: items) in groupByDay(
        events,
      ).entries) ...[
        _dayHeader(context, day, items.first),
        for (final (i, event) in items.indexed) ...[
          if (i > 0) const SizedBox(height: 8),
          EventCard(
            s: _s,
            event: event,
            onEdit: event.id.isEmpty ? null : () => _edit(event),
            onDelete: event.id.isEmpty ? null : () => _delete(event),
          ),
        ],
      ],
    ],
  );

  Widget _dayHeader(BuildContext context, String day, CalendarEvent first) {
    final theme = Theme.of(context);
    final start = parseLocal(first.start);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
      child: Text(
        start == null
            ? '${first.weekday}, $day'
            : dayTitle(start, isEn: _s.isEn),
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}
