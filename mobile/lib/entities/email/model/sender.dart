/// Имя из «Имя <адрес>», а без него — часть адреса до собаки.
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
