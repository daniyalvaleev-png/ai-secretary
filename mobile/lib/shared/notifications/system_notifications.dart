import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart' show Color;

import 'notifier.dart';

/// Системные уведомления: на Android — в шторке, в браузере — всплывашка Windows.
class SystemNotifications implements Notifier {
  SystemNotifications._();
  static final instance = SystemNotifications._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _initAttempted = false;

  void Function(int id)? _onTap;

  @override
  set onTap(void Function(int id)? handler) => _onTap = handler;

  static bool get supported =>
      kIsWeb || defaultTargetPlatform == TargetPlatform.android;

  WebFlutterLocalNotificationsPlugin? get _web => _plugin
      .resolvePlatformSpecificImplementation<
        WebFlutterLocalNotificationsPlugin
      >();

  @override
  Future<void> init() async {
    if (!supported || _ready || _initAttempted) return;
    _initAttempted = true;
    try {
      final ok = await _plugin.initialize(
        settings: const InitializationSettings(
          // Белые звёздочки — значок в строке состояния (res/drawable-*/ic_notification.png)
          android: AndroidInitializationSettings('ic_notification'),
        ),
        onDidReceiveNotificationResponse: (r) {
          final id = int.tryParse(r.payload ?? '');
          if (id != null) _onTap?.call(id);
        },
      );
      _ready = ok ?? false;
      // Android 13+: разрешение спрашиваем сразу. В браузере так нельзя — только по кнопке (см. askPermission)
      if (!kIsWeb && _ready) {
        await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.requestNotificationsPermission();
      }
    } catch (e) {
      // Headless widget tests do not register platform notification plugins.
      if (!e.toString().contains('LateInitializationError')) {
        debugPrint('Уведомления не включились: $e');
      }
    }
  }

  @override
  bool get needsPermission =>
      kIsWeb &&
      _ready &&
      _web?.permissionStatus == WebNotificationPermission.defaultPermissions;

  @override
  Future<void> askPermission() async {
    await _web?.requestNotificationsPermission();
  }

  @override
  Future<void> show({
    required int id,
    required String title,
    String body = '',
  }) async {
    if (!_ready || title.isEmpty) return;
    if (kIsWeb && _web?.permissionStatus != WebNotificationPermission.granted) {
      return;
    }
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: '$id',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'mail', // канал: пользователь может настроить его в настройках телефона
            'Почта',
            channelDescription: 'Новые письма и готовые черновики',
            importance: Importance.high,
            priority: Priority.high,
            color: Color(0xFF4F46E5),
          ),
        ),
      );
    } catch (err) {
      debugPrint('Уведомление не показалось: $err');
    }
  }
}
