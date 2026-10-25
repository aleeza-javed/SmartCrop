// Delivery gating and the pending queue (outbox): a blocked post must
// neither stamp the cooldown nor lose the condition, the hook must fire at
// init and on resume, and a failed show must stay pending for a retry.
//
// Letters refer to the agreed defect list:
//   a - blocked stage leaves the threshold live (no retrospective stamp)
//   b - enabled-hook at init and on resume
//   c - currently-blocked services queue nothing
//   d - blocked-then-delivered condition stamps exactly once (delivery-time
//       cooldown), including across a restart
//   e - a failed show is a recordable undelivered condition
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_service.dart';

import 'notification_harness.dart';

class Clock {
  DateTime _t = DateTime(2026);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

// Soil moisture was unremarkable in every band except a low reading.
// 40-70 % with buffer 10, so 35 is a warning and the settled hysteresis
// line is 45.
const moistureCfg = {
  'min': 40.0,
  'max': 70.0,
  'buffer': 10.0,
  'unit': '%',
  'label': 'Soil moisture',
};

SensorData reading({double soilMoisture = 55}) => SensorData(
  airHumidity: 60,
  airTemp: 24,
  ec: 1.0,
  k: 90,
  n: 60,
  p: 30,
  rainPercent: 0,
  soilHumidity: soilMoisture,
  soilMoisturePercent: soilMoisture,
  soilTemp: 22,
  pH: 6.8,
);

Future<AlertMonitorService> boot({
  DateTime Function()? now,
  SharedPreferences? prefs,
}) async {
  late final SharedPreferences p;
  if (prefs != null) {
    p = prefs;
  } else {
    SharedPreferences.setMockInitialValues({});
    p = await SharedPreferences.getInstance();
  }
  final monitor = AlertMonitorService(
    rules: [AlertRule.fromThreshold('soil_moisture', moistureCfg)],
    crop: 'maize',
    now: now,
    prefs: p,
  );
  await monitor.ready;
  return monitor;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a blocked delivery leaves the threshold live', () async {
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = false;
    await initNotificationHarness();

    final monitor = await boot();
    for (var i = 0; i < 3; i++) {
      final delivered = await monitor.onReading(reading(soilMoisture: 35));
      expect(delivered, isEmpty, reason: 'blocked, nothing is stamped');
    }
    expect(shownCount, 0);

    // Nothing was shown and no stamp is in effect: flipping the OS switch
    // back on and delivering the pending condition is enough, with no new
    // data and no dwell restart.
    notificationsEnabledForTest = true;
    final delivered = await monitor.deliverPending();
    expect(delivered, hasLength(1));
    expect(shownCount, 1);
  });

  test('a currently-blocked service queues nothing', () async {
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = false;
    await initNotificationHarness();

    final monitor = await boot();
    final delivered = await monitor.onReading(reading(soilMoisture: 35));
    expect(delivered, isEmpty);
    expect(
      shownCalls,
      isEmpty,
      reason: 'blocked checking happens before anything is queued',
    );
  });

  test('the enabled-hook fires at init and on resume', () async {
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = false;

    final hooks = <String>[];
    NotificationService.instance.onNotificationsEnabled = () async {
      hooks.add('enabled');
    };

    await initNotificationHarness();
    expect(hooks, isEmpty, reason: 'blocked at init time: hook stays off');

    notificationsEnabledForTest = true;
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await pumpEventQueue();
    expect(hooks, ['enabled'], reason: 'resume re-checks and fires the hook');
  });

  test('a blocked-then-delivered condition stamps exactly once', () async {
    final clock = Clock();
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = false;
    await initNotificationHarness();

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final monitor = await boot(now: () => clock(), prefs: prefs);
    for (var i = 0; i < 3; i++) {
      await monitor.onReading(reading(soilMoisture: 35));
    }
    expect(shownCount, 0);

    notificationsEnabledForTest = true;
    clock.advance(const Duration(minutes: 5));
    final delivered = await monitor.deliverPending();
    expect(delivered, hasLength(1));
    expect(shownCount, 1);
    await monitor.flush();

    // A restart over the same storage must not re-fire inside the cooldown:
    // the stamp lives on the side the delivered event carried.
    final second = await boot(now: () => clock(), prefs: prefs);
    expect(
      await second.onReading(reading(soilMoisture: 35)),
      isEmpty,
      reason: 'delivered means stamped, means cooled down',
    );
    expect(shownCount, 1, reason: 'still exactly one tray notification');
  });

  test('a failed show is a recordable undelivered condition', () async {
    installNotificationHarnessWithTearDown();
    showThrowsForTest = true;
    await initNotificationHarness();

    final monitor = await boot();
    for (var i = 0; i < 3; i++) {
      final delivered = await monitor.onReading(reading(soilMoisture: 35));
      expect(
        delivered,
        isEmpty,
        reason: 'show threw: the post did not deliver',
      );
    }
    expect(shownCalls, isEmpty, reason: 'no history row for a failed show');

    showThrowsForTest = false;
    final delivered = await monitor.deliverPending();
    expect(
      delivered,
      hasLength(1),
      reason: 'the outbox absorbs the failure and retries',
    );
    expect(shownCount, 1);
    expect(shownCalls, hasLength(1));
  });
}
