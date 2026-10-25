// The fluctuation audit, made permanent (S1-S7):
//
// One dead, flapping or noisy sensor must not turn the tray into a
// siren. Every scenario runs the real pipeline (rules -> dwell ->
// cooldown -> NotificationService) on injected 5-second readings and
// asserts the post-fix outcomes; the numbers these scenarios produced
// before the fixes are in the audit report:
//
//   S1 N jitter +/-1 ppm around the band minimum ..... 5 alerts, 2 per hour
//   S2 hover between out-of-range and held-in-range ... 3 alerts (1/h)
//   S3 low/high flapping ............................. 6 alerts, 2 per hour
//   S4 noise beyond hysteresis, all parameters, 3 h .. 51 rows (~17/h)
//   S5 sub-hysteresis oscillation .................... 5 alerts, 2 per hour
//   S6 threshold table flip every 3 minutes .......... 90 alerts (10/h)
//   S7 S2 plus restarts every 20 minutes ............. 3 alerts (acceptable)
//
// Post-fix expectations, built from the fixed mechanisms: one alarm
// cooldown per (crop, parameter) shared by both directions, gate-side
// wording, band changes that keep cooldown stamps, three-settled-reading
// recoveries, and the rule-change stamp preservation.
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/alert_rule.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';

import 'notification_harness.dart';

const _step = Duration(seconds: 5);
const _steps = 3 * 60 * 60 ~/ 5; // 3 h of 5 s readings

