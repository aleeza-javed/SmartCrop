import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_service.dart';

/// Real entry from crop_thresholds.py for wheat: N alerts below 95 ppm
/// (min 107, buffer 12).
const wheatNConfig = {
  'min': 107.0,
  'max': 131.0,
  'buffer': 12.0,
  'unit': 'ppm',
  'label': 'Nitrogen',
  'fertilizer': 'nitrogen-based',
};

List<AlertRule> nRules() => [AlertRule.fromThreshold('N', wheatNConfig)];

SensorData nitrogen(double n) => SensorData(
      airHumidity: 60,
      airTemp: 17,
      ec: 643,
      k: 45,
      n: n,
      p: 61,
      rainPercent: 0,
      soilHumidity: 76,
      soilMoisturePercent: 36,
      soilTemp: 25,
      pH: 6.8,
    );

/// Injectable clock: the whole test runs on this instant unless advanced,
/// so the 60-minute cooldown can be crossed without sleeping.
class Clock {
  DateTime _t = DateTime(2026, 10, 25, 8);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

/// Fresh monitor over mock storage, NotificationService muted so the
/// state machine's decisions are all that is under test.
Future<AlertMonitorService> monitorWith(
  SharedPreferences prefs, {
  DateTime Function()? now,
}) async {
  final monitor = AlertMonitorService(
    rules: nRules(),
    crop: 'wheat',
    now: now ?? (() => DateTime(2026, 10, 25, 8)),
    prefs: prefs,
  );
  NotificationService.instance.enabled = false;
  await monitor.ready;
  return monitor;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationService.instance.enabled = false;
    NotificationService.instance.resetForTest();
  });

  group('resetAlertState (profile screen debug action)', () {
    test('cleared cooldown: the next same-condition reading alerts again',
        () async {
      final prefs = await SharedPreferences.getInstance();
      final clock = Clock();
      final monitor = await monitorWith(prefs, now: clock.call);

      // First reading: previous == null, critical -> the first-eval bypass
      // fires and the 60-minute cooldown starts.
      expect(monitor.evaluate(nitrogen(40)), isNotEmpty);

      // A different, still-critical value within the cooldown window is
      // suppressed.
      expect(monitor.evaluate(nitrogen(41)), isEmpty);

      await monitor.resetAlertState();

      // The same condition is now evaluated as brand new: the bypass fires
      // again.
      expect(monitor.evaluate(nitrogen(42)), isNotEmpty);
    });

    test('clears the persisted state so a restarted process is fresh',
        () async {
      final prefs = await SharedPreferences.getInstance();
      final monitor = await monitorWith(prefs);
      expect(monitor.evaluate(nitrogen(40)), isNotEmpty);
      // (state machine finished its synchronous work before persisting is
      // awaited through flush below)

      expect(prefs.getString('alert_state_v1'), isNotNull);

      await monitor.resetAlertState();
      expect(prefs.getString('alert_state_v1'), isNull);

      // A separate instance (as after an app restart) reloads nothing and
      // treats the very next abnormal reading as first-time critical.
      final restarted = await monitorWith(prefs);
      expect(restarted.evaluate(nitrogen(40)), isNotEmpty);
    });

    test('keeps the persisted rule table and unrelated prefs intact',
        () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('firebase_session', 'stays');
      final monitor = await monitorWith(prefs);
      await monitor.setRules(nRules(), crop: 'wheat');
      await monitor.flush();
      expect(prefs.getString('alert_rules_v1'), isNotNull);

      await monitor.resetAlertState();

      expect(prefs.getString('alert_rules_v1'), isNotNull);
      expect(prefs.getString('firebase_session'), equals('stays'));
    });

    test('no-op against clean prefs, then still functional', () async {
      final prefs = await SharedPreferences.getInstance();
      final monitor = await monitorWith(prefs);
      await monitor.resetAlertState();
      expect(prefs.getString('alert_state_v1'), isNull);

      // The state machine still works right after a blind reset.
      expect(monitor.evaluate(nitrogen(40)), isNotEmpty);
    });

    test('rule signatures survive so reinstalling the same rules keeps '
        'fresh state rather than re-dropping it', () async {
      final prefs = await SharedPreferences.getInstance();
      final monitor = await monitorWith(prefs);
      await monitor.setRules(nRules(), crop: 'wheat');
      await monitor.flush();
      final signaturesBefore = prefs.getString('alert_rules_v1');

      await monitor.resetAlertState();

      expect(prefs.getString('alert_rules_v1'), signaturesBefore);
    });
  });
}
