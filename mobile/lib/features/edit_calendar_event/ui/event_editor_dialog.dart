import 'package:material_ui/material_ui.dart';

import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/event_editor_controller.dart';
import '../model/event_form.dart';

/// Открывает окно события. `true`, если календарь изменился.
Future<bool> showEventEditor(
  BuildContext context, {
  required CalendarRepository calendar,
  required S s,
  required String timezone,
  CalendarEvent? existing,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => _EventEditorDialog(
      calendar: calendar,
      s: s,
      timezone: timezone,
      existing: existing,
    ),
  );
  return saved == true;
}

class _EventEditorDialog extends StatefulWidget {
  const _EventEditorDialog({
    required this.calendar,
    required this.s,
    required this.timezone,
    this.existing,
  });

  final CalendarRepository calendar;
  final S s;
  final String timezone;
  final CalendarEvent? existing;

  @override
  State<_EventEditorDialog> createState() => _EventEditorDialogState();
}

class _EventEditorDialogState extends State<_EventEditorDialog> {
  late final _controller = EventEditorController(
    widget.calendar,
    timezone: widget.timezone,
    existing: widget.existing,
  );
  late final EventForm _initial = switch (widget.existing) {
    null => EventForm.blank(DateTime.now()),
    final event => EventForm.of(event, DateTime.now()),
  };
  late final _title = TextEditingController(text: _initial.title);
  late final _date = TextEditingController(text: _initial.startDate);
  late final _endDate = TextEditingController(text: _initial.endDate);
  late final _startTime = TextEditingController(text: _initial.startTime);
  late final _endTime = TextEditingController(text: _initial.endTime);
  late final _desc = TextEditingController(text: _initial.description);
  bool _endDateTouched = false;

  @override
  void initState() {
    super.initState();
    // Пока дату окончания не трогали, она следует за датой начала.
    _date.addListener(() {
      if (!_endDateTouched) _endDate.text = _date.text;
    });
    for (final field in [_date, _endDate, _startTime, _endTime]) {
      field.addListener(_controller.intervalChanged);
    }
  }

  @override
  void dispose() {
    for (final field in [
      _title,
      _date,
      _endDate,
      _startTime,
      _endTime,
      _desc,
    ]) {
      field.dispose();
    }
    _controller.dispose();
    super.dispose();
  }

  EventForm get _form => EventForm(
    title: _title.text,
    startDate: _date.text,
    endDate: _endDate.text,
    startTime: _startTime.text,
    endTime: _endTime.text,
    description: _desc.text,
  );

  void _useSlot(FreeSlot slot) {
    _startTime.text = clockOf(slot.start);
    _endTime.text = clockOf(slot.end);
  }

  Future<void> _submit() async {
    if (await _controller.submit(_form) && mounted) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final c = _controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => AlertDialog(
        title: Text(
          widget.existing == null
              ? s.t('Новое событие', 'New Event')
              : s.t('Изменить событие', 'Edit Event'),
        ),
        content: ResponsiveDialogContent(
          maxWidth: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _title,
                decoration: InputDecoration(
                  labelText: s.t('Название', 'Title'),
                ),
              ),
              const SizedBox(height: 10),
              ResponsiveFieldPair(
                first: TextField(
                  controller: _date,
                  decoration: InputDecoration(
                    labelText: s.t('Дата начала', 'Start date'),
                  ),
                ),
                second: TextField(
                  controller: _endDate,
                  onChanged: (_) => _endDateTouched = true,
                  decoration: InputDecoration(
                    labelText: s.t('Дата окончания', 'End date'),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              ResponsiveFieldPair(
                first: TextField(
                  controller: _startTime,
                  decoration: InputDecoration(
                    labelText: s.t('Начало (ЧЧ:ММ)', 'Start (HH:MM)'),
                  ),
                ),
                second: TextField(
                  controller: _endTime,
                  decoration: InputDecoration(
                    labelText: s.t('Конец (ЧЧ:ММ)', 'End (HH:MM)'),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _desc,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                  labelText: s.t('Описание', 'Description'),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                children: [
                  OutlinedButton.icon(
                    onPressed: c.busy ? null : () => c.findConflicts(_form),
                    icon: const Icon(Icons.event_busy, size: 16),
                    label: Text(s.t('Проверить конфликты', 'Check conflicts')),
                  ),
                ],
              ),
              if (c.conflicts.isNotEmpty) ...[
                const SizedBox(height: 10),
                InlineAlert(
                  title: s.t('Найдены пересечения', 'Conflicts detected'),
                  message: c.conflicts
                      .map((c) => '• ${c.title} (${c.start}–${c.end})')
                      .join('\n'),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: c.allowConflicts,
                  onChanged: (v) => c.setAllowConflicts(v ?? false),
                  title: Text(
                    s.t(
                      'Всё равно создать с пересечением',
                      'Allow overlapping event anyway',
                    ),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
              if (c.freeSlots.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  s.t(
                    'Свободные слоты на этот день:',
                    'Free slots on this day:',
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final slot in c.freeSlots)
                      ActionChip(
                        label: Text(
                          '${clockOf(slot.start)}–${clockOf(slot.end)}',
                        ),
                        onPressed: () => _useSlot(slot),
                      ),
                  ],
                ),
              ],
              if (c.error != null) ...[
                const SizedBox(height: 10),
                InlineAlert(message: c.error!.of(s)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: c.busy ? null : () => Navigator.pop(context, false),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: c.busy ? null : _submit,
            child: c.busy ? const ButtonSpinner() : Text(s.save),
          ),
        ],
      ),
    );
  }
}
