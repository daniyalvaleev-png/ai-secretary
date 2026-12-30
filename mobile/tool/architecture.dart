/// Правила FSD и чистой архитектуры, которым обязан следовать код в `lib`.
///
/// Проверяет их `test/architecture/architecture_test.dart`: нарушение роняет
/// тесты, поэтому не попадёт в основную ветку незаметно.
library;

/// Слои сверху вниз. Импортировать можно только то, что ниже.
const layers = ['app', 'pages', 'widgets', 'features', 'entities', 'shared'];

/// В этих слоях каждая папка — отдельная часть, и о соседях она не знает.
const _sliced = {'pages', 'widgets', 'features', 'entities'};

final _directive = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
  multiLine: true,
);

/// Нарушения во всех файлах: путь от `lib` → исходный текст.
List<String> findViolations(Map<String, String> files) => [
  for (final MapEntry(key: path, value: source) in files.entries)
    if (path != 'main.dart')
      for (final target in importsOf(path, source))
        if (_violation(path, target) case final reason?)
          '$path → $target: $reason',
];

/// Что импортирует файл. Пути внутри приложения приводятся к виду от `lib`.
List<String> importsOf(String path, String source) => [
  for (final match in _directive.allMatches(source)) _resolve(path, match[1]!),
];

String _resolve(String from, String target) {
  const own = 'package:secretary_app/';
  if (target.startsWith(own)) return target.substring(own.length);
  if (target.contains(':')) return target;
  return Uri.parse(from).resolve(target).path;
}

String? _violation(String from, String to) {
  final source = _Place(from);
  if (!layers.contains(source.layer)) return 'файл лежит вне слоёв';
  if (to.contains(':')) return _packageViolation(source, to);

  final target = _Place(to);
  final sourceLevel = layers.indexOf(source.layer);
  final targetLevel = layers.indexOf(target.layer);
  if (targetLevel < sourceLevel) return 'импорт из слоя выше';

  final sameSlice =
      source.layer == target.layer && source.slice == target.slice;
  if (_sliced.contains(target.layer) && !sameSlice) {
    if (source.layer == target.layer) return 'импорт соседа по слою';
    // Приложение выбирает реализации, поэтому только ему видны папки api.
    final wiring = source.layer == 'app' && target.segment == 'api';
    if (!target.isPublic && !wiring) return 'импорт в обход публичного файла';
  }
  if (sameSlice && source.segment == 'model' && target.segment != 'model') {
    return 'логика зависит от ${target.segment}';
  }
  if (sameSlice && source.segment == 'ui' && target.segment == 'api') {
    return 'экран обращается к данным напрямую';
  }
  if (const {'model', 'ui'}.contains(source.segment) &&
      _sliced.contains(source.layer) &&
      target.layer == 'shared' &&
      const {'api', 'storage'}.contains(target.slice)) {
    return 'логика и экраны не знают, откуда данные';
  }
  if (source.isDomain && !const {'core'}.contains(target.slice) && !sameSlice) {
    return 'сущность зависит от внешнего слоя';
  }
  return null;
}

/// Сущность не знает ни про Flutter, ни про сеть, ни про хранилище. Логика
/// экранов — почти так же: ей можно только оповещать о своей смене.
String? _packageViolation(_Place source, String target) {
  const pure = {'dart:async', 'dart:typed_data', 'dart:math', 'dart:convert'};
  if (source.isDomain && !pure.contains(target)) {
    return 'сущность зависит от внешней библиотеки';
  }
  if (source.segment == 'model' &&
      _sliced.contains(source.layer) &&
      !pure.contains(target)) {
    return 'логика зависит от внешней библиотеки';
  }
  return null;
}

/// Место файла: слой / часть / сегмент.
class _Place {
  _Place(String path) : _parts = path.split('/');

  final List<String> _parts;

  String get layer => _parts.first;
  String get slice => _parts.length > 2 ? _parts[1] : '';
  String get segment => _parts.length > 3 ? _parts[2] : '';

  /// `pages/inbox/inbox.dart` — всё, что часть показывает остальным.
  bool get isPublic => _parts.length == 3 && _parts[2] == '${_parts[1]}.dart';

  bool get isDomain => layer == 'entities' && segment == 'model';
}
