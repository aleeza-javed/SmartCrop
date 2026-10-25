// Saved-readings mode ("Use saved readings when the sensor is offline"):
// when OFF the stale feed stays paused, when ON the stored snapshot is
// evaluated exactly like a live publish - with the saved mark on the
// events - and the mode can flip at runtime without a restart. The
// persisted setting itself is covered by the service test at the bottom.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_history_service.dart';
import 'package:smart_crop/services/saved_readings_service.dart';

import 'notification_harness.dart';

// 40-70 % with buffer 10: 55 normal, 35 a warning, 10 critical-low,
// mirroring the freshness tests.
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
  late ValueNotifier<bool> savedMode;
  Duration? age;

  setUp(() {
    installNotificationHarnessWithTearDown();
    notificationsEnabledForTest = true;
    SharedPreferences.setMockInitialValues({});
    savedMode = ValueNotifier(false);
    return initNotificationHarness();
  });

  Future<void> boot(Duration initialAge) async {
    age = initialAge;
    clock = _Clock();
    controller = StreamController<SensorData>();
    monitor = AlertMonitorService(
      rules: [AlertRule.fromThreshold('soil_moisture', _moistureCfg)],
      crop: 'wheat',
      now: clock.call,
      lastUpdateAge: () async => age,
      savedMode: savedMode,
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

  group('mode off (default)', () {
    test('(a) stale feed stays paused and the state knows why', () async {
      await boot(const Duration(minutes: 30));

      await emits(_reading(soilMoisture: 10));
      await emits(_reading(soilMoisture: 36));

      expect(shownCount, 0);
      expect(monitor.liveness.value.mode, MonitorLiveness.offline);
      expect(monitor.liveness.value.minutesAgo, 30);
    });

    test('(a2) the persisted setting defaults to OFF everywhere', () {
      expect(SavedReadingsService.instance.enabled.value, isFalse);
      expect(savedMode.value, isFalse);
    });
  });

  group('mode on', () {
    test('(b1) stale snapshot is evaluated like a live publish', () async {
      await boot(const Duration(minutes: 30));
      savedMode.value = true;
      await pumpEventQueue();

      // Dwell builds over three stored readings, then the saved alert
      // fires on the third - delivery, cooldowns and history all run.
      await emits(_reading());
      await emits(_reading(soilMoisture: 35));
      await emits(_reading(soilMoisture: 36));
      await emits(_reading(soilMoisture: 37));

      expect(shownCount, 1);
      expect(monitor.liveness.value.isSaved, isTrue);
      expect(
        monitor.liveness.value.minutesAgo,
        30,
        reason: 'the chip gets its age from the stamp',
      );
    });

    test('(b2) saved alert carries the "Saved data ·" title and a '
        'saved=true history row', () async {
      await boot(const Duration(minutes: 30));
      savedMode.value = true;
      await pumpEventQueue();

      await emits(_reading());
      await emits(_reading(soilMoisture: 35));
      await emits(_reading(soilMoisture: 36));
      await emits(_reading(soilMoisture: 37));
      expect(shownCount, 1);

      final posts = shownCalls
          .where((c) => c.method == 'show')
          .map((c) => c.arguments['title'] as String?)
          .whereType<String>()
          .toList(growable: false);
      expect(posts, hasLength(1));
      expect(
        posts.single,
        startsWith('Saved data · '),
        reason: 'tray title marks stored-data alerts',
      );
      expect(posts.single, contains('Soil moisture'));

      final rows =
          jsonDecode(
                (await SharedPreferences.getInstance()).getString(
                      NotificationHistoryService.storageKey,
                    ) ??
                    '[]',
              )
              as List<dynamic>;
      expect(rows, hasLength(1));
      expect(
        rows.single['saved'],
        isTrue,
        reason: 'the marker survives restarts via the history store',
      );
    });

    test(
      '(c) flipping OFF re-applies the gate and keeps cooldown stamps',
      () async {
        await boot(Duration.zero);
        savedMode.value = true;

        await emits(_reading());
        await emits(_reading(soilMoisture: 35));
        await emits(_reading(soilMoisture: 36));
        await emits(_reading(soilMoisture: 37));
        expect(shownCount, 1, reason: 'saved-mode alert delivered');

        // Mode flips back to OFF mid-session: the next stored snapshot is
        // gate-rejected again and liveness returns to the offline state.
        savedMode.value = false;
        await pumpEventQueue();
        age = const Duration(minutes: 45);
        await emits(_reading(soilMoisture: 10));
        expect(shownCount, 1);
        expect(monitor.liveness.value.mode, MonitorLiveness.offline);

        // The saved alert's cooldown stamp survived the whole detour: an
        // hour later (with a live-looking feed) the condition may re-alert,
        // exactly once.
        savedMode.value = true;
        await pumpEventQueue();
        clock.advance(const Duration(minutes: 61));
        final resumed = await monitor.onReading(_reading(soilMoisture: 10));
        expect(resumed, hasLength(1), reason: 'one hour after the saved alert');
        expect(shownCount, 2);
      },
    );

    test(
      '(c2) flipping ON re-evaluates the stored snapshot right away',
      () async {
        await boot(const Duration(minutes: 20));
        await emits(_reading(soilMoisture: 10)); // gate-rejected
        expect(shownCount, 0);

        // No restart: the flip re-derives the liveness and runs the stored
        // sample through the machine - the first normal sample plus the
        // next two build the dwell.
        savedMode.value = true;
        await pumpEventQueue();
        expect(
          monitor.liveness.value.isSaved,
          isTrue,
          reason: 'banner flips to the saved chip immediately',
        );

        await emits(_reading(soilMoisture: 36));
        await emits(_reading(soilMoisture: 37));
        expect(shownCount, 1, reason: '10 (dwell 1), 36, 37 -> gate opens');
      },
    );
  });

  test('(d) the persisted setting survives a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final service = SavedReadingsService.instance;
    await service.load();
    expect(service.enabled.value, isFalse, reason: 'default OFF');

    await service.set(true);
    // "Restart": the same SharedPreferences store re-read by load().
    service.enabled.value = false;
    await service.load();

    expect(
      service.enabled.value,
      isTrue,
      reason: 'release-real SharedPreferences keeps the toggle',
    );
  });
}
