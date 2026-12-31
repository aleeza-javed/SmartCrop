import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/alert_rule.dart';
import '../models/sensor_data.dart';
import 'active_crop_service.dart';
import 'saved_readings_service.dart';
import 'notification_service.dart';
import 'sensor_service.dart';

/// How trustworthy the current sensor snapshot is.
enum MonitorLiveness {
  /// Root LastUpdate stamp is fresh (< 2 min) or the feed was proven live
  /// by a changed snapshot; alerts run normally.
  live,

  /// No LastUpdate stamp yet for this process: the snapshot may be a replay
  /// of stored data, so evaluation waits for a distinct sample.
  unverified,

  /// LastUpdate is stale and the saved-readings mode is OFF: snapshots are
  /// stored data, alerts are paused.
  offline,

  /// The user enabled "use saved readings": the stored snapshot is
  /// evaluated like a live publish, with [saved] labels on the alerts and
  /// the age shown on the dashboard.
  saved,
}

/// Value carried by [AlertMonitorService.liveness].
class MonitorLivenessState {
  final MonitorLiveness mode;

  /// Rounded-up age of the LastUpdate stamp in minutes. Known for
  /// [MonitorLiveness.offline] (always) and [MonitorLiveness.saved] (when
  /// the stamp exists); null everywhere else ("age unknown").
  final int? minutesAgo;

  const MonitorLivenessState(this.mode, {this.minutesAgo});

  const MonitorLivenessState.fresh()
    : mode = MonitorLiveness.live,
      minutesAgo = null;

  const MonitorLivenessState.saved({this.minutesAgo})
    : mode = MonitorLiveness.saved;

  bool get isLive => mode == MonitorLiveness.live;

  bool get isSaved => mode == MonitorLiveness.saved;
}

/// Default quiet period for the same (crop, parameter) condition after a
/// notification. A field sitting out of range for a week gets one alert per
/// parameter per cooldown, not one per sensor sample.
///
/// Per-rule overrides live on [AlertRule.cooldown] (backend
/// `cooldown_minutes`); this constant is the fallback for rules that do not
/// set one.
const Duration alertCooldown = defaultAlertCooldown;

/// Consecutive abnormal readings required before the first alert fires, so a
/// single glitched sample (or one noisy spike) stays silent.
const int alertDwellReadings = 3;

/// Consecutive settled readings required to confirm a recovery before its
/// notification is posted. One settled reading inside the margin proves
/// nothing - sub-hysteresis bounces recovered instantly in the audit (S4):
/// nearly half of them produce 2+ contradictory alarms per hour.
const int recoveryRunsReadings = 3;

/// SharedPreferences keys. Versions live in the key names so a future
/// encoding change can drop (rather than misread) old state.
const String _kStateKey = 'alert_state_v1';
const String _kRulesKey = 'alert_rules_v1';

