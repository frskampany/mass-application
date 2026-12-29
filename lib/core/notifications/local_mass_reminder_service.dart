import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

/// Schedules device-local reminders for pending Mass intentions. No push service
/// or privileged Supabase key is used.
class LocalMassReminderService {
  LocalMassReminderService._();

  static final LocalMassReminderService instance = LocalMassReminderService._();

  static const String preferenceKey = 'mass_register_reminders_enabled';
  static const String _payloadPrefix = 'mass-register-reminder:';
  static const int _testReminderId = 0x4D520001;

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  SharedPreferences? _preferences;
  bool _initialized = false;

  Future<void> initialize(SharedPreferences preferences) async {
    if (_initialized) return;
    _preferences = preferences;
    tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@drawable/ic_notification'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: _onNotificationResponse,
    );
    _initialized = true;
  }

  bool get enabled => _preferences?.getBool(preferenceKey) ?? false;

  void _onNotificationResponse(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || !payload.startsWith(_payloadPrefix)) return;
    final pieces = payload.substring(_payloadPrefix.length).split(':');
    if (pieces.isNotEmpty) cancelRemainingForDate(pieces.first);
  }

  Future<void> cancelRemainingForDate(String date) async {
    if (!_initialized) return;
    final pending = await _plugin.pendingNotificationRequests();
    for (final item in pending) {
      if (item.payload?.startsWith('$_payloadPrefix$date:') ?? false) {
        await _plugin.cancel(item.id);
      }
    }
  }

  Future<bool> requestPermission() async {
    if (!_initialized) return false;
    final android = await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
    if (android != null) return android;

    final ios = await _plugin
        .resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin
        >()
        ?.requestPermissions(alert: true, badge: true, sound: true);
    return ios ?? true;
  }

  /// Schedules a one-off reminder two minutes from now for notification tests.
  /// This is independent of the daily pending-Mass reminder schedule.
  Future<bool> scheduleTestReminder() async {
    if (!_initialized || !await requestPermission()) return false;
    final scheduled = tz.TZDateTime.now(
      tz.local,
    ).add(const Duration(minutes: 2));
    await _plugin.zonedSchedule(
      _testReminderId,
      'Mass Register test reminder',
      'Notifications are enabled on this device.',
      scheduled,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          'mass_register_reminders',
          'Mass reminders',
          channelDescription: 'Reminders for pending Mass intentions.',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
      ),
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
    return true;
  }

  Future<void> setEnabled(bool value) async {
    await _preferences?.setBool(preferenceKey, value);
    if (!value) await clearScheduled();
  }

  Future<void> syncPendingDates(List<String> dates) async {
    if (!_initialized || !enabled) return;

    await _cancelReminderNotifications();
    final countsByDate = <String, int>{};
    for (final date in dates) {
      countsByDate.update(date, (count) => count + 1, ifAbsent: () => 1);
    }

    final sortedDates = countsByDate.keys.toList()..sort();
    for (final date in sortedDates.take(60)) {
      final parts = date.split('-').map((part) => int.tryParse(part)).toList();
      if (parts.length != 3 || parts.any((part) => part == null)) continue;
      final year = parts[0]!;
      final month = parts[1]!;
      final day = parts[2]!;
      final count = countsByDate[date]!;
      final label = count == 1 ? 'Mass intention' : 'Mass intentions';
      for (final reminder in const [
        (hour: 5, minute: 0),
        (hour: 5, minute: 30),
        (hour: 6, minute: 0),
      ]) {
        final id =
            year * 1000000 +
            month * 10000 +
            day * 100 +
            reminder.hour * 2 +
            reminder.minute ~/ 30;
        final scheduled = tz.TZDateTime(
          tz.local,
          year,
          month,
          day,
          reminder.hour,
          reminder.minute,
        );
        if (!scheduled.isAfter(tz.TZDateTime.now(tz.local))) continue;
        await _plugin.zonedSchedule(
          id,
          'Mass Register reminder',
          'You have $count pending $label today. Close this reminder to dismiss today’s remaining reminders.',
          scheduled,
          const NotificationDetails(
            android: AndroidNotificationDetails(
              'mass_register_reminders',
              'Mass reminders',
              channelDescription: 'Reminders for pending Mass intentions.',
              importance: Importance.high,
              priority: Priority.high,
            ),
            iOS: DarwinNotificationDetails(
              presentAlert: true,
              presentSound: true,
            ),
          ),
          uiLocalNotificationDateInterpretation:
              UILocalNotificationDateInterpretation.absoluteTime,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          payload: '$_payloadPrefix$date:${reminder.hour}:${reminder.minute}',
        );
      }
    }
  }

  Future<void> clearScheduled() async {
    if (!_initialized) return;
    await _cancelReminderNotifications();
  }

  Future<void> _cancelReminderNotifications() async {
    final pending = await _plugin.pendingNotificationRequests();
    for (final notification in pending) {
      if (notification.payload?.startsWith(_payloadPrefix) ?? false) {
        await _plugin.cancel(notification.id);
      }
    }
  }
}
