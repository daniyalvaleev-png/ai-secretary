import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';

/// Bilingual offline recovery screen preserving local session on transient Core outages.
class OfflineSessionPage extends StatelessWidget {
  const OfflineSessionPage({
    super.key,
    required this.message,
    required this.onRetry,
    required this.onSignOutLocally,
    this.isEn = false,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback onSignOutLocally;
  final bool isEn;

  @override
  Widget build(BuildContext context) {
    final s = S(isEn);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: EmptyState(
                icon: Icons.cloud_off,
                title: s.t(
                  'Сервер временно недоступен',
                  'Server temporarily unavailable',
                ),
                subtitle: s.t(
                  '$message\n\nЛокальная сессия сохранена. Повторите подключение, когда Core снова станет доступен.',
                  '$message\n\nYour local session is preserved. Retry once Core is reachable again.',
                ),
                action: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh),
                      label: Text(
                        s.t('Повторить подключение', 'Retry connection'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: onSignOutLocally,
                      child: Text(
                        s.t(
                          'Сменить сервер / Войти заново',
                          'Change server / Sign in again',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
