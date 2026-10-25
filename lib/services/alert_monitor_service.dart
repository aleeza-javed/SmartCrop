import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/alert_rule.dart';
import '../models/sensor_data.dart';
import 'active_crop_service.dart';
import 'notification_service.dart';
import 'sensor_service.dart';

/// How long the same (crop, parameter, direction) condition stays quiet
/// after a notification. A field sitting out of range for a week gets one
/// alert per direction per hour, not one per sensor sample.
const Duration alertCooldown = Duration(minutes: 60);

/// Consecutive abnormal readings required before the first alert fires, so a
/// single glitched sample (or one noisy spike) stays silent.
const int alertDwellReadings = 3;

/// SharedPreferences keys. Versions live in the key names so a future
/// encoding change can drop (rather than misread) old state.
const String _kStateKey = 'alert_state_v1';
const String _kRulesKey = 'alert_rules_v1';

/// Persisted per `$crop|$param|$direction`: which band the condition was in
/// when last seen, when a notification was last posted for it, and the value
/// that accompanied it. The band and value are replicated across the two
/// direction entries by design (they describe one condition, the cooldown is
/// what differs per direction).
class _SideState {
  AlertStatus? band;
  DateTime? lastNotifiedAt;
  double? lastValue;

  bool get hasNotified => lastNotifiedAt != null;

  Map<String, dynamic> toJson() => {
        'band': band?.name,
        'notifiedAt': lastNotifiedAt?.millisecondsSinceEpoch,
        'value': lastValue,
      };

  static _SideState fromJson(Map<dynamic, dynamic> json) {
    final state = _SideState();
    final bandName = '${json['band']}';
    for (final status in AlertStatus.values) {
      if (status.name == bandName) state.band = status;
    }
    final notifiedAt = json['notifiedAt'];
    if (notifiedAt is int) {
      state.lastNotifiedAt = DateTime.fromMillisecondsSinceEpoch(notifiedAt);
    }
    final value = json['value'];
    if (value is num) state.lastValue = value.toDouble();
    return state;
  }
}

/// Long-lived threshold monitor: turns the raw sensor stream into
/// notifications at most once per condition, and remembers that decision
/// across app restarts.
///
/// The piece of state worth persisting per (crop, parameter) is the current
/// severity band; per (crop, parameter, *direction*) it is the time of the
/// last notification for that direction. Together they give:
///
/// * **Cooldown** - 60 minutes between alerts for the same direction, so a
///   stable or hovering out-of-range value cannot spam. Because the band and
///   timestamps are persisted, a process restart does not reset it, and an
///   abnormal condition at launch re-alerts only once the cooldown has
///   elapsed.
/// ** Dwell** - [alertDwellReadings] abnormal readings in a row before the
///   first alert. Single glitched samples do nothing. When the state is
///   restored from storage with a band already abnormal, dwell is considered
///   satisfied: the condition predates this process, so re-alerting follows
///   the cooldown alone.
/// * **Hysteresis** - a recovery is only declared once the value is back
///   inside the range by half the buffer (5% of the range width when the
///   buffer is 0), so a value hovering on the boundary cannot chatter
///   alert/recover pairs.
/// * **Zero guard** - a reading the device does not report (NaN), or reports
///   as 0 (how `SensorData.fromJson` maps an absent field), is skipped
///   without touching any state; a disconnected node must never read as a
///   field deficient in everything at once.
/// * **Rule invalidation** - when the rule table for a crop changes (backend
///   update, crop switch to *different* bands) the state for the affected
///   parameters is dropped; re-picking the same crop, with identical rules,
///   keeps it. There is deliberately no `reset()`.
///
/// One subtlety is allowed to breach the dwell gate: on the very first
/// evaluation after launch, a parameter with *no* stored state that reads
/// [AlertStatus.critical] alerts immediately (subject to cooldown, which for
/// a fresh parameter is empty). A field at 8% soil moisture should be
/// reported as soon as the app opens, not after three samples. The flag
/// applies once per process, so subsequent crop switches are dwell-gated
/// like everything else.
///
/// Tests inject [now], [rules], [crop] and [prefs]; production uses
/// [AlertMonitorService.instance] with `SharedPreferences` behind it. Use
/// [flush] to wait for queued writes before simulating a restart.
class AlertMonitorService {
  /// Production instance. Created lazily on first touch; loads its persisted
  /// state in the background (see [ready]).
  static final AlertMonitorService instance = AlertMonitorService();

  /// Band definitions in force. Swapped for the active crop's backend
  /// thresholds via [setRules].
  List<AlertRule> rules;

