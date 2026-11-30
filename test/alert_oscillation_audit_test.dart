// Flapping audit for the threshold monitor, per sensor.
//
// Each scenario runs the real pipeline (rules -> dwell -> hysteresis ->
// cooldown -> NotificationService) on injected 5-second readings and counts
// what actually got delivered. The oscillation cases feed a value that
// crosses a threshold on every single reading; the monitor must still emit
// at most one notification per real state change (one per abnormal episode,
// or one per cooldown window for a value that keeps flipping sides).
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';

import 'notification_harness.dart';

const _step = Duration(seconds: 5);

class _Clock {
  DateTime t = DateTime(2026);
  DateTime call() => t;
  void advance(Duration d) => t = t.add(d);
}

/// Healthy reading for every default rule, with [overrides] applied.
SensorData _reading([Map<String, double> overrides = const {}]) {
  double n = 70, p = 35, k = 100, ph = 6.75, temp = 25, humidity = 60, moisture = 55;
  overrides.forEach((key, value) {
    switch (key) {
      case 'N':
        n = value;
      case 'P':
        p = value;
      case 'K':
        k = value;
      case 'ph':
        ph = value;
      case 'temperature':
        temp = value;
      case 'humidity':
        humidity = value;
      case 'soil_moisture':
        moisture = value;
      default:
        throw ArgumentError.value(key, 'key', 'unknown parameter');
    }
  });
  return SensorData(
    airHumidity: humidity,
    airTemp: temp,
    ec: 1.0,
    k: k,
    n: n,
    p: p,
    rainPercent: 0,
    soilHumidity: moisture,
    soilMoisturePercent: moisture,
    soilTemp: 22,
    pH: ph,
  );
}

Future<AlertMonitorService> _boot(
  _Clock clock, {
  List<AlertRule>? rules,
  String crop = 'wheat',
  SharedPreferences? prefs,
}) async {
  installNotificationHarnessWithTearDown();
  await initNotificationHarness();
  if (prefs == null) SharedPreferences.setMockInitialValues({});
  final monitor = AlertMonitorService(
    rules: rules ?? defaultAlertRules,
    crop: crop,
    now: clock.call,
    prefs: prefs,
  );
  await monitor.ready;
  return monitor;
}

int _alerts(List<AlertEvent> events) =>
    events.where((e) => e.resolvedDirection != 'recovered').length;

