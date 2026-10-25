// Verifies the save-on-show path: exactly one history record per notification
// actually shown, and nothing recorded for alerts the monitor suppressed.
//
// The flutter_local_notifications platform channel is mocked, so no real
// notification is ever posted.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/services/notification_history_service.dart';
import 'package:smart_crop/services/notification_service.dart';

const _channel = MethodChannel('dexterous.com/flutter/local_notifications');

final _shown = <MethodCall>[];
final _history = NotificationHistoryService.instance;

SensorData reading({
  double n = 119,
  double p = 61,
  double k = 45,
  double ph = 6.8,
  double airTemp = 17,
  double airHumidity = 60,
  double soilMoisture = 36,
}) => SensorData(
  airHumidity: airHumidity,
  airTemp: airTemp,
  ec: 0,
  k: k,
  n: n,
  p: p,
  rainPercent: 0,
  soilHumidity: soilMoisture,
  soilMoisturePercent: soilMoisture,
  soilTemp: 0,
  pH: ph,
);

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

/// The production pipeline: the monitor evaluates and posts; crop identity
/// comes from setRules via the monitor's own state.
Future<void> run(AlertMonitorService m, SensorData d) => m.onReading(d);

int get _shownCount => _shown.where((c) => c.method == 'show').length;

Future<List<dynamic>> stored() async =>
    jsonDecode(
          (await SharedPreferences.getInstance()).getString(
                NotificationHistoryService.storageKey,
              ) ??
              '[]',
        )
        as List<dynamic>;

Future<AlertMonitorService> wheatMonitor() async => AlertMonitorService(
  rules: wheatRules(),
  crop: 'wheat',
  // The freshness gate runs on the stream path; production carries a
  // fresh ESP32 LastUpdate stamp, so the pipeline tests inject one too
  // (the replay test in alert_freshness_test covers the no-stamp case).
  lastUpdateAge: () async => Duration.zero,
);

/// Injectable clock advancing on demand, mirroring what actually ran.
class FakeClock {
  DateTime t = DateTime(2026);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // No native registrant under `flutter test`, and defaultTargetPlatform
    // follows the host OS, so both must be forced for the Android path.
    FlutterLocalNotificationsPlatform.instance =
        AndroidFlutterLocalNotificationsPlugin();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDownAll(() => debugDefaultTargetPlatformOverride = null);

  setUp(() async {
    _shown.clear();
    SharedPreferences.setMockInitialValues({});
    _history.resetUnreadForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
          _shown.add(call);
          if (call.method == 'initialize') return true;
          if (call.method == 'requestNotificationsPermission') return true;
          return null;
        });
    NotificationService.instance.enabled = true;
    NotificationService.instance.resetForTest();

    // The limiter's spacing is simulated, not waited out: the scheduler
    // advances the fake clock and completes immediately.
    final fake = FakeClock();
    NotificationService.instance.clock = () => fake.t;
    NotificationService.instance.scheduleImpl = (duration, callback) {
      fake.t = fake.t.add(duration);
      callback();
    };
    addTearDown(() {
      final svc = NotificationService.instance;
      svc.clock = () => DateTime.now();
      svc.scheduleImpl = NotificationService.defaultSchedule;
      svc.resetForTest();
    });

    await NotificationService.instance.init();
    // Drain any op the previous test left queued, in the real zone.
    await _history.clearAll();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  test('one shown notification produces exactly one record', () async {
    final m = await wheatMonitor();
    await run(m, reading());
    expect(_shownCount, 0, reason: 'healthy baseline, silent');
    expect(await stored(), isEmpty);

    // The monitor requires 3 consecutive abnormal readings (dwell).
    await run(m, reading(n: 90));
    expect(_shownCount, 0, reason: 'dwell 1 of 3');

    await run(m, reading(n: 90));
    await run(m, reading(n: 90));
    expect(_shownCount, 1, reason: 'dwell satisfied: one tray notification');
    final shown = _shown.where((c) => c.method == 'show').single;
    expect(
      shown.arguments['body'],
      'Wheat: Nitrogen is low (90 kg/ha). Acceptable range: 107-131 kg/ha.',
    );
    final saved = await stored();
    expect(saved.length, 1, reason: 'one history record');
    expect((saved.single as Map)['parameter'], 'N');
    expect((saved.single as Map)['direction'], 'low');
    expect((saved.single as Map)['crop'], 'Wheat');
  });