  final DateTime Function() _now;
  final SharedPreferences? _injectedPrefs;
  SharedPreferences? _prefs;

  String _crop;

  /// Cooldown state, keyed `$crop|$param|$direction` where direction is
  /// `low`, `high`, or the separate `recovered` timer.
  final Map<String, _SideState> _sides = {};

  /// Current band per `$crop|$param`; drives transitions and hysteresis.
  final Map<String, AlertStatus> _bands = {};

  /// Which side (low/high) the condition started on per `$crop|$param`.
  ///
  /// Needed because a *held* abnormal value (inside the range but not past
  /// the hysteresis line) computes no side of its own; the alert must stay
  /// on the cooldown key the condition originally alerted through.
  final Map<String, String> _directions = {};

  /// Consecutive abnormal readings per `$crop|$param`. In-memory only: a
  /// process restart with a persisted abnormal band resumes as dwell-satisfied.
  final Map<String, int> _dwell = {};

  /// `"$crop|$param"` -> `"min,max,buffer"`, persisted so [setRules] can tell
  /// a genuine rule change from a re-install of the same rules.
  final Map<String, String> _ruleSignatures = {};

  /// True only until the first evaluation with data, enabling the
  /// critical-on-first-reading exception described in the class doc.
  bool _firstEvaluationBypass = true;

  // Persistence plumbing. Writes are queued even before the async
  // load has handed us the prefs instance, and flushed on load completion,
  // so early readings can never lose state.
  bool _statePending = false;
  bool _rulesPending = false;
  Future<bool>? _stateWrite;
  Future<bool>? _rulesWrite;

  /// Completes once persisted state has been decoded into memory. callers
  /// should `await` this (directly or via [onReading]/[setRules]) before
  /// trusting decisions derived from past state.
  late final Future<void> ready;

  AlertMonitorService({
    List<AlertRule>? rules,
    String? crop,
    DateTime Function()? now,
    SharedPreferences? prefs,
  })  : rules = rules ?? defaultAlertRules,
        _crop = crop ?? '',
        _now = now ?? DateTime.now,
        _injectedPrefs = prefs {
    ready = _load();
  }

  Future<void> _load() async {
    try {
      final prefs = _injectedPrefs ?? await SharedPreferences.getInstance();
      _prefs = prefs;
      final rawState = prefs.getString(_kStateKey);
      if (rawState != null) _decodeState(rawState);
      final rawRules = prefs.getString(_kRulesKey);
      if (rawRules != null) _decodeRules(rawRules);
      // Anything mutated before the instance finished loading is now written.
      if (_statePending) _persistState();
      if (_rulesPending) _persistRules();
    } catch (e) {
      // Degraded but runnable: evaluation proceeds with in-memory state.
      debugPrint('AlertMonitorService: loading persisted state failed: $e');
    }
  }

  /// How long the raw sensor stream is allowed to pile up before the newest
  /// sample is evaluated. The ESP32 republishes roughly every 5 seconds and
  /// the publishing rate is beyond our control; the debounce turns the
  /// bursty stream into at most one state-machine run per interval, and
  /// identical snapshots are skipped entirely (see [evaluatePending]).
  static const Duration evaluationDebounce = Duration(seconds: 3);

  /// UI-facing mirror of the last raw reading the stream delivered.
  ///
  /// Screens only watch this (and call [start] once from `main.dart`) - this
  /// service is the single listener that evaluates and records readings, so
  /// a dashboard rebuild can no longer spawn duplicate alert paths.
  final ValueNotifier<SensorData?> sensorData = ValueNotifier(null);

  Timer? _evalTimer;
  StreamSubscription<SensorData>? _subscription;
  SensorService? _sensorService;
  SensorData? _pending;
  String? _lastEvaluatedSignature;

  /// Starts consuming the live sensor stream. Idempotent.
  ///
  /// In production `main.dart` calls this once, unawaited; nothing is
  /// evaluated until the dashboard has mounted and supplied the active
  /// crop's bands via [setRules] (the 3-reading dwell makes that very short
  /// window benign, and a differing rule set invalidates whatever was
  /// judged against the defaults).
  ///
  /// Tests inject [sensorStream] so no Firebase connection is needed.
  Future<void> start({Stream<SensorData>? sensorStream}) async {
    if (_subscription != null) return;
    try {
      _sensorService = SensorService();
    } catch (e) {
      // Without Firebase there is nothing to record or mirror; keep the
      // process usable (e.g. widget tests).
      debugPrint('AlertMonitorService: SensorService unavailable: $e');
    }

    try {
      final crop = await ActiveCropService.getActiveCrop();
      // Seeded early so the (single) write-back path files history under the
      // crop the user last picked, even before the dashboard mounts.
      if (_crop.isEmpty) _crop = crop;
    } catch (e) {
      debugPrint('AlertMonitorService: active crop load failed: $e');
    }

    final stream = sensorStream ?? _sensorService?.sensorDataStream();
    if (stream == null) {
      debugPrint('AlertMonitorService: no sensor stream available');
      return;
    }
    _subscription = stream.listen(
      _ingest,
      onError: (Object e) =>
          debugPrint('AlertMonitorService: sensor stream error: $e'),
    );
  }

