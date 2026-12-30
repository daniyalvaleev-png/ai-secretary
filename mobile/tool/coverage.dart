import 'dart:io';

/// Проверяет покрытие после `flutter test --coverage`:
///
///     dart run tool/coverage.dart
///
/// Экраны и связка — не ниже [_total]. Бизнес-правила (`model`) — полностью:
/// в них решается, что можно сделать с письмом и чьи это данные.
const _total = 95.0;
const _rules = 100.0;

/// Работает только на настоящем устройстве или в браузере, поэтому в тестах
/// не запускается.
const _platformOnly = {
  'lib/main.dart',
  'lib/shared/notifications/system_notifications.dart',
};

void main() {
  final files = _read(File('coverage/lcov.info'));
  final rules = {
    for (final MapEntry(:key, :value) in files.entries)
      if (key.contains('/model/')) key: value,
  };
  for (final MapEntry(:key, :value)
      in files.entries.toList()
        ..sort((a, b) => a.value.percent.compareTo(b.value.percent))) {
    if (value.percent < 100) {
      stdout.writeln('${value.text}  $key  строки: ${value.missed.join(', ')}');
    }
  }
  final passed = [
    _check('Всё приложение', files.values, _total),
    _check('Бизнес-правила', rules.values, _rules),
  ].every((ok) => ok);
  if (!passed) exitCode = 1;
}

bool _check(String name, Iterable<_Coverage> parts, double required) {
  final all = parts.fold(_Coverage(), (sum, part) => sum..add(part));
  stdout.writeln('$name: ${all.text}, нужно ${required.toStringAsFixed(0)}%');
  return all.percent >= required;
}

Map<String, _Coverage> _read(File report) {
  final files = <String, _Coverage>{};
  var current = _Coverage();
  for (final line in report.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      final path = line.substring(3).replaceAll(r'\', '/');
      current = _Coverage();
      if (!_platformOnly.contains(path)) files[path] = current;
    } else if (line.startsWith('DA:')) {
      final [number, hits, ...] = line.substring(3).split(',');
      current.count(int.parse(number), hit: int.parse(hits) > 0);
    }
  }
  return files;
}

class _Coverage {
  int _hit = 0;
  int _lines = 0;
  final missed = <int>[];

  double get percent => _lines == 0 ? 100 : _hit * 100 / _lines;
  String get text => '${percent.toStringAsFixed(1)}% ($_hit/$_lines)';

  void count(int line, {required bool hit}) {
    _lines++;
    hit ? _hit++ : missed.add(line);
  }

  void add(_Coverage other) {
    _hit += other._hit;
    _lines += other._lines;
  }
}
