import 'package:material_ui/material_ui.dart';

import '../../../entities/calendar_event/calendar_event.dart';
import '../../../shared/i18n/l10n.dart';
import '../../../shared/ui/dialogs.dart';
import '../../../shared/ui/layout_primitives.dart';
import '../model/calendar_controller.dart';

/// Операции, ответ на которые потерялся. Пользователь сверяет их сам, иначе
/// повтор мог бы создать дубликат.
class UnknownOperationsCard extends StatelessWidget {
  const UnknownOperationsCard({
    super.key,
    required this.s,
    required this.controller,
  });

  final S s;
  final CalendarController controller;

  Future<void> _confirm(
    BuildContext context,
    CalendarUnknownOp op,
    OperationCheck check,
  ) async {
    final agreed = await askConfirmation(
      context,
      s: s,
      title: s.t('Подтвердить результат?', 'Confirm outcome?'),
      text: check == OperationCheck.confirmApplied
          ? s.t(
              'Вы проверили, что операция выполнена?',
              'Have you verified the operation was applied?',
            )
          : s.t(
              'Вы проверили, что операция не выполнена? Повтор может создать дубликат.',
              'Have you verified the operation was not applied? A retry may create a duplicate.',
            ),
      yes: s.t('Подтвердить', 'Confirm'),
    );
    if (agreed) await controller.checkOperation(op, check);
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final operations = c.unknownOperations;
    return SectionCard(
      icon: Icons.warning_amber_rounded,
      title: s.t(
        'Неподтверждённые операции календаря (${operations.length})',
        'Uncertain calendar operations (${operations.length})',
      ),
      child: Column(
        children: [
          for (final op in operations)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${op.operation}: ${op.title.isEmpty ? op.eventId : op.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: c.isChecking(op)
                            ? null
                            : () => c.checkOperation(op, OperationCheck.verify),
                        child: Text(s.t('Проверить', 'Verify')),
                      ),
                      TextButton(
                        onPressed: c.isChecking(op)
                            ? null
                            : () => _confirm(
                                context,
                                op,
                                OperationCheck.confirmNotApplied,
                              ),
                        child: Text(s.t('Не выполнено', 'Not applied')),
                      ),
                      TextButton(
                        onPressed: c.isChecking(op)
                            ? null
                            : () => _confirm(
                                context,
                                op,
                                OperationCheck.confirmApplied,
                              ),
                        child: Text(s.t('Выполнено', 'Applied')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