  /// Detaches from the sensor stream. Only used by tests.
  void stop() {
    _subscription?.cancel();
    _subscription = null;
    _evalTimer?.cancel();
    _evalTimer = null;
    _pending = null;
  }

  /// Newest sample wins: throttle the stream into one evaluation per
  /// [evaluationDebounce], while the UI mirror stays live.
  void _ingest(SensorData data) {
    sensorData.value = data;
    _pending = data;
    _evalTimer?.cancel();
    _evalTimer = Timer(evaluationDebounce, _flushPending);
  }

  void _flushPending() {
    unawaited(evaluatePending());
  }

  /// Runs the state machine once for the newest pending sample, or nothing
  /// when that sample is byte-identical to the last evaluated one.
  ///
  /// The single write-back to Firebase (via [SensorService.recordReading])
  /// happens here too: exactly one writer, driven by the one listener.
  @visibleForTesting
  Future<void> evaluatePending() async {
    final data = _pending;
    if (data == null) return;
    _pending = null;

    final signature = SensorService.signatureOf(data);
    if (signature == _lastEvaluatedSignature) return;
    _lastEvaluatedSignature = signature;

    try {
      final service = _sensorService;
      if (service != null) {
        await service.recordReading(data, crop: _crop.isEmpty ? 'unknown' : _crop);
      }
    } catch (e) {
      // Recording must never break alerting.
      debugPrint('AlertMonitorService: recording reading failed: $e');
    }
    await onReading(data);
  }

  /// Installs the active crop's rule table.
  ///
  /// State is dropped only for parameters whose [AlertRule.min] /
  /// [AlertRule.max] / [AlertRule.buffer] actually changed for the given
  /// [crop] - the same rules re-installed (same crop re-picked, dashboard
  /// rebuild) leave cooldowns and bands alone, so nothing re-fires. The
  /// previous signature is remembered across restarts, and until one has
  /// been stored for this crop the in-memory rule list is the reference.
  Future<void> setRules(List<AlertRule> next, {String? crop}) async {
    await ready;
    final previousRules = rules; // belongs to the crop currently applied
    final previousCrop = _crop;

    rules = next;
    final appliedCrop = crop ?? _crop;
    _crop = appliedCrop;

    for (final rule in rules) {
      final paramKey = '$appliedCrop|${rule.key}';
      final signature = 'min=${rule.min},max=${rule.max},buffer=${rule.buffer}';
      final stored = _ruleSignatures[paramKey];
      if (stored != null) {
        if (stored != signature) {
          // A real band change: the stored decisions no longer describe the
          // condition being evaluated, so drop them.
          _dropStateFor(paramKey);
          _ruleSignatures[paramKey] = signature;
        }
        continue;
      }
      // No stored signature yet. Same crop still switching tables in-process
      // (e.g. cached thresholds resolving after construction) falls back to
      // comparing with the in-memory rule list; a first-time crop keeps any
      // state it may have restored (it belongs to this crop by definition).
      if (previousCrop == appliedCrop) {
        AlertRule? previousRule;
        for (final r in previousRules) {
          if (r.key == rule.key) {
            previousRule = r;
            break;
          }
        }
        if (previousRule != null &&
            (previousRule.min != rule.min ||
                previousRule.max != rule.max ||
                previousRule.buffer != rule.buffer)) {
          _dropStateFor(paramKey);
        }
      }
      _ruleSignatures[paramKey] = signature;
    }
    _persistRules();
  }

  /// Severity band currently held for [key] under the active crop, or `null`
  /// if the parameter has not been evaluated yet.
  AlertStatus? statusOf(String key) => _bands['$_crop|$key'];

  /// Every parameter currently in an abnormal band, with the value that was
  /// last seen for it.
  List<AlertEvent> get activeIssues {
    final now = _now();
    return [
      for (final rule in rules)
        if (_bands['$_crop|${rule.key}'] case final AlertStatus band?)
          if (band.isAbnormal)
            AlertEvent(
              rule: rule,
              value: _lastSeenFor('$_crop|${rule.key}'),
              status: band,
              previous: band,
              at: now,
            ),
    ];
  }

