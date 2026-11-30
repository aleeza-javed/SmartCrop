import 'sensor_data.dart';

/// Quiet period between two notifications for the same condition.
///
/// Defaults to one hour. A rule may override it (backend
/// `cooldown_minutes`, or the [AlertRule.cooldown] constructor argument in
/// tests) so a fast-moving parameter such as air temperature can be reported
/// more often than slow soil chemistry without changing the monitor.
const Duration defaultAlertCooldown = Duration(minutes: 60);

/// Severity band for a single monitored parameter.
///
/// The classification mirrors the backend monitoring engine
/// (`fertillizer Alerts/monitoring_engine.py`), so an alert raised on-device
/// and one raised by `POST /monitor` mean the same thing:
///
/// * [normal]   - inside `[min, max]`
/// * [warning]  - outside `[min, max]` but within [AlertRule.buffer] of it
/// * [critical] - farther than [AlertRule.buffer] from the range
enum AlertStatus { normal, warning, critical }

extension AlertStatusX on AlertStatus {
  bool get isAbnormal => this != AlertStatus.normal;

  /// Sort weight so the most severe band wins when several parameters trip
  /// on the same reading.
  int get weight => switch (this) {
    AlertStatus.normal => 0,
    AlertStatus.warning => 1,
    AlertStatus.critical => 2,
  };

  String get label => switch (this) {
    AlertStatus.normal => 'Normal',
    AlertStatus.warning => 'Warning',
    AlertStatus.critical => 'Critical',
  };
}

/// Reads a backend-named parameter out of a [SensorData].
///
/// The keys match `CROP_THRESHOLDS` in `crop_thresholds.py` and the `current`
/// contract of `POST /monitor`. Returns NaN for a parameter the ESP32 does
/// not report, so such a rule is skipped rather than compared.
double sensorValueFor(SensorData data, String key) => switch (key) {
  'N' => data.n,
  'P' => data.p,
  'K' => data.k,
  'temperature' => data.airTemp,
  'humidity' => data.airHumidity,
  'ph' => data.pH,
  'soil_moisture' => data.soilMoisturePercent,
  _ => double.nan,
};

/// A threshold band for one sensor reading.
///
/// [min] and [max] are the acceptable range and [buffer] is how far outside it
/// a reading may drift before escalating from [AlertStatus.warning] to
/// [AlertStatus.critical].
///
/// Normally built by [AlertRule.fromThreshold] from the backend
/// `crop_thresholds.py` configuration, so on-device alerts and the Sensors
/// tab agree on what "too low" means. [defaultAlertRules] exists only as an
/// offline fallback for the case where the backend has never been reachable.
class AlertRule {
  final String key;
  final String label;
  final String unit;
  final double min;
  final double max;
  final double buffer;
  final double Function(SensorData data) read;

  /// Minimum spacing between two notifications for this parameter, shared by
  /// its low and high directions. Defaults to [defaultAlertCooldown].
  final Duration cooldown;

  /// Fertilizer descriptor from the backend config, e.g.
  /// `"nitrogen-based"`. Null for non-nutrient parameters.
  final String? fertilizer;

  AlertRule({
    required this.key,
    required this.label,
    required this.unit,
    required this.min,
    required this.max,
    required this.buffer,
    required this.read,
    this.cooldown = defaultAlertCooldown,
    this.fertilizer,
  });

  /// Builds a rule from one entry of `CROP_THRESHOLDS` as served by
  /// `GET /monitor/config`.
  ///
  /// The `fertilizer` field is absent on non-nutrient parameters. It is no
  /// longer used for wording (notification copy is generic in
  /// `NotificationRecord`), but it stays part of the backend contract.
  factory AlertRule.fromThreshold(String key, Map<String, dynamic> cfg) {
    double read(SensorData d) => sensorValueFor(d, key);
    return AlertRule(
      key: key,
      label: cfg['label'] as String? ?? key,
      unit: cfg['unit'] as String? ?? '',
      min: (cfg['min'] as num).toDouble(),
      max: (cfg['max'] as num).toDouble(),
      buffer: (cfg['buffer'] as num?)?.toDouble() ?? 0,
      cooldown: _cooldownFrom(cfg),
      fertilizer: cfg['fertilizer'] as String?,
      read: read,
    );
  }

  /// Optional per-parameter override from the backend config. `cooldown_minutes`
  /// is the documented key; `cooldown_seconds` is accepted for tests and
  /// short-lived parameters. Missing, zero or negative values keep the
  /// one-hour default.
  static Duration _cooldownFrom(Map<String, dynamic> cfg) {
    final minutes = cfg['cooldown_minutes'];
    if (minutes is num && minutes > 0) {
      return Duration(minutes: minutes.round());
    }
    final seconds = cfg['cooldown_seconds'];
    if (seconds is num && seconds > 0) {
      return Duration(seconds: seconds.round());
    }
    return defaultAlertCooldown;
  }