  test('a batch of two produces two records and two notifications', () async {
    final m = await wheatMonitor();
    await run(m, reading());
    // N low and soil moisture high in the same reading, three times over.
    await run(m, reading(n: 90, soilMoisture: 80));
    await run(m, reading(n: 90, soilMoisture: 80));
    await run(m, reading(n: 90, soilMoisture: 80));

    expect(_shownCount, 2);
    final saved = await stored();
    expect(saved.length, 2);
    final dirs = saved.map((e) => (e as Map)['direction']).toSet();
    expect(dirs, {'low', 'high'});
  });

  test('a same-band repeat is neither shown nor saved', () async {
    final m = await wheatMonitor();
    await run(m, reading());
    await run(m, reading(n: 90));
    await run(m, reading(n: 90));
    await run(m, reading(n: 90));
    expect(_shownCount, 1);
    final after = (await stored()).length;

    // Still low afterwards, many times over: dwell is satisfied but the
    // 60-minute cooldown keeps everything quiet.
    for (var i = 0; i < 30; i++) {
      await run(m, reading(n: 88 + i * 0.1));
    }
    expect(_shownCount, 1, reason: 'no further tray notifications');
    expect(
      (await stored()).length,
      after,
      reason: 'no further history records',
    );
  });

  test('an all-zero reading is never shown or saved', () async {
    final m = await wheatMonitor();
    const zero = SensorData(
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
    for (var i = 0; i < 10; i++) {
      await run(m, zero);
    }
    expect(_shownCount, 0, reason: 'reset sensor must not alert');
    expect(await stored(), isEmpty);
  });

  test(
    'a partly-zero probe alerts nothing but healthy probes still run',
    () async {
      final m = await wheatMonitor();
      await run(m, reading());
      // Only N dead: N must be skipped, moisture still observed (dwell).
      await run(m, reading(n: 0, soilMoisture: 80));
      await run(m, reading(n: 0, soilMoisture: 80));
      await run(m, reading(n: 0, soilMoisture: 80));

      final saved = await stored();
      expect(saved, hasLength(1));
      expect(
        (saved.single as Map)['parameter'],
        'soil_moisture',
        reason: 'the dead probe is never the subject of an alert',
      );
    },
  );

  test(
    'a recovery is saved with direction recovered and never posted',
    () async {
      final m = await wheatMonitor();
      await run(m, reading()); // baseline
      await run(m, reading(n: 90));
      await run(m, reading(n: 90));
      await run(m, reading(n: 90)); // warning fires - a real tray post
      expect(_shownCount, 1);

      // 118 is back inside 107-131 but past the hysteresis line (113+); a
      // recovery needs three settled readings and is history-only.
      expect(
        await m.onReading(reading(n: 118)),
        isEmpty,
        reason: 'recovery run 1',
      );
      expect(
        await m.onReading(reading(n: 118)),
        isEmpty,
        reason: 'recovery run 2',
      );
      expect(
        await m.onReading(reading(n: 118)),
        hasLength(1),
        reason: 'recovery run 3 confirms and delivers (history-only)',
      );

      // No tray post may exist for the recovery.
      expect(_shownCount, 1);
      final saved = await stored();
      expect(saved, hasLength(2), reason: 'the alert and then the recovery');
      final rec = saved.first as Map;
      expect(rec['direction'], 'recovered');
      expect(rec['severity'], 'normal');
      expect(rec['crop'], 'Wheat');
      expect(rec['title'], contains('Wheat'));
    },
  );

  test('a disabled service neither shows nor saves', () async {
    final svc = NotificationService.instance;
    svc.enabled = false;
    addTearDown(() => svc.enabled = true);

    final m = await wheatMonitor();
    await run(m, reading());
    await run(m, reading(n: 90));
    await run(m, reading(n: 90));
    await run(m, reading(n: 90));

    expect(_shownCount, 0);
    expect(await stored(), isEmpty);
  });

  group('stream pipeline (the path main.dart starts once)', () {
    late StreamController<SensorData> controller;

    setUp(() => controller = StreamController<SensorData>());

    tearDown(() async {
      if (!controller.isClosed) await controller.close();
    });

    Future<AlertMonitorService> startPipeline() async {
      final m = await wheatMonitor();
      await m.start(sensorStream: controller.stream);
      return m;
    }

    test(
      'mirrors every emission for the UI and evaluates distinct ones',
      () async {
        final m = await startPipeline();

        // Healthy baseline consumes the first-evaluation exception.
        controller.add(reading());
        await pumpEventQueue();
        await m.evaluatePending();

        controller.add(reading(n: 90));
        await pumpEventQueue();
        expect(m.sensorData.value?.n, 90, reason: 'UI mirror is live');

        // Identical snapshot republished: newest pending sample is the same,
        // so the evaluator has nothing new to say.
        controller.add(reading(n: 90));
        await pumpEventQueue();
        expect(m.sensorData.value?.n, 90);
        await m.evaluatePending();
        controller.add(reading(n: 91));
        await pumpEventQueue();
        await m.evaluatePending();

        expect(_shownCount, 0, reason: 'dwell 2 of 3');
      },
    );

    test('fires once after three distinct abnormal evaluations', () async {
      final m = await startPipeline();

      controller.add(reading()); // baseline consumes the bypass
      await pumpEventQueue();
      await m.evaluatePending();

      controller.add(reading(n: 90));
      await pumpEventQueue();
      await m.evaluatePending();

      controller.add(reading(n: 91));
      await pumpEventQueue();
      await m.evaluatePending();

      controller.add(reading(n: 92));
      await pumpEventQueue();
      await m.evaluatePending();
      expect(
        _shownCount,
        1,
        reason: 'dwell satisfied: exactly one tray notification',
      );
      await pumpEventQueue();
      expect((await stored()), hasLength(1));

      // Subsequent distinct-but-still-low samples fall under the cooldown.
      controller.add(reading(n: 93));
      await pumpEventQueue();
      await m.evaluatePending();
      expect(_shownCount, 1, reason: 'cooldown holds');
    });

    test('stops without evaluated side effects after stop()', () async {
      final m = await startPipeline();

      controller.add(reading()); // baseline, so a later bypass cannot fire
      await pumpEventQueue();
      await m.evaluatePending();

      m.stop();

      controller.add(reading(n: 90));
      await pumpEventQueue();
      expect(
        m.sensorData.value?.n,
        119,
        reason: 'detached: the notifier no longer moves',
      );
      await m.evaluatePending();
      expect(_shownCount, 0);
    });
  });

  group('global limiter and ids', () {
    test(
      'ids are stable per (crop, parameter) and never collide across fields',
      () {
        expect(
          NotificationService.idFor('wheat', 'N'),
          NotificationService.idFor('wheat', 'N'),
        );
        expect(
          NotificationService.idFor('wheat', 'N'),
          isNot(NotificationService.idFor('rice', 'N')),
          reason: 'a same-field replacement must not eat another crop',
        );
        expect(
          NotificationService.idFor('wheat', 'N'),
          isNot(NotificationService.idFor('wheat', 'soil_moisture')),
        );
      },
    );

    test('a burst is spread at least 3 s apart and none are lost', () async {
      final batch = [
        for (var i = 0; i < 10; i++)
          AlertEvent(
            rule: AlertRule(
              key: 'p$i',
              label: 'Param $i',
              unit: '',
              min: 50,
              max: 100,
              buffer: 5,
              read: (d) => d.n,
            ),
            value: 10,
            status: AlertStatus.critical,
            previous: AlertStatus.normal,
            at: DateTime(2026, 1, 1),
          ),
      ];

      for (var i = 0; i < batch.length; i++) {
        await NotificationService.instance.showAlert(batch[i], crop: 'crop$i');
      }

      expect(_shownCount, 10, reason: 'queued, not dropped');
      // Delivery gating now also consults the channel at run time, so the
      // recorded calls include non-show traffic; assert ids on shows only.
      final shows = _shown.where((c) => c.method == 'show');
      final ids = shows.map((c) => c.arguments['id'] as int).toList();
      expect(
        ids.toSet(),
        hasLength(10),
        reason: 'one distinct id per (crop, parameter)',
      );

      // Simulated (never waited-out) spacing between posts.
      final times = NotificationService.instance.postedTimes.values.toList()
        ..sort();
      expect(times, hasLength(10));
      for (var i = 1; i < times.length; i++) {
        expect(
          times[i].difference(times[i - 1]),
          greaterThanOrEqualTo(NotificationService.globalLimiterInterval),
          reason: 'post ${i + 1}/10 must respect the global spacing',
        );
      }
      expect(
        (await stored()),
        hasLength(10),
        reason: 'the history records everything actually shown',
      );
    });
  });
}
