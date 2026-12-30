import 'package:material_ui/material_ui.dart';

import '../../../entities/mail_account/mail_account.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../../../shared/ui/pill.dart';
import '../model/accounts_controller.dart';

/// Ящик: состояние синхронизации, итог проверки и действия.
class AccountCard extends StatelessWidget {
  const AccountCard({
    super.key,
    required this.s,
    required this.controller,
    required this.account,
    required this.onEdit,
  });

  final S s;
  final AccountsController controller;
  final MailAccount account;
  final VoidCallback onEdit;

  Future<void> _archive(BuildContext context) async {
    final agreed = await askConfirmation(
      context,
      s: s,
      title: s.t('Архивировать аккаунт?', 'Archive account?'),
      text: s.t(
        'Пароли IMAP/SMTP для ${account.sender} будут безвозвратно удалены, синхронизация остановится. История писем сохранится.',
        'IMAP/SMTP secrets for ${account.sender} will be wiped and sync stopped. Existing email history is preserved.',
      ),
      yes: s.t('Архивировать', 'Archive'),
    );
    if (agreed) await controller.archive(account);
  }

  Future<void> _purge(BuildContext context) async {
    final agreed = await askConfirmation(
      context,
      s: s,
      title: s.t('Удалить аккаунт навсегда?', 'Permanently delete account?'),
      text: s.t(
        'Будут безвозвратно удалены архивный аккаунт ${account.sender} и все его локальные письма/история синхронизации.',
        'Archived account ${account.sender} and all its local messages/sync history will be permanently deleted.',
      ),
      yes: s.delete,
    );
    if (agreed) await controller.purge(account);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = controller.isBusy(account);
    final test = controller.testOf(account);
    final (syncBg, syncFg) = statusColors(context, account.sync.status);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            account.label,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (account.isDefault)
                            Pill(
                              label: s.t('Основной', 'Default'),
                              bg: colors.primaryContainer,
                              fg: colors.onPrimaryContainer,
                            ),
                          if (account.archived)
                            Pill(
                              label: s.t('В архиве', 'Archived'),
                              bg: colors.surfaceContainerHighest,
                              fg: colors.onSurfaceVariant,
                            )
                          else
                            Pill(
                              label: humanSyncStatus(
                                account.sync.status,
                                isEn: s.isEn,
                              ),
                              bg: syncBg,
                              fg: syncFg,
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        account.sender,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!account.archived)
                  Switch(
                    value: account.enabled,
                    onChanged: busy
                        ? null
                        : (v) => controller.setEnabled(account, v),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                _Meta(
                  Icons.download_outlined,
                  account.imapHost.isEmpty
                      ? 'IMAP: —'
                      : 'IMAP: ${account.imapHost}:${account.imapPort} (${account.hasImapPassword ? s.t("пароль задан", "secret saved") : s.t("без пароля", "no secret")})',
                ),
                _Meta(
                  Icons.upload_outlined,
                  account.smtpHost.isEmpty
                      ? 'SMTP: —'
                      : 'SMTP: ${account.smtpHost}:${account.smtpPort} (${account.hasSmtpPassword ? s.t("пароль задан", "secret saved") : s.t("без пароля", "no secret")})',
                ),
                _Meta(
                  Icons.schedule,
                  '${s.t("Интервал", "Interval")}: ${account.syncIntervalSeconds}s · ${account.folder}',
                ),
                _Meta(
                  Icons.mark_email_read_outlined,
                  '${s.t("Писем", "Synced")}: ${account.sync.syncedMessages} · AI: ${account.sync.pendingAi}',
                ),
              ],
            ),
            if (account.sync.lastError.isNotEmpty) ...[
              const SizedBox(height: 10),
              InlineAlert(
                title: s.t(
                  'Последняя ошибка синхронизации (${account.sync.lastErrorCode})',
                  'Last sync error (${account.sync.lastErrorCode})',
                ),
                message: account.sync.lastError,
              ),
            ],
            if (test != null) ...[
              const SizedBox(height: 10),
              ConnectionReport(
                result: test,
                s: s,
                okTitle: const Phrase(
                  'Проверка подключения: ОК',
                  'Connection test: OK',
                ),
                failedTitle: const Phrase(
                  'Проверка подключения: ошибка',
                  'Connection test: failed',
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!account.archived) ...[
                  OutlinedButton.icon(
                    onPressed: busy
                        ? null
                        : () => controller.testConnection(account),
                    icon: const Icon(Icons.network_check, size: 16),
                    label: Text(s.t('Проверить', 'Test')),
                  ),
                  OutlinedButton.icon(
                    onPressed: (busy || !account.enabled)
                        ? null
                        : () => controller.requestSync(account),
                    icon: const Icon(Icons.sync, size: 16),
                    label: Text(s.t('Синхронизировать', 'Sync now')),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy ? null : onEdit,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: Text(s.edit),
                  ),
                  if (!account.isDefault)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => controller.makeDefault(account),
                      child: Text(s.t('Сделать основным', 'Set default')),
                    ),
                  TextButton(
                    onPressed: busy ? null : () => _archive(context),
                    child: Text(s.t('Архивировать', 'Archive')),
                  ),
                ] else
                  OutlinedButton.icon(
                    onPressed: busy ? null : () => _purge(context),
                    icon: const Icon(Icons.delete_forever_outlined, size: 16),
                    label: Text(s.t('Удалить навсегда', 'Delete permanently')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 14, color: colors.onSurfaceVariant),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            text,
            style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