  AlertStatus classify(double value) {
    if (value < min - buffer || value > max + buffer) {
      return AlertStatus.critical;
    }
    if (value < min || value > max) {
      return AlertStatus.warning;
    }
    return AlertStatus.normal;
  }

  /// `40-70 %`. Exposed for the in-app UI; deliberately not used in
  /// notification text.
  String get rangeLabel =>
      '${_trim(min)}-${_trim(max)}${unit.isEmpty ? '' : ' $unit'}';

  static String _trim(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
}

/// Offline fallback bands, used only when `GET /monitor/config` has never
/// succeeded on this device.
///
/// PROTOTYPE: these are general agronomic placeholders. The authoritative
/// values are the per-crop ranges in the backend's `crop_thresholds.py`.
final List<AlertRule> defaultAlertRules = [
  AlertRule(
    key: 'soil_moisture',
    label: 'Soil moisture',
    unit: '%',
    min: 40,
    max: 70,
    buffer: 10,
    read: (d) => d.soilMoisturePercent,
  ),
  AlertRule(
    key: 'N',
    label: 'Nitrogen',
    unit: 'ppm',
    min: 20,
    max: 120,
    buffer: 12,
    fertilizer: 'nitrogen-based',
    read: (d) => d.n,
  ),
  AlertRule(
    key: 'P',
    label: 'Phosphorus',
    unit: 'ppm',
    min: 10,
    max: 60,
    buffer: 8,
    fertilizer: 'phosphorus-based',
    read: (d) => d.p,
  ),
  AlertRule(
    key: 'K',
    label: 'Potassium',
    unit: 'ppm',
    min: 20,
    max: 180,
    buffer: 10,
    fertilizer: 'potassium-based',
    read: (d) => d.k,
  ),
  AlertRule(
    key: 'ph',
    label: 'Soil pH',
    unit: '',
    min: 6.0,
    max: 7.5,
    buffer: 0.4,
    read: (d) => d.pH,
  ),
  AlertRule(
    key: 'temperature',
    label: 'Air temperature',
    unit: 'degC',
    min: 15,
    max: 35,
    buffer: 5,
    read: (d) => d.airTemp,
  ),
  AlertRule(
    key: 'humidity',
    label: 'Relative humidity',
    unit: '%',
    min: 40,
    max: 80,
    buffer: 10,
    read: (d) => d.airHumidity,
  ),
];

/// A single threshold crossing, produced by `AlertMonitorService`.
///
/// [previous] is `null` for the first reading of a parameter, i.e. when there
/// is no prior state to compare against.
///
/// [direction] pins the side the monitor's gate resolved this event through
/// (`low`, `high`, or `recovered`). It matters for held states: a value that
/// sits inside `[min, max]` but has not cleared the hysteresis margin is
/// still part of a low-side condition, and both the cooldown key and the
/// copy must say so - deriving it from the value alone would claim the
/// opposite side. Events built without a monitor fall back to the value
/// comparison ([isLow]).
class AlertEvent {
  final AlertRule rule;
  final double value;
  final AlertStatus status;
  final AlertStatus? previous;
  final DateTime at;
  final String? direction;

  /// True when the value this event describes came from stored data under
  /// the saved-readings mode: titles get a "Saved data · " prefix and the
  /// history row is flagged so the marker survives restarts.
  final bool saved;

  const AlertEvent({
    required this.rule,
    required this.value,
    required this.status,
    required this.previous,
    required this.at,
    this.direction,
    this.saved = false,
  });

  /// The parameter came back inside its acceptable range.
  bool get isRecovery =>
      status == AlertStatus.normal && (previous?.isAbnormal ?? false);

  /// The parameter moved into a worse band, e.g. normal -> warning.
  bool get isEscalation =>
      status.isAbnormal &&
      (previous == null || status.weight > previous!.weight);

  /// Whether this event was caused by being under [AlertRule.min] (as
  /// opposed to over [AlertRule.max]). Only meaningful while the status is
  /// abnormal.
  bool get isLow => value < rule.min;

  /// The authoritative wording/cooldown side of this event: the gate's
  /// pin when present, the value comparison otherwise.
  String get resolvedDirection =>
      direction ??
      (isRecovery
          ? 'recovered'
          : isLow
          ? 'low'
          : 'high');

  /// Notification title: which parameter, and which way it went wrong.
  ///
  /// The full text the user sees (crop prefix, measured value, acceptable
  /// range) is built by `NotificationRecord.fromEvent`, which also knows the
  /// active crop.
  String get title {
    if (isRecovery) return '${rule.label} recovered';
    return '${rule.label} ${status.label.toLowerCase()}';
  }
}
