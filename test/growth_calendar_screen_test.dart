import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/models/crop_stage.dart';
import 'package:smart_crop/models/sensor_data.dart';
import 'package:smart_crop/screens/growth_calendar_screen.dart';
import 'package:smart_crop/screens/insights_tab.dart';

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _daysAgo(int days) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day)
      .subtract(Duration(days: days));
}

const _sensor = SensorData(
  airHumidity: 55,
  airTemp: 28,
  ec: 1.2,
  k: 120,
  n: 80,
  p: 40,
  rainPercent: 0,
  soilHumidity: 50,
  soilMoisturePercent: 45,
  soilTemp: 24,
  pH: 6.8,
);

Future<void> _pump(WidgetTester tester, String crop,
    {SensorData? sensorData}) async {
  await tester.pumpWidget(MaterialApp(
    home: GrowthCalendarScreen(crop: crop, sensorData: sensorData),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('wheat with a saved date shows the active stage', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(30)),
      'province': 'punjab',
    });

    await _pump(tester, 'wheat', sensorData: _sensor);

    expect(find.text('Growth Calendar'), findsOneWidget);
    expect(find.textContaining('Day 30 of ~160'), findsOneWidget);
    expect(find.text('Crown root initiation'), findsWidgets);
    expect(find.text('Set a sowing date'), findsNothing);
  });

  testWidgets('flooded rice renders an active stage', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_rice': _iso(_daysAgo(20)),
    });

    await _pump(tester, 'rice');

    expect(find.textContaining('Day 20 of ~'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('apple needs no date and tracks by month', (tester) async {
    await _pump(tester, 'apple');

    expect(find.text('Tracked by month'), findsOneWidget);
    expect(find.text('Set a sowing date'), findsNothing);
    expect(find.textContaining('of ~'), findsNothing);
  });

  testWidgets('maize uses the stored season length', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_maize': _iso(_daysAgo(10)),
      'season_variant_maize': 'Autumn',
    });

    await _pump(tester, 'maize');

    // Autumn is 115 days, not the 125-day default.
    expect(find.textContaining('Day 10 of ~115'), findsOneWidget);
  });

  testWidgets('tomato guesses the season from the date', (tester) async {
    final date = _daysAgo(10);
    SharedPreferences.setMockInitialValues({
      'sowing_date_tomato': _iso(date),
    });
    final profile = profileFor('tomato')!;
    final guessed = profile.suggestedVariantForDate(date)?.name;
    final expected = profile.durationForVariant(guessed);

    await _pump(tester, 'tomato');

    expect(find.textContaining('Day 10 of ~$expected'), findsOneWidget);
  });

  testWidgets('banana past its first bunch still produces', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_banana': _iso(_daysAgo(401)),
    });

    await _pump(tester, 'banana');

    expect(find.text('Still producing'), findsOneWidget);
  });

  testWidgets('a crop with no calendar is explained, not crashed',
      (tester) async {
    await _pump(tester, 'millet');

    expect(find.text('No stage calendar for Millet'), findsOneWidget);
  });

  testWidgets('no saved date asks for one', (tester) async {
    await _pump(tester, 'wheat');

    expect(find.text('Set a sowing date'), findsOneWidget);
  });

  testWidgets('a future date is planned, not an error', (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(-10)),
    });

    await _pump(tester, 'wheat');

    expect(find.text('Sowing planned in 10 days'), findsOneWidget);
  });

  testWidgets('a date past the cycle says the harvest window ended',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(161)),
    });

    await _pump(tester, 'wheat');

    expect(find.text('Expected harvest window has ended'), findsOneWidget);
  });

  testWidgets('switching crop on the same screen reloads its settings',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(30)),
    });

    await _pump(tester, 'wheat');
    expect(find.textContaining('Day 30 of ~160'), findsOneWidget);

    await _pump(tester, 'maize');
    expect(find.textContaining('Day 30 of ~160'), findsNothing);
    expect(find.text('Set a sowing date'), findsOneWidget);
    expect(find.text('Maize'), findsWidgets);
  });

  testWidgets('the calendar fits a 320dp screen at 2x text', (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(30)),
      'province': 'punjab',
    });

    await _pump(tester, 'wheat', sensorData: _sensor);

    expect(find.text('Growth Calendar'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the perennial card fits a 320dp screen at 2x text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await _pump(tester, 'apple');

    expect(find.text('Tracked by month'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Insights entry is renamed and refreshes on crop change',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'sowing_date_wheat': _iso(_daysAgo(30)),
    });

    Widget tab(String crop) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: InsightsTab(sensorData: null, crop: crop),
            ),
          ),
        );

    await tester.pumpWidget(tab('wheat'));
    await tester.pumpAndSettle();

    expect(find.text('Growth Calendar'), findsOneWidget);
    expect(find.text('Growth Stage Tracker'), findsNothing);
    expect(find.text('Crown root initiation'), findsOneWidget);

    await tester.pumpWidget(tab('maize'));
    await tester.pumpAndSettle();

    // The wheat stage must not linger on the maize entry.
    expect(find.text('Crown root initiation'), findsNothing);
    expect(find.text('Set sowing date'), findsOneWidget);
  });
}
