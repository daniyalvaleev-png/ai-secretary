import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../model/timezones.dart';

/// Выбор одного варианта из нескольких рядом стоящих. Без [onChanged] выбор
/// закрыт: идёт сохранение.
class SegmentedChoice extends StatelessWidget {
  const SegmentedChoice({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  final List<({String value, String label, IconData? icon})> options;
  final String selected;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: SegmentedButton<String>(
      showSelectedIcon: false,
      segments: [
        for (final option in options)
          ButtonSegment(
            value: option.value,
            icon: option.icon == null ? null : Icon(option.icon, size: 16),
            label: Text(
              option.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      selected: {selected},
      onSelectionChanged: onChanged == null ? null : (v) => onChanged!(v.first),
    ),
  );
}

class ThemeModeChoice extends StatelessWidget {
  const ThemeModeChoice({
    super.key,
    required this.s,
    required this.selected,
    required this.onChanged,
    this.showIcons = false,
  });

  final S s;
  final String selected;
  final ValueChanged<String>? onChanged;
  final bool showIcons;

  @override
  Widget build(BuildContext context) {
    IconData? icon(IconData data) => showIcons ? data : null;
    return SegmentedChoice(
      options: [
        (
          value: 'system',
          label: s.t('Системная', 'System'),
          icon: icon(Icons.brightness_auto),
        ),
        (
          value: 'light',
          label: s.t('Светлая', 'Light'),
          icon: icon(Icons.light_mode_outlined),
        ),
        (
          value: 'dark',
          label: s.t('Тёмная', 'Dark'),
          icon: icon(Icons.dark_mode_outlined),
        ),
      ],
      selected: selected,
      onChanged: onChanged,
    );
  }
}

/// Готовые варианты, переносятся на новую строку.
class ChipChoice<T> extends StatelessWidget {
  const ChipChoice({
    super.key,
    required this.options,
    required this.selected,
    required this.onChanged,
  });

  final List<(T value, String label)> options;
  final T selected;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final (value, label) in options)
        ChoiceChip(
          label: Text(label),
          selected: selected == value,
          onSelected: onChanged == null ? null : (_) => onChanged!(value),
        ),
    ],
  );
}

/// Тон, которым ИИ пишет черновики.
List<(String, String)> replyToneOptions(S s) => [
  ('neutral', s.t('Нейтральный', 'Neutral')),
  ('formal', s.t('Официальный', 'Formal')),
  ('friendly', s.t('Дружелюбный', 'Friendly')),
  ('concise', s.t('Краткий', 'Concise')),
];

List<(String, String)> timezoneOptions() => [
  for (final zone in commonTimezones.take(8)) (zone, zone),
];

List<(int, String)> syncIntervalOptions(S s, List<int> seconds) => [
  for (final value in seconds)
    (
      value,
      value >= 3600
          ? s.t('${value ~/ 3600} ч', '${value ~/ 3600}h')
          : s.t('${value ~/ 60} мин', '${value ~/ 60} min'),
    ),
];
