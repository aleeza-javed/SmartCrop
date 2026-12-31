import 'package:flutter/foundation.dart';

import '../models/sensor_data.dart';
import '../models/weather_model.dart';
import 'location_service.dart';
import 'saved_readings_service.dart';
import 'sensor_service.dart';
import 'weather_service.dart';

/// Where the climate inputs of the crop suggestion came from.
///
/// [savedSensor] is the DHT11 fallback evaluated while the user has
/// enabled "Use saved readings": the values are real but may be older than
/// [CropSuggestionService.sensorFreshLimit], so the UI labels them saved.
enum ClimateSource { weather, sensor, savedSensor }

/// Climate (temperature + humidity) resolved to exactly one source, with the
/// place name the user will recognise it by.
@immutable
class ClimateReading {
  /// -10..55 °C and 1..100 %, by construction of resolveClimate.
  final double temperature;
  final double humidity;

  final ClimateSource source;

  /// Human-readable place identity:
  /// * source == weather - the saved field location's name;
  /// * source == sensor - null, the chip simply says "sensor".
  final String? place;

  const ClimateReading({
    required this.temperature,
    required this.humidity,
    required this.source,
    this.place,
  });
}

/// Result of a climate resolution attempt. Either a [ClimateReading],
/// or a user-facing reason why neither source could deliver.
@immutable
class ClimateResolution {
  final ClimateReading? reading;

  /// Non-null exactly when [reading] is null.
  final String? failureReason;

  const ClimateResolution.reading(ClimateReading this.reading)
      : failureReason = null;

  const ClimateResolution.unavailable(String this.failureReason)
      : reading = null;
}

/// Assembles and gates the inputs of the AI crop suggestion.
///
/// Rules (decisions 1-3):
///  * Temperature and humidity come from the location-based Open-Meteo
///    weather call first (cached for 10 minutes by WeatherService);
///  * the DHT11 values (/AirTemp, /AirHumidity) are used only when the
///    weather attempt failed AND the sensor published a fresh LastUpdate
///    timestamp - without a timestamp the root values cannot be dated and
///    are never used;
///  * nothing silently becomes zero: N/P/K/pH probes and climate must all
///    be present before an analysis may run, and the caller shows exactly
///    what is missing and why.
///
/// Server limits are already sanity-limited; these client limits are the
/// stricter validity band the user-facing chip promises.
class CropSuggestionService {
  static const double minTemperature = -10;
  static const double maxTemperature = 55;
  static const double minHumidity = 1;
  static const double maxHumidity = 100;
  static const Duration sensorFreshLimit = Duration(minutes: 2);

  /// Model feature order (train.py FEATURES). The payload must name the
  /// keys in exactly this order.
  static const List<String> featureOrder = [
    'N',
    'P',
    'K',
    'temperature',
    'humidity',
    'ph',
    'rainfall',
  ];

  /// The rainfall placeholder: a fixed regional estimate, not a reading.
  static const double defaultRainfallMm = 100.0;

  final Future<WeatherData> Function() _fetchWeather;
  final Future<Duration?> Function() _sensorAge;
  final Future<String?> Function() _placeName;
  final bool Function() _savedModeOn;

  CropSuggestionService({
    /// Defaults to WeatherService.getWeatherForAnalysis: saved field
    /// location, short timeout, 10-minute cache.
    Future<WeatherData> Function()? fetchWeather,
    /// Defaults to SensorService().lastUpdateAge() - the age of the
    /// optional root LastUpdate stamp.
    Future<Duration?> Function()? sensorAge,
    Future<String?> Function()? placeName,
    /// Defaults to the persisted "Use saved readings" setting. When ON,
    /// the stored sensor snapshot is allowed through even when the
    /// ESP32 has stopped publishing, and is labelled as saved.
    bool Function()? savedMode,
  })  : _fetchWeather = fetchWeather ?? WeatherService.getWeatherForAnalysis,
        _sensorAge = sensorAge ?? _defaultSensorAge,
        _placeName = placeName ?? _defaultPlaceName,
        _savedModeOn =
            savedMode ?? (() => SavedReadingsService.instance.enabled.value);

  static Future<Duration?> _defaultSensorAge() =>
      SensorService().lastUpdateAge();

  static Future<String?> _defaultPlaceName() async {
    final location = await LocationService.getSavedLocation();
    return location?.name;
  }

