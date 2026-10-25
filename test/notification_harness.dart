// Shared fake platform channel for notification-service tests: no real
// notification is ever posted, availability is a switch, and limiter
// spacing is simulated instead of waited out.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/models/notification_record.dart';
import 'package:smart_crop/services/notification_history_service.dart';
import 'package:smart_crop/services/notification_service.dart';

const notificationChannel = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);

/// Every `show` call the harness accepted, in order.
final shownCalls = <MethodCall>[];

/// Whether the harness reports notifications as currently available.
bool notificationsEnabledForTest = true;

/// When true, `show` throws - simulating a plugin or OS failure.
bool showThrowsForTest = false;

int get shownCount => shownCalls.length;

/// Standard staggered clock for NotificationService tests.
class FakeNotificationClock {
  DateTime t = DateTime(2026);
}

/// Installs the fake platform channel, forces the Android path, and resets
/// the notifier's in-memory engagement state.
void installNotificationHarness() {
  FlutterLocalNotificationsPlatform.instance =
      AndroidFlutterLocalNotificationsPlugin();
  debugDefaultTargetPlatformOverride = TargetPlatform.android;

  notificationsEnabledForTest = true;
  showThrowsForTest = false;
  shownCalls.clear();

  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(notificationChannel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'requestNotificationsPermission') return true;
        if (call.method == 'areNotificationsEnabled') {
          return notificationsEnabledForTest;
        }
        if (call.method == 'show') {
          if (showThrowsForTest) {
            throw PlatformException(code: 'mock', message: 'show failed');
          }
          shownCalls.add(call);
          return null;
        }
        return null;
      });

  NotificationService.instance.enabled = true;
  NotificationService.instance.resetForTest();

  // The limiter's spacing is simulated, not waited out: the scheduler
  // advances the fake clock and completes immediately.
  final fake = FakeNotificationClock();
  NotificationService.instance.clock = () => fake.t;
  NotificationService.instance.scheduleImpl = (duration, callback) {
    fake.t = fake.t.add(duration);
    callback();
  };
}

/// Installs [installNotificationHarness] plus a tearDown restoring
/// everything, without running `init` (call that explicitly when the test
/// needs a distinct `init`-time step).
void installNotificationHarnessWithTearDown() {
  NotificationService.instance.onNotificationsEnabled = null;
  installNotificationHarness();
  addTearDown(() {
    final svc = NotificationService.instance;
    svc.clock = () => DateTime.now();
    svc.scheduleImpl = NotificationService.defaultSchedule;
    svc.onNotificationsEnabled = null;
    svc.resetForTest();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationChannel, null);
  });
}

/// Standard init after the harness is installed: initializes the plugin and
/// returns so tests can assert on what init did.
Future<void> initNotificationHarness() async {
  await NotificationService.instance.init();
}

/// Wipes the whole history so count assertions are unambiguous.
Future<void> clearNotificationHarnessHistory() async {
  await NotificationHistoryService.instance.clearAll();
  NotificationHistoryService.instance.resetUnreadForTest();
}

/// History records present so far (utilized by copy/count assertions).
Future<List<NotificationRecord>> harnessHistory() =>
    NotificationHistoryService.instance.getAll();
