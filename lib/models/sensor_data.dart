class SensorData {
  final double airHumidity;
  final double airTemp;

  /// Live light intensity reported by the device as `LightPercent` (0–100 %).
  final double lightPercent;
  final double ec;
  final double k;
  final double n;
  final double p;
  final double rainPercent;
  final double soilHumidity;
  final double soilMoisturePercent;
  final double soilTemp;
  final double pH;

  /// Root `LastUpdate` stamp published by the device, when present.
  ///
  /// Kept alongside the readings so the dashboard can show when the snapshot
  /// was actually produced instead of the phone's current clock.
  final DateTime? lastUpdate;

  const SensorData({
    required this.airHumidity,
    required this.airTemp,
    this.lightPercent = 0,
    required this.ec,
    required this.k,
    required this.n,
    required this.p,
    required this.rainPercent,
    required this.soilHumidity,
    required this.soilMoisturePercent,
    required this.soilTemp,
    required this.pH,
    this.lastUpdate,
  });

  factory SensorData.fromJson(Map<dynamic, dynamic> json) {
    return SensorData(
      airHumidity: (json['AirHumidity'] as num?)?.toDouble() ?? 0,
      airTemp: (json['AirTemp'] as num?)?.toDouble() ?? 0,
      lightPercent: (json['LightPercent'] as num?)?.toDouble() ?? 0,
      ec: (json['EC'] as num?)?.toDouble() ?? 0,
      k: (json['K'] as num?)?.toDouble() ?? 0,
      n: (json['N'] as num?)?.toDouble() ?? 0,
      p: (json['P'] as num?)?.toDouble() ?? 0,
      rainPercent: (json['RainPercent'] as num?)?.toDouble() ?? 0,
      soilHumidity: (json['SoilHumidity'] as num?)?.toDouble() ?? 0,
      soilMoisturePercent:
          (json['SoilMoisturePercent'] as num?)?.toDouble() ?? 0,
      soilTemp: (json['SoilTemp'] as num?)?.toDouble() ?? 0,
      pH: (json['pH'] as num?)?.toDouble() ?? 0,
      lastUpdate: _parseLastUpdate(json['LastUpdate']),
    );
  }

  /// Root stamps are epoch-millis, epoch-seconds, or ISO-8601 strings.
  static DateTime? _parseLastUpdate(Object? value) {
    if (value is num) {
      final millis = value >= 10000000000
          ? value.toInt()
          : (value * 1000).round();
      return DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    }
    if (value is String) {
      return DateTime.tryParse(value.trim())?.toLocal();
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'AirHumidity': airHumidity,
    'AirTemp': airTemp,
    'LightPercent': lightPercent,
    'EC': ec,
    'K': k,
    'N': n,
    'P': p,
    'RainPercent': rainPercent,
    'SoilHumidity': soilHumidity,
    'SoilMoisturePercent': soilMoisturePercent,
    'SoilTemp': soilTemp,
    'pH': pH,
    if (lastUpdate != null) 'LastUpdate': lastUpdate!.millisecondsSinceEpoch,
  };

  /// Readings keyed by the names the monitoring backend expects
  /// (POST /monitor `current` and `history` entries).
  Map<String, double> toMonitorValues() => {
    'N': n,
    'P': p,
    'K': k,
    'temperature': airTemp,
    'humidity': airHumidity,
    'ph': pH,
    'soil_moisture': soilMoisturePercent,
  };

  /// True while the device has not reported a usable reading yet.
  ///
  /// `fromJson` maps every absent field to `0`, so a disconnected or
  /// not-yet-published node produces an all-zero [SensorData] - the same
  /// object `SensorService._empty()` returns. Threshold checks must skip
  /// these, otherwise an offline node reads as a field that is critically
  /// deficient in N, P, K, moisture, temperature, humidity and pH all at
  /// once. Only the keys [defaultAlertRules] reads are considered.
  bool get isEmpty =>
      n == 0 &&
      p == 0 &&
      k == 0 &&
      pH == 0 &&
      airTemp == 0 &&
      airHumidity == 0 &&
      soilMoisturePercent == 0 &&
      soilTemp == 0 &&
      ec == 0;
}

enum MoistureStatus { optimal, low, dry }

enum NutrientStatus { unknown, adequate, low, high }

extension MoistureStatusX on double {
  MoistureStatus toMoistureStatus() {
    if (this >= 40) return MoistureStatus.optimal;
    if (this >= 20) return MoistureStatus.low;
    return MoistureStatus.dry;
  }
}

extension NutrientLevelX on double {
  NutrientStatus toNutrientStatus() {
    // The NPK probe publishes 0 when its RS-485 read fails; that is missing
    // data, not a real "high" nutrient level.
    if (this <= 0) return NutrientStatus.unknown;
    if (this >= 20) return NutrientStatus.adequate;
    if (this >= 10) return NutrientStatus.low;
    return NutrientStatus.high;
  }
}
