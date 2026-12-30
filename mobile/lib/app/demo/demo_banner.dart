import 'package:material_ui/material_ui.dart';

import '../../shared/i18n/l10n.dart';
import '../../shared/theme/app_theme.dart';

/// Полоса над приложением: показ нельзя спутать с настоящей почтой.
class DemoBanner extends StatelessWidget {
  const DemoBanner({super.key, required this.s, required this.child});

  final S s;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = statusColors(context, 'pending');
    return Column(
      children: [
        Material(
          color: bg,
          child: SafeArea(
            bottom: false,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                s.t(
                  'Демо: письма выдуманные, ответы никуда не уходят',
                  'Demo: the emails are made up, nothing is sent',
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: fg, fontSize: 12),
              ),
            ),
          ),
        ),
        Expanded(
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: child,
          ),
        ),
      ],
    );
  }
}
