import 'package:flutter/foundation.dart';

/// База для логики экранов: хранит состояние и сообщает о его смене.
///
/// Запросы часто завершаются уже после закрытия экрана, поэтому [update]
/// и [notifyListeners] после [dispose] ничего не делают.
abstract class Controller extends ChangeNotifier {
  bool _disposed = false;

  bool get isDisposed => _disposed;

  @protected
  void update(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
