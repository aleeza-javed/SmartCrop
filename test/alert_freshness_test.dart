// The freshness barrier: the monitor must react to a stale stored
// snapshot exactly like to a sensor that stopped publishing - no band
// writes, no dwell counting, no cooldown churn, no alert - and the
// liveness notifier must expose the state the dashboard banner shows.
//
// Freshness source is the root /LastUpdate age, injected per test; the
// threshold is the production 2-minute window.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';

import 'notification_harness.dart';

// 40-70 % with buffer 10: 55 is comfortably normal, 35 a warning, 10 far
// past any hysteresis margin (critical-low on the first verified sample).
const _moistureCfg = {
  'min': 40.0,
  'max': 70.0,
  'buffer': 10.0,
  'unit': '%',
  'label': 'Soil moisture',
};

class _Clock {
  DateTime _t = DateTime(2026);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

SensorData _reading({double soilMoisture = 55}) => SensorData(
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<SensorData> controller;
  late AlertMonitorService monitor;
  late _Clock clock;
  Duration? age;

  setUp(() {
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = true;
    SharedPreferences.setMockInitialValues({});
    return initNotificationHarness();
  });

  Future<void> boot(Duration initialAge, {Duration? initialClock}) async {
    age = initialAge;
    clock = _Clock();
    if (initialClock != null) clock.advance(initialClock);
    controller = StreamController<SensorData>();
    monitor = AlertMonitorService(
      rules: [AlertRule.fromThreshold('soil_moisture', _moistureCfg)],
      crop: 'wheat',
      now: clock.call,
      lastUpdateAge: () async => age,
    );
    await monitor.ready;
    await monitor.start(sensorStream: controller.stream);
  }

  Future<void> emits(SensorData data) async {
    controller.add(data);
    await pumpEventQueue();
    await monitor.evaluatePending();
    await pumpEventQueue();
  }

  tearDown(() {
    monitor.stop();
    if (!controller.isClosed) controller.close();
  });

  group('LastUpdate stamp present', () {
    test(
      '(a) stale start: nothing evaluates and the banner says offline',
      () async {
        await boot(const Duration(minutes: 30));

        await emits(_reading(soilMoisture: 10));

        expect(shownCount, 0, reason: 'stale data must not alert');
        expect(
          monitor.liveness.value.mode,
          MonitorLiveness.offline,
          reason: 'dashboard banner source',
        );
        expect(monitor.liveness.value.minutesAgo, 30);

        // No state changes: even a still-stale distinct value is rejected
        // before the state machine runs.
        await emits(_reading(soilMoisture: 70));
        await emits(_reading(soilMoisture: 36));
        expect(shownCount, 0);
        // The mirror still sees the payload, but the signature counter was
        // never advanced, so when a fresh stamp arrives the very next
        // snapshot starts clean rather than being swallowed as a duplicate.
        expect(monitor.sensorData.value?.soilMoisturePercent, 36);
      },
    );

    test('(a2) a future stamp is clock skew: clamped to fresh', () async {
      await boot(const Duration(minutes: -5));
      await emits(_reading(soilMoisture: 10));
      expect(
        monitor.liveness.value.isLive,
        isTrue,
        reason: 'SensorService clamps future stamps to 0 before the gate',
      );
      // Changed with the saved-readings work: the live state carries no
      // age - the age label only appears while the feed is not live.
      expect(monitor.liveness.value.minutesAgo, isNull);
      expect(shownCount, 1, reason: 'first-eval critical bypass fires');
    });

    test('(b) fresh stamp: alerts exactly as before', () async {
      await boot(Duration.zero);

      await emits(_reading());
      await emits(_reading(soilMoisture: 35));
      await emits(_reading(soilMoisture: 36));
      await emits(_reading(soilMoisture: 37));
      expect(shownCount, 1, reason: 'fresh feed alerts normally');
      expect(monitor.liveness.value.isLive, isTrue);
    });

    test('(d) stale mid-session pauses, fresh feed resumes with state '
        'intact', () async {
      await boot(Duration.zero);
      await emits(_reading());
      await emits(_reading(soilMoisture: 35));
      await emits(_reading(soilMoisture: 36));
      await emits(_reading(soilMoisture: 37));
      expect(shownCount, 1);

      // The node stops publishing: everything until an hour after the
      // delivered alert stays quiet.
      age = const Duration(minutes: 40);
      await emits(_reading(soilMoisture: 10));
      await emits(_reading(soilMoisture: 10));
      expect(shownCount, 1);
      expect(monitor.liveness.value.mode, MonitorLiveness.offline);
      expect(monitor.liveness.value.minutesAgo, 40);

      // Publishing resumes - and because the pause never touched the
      // bands, dwell or cooldowns, the delivered condition is still
      // inside its cooldown: evaluation runs without re-alerting.
      age = Duration.zero;
      await emits(_reading(soilMoisture: 10));
      expect(shownCount, 1, reason: 'cooldown intact across the pause');
      expect(monitor.liveness.value.isLive, isTrue);

      // An hour later the still-held condition re-alerts exactly once.
      clock.advance(const Duration(minutes: 61));
      final resumed = await monitor.onReading(_reading(soilMoisture: 10));
      expect(resumed, hasLength(1), reason: 'condition never reset');
      expect(shownCount, 2);
    });
  });

  group('LastUpdate stamp absent (older firmware)', () {
    test(
      '(c) replayed first snapshot stays silent until a distinct one',
      () async {
        await boot(Duration.zero);
        age = null;

        // A critical value on the first possible replay must not alert.
        await emits(_reading(soilMoisture: 10));
        expect(shownCount, 0);
        expect(
          monitor.liveness.value.mode,
          MonitorLiveness.unverified,
          reason: 'banner shows waiting-for-live-data',
        );

        // The same stored values republished: still unverified, still
        // silent.
        await emits(_reading(soilMoisture: 10));
        expect(shownCount, 0);
        expect(monitor.liveness.value.mode, MonitorLiveness.unverified);

        // A distinct snapshot proves the feed is live: the first-eval
        // critical bypass applies to the first *verified* snapshot.
        await emits(_reading(soilMoisture: 8));
        expect(shownCount, 1);
        expect(monitor.liveness.value.isLive, isTrue);

        // After the proof, no-stamp snapshots evaluate normally - the next
        // low value falls under the delivered cooldown.
        await emits(_reading(soilMoisture: 9));
        expect(shownCount, 1, reason: 'cooldown holds post-verification');
      },
    );

    test('(c2) a replayed healthy baseline does not disarm the state '
        'machine for later values', () async {
      await boot(Duration.zero);
      age = null;

      await emits(_reading(soilMoisture: 55)); // replayed normal sample
      expect(shownCount, 0);
      expect(monitor.liveness.value.mode, MonitorLiveness.unverified);

      // Distinct -> verified; the critical bypass opens the gate - also
      // THE FIRST verified sample may alert on critical values.
      await emits(_reading(soilMoisture: 10));
      expect(shownCount, 1);
    });

    test('(c3) when the stamp reappears, a replayed critical value is '
        'trusted and alerts', () async {
      await boot(Duration.zero);
      age = null;

      await emits(_reading(soilMoisture: 10)); // unverified replay
      expect(shownCount, 0);

      // Firmware upgrade mid-flight: the stamp comes back fresh and the
      // very same values are now a live publish.
      age = Duration.zero;
      await emits(_reading(soilMoisture: 10));
      expect(shownCount, 1, reason: 'critical on first verified sample');
      expect(monitor.liveness.value.isLive, isTrue);
    });
  });

  test(
    '(f) silent feed: polling LastUpdate pauses without a new snapshot',
    () async {
      await boot(Duration.zero);
      await emits(_reading());
      expect(monitor.liveness.value.isLive, isTrue);

      // The device stops publishing: no new stream event arrives, but the
      // LastUpdate stamp grows old. The periodic check must surface it.
      age = const Duration(minutes: 12);
      await monitor.checkLiveness();

      expect(monitor.liveness.value.mode, MonitorLiveness.offline);
      expect(monitor.liveness.value.minutesAgo, 12);
      expect(shownCount, 0);

      // Publishing resumes; the next poll clears the pause.
      age = Duration.zero;
      await monitor.checkLiveness();
      expect(monitor.liveness.value.isLive, isTrue);
    },
  );

  test('(e) resetAlertState cannot make a stale snapshot alertable', () async {
    await boot(Duration.zero);
    await emits(_reading());
    await emits(_reading(soilMoisture: 35));
    await emits(_reading(soilMoisture: 36));
    await emits(_reading(soilMoisture: 37));
    expect(shownCount, 1);

    await monitor.resetAlertState();

    // The stored value is still stale: the pause outlives the reset.
    age = const Duration(minutes: 10);
    await emits(_reading(soilMoisture: 55));
    expect(shownCount, 1);
    expect(monitor.liveness.value.mode, MonitorLiveness.offline);

    // When fresh data returns, the dwell rebuilds from scratch and the
    // (long expired) cooldown lets the condition alert again.
    age = Duration.zero;
    clock.advance(const Duration(minutes: 61));
    await emits(_reading(soilMoisture: 36));
    await emits(_reading(soilMoisture: 37));
    await emits(_reading(soilMoisture: 38));
    expect(shownCount, 2, reason: 'fresh feed re-alerts after the reset');
  });
}
