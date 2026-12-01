import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/widgets/weather_location_name.dart';

void main() {
  testWidgets('shows the saved weather location name', (tester) async {
    SharedPreferences.setMockInitialValues({
      'field_latitude': 34.1463,
      'field_longitude': 73.2117,
      'field_location_name': 'Abbottabad, Khyber Pakhtunkhwa',
    });

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: WeatherLocationName()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Abbottabad, Khyber Pakhtunkhwa'), findsOneWidget);
  });

  testWidgets('shows a fallback when no weather location is set',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: WeatherLocationName()),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Location unavailable'), findsOneWidget);
  });

  testWidgets('long names wrap without overflow on a narrow screen',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'field_latitude': 34.1463,
      'field_longitude': 73.2117,
      'field_location_name':
          'A very long location name, Khyber Pakhtunkhwa, Pakistan',
    });

    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(2.0)),
        child: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: WeatherLocationName(
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
      find.text('A very long location name, Khyber Pakhtunkhwa, Pakistan'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
