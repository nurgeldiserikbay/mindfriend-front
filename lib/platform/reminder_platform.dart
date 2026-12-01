import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

/// OS boundary for coaching reminders. Text shown on the lock screen is
/// neutral and never contains task, program or journal details (doc 16).
abstract interface class ReminderPlatform {
  Future<bool> requestPermission();
  Future<void> schedule(int id, int utcMillis, String title, String body);
  Future<void> cancel(int id);
}

/// Does nothing; used where the OS is unavailable (host tests).
class NoReminderPlatform implements ReminderPlatform {
  const NoReminderPlatform();

  @override
  Future<bool> requestPermission() async => false;

  @override
  Future<void> schedule(int id, int utcMillis, String t, String b) async {}

  @override
  Future<void> cancel(int id) async {}
}

/// flutter_local_notifications adapter. Inexact scheduling: no exact-alarm
/// permission, a few minutes of drift is acceptable for gentle reminders.
/// Device behaviour (OEM battery limits, reboot) is part of the S3-02 spike.
class LocalNotificationsPlatform implements ReminderPlatform {
  LocalNotificationsPlatform([FlutterLocalNotificationsPlugin? plugin])
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  bool _initialized = false;

  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'coaching',
      'Reminders',
      channelDescription: 'Optional reminders about planned tasks',
      importance: Importance.defaultImportance,
      visibility: NotificationVisibility.private,
    ),
    iOS: DarwinNotificationDetails(),
  );

  Future<void> _init() async {
    if (_initialized) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
    );
    _initialized = true;
  }

  @override
  Future<bool> requestPermission() async {
    await _init();
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    final ios = _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >();
    return await ios?.requestPermissions(alert: true, sound: true) ?? false;
  }

  @override
  Future<void> schedule(
    int id,
    int utcMillis,
    String title,
    String body,
  ) async {
    await _init();
    await _plugin.zonedSchedule(
      id: id,
      scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(
        tz.UTC,
        utcMillis,
      ),
      notificationDetails: _details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      title: title,
      body: body,
    );
  }

  @override
  Future<void> cancel(int id) async {
    await _init();
    await _plugin.cancel(id: id);
  }
}