int _recoveries(List<AlertEvent> events) =>
    events.where((e) => e.resolvedDirection == 'recovered').length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ── 1. One notification per real state change, per sensor ───────────────
  for (final rule in defaultAlertRules) {
    test(
      '${rule.key}: oscillating at the low threshold fires once, then stays quiet',
      () async {
        final clock = _Clock();
        final monitor = await _boot(clock);

        final min = rule.min;
        final margin = rule.buffer > 0
            ? rule.buffer / 2
            : (rule.max - rule.min) * 0.05;
        // Out of range, then back inside [min, max] but short of the settle
        // line (min + margin), so the band is held abnormal and never
        // recovers while the sensor flaps.
        final out = min - 0.1;
        final held = min + margin * 0.4;

        await monitor.onReading(_reading()); // baseline

        var alerts = 0;
        var recoveries = 0;
        // 20 minutes at 5 s = 240 readings, 120 full oscillations. All of it
        // sits inside one cooldown window, so only the first abnormal
        // episode may notify.
        for (var i = 0; i < 240; i++) {
          clock.advance(_step);
          final value = i.isEven ? out : held;
          final events =
              await monitor.onReading(_reading({rule.key: value}));
          alerts += _alerts(events);
          recoveries += _recoveries(events);
        }

        expect(
          alerts,
          1,
          reason: '${rule.key} must alert once for one abnormal episode',
        );
        expect(
          recoveries,
          0,
          reason: '${rule.key} never crossed the hysteresis settle line',
        );
        expect(monitor.statusOf(rule.key)?.isAbnormal, isTrue);
      },
    );
  }

  for (final rule in defaultAlertRules) {
    test(
      '${rule.key}: oscillating at the high threshold fires once, then stays quiet',
      () async {
        final clock = _Clock();
        final monitor = await _boot(clock);

        final max = rule.max;
        final margin = rule.buffer > 0
            ? rule.buffer / 2
            : (rule.max - rule.min) * 0.05;
        // Out of range, then back inside but short of the upper settle line
        // (max - margin), so the high band is held and never recovers.
        final out = max + 0.1;
        final held = max - margin * 0.4;

        await monitor.onReading(_reading()); // baseline

        var alerts = 0;
        var recoveries = 0;
        for (var i = 0; i < 240; i++) {
          clock.advance(_step);
          final value = i.isEven ? out : held;
          final events =
              await monitor.onReading(_reading({rule.key: value}));
          alerts += _alerts(events);
          recoveries += _recoveries(events);
        }

        expect(
          alerts,
          1,
          reason: '${rule.key} must alert once for one abnormal episode',
        );
        expect(
          recoveries,
          0,
          reason: '${rule.key} never crossed the upper settle line',
        );
        expect(monitor.statusOf(rule.key)?.isAbnormal, isTrue);
      },
    );
  }

  // ── 2. Low/high flapping is bounded by the shared cooldown ──────────────
  test('N flipping low/high every reading alerts at most once per cooldown',
      () async {
    final clock = _Clock();
    final monitor = await _boot(clock);

    var alerts = 0;
    var recoveries = 0;
    // 3 hours of 5 s readings: 15 (low) and 130 (high) alternate. Both are
    // abnormal for the default N band [20, 120] with buffer 12.
    for (var i = 0; i < 3 * 60 * 60 ~/ 5; i++) {
      clock.advance(_step);
      final value = i.isEven ? 15.0 : 130.0;
      final events = await monitor.onReading(_reading({'N': value}));
      alerts += _alerts(events);
      recoveries += _recoveries(events);
    }

    expect(alerts, 3, reason: 'one alarm per hour, not one per flip');
    expect(recoveries, 0, reason: 'a side flip is not a recovery');
  });

  // ── 3. Per-sensor, configurable cooldown ────────────────────────────────
  test('a rule cooldown override re-alerts sooner than the default', () async {
    final clock = _Clock();
    final fast = AlertRule(
      key: 'N',
      label: 'Nitrogen',
      unit: 'ppm',
      min: 20,
      max: 120,
      buffer: 12,
      cooldown: const Duration(minutes: 10),
      read: (d) => d.n,
    );
    final slow = AlertRule(
      key: 'K',
      label: 'Potassium',
      unit: 'ppm',
      min: 20,
      max: 180,
      buffer: 10,
      cooldown: defaultAlertCooldown,
      read: (d) => d.k,
    );
    final monitor = await _boot(clock, rules: [fast, slow]);

    final abnormal = _reading({'N': 15, 'K': 15});
    await monitor.onReading(_reading()); // baseline
    await monitor.onReading(abnormal); // dwell 1
    await monitor.onReading(abnormal); // dwell 2
    final first = await monitor.onReading(abnormal); // dwell 3
    expect(
      first.map((e) => e.rule.key).toSet(),
      {'N', 'K'},
      reason: 'both conditions alert once after their dwell',
    );

    clock.advance(const Duration(minutes: 10, seconds: 5));
    final fastRefresh = await monitor.onReading(abnormal);
    expect(
      fastRefresh.map((e) => e.rule.key).toList(),
      ['N'],
      reason: 'the 10-minute rule is free, the 60-minute rule is not',
    );

    clock.advance(const Duration(minutes: 50));
    final both = await monitor.onReading(abnormal);
    expect(
      both.map((e) => e.rule.key).toSet(),
      {'N', 'K'},
      reason: 'past 60 minutes both may refresh',
    );
  });

  test('the backend cooldown_minutes override is parsed', () {
    final custom = AlertRule.fromThreshold('N', {
      'min': 20,
      'max': 120,
      'buffer': 12,
      'cooldown_minutes': 15,
    });
    expect(custom.cooldown, const Duration(minutes: 15));

    final fallback = AlertRule.fromThreshold('N', {
      'min': 20,
      'max': 120,
      'buffer': 12,
    });
    expect(fallback.cooldown, defaultAlertCooldown);
  });

  // ── 4. Zero / null readings are absent, never "low" ─────────────────────
  test('zero and null readings are skipped and never read as low', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);

    await monitor.onReading(_reading());
    for (var i = 0; i < 5; i++) {
      clock.advance(_step);
      expect(await monitor.onReading(_reading({'N': 0})), isEmpty);
    }
    expect(monitor.statusOf('N'), isNot(AlertStatus.critical));
    expect(monitor.statusOf('N')?.isAbnormal ?? false, isFalse);

    // The all-zero snapshot produced by SensorData.fromJson for an offline
    // node is ignored as a whole.
    final offline = SensorData.fromJson(const {});
    expect(offline.isEmpty, isTrue);
    expect(await monitor.onReading(offline), isEmpty);

    // A real low value still alerts after the dwell.
    await monitor.onReading(_reading({'N': 5}));
    await monitor.onReading(_reading({'N': 5}));
    expect(await monitor.onReading(_reading({'N': 5})), hasLength(1));
  });

  // ── 5. Last status and last-notified time survive a restart ─────────────
  test('band and last-notified time persist across a restart', () async {
    final clock = _Clock();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final first = await _boot(clock, prefs: prefs);
    await first.onReading(_reading());
    await first.onReading(_reading({'N': 15}));
    await first.onReading(_reading({'N': 15}));
    expect(await first.onReading(_reading({'N': 15})), hasLength(1));
    await first.flush();

    expect(first.statusOf('N'), AlertStatus.warning);
    final raw = prefs.getString('alert_state_v1')!;
    expect(raw, contains('"band":"warning"'));
    expect(raw, contains('"notifiedAt"'));

    // Restart 10 minutes later: the band is still abnormal (so one reading is
    // dwell-satisfied), but the cooldown stamp is still live.
    clock.advance(const Duration(minutes: 10));
    final second = await _boot(clock, prefs: prefs);
    expect(second.statusOf('N'), AlertStatus.warning);
    expect(await second.onReading(_reading({'N': 15})), isEmpty);

    // Past the hour the persisted stamp no longer blocks the refresh.
    clock.advance(const Duration(minutes: 51));
    expect(await second.onReading(_reading({'N': 15})), hasLength(1));
  });

  // ── 6. Soil temperature is not a monitored parameter ────────────────────
  test('soil temperature is not thresholded (only air temperature is)', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);

    expect(sensorValueFor(_reading(), 'soil_temp').isNaN, isTrue);
    expect(sensorValueFor(_reading(), 'soil_temperature').isNaN, isTrue);
    expect(
      defaultAlertRules.map((r) => r.key),
      isNot(contains('soil_temp')),
    );

    // A freezing soil probe reading is carried in SensorData but no rule
    // reads it, so it can neither alert nor pollute another parameter.
    final coldSoil = SensorData(
      airHumidity: 60,
      airTemp: 25,
      ec: 1,
      k: 100,
      n: 70,
      p: 35,
      rainPercent: 0,
      soilHumidity: 55,
      soilMoisturePercent: 55,
      soilTemp: 2,
      pH: 6.75,
    );
    await monitor.onReading(coldSoil);
    expect(await monitor.onReading(coldSoil), isEmpty);
  });
}