/// Persisted per `$crop|$param|$direction`: which band the condition was in
/// when last seen, when a notification was last *delivered* for it, and the
/// value that accompanied it. The band and value are replicated across the
/// two direction entries by design (they describe one condition, the
/// cooldown is what differs per direction).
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
/// * **Cooldown** - the rule's own quiet period ([AlertRule.cooldown], 60
///   minutes by default) between alerts for the same parameter, so a stable
///   or hovering out-of-range value cannot spam. Because the band and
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
  final ValueListenable<bool>? _injectedSavedMode;
  SharedPreferences? _prefs;

  String _crop;

  /// Cooldown state, keyed `$crop|$param|$direction` where direction is
  /// `low`, `high`, or the separate `recovered` timer.
  final Map<String, _SideState> _sides = {};

  /// Conditions whose event was created but could not be delivered yet
  /// (notifications disabled, plugin failure, process death is borne by the
  /// held band): an in-memory belt so they retry once notifications become
  /// available instead of being lost. Entries are `event` + the `sideKey`
  /// they would stamp on delivery.
  final List<_Pending> _outbox = [];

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

  /// Consecutive settled readings per `$crop|$param` towards a confirmed
  /// recovery ([recoveryRunsReadings]); reset by any out-of-range or
  /// unsettled reading, and irrelevant when no alert has been sent.
  final Map<String, int> _recoveryRuns = {};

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
    Future<Duration?> Function()? lastUpdateAge,
    ValueListenable<bool>? savedMode,
  }) : rules = rules ?? defaultAlertRules,
       _crop = crop ?? '',
       _now = now ?? DateTime.now,
       _injectedPrefs = prefs,
       _lastUpdateAgeFn = lastUpdateAge,
       _injectedSavedMode = savedMode {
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

  /// Live / paused / unverified state of the sensor feed, shown as a small
  /// dashboard banner (see [_freshWindow]).
  final ValueNotifier<MonitorLivenessState> liveness = ValueNotifier(
    const MonitorLivenessState.fresh(),
  );

  /// How old the root `/LastUpdate` stamp may be for a snapshot to still be
  /// considered a live publish rather than a stored replay.
  static const Duration _freshWindow = Duration(minutes: 2);

  /// Injectable LastUpdate-age source (tests); production falls back to the
  /// sensor service's own `lastUpdateAge()`.
  final Future<Duration?> Function()? _lastUpdateAgeFn;

  /// Signature of the first unverified snapshot seen without a LastUpdate
  /// stamp (possible replay); cleared once a distinct snapshot proves the
  /// feed is live.
  String? _replaySignature;

  /// Once true, the feed has been proven live in this process, and later
  /// snapshots without a stamp are evaluated normally.
  bool _liveVerified = false;

  /// True while the snapshot currently being evaluated was admitted by the
  /// saved-readings mode rather than proven live. [AlertEvent]s built
  /// during that evaluation carry `saved`, which prefixes their titles and
  /// flags their history rows.
  bool _snapshotSaved = false;

  /// Wired in [start] (removed in [stop]): flips saved-readings mode at
  /// runtime re-evaluate the stored snapshot without a restart.
  ValueListenable<bool>? _savedModeListen;
  void Function()? _savedModeListener;

  Timer? _evalTimer;
  Timer? _freshnessTimer;
  StreamSubscription<SensorData>? _subscription;
  SensorService? _sensorService;
  SensorData? _pending;

  /// The newest sample seen, kept so [deliverPending] can re-run the gate
  /// for undelivered conditions without a fresh stream emission.
  SensorData? _lastReading;

  /// Whether the current [_lastReading] passed the freshness barrier
  /// (direct [onReading] callers count as live, as before).
  bool _lastReadingVerified = false;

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

    // The saved-readings toggle must be resilient before the stream starts
    // so the first snapshot is judged under the mode the user last chose.
    await SavedReadingsService.instance.load();
    final listenable = _effectiveSavedMode;
    _savedModeListener = _handleSavedModeFlip;
    listenable.addListener(_savedModeListener!);
    _savedModeListen = listenable;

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

    // A silent feed emits nothing, so the freshness barrier never runs
    // again. Poll the LastUpdate stamp so alerts pause and the dashboard
    // banner appears even when the device stops publishing mid-session.
    if (sensorStream == null) {
      _freshnessTimer?.cancel();
      _freshnessTimer = Timer.periodic(
        const Duration(seconds: 30),
        (_) => unawaited(checkLiveness()),
      );
    }
  }

  /// Re-reads the root LastUpdate age when the stream is silent.
  @visibleForTesting
  Future<void> checkLiveness() async {
    if (sensorData.value == null) return;
    final provider = _lastUpdateAgeFn ?? _sensorService?.lastUpdateAge;
    if (provider == null) return;

    Duration? age;
    try {
      age = await provider();
    } catch (e) {
      debugPrint('AlertMonitorService: LastUpdate check failed: $e');
      return;
    }
    if (age == null) return;

    final normalized = age < Duration.zero ? Duration.zero : age;
    if (normalized < _freshWindow) {
      _replaySignature = null;
      _liveVerified = true;
      _setLiveness(const MonitorLivenessState.fresh());
      return;
    }

    final minutesAgo = (normalized.inSeconds / 60).ceil();
    if (_savedReadingsOn) {
      _setLiveness(MonitorLivenessState.saved(minutesAgo: minutesAgo));
    } else {
      _setLiveness(
        MonitorLivenessState(MonitorLiveness.offline, minutesAgo: minutesAgo),
      );
    }
  }

  /// Re-reads the newest snapshot on demand (refresh button / resume).
  ///
  /// A no-op when the feed is unreachable or the snapshot is empty, so a
  /// transient Firebase miss cannot blank the dashboard.
  Future<void> refresh() async {
    final service = _sensorService;
    if (service == null) return;
    try {
      final data = await service.getLatestData();
      if (data.isEmpty) return;
      _ingest(data);
      unawaited(checkLiveness());
    } catch (e) {
      debugPrint('AlertMonitorService: manual refresh failed: $e');
    }
  }

  /// Runtime mode switch (no restart needed). Flipping ON re-derives the
  /// liveness from the current stamp and evaluates the newest stored
  /// snapshot in saved mode; flipping OFF needs no action here - the
  /// freshness gate simply applies again to the next snapshot, and
  /// existing cooldown stamps are kept.
  @visibleForTesting
  Future<List<AlertEvent>> applySavedReadingsMode() async {
    await ready;
    if (!_savedReadingsOn) return const [];
    // Normally the newest evaluated sample; when nothing has been
    // evaluated yet, the newest mirrored sample is the stored data.
    final data = _lastReading ?? sensorData.value;
    if (data == null) return const [];
    final provider = _lastUpdateAgeFn ?? _sensorService?.lastUpdateAge;
    Duration? age;
    if (provider != null) {
      try {
        age = await provider();
      } catch (e) {
        debugPrint('AlertMonitorService: LastUpdate check failed: $e');
      }
    }
    if (age != null) {
      final normalized = age < Duration.zero ? Duration.zero : age;
      if (normalized < _freshWindow) {
        // The feed is live again; saved labels must not stick.
        _replaySignature = null;
        _liveVerified = true;
        _snapshotSaved = false;
        _setLiveness(const MonitorLivenessState.fresh());
        return const [];
      }
      _setLiveness(
        MonitorLivenessState.saved(
          minutesAgo: (normalized.inSeconds / 60).ceil(),
        ),
      );
    } else {
      _setLiveness(const MonitorLivenessState.saved());
    }
    _snapshotSaved = true;
    final events = await onReading(data);
    _snapshotSaved = false;
    return events;
  }

  void _handleSavedModeFlip() {
    unawaited(applySavedReadingsMode());
  }

  /// Detaches from the sensor stream. Only used by tests.
  void stop() {
    _subscription?.cancel();
    _subscription = null;
    _evalTimer?.cancel();
    _evalTimer = null;
    _freshnessTimer?.cancel();
    _freshnessTimer = null;
    _pending = null;
    final listener = _savedModeListener;
    final listenable = _savedModeListen;
    if (listener != null && listenable != null) {
      listenable.removeListener(listener);
    }
    _savedModeListener = null;
    _savedModeListen = null;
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

  /// True when [data] may run through the state machine.
  ///
  /// Freshness source is the root `/LastUpdate` stamp (epoch-ms written by
  /// the ESP32 after each publish): a snapshot whose stamp is older than
  /// [_freshWindow] is presumed a stale stored value, never evaluated, and
  /// pushes [liveness] to [MonitorLiveness.offline] for the dashboard
  /// banner. A missing stamp (older firmware) falls back to replay
  /// detection: the first snapshot after this process subscribed - and
  /// repeats of it - are skipped as possibly-stored values until some
  /// snapshot differs, which proves the feed is live.
  Future<bool> _freshnessBarrier(SensorData data, String signature) async {
    Duration? age;
    final provider = _lastUpdateAgeFn ?? _sensorService?.lastUpdateAge;
    if (provider != null) {
      try {
        age = await provider();
      } catch (e) {
        // Cloud trouble must not pause or fake-age the feed; fall back to
        // replay detection below.
        debugPrint('AlertMonitorService: LastUpdate check failed: $e');
      }
    }
    if (age != null) {
      // Future stamps are clock skew, not stale data: clamp to 0.
      final normalized = age < Duration.zero ? Duration.zero : age;
      if (normalized < _freshWindow) {
        _replaySignature = null;
        _liveVerified = true;
        if (!liveness.value.isLive || liveness.value.minutesAgo != null) {
          liveness.value = const MonitorLivenessState.fresh();
        }
        return true;
      }
      if (_savedReadingsOn) {
        // The user chose to evaluate stored data: treat the snapshot
        // exactly like a live publish - alerts, cooldowns, delivery and
        // history all run - with the saved label attached.
        _snapshotSaved = true;
        _setLiveness(
          MonitorLivenessState.saved(
            minutesAgo: (normalized.inSeconds / 60).ceil(),
          ),
        );
        return true;
      }
      // Stale stamp: pause the whole state machine - bands, dwell,
      // cooldowns and the outbox stay untouched so resuming later starts
      // exactly where the feed stopped.
      _setLiveness(
        MonitorLivenessState(
          MonitorLiveness.offline,
          minutesAgo: (normalized.inSeconds / 60).ceil(),
        ),
      );
      return false;
    }
    if (_savedReadingsOn) {
      // No stamp and saved-readings is on: same deal, the age is unknown.
      _snapshotSaved = true;
      _setLiveness(const MonitorLivenessState.saved());
      return true;
    }
    // No stamp available: trust only what this process has proven live.
    if (_liveVerified) {
      _setLiveness(const MonitorLivenessState.fresh());
      return true;
    }
    if (_replaySignature == null) {
      _replaySignature = signature;
      _setLiveness(const MonitorLivenessState(MonitorLiveness.unverified));
      return false;
    }
    if (signature == _replaySignature) {
      // Same stored values republished (or a repeated manual run before
      // anything changes): still unverified.
      return false;
    }
    _replaySignature = null;
    _liveVerified = true;
    _setLiveness(const MonitorLivenessState.fresh());
    return true;
  }

  /// The saved-readings setting this monitor watches: the injected
  /// listenable (tests) or the shared one (production). Defaults to OFF
  /// while nothing is wired yet.
  ValueListenable<bool> get _effectiveSavedMode =>
      _injectedSavedMode ?? SavedReadingsService.instance.enabled;

  bool get _savedReadingsOn => _effectiveSavedMode.value;

  void _setLiveness(MonitorLivenessState state) {
    if (liveness.value.mode == state.mode &&
        liveness.value.minutesAgo == state.minutesAgo) {
      return;
    }
    liveness.value = state;
  }

  /// Runs the state machine once for the newest pending sample, or nothing
  /// when that sample is byte-identical to the last evaluated one.
  ///
  /// [force] bypasses only the signature skip - used by [deliverPending] to
  /// retry undelivered conditions against the last data without a new
  /// stream emission. The single write-back to Firebase (via
  /// [SensorService.recordReading]) happens here too: exactly one writer,
  /// driven by the one listener (identical samples are deduplicated by the
  /// sensor service itself).
  @visibleForTesting
  Future<List<AlertEvent>> evaluatePending({bool force = false}) async {
    final pendingReading = _pending;
    final data = pendingReading ?? (force ? _lastReading : null);
    if (data == null) return const [];
    final fromStream = identical(data, pendingReading);
    _pending = null;
    if (fromStream) _snapshotSaved = false;

    final signature = SensorService.signatureOf(data);
    if (!force && signature == _lastEvaluatedSignature) {
      return const [];
    }

    if (fromStream) {
      final allowed = await _freshnessBarrier(data, signature);
      if (!allowed) return const [];
    } else if (!_lastReadingVerified) {
      // A forced retry (deliverPending) re-evaluates the stored newest
      // sample (the same object - _pending is null on this path); if that
      // sample never passed the barrier, the retry stays paused with it.
      return const [];
    }

    _lastEvaluatedSignature = signature;
    _lastReading = data;
    _lastReadingVerified = true;

    try {
      final service = _sensorService;
      if (service != null) {
        await service.recordReading(
          data,
          crop: _crop.isEmpty ? 'unknown' : _crop,
        );
      }
    } catch (e) {
      // Recording must never break alerting.
      debugPrint('AlertMonitorService: recording reading failed: $e');
    }
    return onReading(data);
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
            // The band does NOT drop to normal yet: it stays on the
            // alerted side until a settled stretch confirms the recovery
            // (see recoveryRunsReadings). A settled reading in between
            // bounces must not reset the condition on its own.
            effective = previous;
          } else {
            abnormalNow = true;
            // rawStatus == normal here means "inside the range but inside
            // the hysteresis margin": hold the band that is already
            // alerted.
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
            _recoveryRuns[paramKey] = 0;
            // Settled without ever alerting (or already recovered): no
            // stale undelivered alarm may survive this moment.
            _dropPendingAlerts(paramKey);
            continue;
          }

          // The alert of this condition was delivered at some point
          // (`alerted`); what is owed now is either a confirmed recovery
          // or nothing at all. One settled reading proves nothing - audit
          // S4 showed bounce recoveries immediately re-alerting when the
          // band snapped back. [recoveryRunsReadings] settled readings in
          // a row confirm it; any out-of-range or unsettled reading in
          // between resets the count (in the abnormal branch below).
          final low = _side('$paramKey|low');
          final high = _side('$paramKey|high');
          final alerted = low.hasNotified || high.hasNotified;
          _dwell[paramKey] = 0;
          if (!alerted) {
            _recoveryRuns[paramKey] = 0;
            // No alert ever went out: back to a plain normal state
            // without any recovery sequel.
            _bands[paramKey] = AlertStatus.normal;
            _dropPendingAlerts(paramKey);
            continue;
          }

          final runs = (_recoveryRuns[paramKey] ?? 0) + 1;
          _recoveryRuns[paramKey] = runs;
          if (runs < recoveryRunsReadings) {
            continue; // band stays abnormal until the stretch completes
          }

          // Confirmed: the band may come to normal now, no matter whether
          // a recovery copy will be suppressed by the recovered cooldown.
          _recoveryRuns[paramKey] = 0;
          _bands[paramKey] = AlertStatus.normal;
          _dropPendingAlerts(paramKey);

          final recovered = _side('$paramKey|recovered');
          if (!_cooldownExpired(recovered, now, rule.cooldown)) continue;
          // Delivered-stamps only: the recovered cooldown starts when the
          // recovery notification is actually sent (see onReading).
          events.add(
            AlertEvent(
              rule: rule,
              value: value,
              status: AlertStatus.normal,
              previous: previous,
              at: now,
              direction: 'recovered',
              saved: _snapshotSaved,
            ),
          );
          continue;
        }

        // Abnormal: one more consecutive reading on the dwell counter, and
        // any recovery progress collapses - the condition is not over.
        final dwell = (_dwell[paramKey] ?? 0) + 1;
        _dwell[paramKey] = dwell;
        _recoveryRuns[paramKey] = 0;

        final direction = _sideFor(paramKey, rule, value, rawStatus);
        final bypassEligible =
            _firstEvaluationBypass &&
            previous == null &&
            effective == AlertStatus.critical;

        // A condition with an undelivered event already in the outbox stays
        // gate-open, so a later evaluation can refresh the pending event
        // instead of needing the dwell all over again after a re-enable.
        final pendingRetry = _outboxHas('$paramKey|$direction');

        // Low and high share ONE alarm cooldown per (crop, parameter): a
        // delivery stamps both sides, and the gate asks the newer of the
        // two. Flipping from "too low" to "too high" minutes later must not
        // appear as two alarms about the same instability (audit S3/S5).
        final gateOpen =
            (dwell >= alertDwellReadings || bypassEligible || pendingRetry) &&
            _alertCooldownOpen(paramKey, now, rule.cooldown);
        if (!gateOpen) continue;

        // The cooldown is a consequence of an alarm the user actually saw.
        // A value held inside the hysteresis margin is not such a moment:
        // no event, no stamp - the band keeps the condition alive instead.
        if (!rawStatus.isAbnormal) continue;

        // No side stamp here: the cooldown clocks from *delivery* (the
        // only moment we know the notification was actually accepted), and
        // onReading applies it.
        events.add(
          AlertEvent(
            rule: rule,
            value: value,
            status: effective,
            previous: previous,
            at: now,
            direction: direction,
            saved: _snapshotSaved,
          ),
        );
      }

      return events;
    } finally {
      if (!data.isEmpty) _firstEvaluationBypass = false;
      _persistState();
    }
  }

  /// Evaluates [data] and posts any resulting events, plus anything still
  /// pending in the outbox. This is the one entry point the UI needs: it is
  /// safe to call for every sensor emission however often it arrives - the
  /// state machine inside discards repeats, and the notifier's in-flight
  /// guard collapses duplicate conditions.
  ///
  /// Returns the events that were actually delivered. Only those install
  /// their cooldown stamp: a blocked or failed post stays pending - band
  /// held, no stamp - and retries when notifications become available
  /// ([deliverPending] or the next evaluation that re-fires the gate).
  Future<List<AlertEvent>> onReading(SensorData data) async {
    await ready;
    _lastReading = data;
    _lastReadingVerified = true;
    final events = evaluate(data);
    final batch = _eventsWithPending(events);
    if (batch.isEmpty) return const [];
    return _postBatch(batch);
  }

  /// Re-runs the gate for undelivered conditions with the newest data on
  /// record, returning what got delivered. Called by the notification
  /// service's enabled/on-resume hook - never on a timer. The forced re-run
  /// flows through [onReading], so the outbox ships in the same batch as
  /// any freshly gated events.
  Future<List<AlertEvent>> deliverPending() async {
    await ready;
    return evaluatePending(force: true);
  }

  /// Ships [batch] through the notifier, stamps the cooldowns for whatever
  /// was actually delivered, and rebuilds the outbox with everything else.
  Future<List<AlertEvent>> _postBatch(List<AlertEvent> batch) async {
    final delivered = await NotificationService.instance.showAll(
      batch,
      crop: _crop,
    );
    final deliveredKeys = {for (final e in delivered) _sideKeyOf(e)};
    final now = _now();
    for (final e in delivered) {
      final paramKey = '$_crop|${e.rule.key}';
      if (e.resolvedDirection == 'recovered') {
        // Recoveries keep their own (still separate) cooldown slot.
        _side('$paramKey|recovered').lastNotifiedAt = now;
      } else {
        // One shared alarm cooldown per (crop, parameter): stamp both
        // directions so a side flip minutes later cannot double-notify,
        // and the gate reads the newer stamp either way.
        _side('$paramKey|low').lastNotifiedAt = now;
        _side('$paramKey|high').lastNotifiedAt = now;
      }
    }
    _outbox
      ..clear()
      ..addAll([
        for (final e in batch)
          if (!deliveredKeys.contains(_sideKeyOf(e)))
            _Pending(e, _sideKeyOf(e)),
      ]);
    if (delivered.isNotEmpty) _persistState();
    return delivered;
  }

  /// Merges newly evaluated events with the outbox, fresh entries winning
  /// per side key, then leaves the delivery order to [showAll].
  List<AlertEvent> _eventsWithPending(List<AlertEvent> events) {
    if (_outbox.isEmpty && events.isEmpty) return const [];
    final merged = <String, AlertEvent>{
      for (final e in _outbox) e.sideKey: e.event,
      for (final e in events) _sideKeyOf(e): e,
    };
    return merged.values.toList();
  }

  /// The notifier's delivery key of [event] (crop, parameter, direction) -
  /// the same identity the side map and the limiter share. The gate's pin
  /// wins over a value comparison so a held in-range reading cannot flip
  /// the side the cooldown stamps.
  String _sideKeyOf(AlertEvent event) =>
      '$_crop|${event.rule.key}|'
      '${event.isRecovery ? 'recovered' : event.resolvedDirection}';

  bool _outboxHas(String sideKey) => _outbox.any((p) => p.sideKey == sideKey);

  /// A condition that settled (back inside the band or out of scope) has no
  /// undelivered alert to ship any more: the stale alarm would be misleading
  /// and a fresh event has to pass the gate anew.
  void _dropPendingAlerts(String paramKey) {
    _outbox.removeWhere(
      (p) => p.sideKey == '$paramKey|low' || p.sideKey == '$paramKey|high',
    );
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
    _recoveryRuns.clear();
    _directions.clear();
    _sides.clear();
    _outbox.clear();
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

  _SideState _side(String key) => _sides.putIfAbsent(key, _SideState.new);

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

  /// A rule change genuinely redefines the condition, so the band, the
  /// dwell counter, the recovery progress, the held direction and the
  /// outbox re-arm - but the cooldown stamps survive untouched: the user
  /// has just heard about this parameter, and a backend table that flips
  /// between sources every few minutes must not re-arm the alarm into a
  /// re-fire each time it does (audit S6: 90 notifications in 3 hours).
  void _dropStateFor(String paramKey) {
    _bands.remove(paramKey);
    _dwell.remove(paramKey);
    _recoveryRuns.remove(paramKey);
    _directions.remove(paramKey);
    for (final suffix in const ['|low', '|high', '|recovered']) {
      final side = _sides['$paramKey$suffix'];
      if (side != null) {
        side.band = null;
        side.lastValue = null;
        // lastNotifiedAt deliberately kept: the cooldown is not the rule's
        // property, it is an acknowledgement of a delivery.
      }
    }
    _outbox.removeWhere((p) => p.sideKey.startsWith('$paramKey|'));
    _persistState();
  }

  bool _cooldownExpired(_SideState side, DateTime now, Duration cooldown) {
    final last = side.lastNotifiedAt;
    if (last == null) return true;
    return now.isAfter(last.add(cooldown));
  }

  /// Whether the shared alarm cooldown is over for `$crop|$param`. The two
  /// directions are stamped together on delivery, so the newer of the two
  /// stamps is the one the user last saw an alarm through. [cooldown] comes
  /// from the rule, so each sensor can have its own quiet period.
  bool _alertCooldownOpen(String paramKey, DateTime now, Duration cooldown) {
    final low = _side('$paramKey|low').lastNotifiedAt;
    final high = _side('$paramKey|high').lastNotifiedAt;
    final DateTime? newest;
    if (low == null) {
      newest = high;
    } else if (high == null) {
      newest = low;
    } else {
      newest = low.isAfter(high) ? low : high;
    }
    if (newest == null) return true;
    return now.isAfter(newest.add(cooldown));
  }

  /// Which notification direction [value] belongs to for a rule already in
  /// an abnormal band. Readings genuinely outside `[min, max]` name their
  /// own side; readings held inside the range only by the hysteresis rule
  /// stay on the side the condition started on.
  String _sideFor(
    String paramKey,
    AlertRule rule,
    double value,
    AlertStatus rawStatus,
  ) {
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
    'bands': {for (final e in _bands.entries) e.key: e.value.name},
    'directions': Map<String, String>.from(_directions),
    'sides': {for (final e in _sides.entries) e.key: e.value.toJson()},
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

/// One undelivered condition: the event as the gate produced it and the
/// side key its delivery would stamp. In-memory only - a restart loses the
/// belt on purpose (see the outbox docs).
class _Pending {
  final AlertEvent event;
  final String sideKey;

  const _Pending(this.event, this.sideKey);
}
