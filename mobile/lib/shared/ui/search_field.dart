import 'package:material_ui/material_ui.dart';

import '../i18n/l10n.dart';

/// Поле поиска с кнопкой очистки.
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.s,
    required this.controller,
    required this.hint,
    required this.onChanged,
  });

  final S s;
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => TextField(
      controller: controller,
      onChanged: onChanged,
      decoration: InputDecoration(
        hintText: hint,
        prefixIcon: const Icon(Icons.search, size: 20),
        isDense: true,
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: s.t('Очистить', 'Clear'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
      ),
    ),
  );
}
