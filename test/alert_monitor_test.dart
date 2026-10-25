import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/notification_record.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_service.dart';

import 'notification_harness.dart';

/// Builds a reading. Named params default to healthy values so each test
/// only states the parameter it is exercising.
SensorData reading({
  double n = 60,
  double p = 30,
  double k = 90,
  double ph = 6.8,
  double airTemp = 24,
  double airHumidity = 60,
  double soilMoisture = 55,
  double soilTemp = 22,
  double ec = 1.0,
}) {
  return SensorData(
    airHumidity: airHumidity,
    airTemp: airTemp,
    ec: ec,
    k: k,
    n: n,
    p: p,
    rainPercent: 0,
    soilHumidity: soilMoisture,
    soilMoisturePercent: soilMoisture,
    soilTemp: soilTemp,
    pH: ph,
  );
}

/// The same, with defaults that healthy against wheat's real bands
/// (N 107-131, moisture 27-46, air temp 14.4-20.2, ...).
SensorData wheatReading({
  double n = 119,
  double p = 61,
  double k = 45,
  double ph = 6.8,
  double airTemp = 17,
  double airHumidity = 60,
  double soilMoisture = 36,
}) {
  return reading(
    n: n,
    p: p,
    k: k,
    ph: ph,
    airTemp: airTemp,
    airHumidity: airHumidity,
    soilMoisture: soilMoisture,
  );
}

double readN(SensorData data) => data.n;

