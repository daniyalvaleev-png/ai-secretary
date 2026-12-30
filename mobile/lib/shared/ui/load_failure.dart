import 'package:material_ui/material_ui.dart';

import '../i18n/l10n.dart';
import 'layout_primitives.dart';

/// Ошибка вместо содержимого экрана, с кнопкой повтора.
class LoadFailure extends StatelessWidget {
  const LoadFailure({
    super.key,
    required this.s,
    required this.message,
    required this.onRetry,
  });

  final S s;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: EmptyState(
      icon: Icons.cloud_off,
      title: message,
      action: TextButton(onPressed: onRetry, child: Text(s.retry)),
    ),
  );
}