/// Real wheat tables from the backend config (`crop_thresholds.py`).
const _wheatCfg = {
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

List<AlertRule> _wheatRules() => [
  for (final e in _wheatCfg.entries) AlertRule.fromThreshold(e.key, e.value),
];

/// The generic (backend-independent) wheat table: N moves to [20, 120],
/// which keeps the S6 generator reads abnormal under both tables.
List<AlertRule> _altNRules(double nMin) => [
  ..._wheatRules().where((r) => r.key != 'N'),
  AlertRule(
    key: 'N',
    label: 'Nitrogen',
    unit: 'kg/ha',
    min: nMin,
    max: 131,
    buffer: 12,
    read: (d) => d.n,
  ),
];

class _Clock {
  DateTime _t = DateTime(2026);
  DateTime call() => _t;
  void advance(Duration d) => _t = _t.add(d);
}

class _State {
  int alerts = 0;
  int recoveries = 0;
  final Map<String, int> alertsPerParam = {};
  final List<int> showIds = [];
  final List<String> bodies = [];

  /// Cursor into [shownCalls]: the harness list only grows, so every
  /// tally step consumes just the new tail instead of re-counting.
  int seenShows = 0;

  int get shows => showIds.length;
}

/// Healthy-all-around reading with [overrides] applied.
SensorData _reading(Map<String, double> overrides) {
  double n = 119,
      p = 61,
      k = 45,
      ph = 6.8,
      temp = 17,
      humidity = 60,
      moisture = 36;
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

Future<AlertMonitorService> _boot(_Clock clock) async {
  installNotificationHarnessWithTearDown();
  await initNotificationHarness();
  SharedPreferences.setMockInitialValues({});
  final monitor = AlertMonitorService(
    rules: _wheatRules(),
    crop: 'wheat',
    now: () => clock(),
  );
  await monitor.ready;
  return monitor;
}

/// Records what one delivered batch did.
void _tally(List<AlertEvent> delivered, _State state) {
  for (final e in delivered) {
    if (e.resolvedDirection == 'recovered') {
      state.recoveries++;
    } else {
      state.alerts++;
      state.alertsPerParam[e.rule.key] =
          (state.alertsPerParam[e.rule.key] ?? 0) + 1;
    }
  }
}

void _tallyShows(_State state) {
  for (final c in shownCalls.skip(state.seenShows)) {
    if (c.method == 'show') {
      state.showIds.add(c.arguments['id'] as int);
      state.bodies.add('${c.arguments['title']}|${c.arguments['body']}');
    }
  }
  state.seenShows = shownCalls.length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'S1: N jitter around the band minimum re-alerts at most once an hour',
    () async {
      final clock = _Clock();
      final monitor = await _boot(clock);
      final state = _State();

      // The sensor is dying: readings oscillate between just out of range
      // (106 < 107) and just inside the band (108, which stays on the held
      // low side: the settle line is 113).
      for (var i = 0; i < _steps; i++) {
        clock.advance(_step);
        final value = i.isEven ? 106.0 : 108.0;
        _tally(await monitor.onReading(_reading({'N': value})), state);
      }
      _tallyShows(state);

      // Audit before the fixes: 5 alerts over 3 h (a fresh alert every ~35
      // min in pairs). One cooldown per parameter produces one refresh per
      // hour at most, and every copy must say "low".
      expect(
        state.alerts,
        lessThanOrEqualTo(4),
        reason: 'one refresh per hour for N, not a pair per boundary',
      );
      expect(
        [
          for (final b in state.bodies)
            if (b.contains('Nitrogen')) b,
        ],
        everyElement(contains('is low')),
        reason: 'no oscillation of the wording between low and high',
      );
      expect(state.recoveries, 0, reason: '108 never reaches the settle line');
    },
  );

  test(
    'S2: hovering between out-of-range and held-in-range stays quiet',
    () async {
      final clock = _Clock();
      final monitor = await _boot(clock);
      final state = _State();

      await monitor.onReading(_reading({})); // baseline
      for (var i = 0; i < _steps; i++) {
        clock.advance(_step);
        // Moisture [27, 46], hysteresis margin 5: 24 is out of range, 29 is
        // inside the band but below the 32 settle line.
        final value = i.isEven ? 24.0 : 29.0;
        _tally(
          await monitor.onReading(_reading({'soil_moisture': value})),
          state,
        );
      }
      _tallyShows(state);

      expect(
        state.alerts,
        lessThanOrEqualTo(3),
        reason: 'one refresh per hour for moisture',
      );
      expect(
        state.recoveries,
        0,
        reason: '29 is held but never settles, so nothing may recover',
      );
      expect(
        state.shows,
        lessThanOrEqualTo(3),
        reason: 'the tray saw the same alarm the monitor did',
      );
    },
  );

  test('S3: low/high flapping announces each hour at most once', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);
    final state = _State();

    for (var i = 0; i < _steps; i++) {
      clock.advance(_step);
      final value = i.isEven ? 90.0 : 140.0; // 90 low, 140 high (131+12+1)
      _tally(await monitor.onReading(_reading({'N': value})), state);
    }
    _tallyShows(state);

    // Both directions live in the same shared cooldown: ~1/h, never two
    // announcements about the same instability minutes apart.
    expect(
      state.alerts,
      lessThanOrEqualTo(4),
      reason: 'one announcement per hour for N',
    );
    expect(state.recoveries, 0);
  });

  test(
    'S4: noise beyond hysteresis across all parameters stays bounded',
    () async {
      final clock = _Clock();
      final monitor = await _boot(clock);
      final state = _State();

      final noise = <String, ({double out, double held})>{
        // Scale-neutral noise: `out` is out of range but still a warning
        // (band re-entry, no critical), `held` is inside the band but below
        // the settle line (min + margin), so it keeps the condition without
        // ever settling it.
        for (final e in _wheatCfg.entries)
          e.key: (() {
            final min = (e.value['min'] as num).toDouble();
            final buffer = (e.value['buffer'] as num).toDouble();
            return (out: min - buffer * 0.75, held: min + buffer * 0.45);
          })(),
      };

      await monitor.onReading(_reading({})); // baseline
      for (var i = 0; i < _steps; i++) {
        clock.advance(_step);
        final overrides = {
          for (final e in noise.entries)
            e.key: i.isEven ? e.value.out : e.value.held,
        };
        _tally(await monitor.onReading(_reading(overrides)), state);
      }
      _tallyShows(state);

      // Audit before the fixes: 33 alerts + 18 recoveries (~17 tray rows
      // per hour). Per parameter at most one alarm per hour, and nothing
      // settles, so no recoveries at all.
      for (final e in state.alertsPerParam.entries) {
        expect(
          e.value,
          lessThanOrEqualTo(4),
          reason: '${e.key} re-alerts at most once per hour',
        );
      }
      expect(
        state.alertsPerParam.keys,
        hasLength(7),
        reason: 'every parameter is genuinely violated, all may alarm',
      );
      expect(
        state.recoveries,
        0,
        reason: 'held() never settles, so no recovery is ever confirmed',
      );
      expect(
        state.shows,
        lessThanOrEqualTo(22),
        reason: 'all seven parameters may share ~7 announcements per hour',
      );
    },
  );

  test('S4b: bounce recoveries calm down to one recovery per hour', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);
    final state = _State();

    for (var i = 0; i < _steps; i++) {
      clock.advance(_step);
      // Realistic noise comes in stretches, not alternations: three
      // readings out of range (106 < 107), three settled (119 past the
      // 113 settle line). This is the exact pattern that used to
      // generate alert/recovery pairs per bounce.
      final value = (i % 6) < 3 ? 106.0 : 119.0;
      _tally(await monitor.onReading(_reading({'N': value})), state);
      _tallyShows(state);
    }

    expect(
      state.alerts,
      lessThanOrEqualTo(4),
      reason: 'one alarm per hour for N',
    );
    expect(
      state.recoveries,
      lessThanOrEqualTo(4),
      reason: 'three settled readings rescue recovery, one per hour',
    );
    expect(
      state.shows,
      lessThanOrEqualTo(4),
      reason: 'recoveries are history-only, they do not touch the tray',
    );
  });

  test('S5: sub-hysteresis oscillation never contradicts itself', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);
    final state = _State();

    for (var i = 0; i < _steps; i++) {
      clock.advance(_step);
      // N: 105 (out) vs 109 (border of held low: the gate pins it low).
      final value = i.isEven ? 105.0 : 109.0;
      _tally(await monitor.onReading(_reading({'N': value})), state);
    }
    _tallyShows(state);

    expect(state.alerts, lessThanOrEqualTo(4));
    expect(
      [
        for (final b in state.bodies)
          if (b.contains('Nitrogen')) b,
      ],
      everyElement(contains('is low')),
      reason:
          'a "is high (109)" copy next to "is low (105)" is the bug '
          'compounded twice per hour',
    );
    expect(state.recoveries, 0);
  });

  test('S6: threshold table flips every 3 minutes do not re-fire', () async {
    final clock = _Clock();
    final monitor = await _boot(clock);
    final state = _State();

    // 45 flips at 4-minute cadence: always a real band change for N
    // (107 vs 95), so the state machine rebuilds its band each time - and
    // the cooldown, written by delivery, survives.
    final flips = 3 * 60 ~/ 4;
    for (var i = 0; i < flips; i++) {
      clock.advance(const Duration(minutes: 4));
      await monitor.setRules(
        i.isEven ? _altNRules(95) : _wheatRules(),
        crop: 'wheat',
      );
      _tally(await monitor.onReading(_reading({'N': 90})), state);
      _tallyShows(state);
    }
    // Dwell needs readings between the flips too; a 4-minute gap is 48
    // readings, so run the last window quiet to prove exicity without
    // swap traffic.
    for (var i = 0; i < 60; i++) {
      clock.advance(_step);
      _tally(await monitor.onReading(_reading({'N': 90})), state);
    }
    _tallyShows(state);

    // Audit before the fixes: 90 alerts (10/h). The pre-fix dwell loss
    // re-armed everything on each flip.
    expect(
      state.alerts,
      lessThanOrEqualTo(3),
      reason: 'one alarm per hour for N',
    );
    expect(state.alertsPerParam.keys, everyElement('N'));
  });

  test(
    'S7: restarts during a hover do not re-alert inside the window',
    () async {
      final clock = _Clock();
      final state = _State();
      var monitor = await _boot(clock);

      await monitor.onReading(_reading({})); // baseline
      for (var i = 0; i < _steps; i++) {
        clock.advance(_step);
        final value = i.isEven ? 24.0 : 29.0;
        _tally(
          await monitor.onReading(_reading({'soil_moisture': value})),
          state,
        );
        _tallyShows(state);

        // Every 20 minutes the app restarts: a new monitor over the same
        // storage. Persisted stamp -> bands keep the live cooldown window;
        // no state is wiped here, that is the whole point of the restart.
        if (i % 240 == 0 && i > 0) {
          await monitor.flush();
          monitor = AlertMonitorService(
            rules: _wheatRules(),
            crop: 'wheat',
            now: () => clock(),
          );
          await monitor.ready;
        }
      }

      expect(
        state.alerts,
        lessThanOrEqualTo(3),
        reason: 'restarts may not re-arm a live cooldown',
      );
      expect(state.recoveries, 0);
    },
  );
}