/// Injectable clock so cooldown windows can be crossed in-sim.
class Clock {
  DateTime _t = DateTime(2026);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

/// Real entry from crop_thresholds.py for wheat.
const wheatCfg = {
  'N': {
    'min': 107.0,
    'max': 131.0,
    'buffer': 12.0,
    'unit': 'kg/ha',
    'label': 'Nitrogen',
    'fertilizer': 'nitrogen-based',
  },
  'P': {
    'min': 48.0,
    'max': 74.0,
    'buffer': 8.0,
    'unit': 'kg/ha',
    'label': 'Phosphorus',
    'fertilizer': 'phosphorus-based',
  },
  'K': {
    'min': 35.0,
    'max': 54.0,
    'buffer': 5.0,
    'unit': 'kg/ha',
    'label': 'Potassium',
    'fertilizer': 'potassium-based',
  },
  'ph': {
    'min': 6.3,
    'max': 7.3,
    'buffer': 0.4,
    'unit': 'pH',
    'label': 'Soil pH',
  },
  'soil_moisture': {
    'min': 27.0,
    'max': 46.0,
    'buffer': 10.0,
    'unit': '%',
    'label': 'Soil moisture',
  },
  'temperature': {
    'min': 14.4,
    'max': 20.2,
    'buffer': 3.0,
    'unit': 'degC',
    'label': 'Air temperature',
  },
  'humidity': {
    'min': 54.0,
    'max': 66.0,
    'buffer': 7.0,
    'unit': '%',
    'label': 'Relative humidity',
  },
};

List<AlertRule> wheatRules() => [
  for (final e in wheatCfg.entries) AlertRule.fromThreshold(e.key, e.value),
];

/// Fresh monitor over a fresh mock storage. Every test gets its own instance
/// and its own clock, so state never leaks between cases. The notification
/// harness is installed so cooldown behaviour can be exercised end to end:
/// cooldown stamps only install when a notification is actually delivered.
Future<AlertMonitorService> boot({
  List<AlertRule>? rules,
  String? crop,
  DateTime Function()? now,
}) async {
  installNotificationHarnessWithTearDown();
  await NotificationService.instance.init();
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final monitor = AlertMonitorService(
    rules: rules,
    crop: crop,
    now: now,
    prefs: prefs,
  );
  await monitor.ready;
  return monitor;
}

final _moistureRule = defaultAlertRules.firstWhere(
  (r) => r.key == 'soil_moisture',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AlertRule.classify', () {
    // 40-70 %, buffer 10
    test('inside range is normal', () {
      expect(_moistureRule.classify(55), AlertStatus.normal);
      expect(_moistureRule.classify(40), AlertStatus.normal);
      expect(_moistureRule.classify(70), AlertStatus.normal);
    });

    test('just outside range is warning', () {
      expect(_moistureRule.classify(39), AlertStatus.warning);
      expect(_moistureRule.classify(71), AlertStatus.warning);
      expect(_moistureRule.classify(30), AlertStatus.warning);
      expect(_moistureRule.classify(80), AlertStatus.warning);
    });

    test('beyond buffer is critical', () {
      expect(_moistureRule.classify(29.9), AlertStatus.critical);
      expect(_moistureRule.classify(12), AlertStatus.critical);
      expect(_moistureRule.classify(95), AlertStatus.critical);
    });
  });

  group('AlertMonitorService', () {
    test('first healthy reading is a silent baseline', () async {
      final monitor = await boot(rules: wheatRules(), crop: 'wheat');
      expect(monitor.evaluate(wheatReading()), isEmpty);
      expect(monitor.statusOf('soil_moisture'), AlertStatus.normal);
    });

    test('all-zero reading from a disconnected node is ignored', () async {
      final monitor = await boot(rules: wheatRules(), crop: 'wheat');
      final empty = const SensorData(
        airHumidity: 0,
        airTemp: 0,
        ec: 0,
        k: 0,
        n: 0,
        p: 0,
        rainPercent: 0,
        soilHumidity: 0,
        soilMoisturePercent: 0,
        soilTemp: 0,
        pH: 0,
      );
      // Must not raise nine "critically deficient" alerts at once.
      expect(empty.isEmpty, isTrue);
      expect(monitor.evaluate(empty), isEmpty);
      expect(monitor.statusOf('N'), isNull);
    });

    test(
      'a partly-zero probe is a missing reading, not a deficiency',
      () async {
        // Originally CASE 5b alerted here; the firm decision is that any zero
        // for a watched parameter means "not measured", so a dead probe can
        // never claim the field is deficient in that nutrient.
        final monitor = await boot(rules: wheatRules(), crop: 'wheat');
        monitor.evaluate(wheatReading());
        expect(monitor.statusOf('N'), AlertStatus.normal);

        expect(monitor.evaluate(wheatReading(n: 0)), isEmpty);
        expect(
          monitor.statusOf('N'),
          AlertStatus.normal,
          reason: 'N=0 must not change state or dwell',
        );
      },
    );

    test(
      'dwell: one glitched sample stays silent, three in a row fires',
      () async {
        final monitor = await boot(crop: 'wheat');
        monitor.evaluate(reading()); // baseline

        expect(
          monitor.evaluate(reading(soilMoisture: 35)),
          isEmpty,
          reason: 'single out-of-range sample starts the dwell, silently',
        );
        // Healthy gap resets the dwell.
        expect(monitor.evaluate(reading()), isEmpty);
        for (var i = 0; i < 3; i++) {
          expect(monitor.evaluate(reading(soilMoisture: 35)), isEmpty);
          expect(monitor.evaluate(reading()), isEmpty);
        }

        expect(monitor.evaluate(reading(soilMoisture: 35)), isEmpty);
        expect(monitor.evaluate(reading(soilMoisture: 35)), isEmpty);
        final fired = monitor.evaluate(reading(soilMoisture: 35));
        expect(fired.single.rule.key, 'soil_moisture');
        expect(fired.single.status, AlertStatus.warning);
      },
    );

    test('stable abnormal value alerts once per cooldown window', () async {
      final clock = Clock();
      final monitor = await boot(
        rules: wheatRules(),
        crop: 'wheat',
        now: () => clock(),
      );
      await monitor.onReading(wheatReading());
      await monitor.onReading(wheatReading(n: 90));
      await monitor.onReading(wheatReading(n: 90));
      expect(
        await monitor.onReading(wheatReading(n: 90)),
        hasLength(1),
        reason: 'third consecutive abnormal reading fires the alert',
      );

      // Still low ten simulated minutes later: completely silent.
      clock.advance(const Duration(minutes: 10));
      for (var i = 0; i < 20; i++) {
        expect(await monitor.onReading(wheatReading(n: 90 + i * 0.1)), isEmpty);
      }

      // 61 minutes after the alert: exactly one refresh, not a burst.
      clock.advance(const Duration(minutes: 49));
      expect(
        await monitor.onReading(wheatReading(n: 90)),
        isEmpty,
        reason: '59 minutes in, still cooling down',
      );
      clock.advance(const Duration(minutes: 2));
      expect(
        await monitor.onReading(wheatReading(n: 90)),
        hasLength(1),
        reason: 'past 60 minutes the condition may re-alert',
      );
      expect(
        await monitor.onReading(wheatReading(n: 91)),
        isEmpty,
        reason: 'the refresh restarts its own cooldown',
      );
    });

    test('escalation within the same direction does not re-notify', () async {
      final monitor = await boot(crop: 'wheat');
      await monitor.onReading(reading());
      await monitor.onReading(reading(soilMoisture: 35));
      await monitor.onReading(reading(soilMoisture: 35));
      await monitor.onReading(reading(soilMoisture: 35)); // warning fires

      // Escalating warning -> critical keeps the same low/high wording, so
      // it must not produce a second notification.
      final escalation = await monitor.onReading(reading(soilMoisture: 10));
      expect(escalation, isEmpty);
      expect(
        monitor.statusOf('soil_moisture'),
        AlertStatus.critical,
        reason: 'the band itself does move to critical',
      );
    });

    test('a low-then-high flip shares one cooldown window', () async {
      final clock = Clock();
      final monitor = await boot(
        rules: [_moistureRule],
        crop: 'wheat',
        now: () => clock(),
      );
      await monitor.onReading(reading(soilMoisture: 55)); // baseline
      await monitor.onReading(reading(soilMoisture: 39.5)); // dwell 1
      await monitor.onReading(reading(soilMoisture: 39.5)); // dwell 2
      expect(
        await monitor.onReading(reading(soilMoisture: 39.5)),
        hasLength(1),
      );

      // Halfway through the cooldown the sensor swings high: dwell fills
      // (75 is genuinely out of range), but the shared alarm cooldown is
      // not over - the flip may not look like a second alarm (audit S3/S5
      // "opposite fires seconds after" legacy behavior).
      clock.advance(const Duration(minutes: 30));
      for (var i = 0; i < 4; i++) {
        expect(
          await monitor.onReading(reading(soilMoisture: 75)),
          isEmpty,
          reason: 'high side at ${i * 10 + 30} min is inside the window',
        );
      }

      // 61 minutes after the original alert: the flip may fire, once.
      clock.advance(const Duration(minutes: 31));
      final flip = await monitor.onReading(reading(soilMoisture: 75));
      expect(flip.single.direction, 'high');
      expect(
        await monitor.onReading(reading(soilMoisture: 76)),
        isEmpty,
        reason: 'the flip restarts the shared window',
      );
    });

    test('hovering across a boundary produces at most one alert', () async {
      final clock = Clock();
      // 40-70 with buffer 10, so 44 is "normal" but inside the hysteresis
      // band (recovery requires 45+).
      final monitor = await boot(rules: [_moistureRule], now: () => clock());
      monitor.evaluate(reading(soilMoisture: 55));

      var alerts = 0;
      var recoveries = 0;
      for (var i = 0; i < 200; i++) {
        // Dips just under the range (39.5) and back to 44, which is inside
        // [40, 70] but not past the 45 hysteresis line - so the band holds.
        final value = i.isEven ? 39.5 : 44.0;
        clock.advance(const Duration(seconds: 10));
        final delivered = await monitor.onReading(reading(soilMoisture: value));
        for (final event in delivered) {
          if (event.isRecovery) {
            recoveries++;
          } else {
            alerts++;
          }
        }
      }
      expect(alerts, 1, reason: 'one alert, not one per oscillation');
      expect(
        recoveries,
        0,
        reason: 'hysteresis must never let a boundary hover recover',
      );
    });

    test('recovery fires once, then goes quiet', () async {
      final monitor = await boot(rules: wheatRules(), crop: 'wheat');
      await monitor.onReading(wheatReading());
      await monitor.onReading(wheatReading(n: 90));
      await monitor.onReading(wheatReading(n: 90));
      expect(await monitor.onReading(wheatReading(n: 90)), hasLength(1));

      // Three settled readings confirm the recovery; it is delivered on
      // the third (as history-only, no tray post).
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 1 proves nothing by itself',
      );
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 2',
      );
      final recovered = await monitor.onReading(wheatReading(n: 118));
      expect(recovered.single.status, AlertStatus.normal);
      expect(recovered.single.isRecovery, isTrue);

      expect(await monitor.onReading(wheatReading(n: 119)), isEmpty);
    });

    test(
      'recovery needs the hysteresis margin and a previously sent alert',
      () async {
        final clock = Clock();
        final monitor = await boot(rules: [_moistureRule], now: () => clock());

        // Nothing was ever alerted: re-entering the range resets the band
        // without any recovery notification.
        await monitor.onReading(reading(soilMoisture: 39));
        expect(
          await monitor.onReading(reading(soilMoisture: 50)),
          isEmpty,
          reason: 'no alert was sent, so nothing to recover from',
        );
        expect(monitor.statusOf('soil_moisture'), AlertStatus.normal);

        // With a sent alert: re-entry without the margin stays abnormal.
        await monitor.onReading(reading(soilMoisture: 39));
        await monitor.onReading(reading(soilMoisture: 39));
        expect(
          await monitor.onReading(reading(soilMoisture: 39)),
          hasLength(1),
        );
        expect(
          await monitor.onReading(reading(soilMoisture: 42)),
          isEmpty,
          reason: 'inside [40, 70] but not past the 45 hysteresis line',
        );
        expect(
          monitor.statusOf('soil_moisture'),
          AlertStatus.warning,
          reason: 'band is held until the hysteresis margin is cleared',
        );
        // Settled at 50: three runs in a row confirm the recovery.
        expect(
          await monitor.onReading(reading(soilMoisture: 50)),
          isEmpty,
          reason: 'recovery run 1',
        );
        expect(
          await monitor.onReading(reading(soilMoisture: 50)),
          isEmpty,
          reason: 'recovery run 2',
        );
        final recovered = await monitor.onReading(reading(soilMoisture: 50));
        expect(recovered.single.isRecovery, isTrue);
      },
    );

    test('recovery has its own cooldown', () async {
      final clock = Clock();
      final monitor = await boot(
        rules: wheatRules(),
        crop: 'wheat',
        now: () => clock(),
      );
      await monitor.onReading(wheatReading());
      await monitor.onReading(wheatReading(n: 90));
      await monitor.onReading(wheatReading(n: 90));
      expect(await monitor.onReading(wheatReading(n: 90)), hasLength(1));

      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 1',
      );
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 2',
      );
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        hasLength(1),
        reason: 'confirmed recovery is delivered (history-only)',
      );
      // Dip and recover again within the recovered cooldown: silent.
      await monitor.onReading(wheatReading(n: 90));
      await monitor.onReading(wheatReading(n: 90));
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 1 after the dip; 90+90 cannot over-dwell',
      );
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'recovery run 2',
      );
      expect(
        await monitor.onReading(wheatReading(n: 118)),
        isEmpty,
        reason: 'second recovery inside the cooldown is suppressed',
      );
      expect(
        monitor.statusOf('N'),
        AlertStatus.normal,
        reason: 'the band still transitions even when the ping is waived',
      );
    });

    test('critical on the very first reading is reported', () async {
      final monitor = await boot(crop: 'wheat');
      final events = monitor.evaluate(reading(soilMoisture: 8));
      expect(events.single.rule.key, 'soil_moisture');
      expect(events.single.status, AlertStatus.critical);
    });

    test('first reading that is only a warning is not reported', () async {
      final monitor = await boot(crop: 'wheat');
      expect(monitor.evaluate(reading(soilMoisture: 35)), isEmpty);
      expect(monitor.statusOf('soil_moisture'), AlertStatus.warning);
    });

    test('multiple abnormal parameters alert together after dwell', () async {
      final monitor = await boot(crop: 'wheat');
      monitor.evaluate(reading()); // consumes the first-eval bypass

      monitor.evaluate(reading(n: 2, k: 200, soilMoisture: 10));
      final events = monitor.evaluate(reading(n: 2, k: 200, soilMoisture: 10));
      expect(events, isEmpty, reason: 'dwell 2 of 3');
      final fired = monitor.evaluate(reading(n: 2, k: 200, soilMoisture: 10));
      expect(fired, hasLength(3));
      expect(fired.map((e) => e.rule.key).toSet(), {'N', 'K', 'soil_moisture'});
    });

    test('activeIssues lists what is currently out of range', () async {
      final monitor = await boot(crop: 'wheat');
      monitor.evaluate(reading());
      monitor.evaluate(reading(soilMoisture: 35, n: 5));
      monitor.evaluate(reading(soilMoisture: 35, n: 5));
      monitor.evaluate(reading(soilMoisture: 35, n: 5));

      final active = monitor.activeIssues.map((e) => e.rule.key).toSet();
      expect(active, {'soil_moisture', 'N'});
    });

    test(
      'a restart does not re-alert inside the cooldown, and re-alerts after',
      () async {
        installNotificationHarnessWithTearDown();
        await NotificationService.instance.init();
        final clock = Clock();
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        final first = AlertMonitorService(
          rules: wheatRules(),
          crop: 'wheat',
          now: () => clock(),
          prefs: prefs,
        );
        await first.ready;
        await first.onReading(wheatReading()); // baseline
        await first.onReading(wheatReading(n: 90));
        await first.onReading(wheatReading(n: 90));
        expect(await first.onReading(wheatReading(n: 90)), hasLength(1));
        await first.flush();

        // New instance over the same storage, 5 minutes later: dwell is
        // satisfied from the persisted band, but the cooldown still holds.
        clock.advance(const Duration(minutes: 5));
        final second = AlertMonitorService(
          rules: wheatRules(),
          crop: 'wheat',
          now: () => clock(),
          prefs: prefs,
        );
        await second.ready;
        expect(
          await second.onReading(wheatReading(n: 90)),
          isEmpty,
          reason: 'restart must not re-fire an alert within its cooldown',
        );
        expect(await second.onReading(wheatReading(n: 90)), isEmpty);

        // 61 minutes after the original alert: one re-alert, not a burst.
        clock.advance(const Duration(minutes: 56));
        final events = await second.onReading(wheatReading(n: 90));
        expect(events, hasLength(1));
        expect(await second.onReading(wheatReading(n: 91)), isEmpty);
        expect(second.statusOf('N'), AlertStatus.critical);
      },
    );

    test(
      'switching to a different crop is dwell-gated, not re-fired',
      () async {
        final monitor = await boot(rules: defaultAlertRules);
        monitor.evaluate(reading()); // baseline on the generic bands

        // Wheat's N band (107-131) makes n=60 a critical deficiency.
        await monitor.setRules([
          AlertRule.fromThreshold('N', wheatCfg['N']!),
        ], crop: 'wheat');
        expect(
          monitor.evaluate(reading(n: 60)),
          isEmpty,
          reason: 'first reading under the new crop is a baseline',
        );
        expect(monitor.evaluate(reading(n: 60)), isEmpty);
        final fired = monitor.evaluate(reading(n: 60));
        expect(fired, hasLength(1));
        expect(fired.single.rule.key, 'N');
        expect(fired.single.status, AlertStatus.critical);
      },
    );

    test('re-installing the same rules keeps dwell and cooldowns', () async {
      final monitor = await boot(rules: defaultAlertRules, crop: 'wheat');
      monitor.evaluate(reading());
      monitor.evaluate(reading(soilMoisture: 35)); // dwell 1
      monitor.evaluate(reading(soilMoisture: 35)); // dwell 2

      // Simulates a dashboard rebuild re-picking the same crop: identical
      // rules, so nothing may reset.
      await monitor.setRules(defaultAlertRules, crop: 'wheat');

      final fired = monitor.evaluate(reading(soilMoisture: 35)); // dwell 3
      expect(
        fired,
        hasLength(1),
        reason: 'dwell continues across a same-crop re-pick',
      );
    });

    test('a genuinely changed rule invalidates only that parameter', () async {
      final monitor = await boot(rules: defaultAlertRules, crop: 'wheat');
      // Record the current bands as the baseline signature.
      await monitor.setRules(defaultAlertRules, crop: 'wheat');
      monitor.evaluate(reading());
      monitor.evaluate(reading(soilMoisture: 35)); // dwell 1
      monitor.evaluate(reading(soilMoisture: 35)); // dwell 2

      // Swap in a rule whose N band differs: N state drops, moisture state
      // keeps counting.
      final shrunk = [
        ...defaultAlertRules.where((r) => r.key != 'N'),
        AlertRule(
          key: 'N',
          label: 'Nitrogen',
          unit: 'ppm',
          min: 40,
          max: 100,
          buffer: 10,
          read: readN,
        ),
      ];
      await monitor.setRules(shrunk, crop: 'wheat');

      final fired = monitor.evaluate(reading(soilMoisture: 35));
      expect(fired, hasLength(1), reason: 'moisture dwell survived');
      expect(fired.single.rule.key, 'soil_moisture');
    });

    test(
      'a rule table swap does not re-arm a recently alerted condition',
      () async {
        final clock = Clock();
        final monitor = await boot(
          rules: wheatRules(),
          crop: 'wheat',
          now: () => clock(),
        );
        await monitor.onReading(wheatReading()); // baseline
        await monitor.onReading(wheatReading(n: 90)); // dwell 1
        await monitor.onReading(wheatReading(n: 90)); // dwell 2
        expect(await monitor.onReading(wheatReading(n: 90)), hasLength(1));

        // Audit S6 scenario: the threshold table takes turns between the
        // backend and the generic fallback every few minutes. Every flip is
        // a signature change that re-arms band, dwell and hysteresis - but
        // the cooldown stamp is an acknowledgement of a delivery, not a
        // property of the table, and must survive.
        final altN = [
          ...wheatRules().where((r) => r.key != 'N'),
          AlertRule(
            key: 'N',
            label: 'Nitrogen',
            unit: 'kg/ha',
            min: 95,
            max: 131,
            buffer: 12,
            read: readN,
          ),
        ];
        for (var i = 0; i < 10; i++) {
          clock.advance(const Duration(minutes: 3));
          await monitor.setRules(i.isEven ? altN : wheatRules(), crop: 'wheat');
          expect(
            await monitor.onReading(wheatReading(n: 90)),
            isEmpty,
            reason: 'table swap ${i + 1} of 10: still inside the window',
          );
        }

        // Past the window and once a fresh dwell fills, the re-alerting
        // resumes, exactly once.
        clock.advance(const Duration(minutes: 31));
        expect(
          await monitor.onReading(wheatReading(n: 90)),
          isEmpty,
          reason: 'dwell 2 of 3 since the last swap',
        );
        expect(await monitor.onReading(wheatReading(n: 90)), hasLength(1));
        expect(
          await monitor.onReading(wheatReading(n: 91)),
          isEmpty,
          reason: 'the refresh restarts the window',
        );
      },
    );
  });

  group('notification copy', () {
    // Real wheat N/P/K/units, verbatim from crop_thresholds.py.
    const wheatNitrogen = {
      'min': 107.0,
      'max': 131.0,
      'buffer': 12.0,
      'unit': 'kg/ha',
      'label': 'Nitrogen',
      'fertilizer': 'nitrogen-based',
    };
    const wheatPotassium = {
      'min': 35.0,
      'max': 54.0,
      'buffer': 5.0,
      'unit': 'kg/ha',
      'label': 'Potassium',
      'fertilizer': 'potassium-based',
    };
    const moistureCfg = {
      'min': 27.0,
      'max': 46.0,
      'buffer': 10.0,
      'unit': '%',
      'label': 'Soil moisture',
    };

    NotificationRecord recordFor(
      String key,
      Map<String, dynamic> cfg,
      double value, {
      String? crop,
      AlertStatus? status,
      AlertStatus? previous,
    }) {
      final rule = AlertRule.fromThreshold(key, cfg);
      final event = AlertEvent(
        rule: rule,
        value: value,
        status: status ?? rule.classify(value),
        previous: previous ?? AlertStatus.normal,
        at: DateTime(2026),
      );
      return NotificationRecord.fromEvent(event, crop: crop);
    }

    test('a low reading says the crop, direction, value and range', () {
      final record = recordFor('N', wheatNitrogen, 40, crop: 'wheat');
      // 40 is past 107 - 12, so it escalated to critical.
      expect(record.title, 'Wheat · Nitrogen critical');
      expect(
        record.body,
        'Wheat: Nitrogen is low (40 kg/ha). Acceptable range: '
        '107-131 kg/ha.',
      );
      expect(record.direction, 'low');
      expect(record.crop, 'Wheat');
    });

    test('a high reading mirrors the wording', () {
      final record = recordFor('K', wheatPotassium, 70, crop: 'wheat');
      expect(record.title, 'Wheat · Potassium critical');
      expect(
        record.body,
        'Wheat: Potassium is high (70 kg/ha). Acceptable range: '
        '35-54 kg/ha.',
      );
      expect(record.direction, 'high');
    });

    test('non-nutrient parameters use the same factual shape', () {
      final record = recordFor('soil_moisture', moistureCfg, 12, crop: 'maize');
      expect(
        record.body,
        'Maize: Soil moisture is low (12 %). Acceptable range: 27-46 %.',
      );
    });

    test('without a known crop the body skips the prefix', () {
      final record = recordFor('N', wheatNitrogen, 40);
      expect(record.title, 'Nitrogen critical');
      expect(
        record.body,
        'Nitrogen is low (40 kg/ha). Acceptable range: 107-131 kg/ha.',
      );
      expect(record.crop, isEmpty);
    });

    test('recovery copy is quiet and factual', () {
      final record = recordFor(
        'N',
        wheatNitrogen,
        120,
        crop: 'wheat',
        status: AlertStatus.normal,
        previous: AlertStatus.warning,
      );
      expect(record.title, 'Wheat · Nitrogen recovered');
      expect(
        record.body,
        'Wheat: Nitrogen is back within its acceptable range.',
      );
      expect(record.direction, 'recovered');
    });

    test('unitless rules omit the unit without mangling the sentence', () {
      final record = recordFor(
        'ph',
        const {'min': 6.3, 'max': 7.3, 'buffer': 0.4, 'label': 'Soil pH'},
        3.0,
        crop: 'wheat',
      );
      expect(
        record.body,
        'Wheat: Soil pH is low (3). Acceptable range: 6.3-7.3.',
      );
    });
  });

  group('backend-derived rules', () {
    test('uses the backend band, not the generic fallback', () {
      final rule = AlertRule.fromThreshold('N', wheatCfg['N']!);
      // Generic fallback would call 100 a warning (20-120). Wheat's real band
      // is 107-131, so 100 is a deficiency.
      expect(rule.min, 107);
      expect(rule.max, 131);
      expect(rule.classify(100), AlertStatus.warning);
      expect(rule.classify(60), AlertStatus.critical); // past 107 - 12
      expect(rule.label, 'Nitrogen');
      expect(rule.fertilizer, 'nitrogen-based');
    });

    test('band boundaries are inclusive', () {
      // CASE 3 of the original spec: exactly at min/max is inside the band.
      final rule = AlertRule.fromThreshold('N', wheatCfg['N']!);
      expect(rule.classify(107), AlertStatus.normal);
      expect(rule.classify(106), AlertStatus.warning);
      expect(rule.classify(131), AlertStatus.normal);
      expect(rule.classify(132), AlertStatus.warning);
    });

    test('backend params map onto the right sensor fields', () {
      final rules = {
        for (final e in wheatCfg.entries)
          e.key: AlertRule.fromThreshold(e.key, e.value),
      };

      // Distinct values per field, so a mis-wired accessor is unambiguous.
      final data = wheatReading();

      // Backend key -> the sensor field it must read from.
      expect(rules['N']!.read(data), 119);
      expect(rules['P']!.read(data), 61);
      expect(rules['K']!.read(data), 45);
      expect(rules['temperature']!.read(data), 17); // from airTemp
      expect(rules['humidity']!.read(data), 60);
      expect(rules['ph']!.read(data), 6.8);
      expect(rules['soil_moisture']!.read(data), 36);

      // And those values land in the band each wheat config implies.
      expect(rules['N']!.classify(119), AlertStatus.normal); // 107-131
      expect(rules['P']!.classify(61), AlertStatus.normal); // 48-74
      expect(rules['K']!.classify(45), AlertStatus.normal); // 35-54
      expect(rules['ph']!.classify(6.8), AlertStatus.normal); // 6.3-7.3
      expect(rules['temperature']!.classify(17), AlertStatus.normal);
      expect(rules['soil_moisture']!.classify(36), AlertStatus.normal);
    });

    test('an unreported parameter is skipped, never alerted on', () async {
      // soilTemp is not a CROP_THRESHOLDS key, so it must not be watched.
      final monitor = await boot(
        rules: [
          AlertRule.fromThreshold('soil_moisture', const {
            'min': 27.0,
            'max': 46.0,
            'buffer': 10.0,
            'label': 'Soil moisture',
          }),
        ],
      );
      expect(sensorValueFor(reading(), 'soil_temp').isNaN, isTrue);
      expect(sensorValueFor(reading(soilMoisture: 70), 'soil_moisture'), 70.0);
      // 70 is past 46 + 10, so the first reading is already critical and the
      // first-evaluation exception reports it.
      final events = monitor.evaluate(reading(soilMoisture: 70));
      expect(events.single.rule.key, 'soil_moisture');
      expect(events.single.status, AlertStatus.critical);
    });

    test('unknown crop falls back to a usable monitor', () async {
      // rulesFor returns [] for an unconfigured crop, so rulesForOrFallback
      // hands back the generic table. The monitor stays usable.
      expect(defaultAlertRules, isNotEmpty);
      final monitor = await boot(rules: defaultAlertRules);
      expect(() => monitor.evaluate(reading()), returnsNormally);
    });

    test('crop lookup tolerates casing and spaces', () {
      // Mirrors CropThresholdService.rulesFor normalisation:
      // table[crop.toLowerCase().trim()].
      final table = <String, dynamic>{'wheat': wheatCfg};
      final variants = ['wheat', 'WHEAT', 'Wheat', '  wheat  '];
      for (final variant in variants) {
        final key = variant.toLowerCase().trim();
        expect(table.containsKey(key), isTrue, reason: variant);
      }
    });

    test(
      'with wheat rules, staying low does not re-notify in the window',
      () async {
        final monitor = await boot(rules: wheatRules(), crop: 'wheat');
        await monitor.onReading(wheatReading()); // baseline
        await monitor.onReading(wheatReading(n: 90));
        await monitor.onReading(wheatReading(n: 90));
        expect(await monitor.onReading(wheatReading(n: 90)), hasLength(1));
        for (var i = 0; i < 25; i++) {
          expect(
            await monitor.onReading(wheatReading(n: 88 + i * 0.1)),
            isEmpty,
            reason: 'no repeat while inside the cooldown window',
          );
        }
      },
    );
  });
}