  /// Classifies [data] against every rule, updating the persisted state, and
  /// returns only the crossings that should become notifications: an alert
  /// that survived dwell + cooldown, or a permitted recovery.
  List<AlertEvent> evaluate(SensorData data) {
    try {
      if (data.isEmpty) return const [];

      final now = _now();
      final events = <AlertEvent>[];

      for (final rule in rules) {
        final value = rule.read(data);
        // NaN: the device does not report this parameter. 0: how an absent
        // field is mapped by SensorData.fromJson, so a partly-silent node
        // must not read as "everything critically deficient". Either way the
        // reading is *absent*, not abnormal - skip without touching state.
        if (value.isNaN || value == 0) continue;

        final paramKey = '$_crop|${rule.key}';
        final previous = _bands[paramKey];
        final hysteresis = rule.buffer > 0
            ? rule.buffer / 2
            : (rule.max - rule.min) * 0.05;

        final rawStatus = rule.classify(value);
        final bool abnormalNow;
        final AlertStatus effective;

        if (previous != null && previous.isAbnormal) {
          // Confirmed recovery needs the value inside the range by the
          // hysteresis margin; merely re-entering [min, max] is not enough.
          final settled =
              value >= rule.min + hysteresis && value <= rule.max - hysteresis;
          if (rawStatus == AlertStatus.normal && settled) {
            abnormalNow = false;
            effective = AlertStatus.normal;
          } else {
            abnormalNow = true;
            // rawStatus == normal here means "inside the range but inside the
            // hysteresis margin": hold the band that is already alerted.
            effective = rawStatus.isAbnormal ? rawStatus : previous;
          }
        } else {
          abnormalNow = rawStatus.isAbnormal;
          effective = rawStatus;
        }

        _writeSides(paramKey, value, effective);
        _bands[paramKey] = effective;

        if (!abnormalNow) {
          final wasAbnormal = previous != null && previous.isAbnormal;
          if (!wasAbnormal) {
            _dwell[paramKey] = 0;
            continue;
          }

          // Recovery is only worth a notification if one was ever sent and
          // the (separate) recovered cooldown allows it. Silent otherwise.
          final low = _side('$paramKey|low');
          final high = _side('$paramKey|high');
          final alerted = low.hasNotified || high.hasNotified;
          _dwell[paramKey] = 0;
          if (!alerted) continue;

          final recovered = _side('$paramKey|recovered');
          if (!_cooldownExpired(recovered, now)) continue;
          recovered.lastNotifiedAt = now;
          events.add(AlertEvent(
            rule: rule,
            value: value,
            status: AlertStatus.normal,
            previous: previous,
            at: now,
          ));
          continue;
        }

        // Abnormal: one more consecutive reading on the dwell counter.
        final dwell = (_dwell[paramKey] ?? 0) + 1;
        _dwell[paramKey] = dwell;

        final direction = _sideFor(paramKey, rule, value, rawStatus);
        final side = _side('$paramKey|$direction');
        final bypassEligible = _firstEvaluationBypass &&
            previous == null &&
            effective == AlertStatus.critical;

        final gateOpen =
            (dwell >= alertDwellReadings || bypassEligible) &&
                _cooldownExpired(side, now);
        if (!gateOpen) continue;

        side.lastNotifiedAt = now;
        events.add(AlertEvent(
          rule: rule,
          value: value,
          status: effective,
          previous: previous,
          at: now,
        ));
      }

      return events;
    } finally {
      if (!data.isEmpty) _firstEvaluationBypass = false;
      _persistState();
    }
  }

  /// Evaluates [data] and posts any resulting events. This is the one entry
  /// point the UI needs: it is safe to call for every sensor emission
  /// however often it arrives - the state machine inside discards repeats.
  Future<void> onReading(SensorData data) async {
    await ready;
    final events = evaluate(data);
    if (events.isEmpty) return;
    await NotificationService.instance.showAll(events, crop: _crop);
  }

  /// Completes once every queued write has landed in storage. Tests use this
  /// before simulating a restart, so the next instance reloads what this one
  /// just decided.
  Future<void> flush() async {
    await ready;
    final state = _stateWrite;
    if (state != null) await state;
    final rules = _rulesWrite;
    if (rules != null) await rules;
  }