  /// Weather first; DHT11 only under the rule-2 fallback. Never throws:
  /// every failure mode is reported through [ClimateResolution.failureReason].
  Future<ClimateResolution> resolveClimate({
    required SensorData? sensor,
  }) async {
    // ── 1. Location-based weather ──
    WeatherData? weather;
    Object? weatherError;
    try {
      weather = await _fetchWeather();
    } catch (error) {
      weatherError = error;
    }

    final weatherValid = weather != null &&
        _validTemperature(weather.temperature) &&
        _validHumidity(weather.humidity);

    if (weatherValid) {
      final place = await _placeName();
      return ClimateResolution.reading(
        ClimateReading(
          temperature: weather.temperature,
          humidity: weather.humidity,
          source: ClimateSource.weather,
          place: place,
        ),
      );
    }

    // ── 2. DHT11 fallback: fresh LastUpdate by default ──
    // Without the timestamp the root values cannot be dated - the last
    // value a switched-off device uploaded stays "current" forever.
    // Exception: the user explicitly enabled "Use saved readings" (the
    // ESP32 is often offline), so the stored snapshot is accepted and
    // marked [ClimateSource.savedSensor] instead of being blocked.
    final weatherNote = _describeWeatherFailure(weather, weatherError);

    final age = await _sensorAge();
    final savedModeOn = _savedModeOn();
    final fresh = age != null && age <= sensorFreshLimit;
    final useSaved = savedModeOn && !fresh;

    if (!useSaved) {
      if (age == null) {
        return ClimateResolution.unavailable(
          'weather unavailable ($weatherNote); and the sensor root has no '
          'freshness timestamp (LastUpdate), so the live DHT11 values '
          'cannot be dated',
        );
      }
      if (age > sensorFreshLimit) {
        return ClimateResolution.unavailable(
          'weather unavailable ($weatherNote); and the sensor reading is '
          'stale (last publish ${_humanize(age)} ago, fresh window is '
          '${_humanize(sensorFreshLimit)})',
        );
      }
    }

    final sensorValid = sensor != null &&
        _validTemperature(sensor.airTemp) &&
        _validHumidity(sensor.airHumidity);
    if (sensorValid) {
      return ClimateResolution.reading(
        ClimateReading(
          temperature: sensor.airTemp,
          humidity: sensor.airHumidity,
          source:
              useSaved ? ClimateSource.savedSensor : ClimateSource.sensor,
        ),
      );
    }

    return ClimateResolution.unavailable(
      'weather unavailable ($weatherNote) and the sensor reading is '
      'missing or outside the valid ranges',
    );
  }

  static String _describeWeatherFailure(
    WeatherData? weather,
    Object? error,
  ) {
    if (weather == null) {
      return '$error'.replaceFirst(RegExp(r'^Exception: '), '');
    }
    // A fetched value the client validity band rejects is a weather
    // failure too: it can never become a climate input.
    return 'temperature ${weather.temperature} °C / humidity '
        '${weather.humidity} % outside valid ranges';
  }

  static String _humanize(Duration duration) {
    if (duration.inMinutes < 1) return '${duration.inSeconds}s';
    if (duration.inMinutes < 60) return '${duration.inMinutes}min';
    return '${duration.inHours}h';
  }

  static bool _validTemperature(double? value) =>
      value != null &&
      !value.isNaN &&
      value >= minTemperature &&
      value <= maxTemperature;

  static bool _validHumidity(double? value) =>
      value != null &&
      !value.isNaN &&
      value >= minHumidity &&
      value <= maxHumidity;

  /// Per-probe blockers for N/P/K/pH. Zero, NaN or a missing reading are
  /// never sent to the model; every problem is named, in probe order.
  ///
  /// Returns an empty list when the probes are analysable.
  static List<String> probeBlockers(SensorData? data) {
    if (data == null) {
      return const [
        'N: no sensor reading reached the app',
        'P: no sensor reading reached the app',
        'K: no sensor reading reached the app',
        'pH: no sensor reading reached the app',
      ];
    }

    final blockers = <String>[];
    void check(String label, double value) {
      if (value.isNaN || value <= 0) {
        blockers.add('$label: probe reading is ${_num(value)}');
      }
    }

    check('N', data.n);
    check('P', data.p);
    check('K', data.k);
    check('pH', data.pH);
    return blockers;
  }

  /// Climate blockers when a [ClimateResolution] has no reading: phrased
  /// per feature, as the missing-input list displays them.
  static List<String> climateBlockers(ClimateResolution resolution) {
    if (resolution.reading != null) return const [];
    return [
      'temperature: ${resolution.failureReason}',
      'humidity: ${resolution.failureReason}',
    ];
  }

  /// Everything that must be fixed before "Run New Analysis" may run.
  static List<String> blockersFor({
    required SensorData? sensor,
    required ClimateResolution climate,
  }) =>
      [
        ...probeBlockers(sensor),
        ...climateBlockers(climate),
      ];

  /// Request body for /predict, in the model's own feature order.
  ///
  /// Callers must have cleared [probeBlockers] and
  /// [climateBlockers] first: a zero temperature or humidity can never be
  /// produced here because the climate reading is validated upstream, and
  /// the probe values going negative would have been refused already.
  static Map<String, double> sampleFeatures({
    required double n,
    required double p,
    required double k,
    required ClimateReading climate,
    required double ph,
    double rainfallMm = defaultRainfallMm,
  }) {
    final Map<String, double> features = {
      'N': n,
      'P': p,
      'K': k,
      'temperature': climate.temperature,
      'humidity': climate.humidity,
      'ph': ph,
      'rainfall': rainfallMm,
    };

    final keys = features.keys.toList();
    assert(
      _orderMatches(keys),
      '/sample payload must stay in model feature order, got $keys',
    );
    return features;
  }

  static bool _orderMatches(List<String> keys) {
    if (keys.length != featureOrder.length) return false;
    for (int i = 0; i < keys.length; i++) {
      if (keys[i] != featureOrder[i]) return false;
    }
    return true;
  }

  static String _num(double value) =>
      value.isNaN ? 'NaN' : value.toString();
}
