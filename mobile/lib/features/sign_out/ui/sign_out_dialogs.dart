import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';

/// Возвращает текст ошибки, если сервер не подтвердил выход.
typedef SignOut = Future<String?> Function();

enum _Unconfirmed { stay, clearLocally, retry }

/// Выход с вопросом. Если сервер не подтвердил отзыв сессии, пользователь сам
/// решает: повторить, остаться или стереть её только на устройстве.
Future<void> confirmSignOut({
  required BuildContext context,
  required S s,
  required String login,
  required SignOut onSignOut,
  required Future<void> Function() onClearLocally,
}) async {
  final agreed = await askConfirmation(
    context,
    s: s,
    title: s.t('Выйти?', 'Sign out?'),
    text: s.t('Ты вошёл как $login.', 'Signed in as $login.'),
    yes: s.logout,
  );
  if (!agreed) return;

  while (context.mounted) {
    final error = await onSignOut();
    if (error == null || !context.mounted) return;
    final choice = await _askAboutUnconfirmed(context, s, error);
    if (choice == _Unconfirmed.retry) continue;
    if (choice == _Unconfirmed.clearLocally) await onClearLocally();
    return;
  }
}

Future<_Unconfirmed?> _askAboutUnconfirmed(
  BuildContext context,
  S s,
  String error,
) => showDialog<_Unconfirmed>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: Text(
      s.t('Выход не подтверждён сервером', 'Logout not confirmed by server'),
    ),
    content: Text(
      s.t(
        'Не удалось отозвать сессию на сервере: $error\n\nСессия на сервере может оставаться активной.',
        'Failed to revoke session on server: $error\n\nYour server session may still remain active.',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(ctx, _Unconfirmed.stay),
        child: Text(s.t('Остаться', 'Stay')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(ctx, _Unconfirmed.clearLocally),
        child: Text(s.t('Очистить только здесь', 'Clear locally only')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(ctx, _Unconfirmed.retry),
        child: Text(s.t('Повторить выход', 'Retry logout')),
      ),
    ],
  ),
);

Future<bool> confirmSignOutEverywhere({
  required BuildContext context,
  required S s,
}) => askConfirmation(
  context,
  s: s,
  title: s.t('Выйти на всех устройствах?', 'Sign out on all devices?'),
  text: s.t(
    'Все активные сессии и текущая привязка Telegram будут немедленно отозваны. Потребуется повторный вход.',
    'All active sessions and your current Telegram binding will be revoked immediately. You will need to sign in again.',
  ),
  yes: s.t('Выйти везде', 'Sign out everywhere'),
);