  /// Debug-only: drops every alert decision - cooldown timers, held bands,
  /// dwell counters, hysteresis directions, recovery timers, and the
  /// last-evaluated signature - from memory **and** from the persisted
  /// `alert_state_v1` blob, so the next reading is judged as the very first
  /// one (the first-eval critical bypass can therefore fire again).
  ///
  /// Deliberately untouched: login, caches, the persisted rule table
  /// (`alert_rules_v1`, what bands were installed for which crop) and the
  /// notification history. Gated by `kDebugMode` at every call site; not a
  /// repair tool, a measurement-reset tool.
  Future<void> resetAlertState() async {
    await ready;
    _bands.clear();
    _dwell.clear();
    _directions.clear();
    _sides.clear();
    _lastEvaluatedSignature = null;
    // The first-eval critical bypass is armed exactly once per process
    // (evaluate disarms it in its finally). A reset hands that once back:
    // the next reading really is judged as the first one again.
    _firstEvaluationBypass = true;

    final prefs = _prefs;
    if (prefs != null) {
      _statePending = false;
      await prefs.remove(_kStateKey);
    } else {
      // Nothing to remove yet; make sure the earlier persist cannot
      // resurrect the encoded state, and the next load stores empty.
      _statePending = true;
    }
  }

  // ---- internals ----

  _SideState _side(String key) =>
      _sides.putIfAbsent(key, _SideState.new);

  void _writeSides(String paramKey, double value, AlertStatus band) {
    _side('$paramKey|low')
      ..band = band
      ..lastValue = value;
    _side('$paramKey|high')
      ..band = band
      ..lastValue = value;
  }

  double _lastSeenFor(String paramKey) =>
      _side('$paramKey|low').lastValue ??
      _side('$paramKey|high').lastValue ??
      0;

  void _dropStateFor(String paramKey) {
    _bands.remove(paramKey);
    _dwell.remove(paramKey);
    _directions.remove(paramKey);
    _sides.remove('$paramKey|low');
    _sides.remove('$paramKey|high');
    _sides.remove('$paramKey|recovered');
  }

  bool _cooldownExpired(_SideState side, DateTime now) {
    final last = side.lastNotifiedAt;
    if (last == null) return true;
    return now.isAfter(last.add(alertCooldown));
  }

  /// Which notification direction [value] belongs to for a rule already in
  /// an abnormal band. Readings genuinely outside `[min, max]` name their
  /// own side; readings held inside the range only by the hysteresis rule
  /// stay on the side the condition started on.
  String _sideFor(
      String paramKey, AlertRule rule, double value, AlertStatus rawStatus) {
    final String direction;
    if (rawStatus == AlertStatus.normal) {
      // Held abnormal: keep the original side.
      direction = _directions[paramKey] ?? 'low';
    } else {
      direction = value < rule.min ? 'low' : 'high';
    }
    _directions[paramKey] = direction;
    return direction;
  }

  // ---- persistence ----

  String _encodeState() => jsonEncode({
        'bands': {
          for (final e in _bands.entries) e.key: e.value.name,
        },
        'directions': Map<String, String>.from(_directions),
        'sides': {
          for (final e in _sides.entries) e.key: e.value.toJson(),
        },
      });

  void _decodeState(String raw) {
    final root = jsonDecode(raw);
    if (root is! Map) return;
    final bands = root['bands'];
    if (bands is Map) {
      bands.forEach((key, value) {
        for (final status in AlertStatus.values) {
          if (status.name == value) {
            _bands['$key'] = status;
            if (status.isAbnormal) _dwell['$key'] = alertDwellReadings;
            break;
          }
        }
      });
    }
    final directions = root['directions'];
    if (directions is Map) {
      directions.forEach((key, value) {
        if (value is String) _directions['$key'] = value;
      });
    }
    final sides = root['sides'];
    if (sides is Map) {
      sides.forEach((key, value) {
        if (value is Map) _sides['$key'] = _SideState.fromJson(value);
      });
    }
  }

  String _encodeRules() => jsonEncode(_ruleSignatures);

  void _decodeRules(String raw) {
    final root = jsonDecode(raw);
    if (root is! Map) return;
    root.forEach((key, value) {
      if (value is String) _ruleSignatures['$key'] = value;
    });
  }

  void _persistState() {
    final prefs = _prefs;
    if (prefs == null) {
      _statePending = true;
      return;
    }
    _stateWrite = prefs.setString(_kStateKey, _encodeState());
  }

  void _persistRules() {
    final prefs = _prefs;
    if (prefs == null) {
      _rulesPending = true;
      return;
    }
    _rulesWrite = prefs.setString(_kRulesKey, _encodeRules());
  }
}
