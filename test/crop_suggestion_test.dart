import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/models/weather_model.dart';
import 'package:smart_crop/services/crop_suggestion_service.dart';
import 'package:smart_crop/services/sensor_service.dart';
import 'package:smart_crop/services/weather_service.dart';

WeatherData weatherOf({
  double temperature = 24.6,
  double humidity = 71,
}) =>
    WeatherData(
      temperature: temperature,
      humidity: humidity,
      precipitation: 0,
      rain: 0,
      precipitationProbability: 0,
      weatherCode: 0,
      windSpeed: 3,
      hourly: const [],
    );

SensorData sensorOf({
  double n = 119,
  double p = 61,
  double k = 44,
  double ph = 6.8,
  double airTemp = 28.9,
  double airHumidity = 56,
}) =>
    SensorData(
      n: n,
      p: p,
      k: k,
      pH: ph,
      airTemp: airTemp,
      airHumidity: airHumidity,
      ec: 643,
      rainPercent: 0,
      soilHumidity: 76.4,
      soilMoisturePercent: 58,
      soilTemp: 25.7,
    );

class CountingWeather {
  int calls = 0;

  Future<WeatherData> Function() ok() => () async {
        calls++;
        return weatherOf();
      };

  Future<WeatherData> Function() failing() => () async {
        calls++;
        throw Exception('weather failed');
      };
}

