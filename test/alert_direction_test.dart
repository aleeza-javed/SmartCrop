import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/notification_record.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_service.dart';

import 'notification_harness.dart';

/// The moisture band the gate-direction tests exercise: [40, 70] with a 10
/// buffer, so the hysteresis margin is 5 - a value must reach 45 to settle
/// a low-side condition, and 44 sits inside the nominal range while the
/// condition is still held (the exact zone that used to produce a
/// contradicted "is high" copy stamped to the dead side).
AlertRule _rule() {
  return AlertRule.fromThreshold('soil_moisture', {
    'min': 40.0,
    'max': 70.0,
    'buffer': 10.0,
    'unit': '%',
    'label': 'Soil moisture',
    'fertilizer': '',
  });
}

SensorData _reading(double moisture) {
  return SensorData(
    airHumidity: 60,
    airTemp: 24,
    ec: 1.0,
    k: 90,
    n: 60,
    p: 30,
    rainPercent: 0,
    soilHumidity: moisture,
    soilMoisturePercent: moisture,
    soilTemp: 22,
    pH: 6.8,
  );
}

class _Clock {
  DateTime _t = DateTime(2026);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

final _nRule = AlertRule.fromThreshold('N', {
  'min': 107.0,
  'max': 131.0,
  'buffer': 12.0,
  'unit': 'kg/ha',
  'label': 'Nitrogen',
  'fertilizer': 'nitrogen-based',
});

final _kRule = AlertRule.fromThreshold('K', {
  'min': 35.0,
  'max': 54.0,
  'buffer': 5.0,
  'unit': 'kg/ha',
  'label': 'Potassium',
  'fertilizer': 'potassium-based',
});

AlertEvent _alert(AlertRule rule) => AlertEvent(
  rule: rule,
  value: rule.min - 5,
  status: AlertStatus.warning,
  previous: AlertStatus.normal,
  at: DateTime(2026),
  direction: 'low',
);

AlertEvent _recovered(AlertRule rule) => AlertEvent(
  rule: rule,
  value: (rule.min + rule.max) / 2,
  status: AlertStatus.normal,
  previous: AlertStatus.warning,
  at: DateTime(2026),
  direction: 'recovered',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AlertEvent resolvedDirection', () {
    final rule = _rule();

    AlertEvent pinned(double value, String direction) => AlertEvent(
      rule: rule,
      value: value,
      status: AlertStatus.warning,
      previous: AlertStatus.normal,
      at: DateTime(2026),
      direction: direction,
    );

    AlertEvent pinless(double value) => AlertEvent(
      rule: rule,
      value: value,
      status: AlertStatus.warning,
      previous: null,
      at: DateTime(2026),
    );

    test('the gate pin wins over the value comparison', () {
      // 48 is inside [40, 70]; a value comparison would say "high", but the
      // low condition is still held: both the copy and the cooldown key
      // must say low.
      final record = NotificationRecord.fromEvent(pinned(48, 'low'));
      expect(record.direction, 'low');
      expect(record.body, contains('is low (48 %)'));
      expect(record.body, isNot(contains('is high')));
      expect(record.title, isNot(contains('high')));
    });

    test('no pin falls back to the value comparison', () {
      expect(pinless(48).resolvedDirection, 'high');
      expect(pinless(39).resolvedDirection, 'low');
      final record = NotificationRecord.fromEvent(pinless(39));
      expect(record.direction, 'low');
      expect(record.body, contains('is low (39 %)'));
    });

    test('a recovery event pins the recovered direction', () {
      final record = NotificationRecord.fromEvent(
        AlertEvent(
          rule: rule,
          value: 55,
          status: AlertStatus.normal,
          previous: AlertStatus.warning,
          at: DateTime(2026),
          direction: 'recovered',
        ),
      );
      expect(record.direction, 'recovered');
      expect(record.body, contains('back within its acceptable range'));
    });
  });

  group('AlertMonitorService gate side', () {
    test(
      'a held in-range reading never re-alerts or claims the wrong side',
      () async {
        installNotificationHarnessWithTearDown();
        await initNotificationHarness();
        final clock = _Clock();
        SharedPreferences.setMockInitialValues({});
        final monitor = AlertMonitorService(
          rules: [_rule()],
          crop: 'wheat',
          now: () => clock(),
        );
        await monitor.ready;
        final baselineShows = shownCount;

        await monitor.onReading(_reading(55)); // baseline: silent normal
        await monitor.onReading(_reading(39.5));
        await monitor.onReading(_reading(39.5));
        final fire = await monitor.onReading(_reading(39.5)); // dwell complete
        expect(fire, hasLength(1));
        expect(fire.single.direction, 'low');
        expect(shownCalls, hasLength(baselineShows + 1));
        expect(
          shownCalls.last.arguments['body'] as String,
          contains('is low (39.5 %)'),
        );

        // 61 minutes later the cooldown has expired. The condition is still
        // held (low band), but the reading sits inside [40, 70] below the 45
        // settle line: it is not a new alarm - no event, no stamp, and in
        // particular no "is high" copy stamped onto a dead |high side, which
        // is what made the next 39.5 fire again a few seconds later (a pair
        // of contradictory alerts per hour, S1 in the audit).
        clock.advance(const Duration(hours: 1, minutes: 1));
        final held = await monitor.onReading(_reading(44));
        expect(held, isEmpty);
        expect(
          shownCalls,
          hasLength(baselineShows + 1),
          reason: 'no extra notification for the held reading',
        );

        // The genuinely out-of-range reading behind it may re-alert now, and
        // it must say "low" on the title, the copy and the cooldown key.
        final reAlert = await monitor.onReading(_reading(39.5));
        expect(reAlert, hasLength(1));
        expect(reAlert.single.direction, 'low');
        final body = shownCalls.last.arguments['body'] as String;
        expect(body, contains('is low (39.5 %)'));
        expect(body, isNot(contains('is high')));
      },
    );

    test(
      'the refill dwell of held in-range readings cannot produce an alert',
      () async {
        installNotificationHarnessWithTearDown();
        await initNotificationHarness();
        final clock = _Clock();
        SharedPreferences.setMockInitialValues({});
        final monitor = AlertMonitorService(
          rules: [_rule()],
          crop: 'wheat',
          now: () => clock(),
        );
        await monitor.ready;

        await monitor.onReading(_reading(55)); // baseline
        await monitor.onReading(_reading(39.5));
        await monitor.onReading(_reading(39.5));
        expect(await monitor.onReading(_reading(39.5)), hasLength(1));

        // Long past the cooldown: a stretch of held in-range readings refills
        // the dwell counter, but nothing out of range ever happened again -
        // the cooldown must not be woken by an in-range value, however many
        // of them arrive. Without the raw-status requirement the third held
        // reading here reported the dead side ("is high (44 %)").
        clock.advance(const Duration(hours: 1, minutes: 1));
        for (var i = 0; i < 5; i++) {
          expect(
            await monitor.onReading(_reading(44)),
            isEmpty,
            reason: 'held in-range reading ${i + 1} is not an alarm',
          );
        }
        // Exactly one show exists: the original fire. Nothing out of range
        // happened again, so no 44-copy may appear however long the held
        // stretch lasts.
        final ids = {for (final c in shownCalls) c.arguments['id'] as int};
        expect(
          ids,
          hasLength(1),
          reason: 'the held stretch must not add any show',
        );
        final bodies = [
          for (final c in shownCalls) c.arguments['body'] as String,
        ];
        expect(bodies.join('\n'), contains('is low (39.5 %)'));
        expect(bodies.join('\n'), isNot(contains('is high')));
      },
    );
  });

  group('NotificationService.summary grouping', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await clearNotificationHarnessHistory();
    });

    test('three simultaneous alerts collapse into one summary post', () async {
      installNotificationHarness();
      await initNotificationHarness();
      final delivered = await NotificationService.instance.showAll([
        _alert(_nRule),
        _alert(_rule()),
        _alert(_kRule),
      ], crop: 'wheat');

      expect(
        delivered,
        hasLength(3),
        reason: 'the cooldown stamps must clock for every parameter',
      );
      expect(shownCount, 1, reason: 'one tray post, not three');
      expect(
        shownCalls.single.arguments['title'] as String,
        contains('Crop alerts: 3 parameters need attention'),
      );
      expect(
        shownCalls.single.arguments['body'] as String,
        contains('Nitrogen, Soil moisture, Potassium'),
      );

      final history = await harnessHistory();
      expect(
        history,
        hasLength(4),
        reason: 'one row per parameter plus the summary row',
      );
      expect(
        {for (final r in history) r.parameter},
        {'N', 'soil_moisture', 'K', '_summary'},
      );
    });

    test('two alerts still post individually', () async {
      installNotificationHarness();
      await initNotificationHarness();
      final delivered = await NotificationService.instance.showAll([
        _alert(_nRule),
        _alert(_kRule),
      ], crop: 'wheat');

      expect(delivered, hasLength(2));
      expect(shownCount, 2);
      final bodies = [
        for (final c in shownCalls) c.arguments['body'] as String,
      ];
      expect(bodies.join('\n'), contains('is low'));
      expect(bodies.join('\n'), isNot(contains('Crop alerts:')));
    });

    test('recoveries in a batch never post, only record', () async {
      installNotificationHarness();
      await initNotificationHarness();
      final delivered = await NotificationService.instance.showAll([
        _recovered(_nRule),
        _recovered(_rule()),
        _recovered(_kRule),
      ], crop: 'wheat');

      expect(delivered, hasLength(3));
      expect(shownCount, 0, reason: 'recoveries are history-only');
      final history = await harnessHistory();
      expect(history, hasLength(3));
      for (final r in history) {
        expect(r.direction, 'recovered');
      }
    });
  });
}
