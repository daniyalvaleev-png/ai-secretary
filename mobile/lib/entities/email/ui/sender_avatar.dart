import 'package:material_ui/material_ui.dart';

import '../../../shared/theme/app_theme.dart';
import '../model/sender.dart';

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
