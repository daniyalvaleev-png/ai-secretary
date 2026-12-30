/// Уведомления вне приложения: в шторке телефона или всплывашкой браузера.
abstract interface class Notifier {
  /// Пользователь нажал на уведомление с этим номером.
  set onTap(void Function(int id)? handler);

  Future<void> init();

  /// Браузер разрешает спросить только по нажатию кнопки.
  bool get needsPermission;

  Future<void> askPermission();

  /// Новое уведомление с тем же [id] заменяет предыдущее.
  Future<void> show({required int id, required String title, String body = ''});
}