CropSuggestionService serviceOf({
  required Future<WeatherData> Function() weather,
  Future<Duration?> Function()? sensorAge,
  Future<String?> Function()? placeName,
  bool Function()? savedMode,
}) =>
    CropSuggestionService(
      fetchWeather: weather,
      sensorAge: sensorAge ?? (() async => null),
      placeName: placeName ?? (() async => 'Ludhiana, Punjab, India'),
      savedMode: savedMode,
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('a. weather-first climate', () {
    late CountingWeather counter;

    setUp(() {
      counter = CountingWeather();
    });

    test('payload uses weather temperature and humidity', () async {
      final resolution = await serviceOf(weather: counter.ok())
          .resolveClimate(sensor: sensorOf(airTemp: 99, airHumidity: 1));

      final climate = resolution.reading!;
      expect(climate.source, ClimateSource.weather);
      expect(climate.temperature, 24.6);
      expect(climate.humidity, 71);
      final features = CropSuggestionService.sampleFeatures(
        n: 119,
        p: 61,
        k: 44,
        ph: 6.8,
        climate: climate,
      );
      expect(features['temperature'], 24.6);
      expect(features['humidity'], 71);
      // Valid sensors far outside the weather band are ignored.
      expect(CropSuggestionService.probeBlockers(sensorOf()), isEmpty);
    });

    test('chips say weather and the place name', () async {
      final resolution = await serviceOf(weather: counter.ok())
          .resolveClimate(sensor: sensorOf());
      final climate = resolution.reading!;
      expect(climate.place, 'Ludhiana, Punjab, India');
    });
  });

  group('b. weather fails, no sensor timestamp -> blocked', () {
    test('climate unavailable with the no-timestamp reason', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => null,
      ).resolveClimate(sensor: sensorOf());

      expect(resolution.reading, isNull);
      expect(resolution.failureReason, contains('no freshness timestamp'));

      final blockers = CropSuggestionService.blockersFor(
        sensor: sensorOf(),
        climate: resolution,
      );
      expect(blockers, hasLength(2));
      expect(blockers[0], startsWith('temperature:'));
      expect(blockers[1], startsWith('humidity:'));
    });
  });

  group('c. weather fails, fresh sensor timestamp -> sensor used', () {
    test('sensor climate, no place', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => const Duration(seconds: 30),
      ).resolveClimate(
        sensor: sensorOf(airTemp: 28.9, airHumidity: 56),
      );

      final climate = resolution.reading!;
      expect(climate.source, ClimateSource.sensor);
      expect(climate.temperature, 28.9);
      expect(climate.humidity, 56);
      expect(climate.place, isNull);
    });
  });

  group('d. weather fails, stale sensor timestamp -> blocked', () {
    test('stale value is named, not used', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => const Duration(minutes: 5),
      ).resolveClimate(
        sensor: sensorOf(airTemp: 28.9, airHumidity: 56),
      );

      expect(resolution.reading, isNull);
      expect(resolution.failureReason, contains('stale'));
      final blockers = CropSuggestionService.blockersFor(
        sensor: sensorOf(),
        climate: resolution,
      );
      expect(blockers.first, contains('temperature'));
      expect(blockers.last, contains('humidity'));
    });
  });

  group('d2. saved readings allow a stale snapshot', () {
    test('stale timestamp + saved mode -> saved sensor used', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => const Duration(days: 3),
        savedMode: () => true,
      ).resolveClimate(
        sensor: sensorOf(airTemp: 28.9, airHumidity: 56),
      );

      final climate = resolution.reading!;
      expect(climate.source, ClimateSource.savedSensor);
      expect(climate.temperature, 28.9);
      expect(climate.humidity, 56);
      expect(
        CropSuggestionService.blockersFor(
          sensor: sensorOf(),
          climate: resolution,
        ),
        isEmpty,
      );
    });

    test('no timestamp + saved mode -> saved sensor used', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => null,
        savedMode: () => true,
      ).resolveClimate(
        sensor: sensorOf(airTemp: 28.9, airHumidity: 56),
      );

      expect(resolution.reading!.source, ClimateSource.savedSensor);
    });

    test('saved mode OFF still blocks stale readings', () async {
      final counter = CountingWeather();
      final resolution = await serviceOf(
        weather: counter.failing(),
        sensorAge: () async => const Duration(days: 3),
        savedMode: () => false,
      ).resolveClimate(sensor: sensorOf());

      expect(resolution.reading, isNull);
      expect(resolution.failureReason, contains('stale'));
    });
  });

  group('e. no saved field location -> weather unavailable', () {
    test('getWeatherForAnalysis refuses with a clear message',
        () async {
      SharedPreferences.setMockInitialValues({});

      expect(
        WeatherService.getWeatherForAnalysis,
        throwsA(isA<Exception>().having(
          (e) => '$e',
          'message',
          contains('Please set your field location'),
        )),
      );
    });

    test('resolution reports it, nothing crashes', () async {
      final resolution = await serviceOf(
        weather: () async => throw Exception(
            'Please set your field location in Profile → Field Location.'),
      ).resolveClimate(sensor: sensorOf());

      expect(resolution.reading, isNull);
      expect(resolution.failureReason, contains('field location'));
    });
  });

  group('f. zero / missing probes are blocked by name', () {
    test('each zeroed probe is named', () {
      final blockers = CropSuggestionService.probeBlockers(
        sensorOf(n: 0, k: 0),
      );
      expect(blockers, hasLength(2));
      expect(blockers[0], contains('N'));
      expect(blockers[0], contains('0'));
      expect(blockers[1], contains('K'));
      expect(blockers[1], contains('0'));
    });

    test('null and all-zero sensor data name everything', () {
      expect(
        CropSuggestionService.probeBlockers(null),
        hasLength(4),
      );
      final allZero = CropSuggestionService.probeBlockers(sensorOf(
        n: 0, p: 0, k: 0, ph: 0,
      ));
      expect(allZero, hasLength(4));
      expect(allZero.join(' '), contains('pH'));
    });
  });

  group('g. payload shape', () {
    final climate = const ClimateReading(
      temperature: 24.6,
      humidity: 71,
      source: ClimateSource.weather,
      place: 'Ludhiana, Punjab, India',
    );

    test('features appear exactly in model order', () {
      final features = CropSuggestionService.sampleFeatures(
        n: 119,
        p: 61,
        k: 44,
        ph: 6.8,
        climate: climate,
      );
      expect(
        features.keys.toList(),
        CropSuggestionService.featureOrder,
      );
      expect(
        features.keys.toList(),
        ['N', 'P', 'K', 'temperature', 'humidity', 'ph', 'rainfall'],
      );
    });

    test('temperature and humidity are never zero', () {
      final features = CropSuggestionService.sampleFeatures(
        n: 119,
        p: 61,
        k: 44,
        ph: 6.8,
        climate: climate,
      );
      expect(features['temperature'], isNot(equals(0.0)));
      expect(features['humidity'], isNot(equals(0.0)));
      expect(features['rainfall'],
          CropSuggestionService.defaultRainfallMm);
    });
  });

  group('h. 10-minute weather cache', () {
    test('second analysis inside 10 min makes no second call',
        () async {
      SharedPreferences.setMockInitialValues({
        'field_latitude': 30.9010,
        'field_longitude': 75.8573,
        'field_location_name': 'Ludhiana, Punjab, India',
      });
      WeatherService.clearAnalysisCache();
      var callCount = 0;
      var clock = DateTime(2026, 10, 21, 20, 30);
      WeatherService.debugNow = () => clock;
      WeatherService.debugFetchWeather = () async {
        callCount++;
        return '{"current":{"temperature_2m":24.6,'
            '"relative_humidity_2m":71,"precipitation":0,"rain":0,'
            '"weather_code":0,"wind_speed_10m":3},'
            '"hourly":{"time":[],"temperature_2m":[],'
            '"precipitation_probability":[],"precipitation":[],'
            '"rain":[],"relative_humidity_2m":[]}}';
      };

      try {
        await WeatherService.getWeatherForAnalysis();
        await WeatherService.getWeatherForAnalysis();
        expect(callCount, 1);

        clock = clock.add(const Duration(minutes: 9));
        await WeatherService.getWeatherForAnalysis();
        expect(callCount, 1);

        clock = clock.add(const Duration(minutes: 1, seconds: 1));
        await WeatherService.getWeatherForAnalysis();
        expect(callCount, 2);
      } finally {
        WeatherService.clearAnalysisCache();
        WeatherService.debugNow = null;
        WeatherService.debugFetchWeather = null;
      }
    });
  });

  group('LastUpdate parsing', () {
    final now = DateTime.utc(2026, 10, 21, 20, 30);

    test('epoch milliseconds age', () {
      final age = SensorService.lastUpdateAgeFrom(
        now.millisecondsSinceEpoch - 30000,
        now: now,
      );
      expect(age, const Duration(seconds: 30));
    });

    test('ISO string age', () {
      final age = SensorService.lastUpdateAgeFrom(
        now.subtract(const Duration(seconds: 45)).toIso8601String(),
        now: now,
      );
      expect(age, const Duration(seconds: 45));
    });

    test('absent or unparseable -> null (cannot be dated)', () {
      expect(SensorService.lastUpdateAgeFrom(null, now: now), isNull);
      expect(
        SensorService.lastUpdateAgeFrom('not a date', now: now),
        isNull,
      );
    });

    test('fresh limit is two minutes', () {
      expect(
        CropSuggestionService.sensorFreshLimit,
        const Duration(minutes: 2),
      );
    });
  });
}
