import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/models/weather_model.dart';
import 'package:smart_crop/screens/ai_crop_screen.dart';
import 'package:smart_crop/services/crop_suggestion_service.dart';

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

SensorData _sensor({double n = 119, double p = 61, double k = 44,
    double ph = 6.8}) =>
    sensorOf(n: n, p: p, k: k, ph: ph);

CropSuggestionService _weatherOk() => CropSuggestionService(
      fetchWeather: () async => weatherOf(),
      sensorAge: () async => null,
      placeName: () async => 'Ludhiana, Punjab, India',
    );

CropSuggestionService _weatherFailNoStamp() => CropSuggestionService(
      fetchWeather: () async => throw Exception('weather failed'),
      sensorAge: () async => null,
    );

CropSuggestionService _weatherFailFreshSensor() => CropSuggestionService(
      fetchWeather: () async => throw Exception('weather failed'),
      sensorAge: () async => const Duration(seconds: 30),
    );

Future<AiCropScreen> screenOf({
  required SensorData? sensor,
  required CropSuggestionService climate,
}) async =>
    AiCropScreen(
      sensorData: sensor,
      crop: 'wheat',
      suggestionService: climate,
    );

void main() {
  group('header honesty', () {
    testWidgets('no fake Live Data pill', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(sensor: _sensor(), climate: _weatherOk()),
        ),
      ));
      await tester.pumpAndSettle();

      // Under the weather-first rules the climate inputs are not just
      // "live sensor data", and a blocked screen would be lying harder
      // still. The pill is gone entirely.
      expect(find.text('Live Data'), findsNothing);
      expect(find.text('AI Crop Prediction'), findsOneWidget);
    });
  });

  group('i. soil snapshot chips + rainfall label', () {
    testWidgets('weather reading shows source and place',
        (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(sensor: _sensor(), climate: _weatherOk()),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('24.6 °C · weather (Ludhiana, Punjab, India)'),
          findsOneWidget);
      expect(find.text('71.0 % · weather (Ludhiana, Punjab, India)'),
          findsOneWidget);
      expect(find.text('Rainfall: 100 mm (estimated default)'),
          findsOneWidget);
    });

    testWidgets('fresh sensor fallback chip says sensor',
        (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(
              sensor: _sensor(), climate: _weatherFailFreshSensor()),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('28.9 °C · sensor'), findsOneWidget);
      expect(find.text('56.0 % · sensor'), findsOneWidget);
      expect(find.textContaining('· weather'), findsNothing);
    });

    testWidgets('unavailable climate chip says so', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(
              sensor: _sensor(), climate: _weatherFailNoStamp()),
        ),
      ));
      await tester.pumpAndSettle();

      expect(find.text('Not available'), findsNWidgets(2));
    });
  });

  group('b. blocked analysis makes no predict call', () {
    testWidgets('disabled button + named missing inputs',
        (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(
              sensor: _sensor(), climate: _weatherFailNoStamp()),
        ),
      ));
      await tester.pumpAndSettle();

      final button = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Run New Analysis'),
      );
      expect(button.onPressed, isNull);

      expect(find.text('Missing inputs - analysis disabled'),
          findsOneWidget);
      expect(find.textContaining('temperature:'), findsOneWidget);
      expect(find.textContaining('humidity:'), findsOneWidget);
      // Tapping a disabled button would have thrown nothing; the point is
      // the button stays disabled so no /predict call can fire.
    });
  });

  group('f. zero probes block by name in the screen', () {
    testWidgets('zeroed N is named on the card', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(
              sensor: _sensor(n: 0), climate: _weatherOk()),
        ),
      ));
      await tester.pumpAndSettle();

      final button = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Run New Analysis'),
      );
      expect(button.onPressed, isNull);
      expect(find.textContaining('N: probe reading is 0'), findsOneWidget);
    });

    testWidgets('null sensor data blocks everything but never crashes',
        (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: await screenOf(
              sensor: null, climate: _weatherFailFreshSensor()),
        ),
      ));
      await tester.pumpAndSettle();

      final button = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Run New Analysis'),
      );
      expect(button.onPressed, isNull);
      expect(find.textContaining('no sensor reading reached the app'),
          findsNWidgets(4));
    });
  });
}
