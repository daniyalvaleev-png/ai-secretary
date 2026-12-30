import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

Future<String?> saveFile(String name, Uint8List bytes) async {
  final directory =
      await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
  return saveInDirectory(directory, name, bytes);
}

Future<String> saveInDirectory(
  Directory directory,
  String name,
  Uint8List bytes,
) async {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      RegExp(r'[\\/:*?"<>|\x00-\x1f\u202a-\u202e\u2066-\u2069]')
          .hasMatch(name) ||
      name.endsWith('.') ||
      name.endsWith(' ')) {
    throw const FormatException('Invalid attachment name');
  }
  await directory.create(recursive: true);
  final target = File('${directory.path}${Platform.pathSeparator}$name');
  await target.create(exclusive: true);
  try {
    await target.writeAsBytes(bytes, flush: true);
  } catch (_) {
    await target.delete();
    rethrow;
  }
  return target.path;
}
