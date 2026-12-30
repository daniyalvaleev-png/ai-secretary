import 'package:material_ui/material_ui.dart';

import '../i18n/l10n.dart';

/// Вопрос с двумя ответами. Закрытие окна без выбора означает «нет».
Future<bool> askConfirmation(
  BuildContext context, {
  required S s,
  required String title,
  required String text,
  required String yes,
}) async {
  final answer = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(text)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(s.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(yes),
        ),
      ],
    ),
  );
  return answer == true;
}

/// Короткое сообщение внизу экрана. Новое сразу заменяет предыдущее.
void showToast(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Крутилка вместо надписи на кнопке.
class ButtonSpinner extends StatelessWidget {
  const ButtonSpinner({super.key, this.size = 16});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: const CircularProgressIndicator(strokeWidth: 2),
  );
}
