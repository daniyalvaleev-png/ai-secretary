import 'package:material_ui/material_ui.dart';

import '../../../entities/job/job.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/theme/app_theme.dart';
import '../../../shared/ui/pill.dart';

/// Доставка события на устройства пользователя.
class DeliveryCard extends StatelessWidget {
  const DeliveryCard({super.key, required this.s, required this.delivery});

  final S s;
  final OutboxDelivery delivery;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        dense: true,
        title: Text(
          '${s.t("Событие Outbox", "Outbox event")} #${delivery.eventId}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '${s.t("Попыток доставки", "Delivery attempts")}: ${delivery.attempts}',
        ),
        trailing: Pill(
          label: humanDeliveryStatus(delivery.status, isEn: s.isEn),
          bg: statusColors(context, delivery.status).$1,
          fg: statusColors(context, delivery.status).$2,
        ),
      ),
    );
  }
}
