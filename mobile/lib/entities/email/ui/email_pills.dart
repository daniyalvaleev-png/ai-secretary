import 'package:material_ui/material_ui.dart';

import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/pill.dart';
import 'status_labels.dart';

class StatusPill extends StatelessWidget {
  const StatusPill(this.status, {super.key, this.isEn = false});

  final String status;
  final bool isEn;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, status);
    final busy =
        status == 'drafting' || status == 'sending' || status == 'running';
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
