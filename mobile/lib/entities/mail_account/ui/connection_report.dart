import 'package:material_ui/material_ui.dart';

import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/mail_account.dart';

/// Итог проверки подключения: отдельно приём и отдельно отправка.
class ConnectionReport extends StatelessWidget {
  const ConnectionReport({
    super.key,
    required this.result,
    required this.s,
    required this.okTitle,
    required this.failedTitle,
  });

  final ConnectionTestResult result;
  final S s;
  final Phrase okTitle;
  final Phrase failedTitle;

  static String _line(String name, ConnectionEndpointResult r) =>
      '$name: ${r.ok ? "OK" : r.message}';

  @override
  Widget build(BuildContext context) => InlineAlert(
    isError: !result.ok,
    title: (result.ok ? okTitle : failedTitle).of(s),
    message: [
      if (result.imap.tested) _line('IMAP', result.imap),
      if (result.smtp.tested) _line('SMTP', result.smtp),
    ].join('\n'),
  );
}
