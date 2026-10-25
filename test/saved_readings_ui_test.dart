// Dashboard banner and age-text rules for the saved-readings mode.
// Pure widget tests - no Firebase, the state comes in as plain values.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/services/alert_monitor_service.dart';
import 'package:smart_crop/widgets/saved_readings.dart';

MonitorLivenessState offline(int minutes) =>
    MonitorLivenessState(MonitorLiveness.offline, minutesAgo: minutes);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('(f) human-friendly age text', () {
    test('minutes / hours / days / unknown', () {
      expect(savedAgeText(null), 'age unknown'); // no stamp at all
      expect(savedAgeText(0), '<1 min'); // clamped future stamp
      expect(savedAgeText(3), '3 min');
      expect(savedAgeText(45), '45 min');
      expect(savedAgeText(60), '1 h');
      expect(savedAgeText(90), '1 h');
      expect(savedAgeText(1439), '23 h');
      expect(savedAgeText(1440), '1 day');
      expect(savedAgeText(2880), '2 days');
    });
  });

  group('(e) banner button flips the mode and clears the banner', () {
    testWidgets('offline state shows copy and button, flip shows the chip', (
      tester,
    ) async {
      final savedMode = ValueNotifier<bool>(false);
      var toggled = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsBannerView(
              state: offline(30),
              savedMode: savedMode,
              onEnableSaved: () {
                toggled = true;
                savedMode.value = true;
              },
            ),
          ),
        ),
      );

      expect(
        find.text('Sensor offline: last data 30 min old. Alerts paused.'),
        findsOneWidget,
        reason: 'decision 4 copy with the human-friendly age',
      );
      final button = find.text('Use saved readings');
      expect(button, findsOneWidget);

      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(toggled, isTrue, reason: 'the button flips the setting');
      expect(
        find.text('Sensor offline: last data 30 min old. Alerts paused.'),
        findsNothing,
        reason: 'banner is cleared as soon as saved mode is on',
      );
      expect(
        find.text('Saved readings · 30 min old'),
        findsOneWidget,
        reason: 'the label takes over from the banner',
      );
      expect(find.text('Use saved readings'), findsNothing);
    });

    testWidgets('unverified state copy also offers the button', (tester) async {
      final savedMode = ValueNotifier<bool>(false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsBannerView(
              state: const MonitorLivenessState(MonitorLiveness.unverified),
              savedMode: savedMode,
              onEnableSaved: () => savedMode.value = true,
            ),
          ),
        ),
      );

      expect(
        find.text('No live sensor data yet. Alerts paused.'),
        findsOneWidget,
      );
      expect(find.text('Use saved readings'), findsOneWidget);
    });

    testWidgets('saved liveness shows the chip even before the mode flips', (
      tester,
    ) async {
      final savedMode = ValueNotifier<bool>(false);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsBannerView(
              state: const MonitorLivenessState.saved(minutesAgo: 75),
              savedMode: savedMode,
              onEnableSaved: () {},
            ),
          ),
        ),
      );

      expect(find.text('Saved readings · 1 h old'), findsOneWidget);
      expect(find.text('Use saved readings'), findsNothing);
    });

    testWidgets('live state renders nothing', (tester) async {
      final savedMode = ValueNotifier<bool>(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsBannerView(
              state: const MonitorLivenessState.fresh(),
              savedMode: savedMode,
              onEnableSaved: () {},
            ),
          ),
        ),
      );

      expect(find.byType(SavedReadingsChip), findsNothing);
      expect(find.text('Use saved readings'), findsNothing);
    });

    testWidgets('unknown age on the chip (replay, no stamp)', (tester) async {
      final savedMode = ValueNotifier<bool>(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsBannerView(
              state: const MonitorLivenessState.saved(),
              savedMode: savedMode,
              onEnableSaved: () {},
            ),
          ),
        ),
      );

      expect(find.text('Saved readings · age unknown'), findsOneWidget);
    });
  });

  group('(g) secondary-screen labels', () {
    testWidgets('saved mode shows the age label on the stored data', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsLabel(
              savedMode: ValueNotifier<bool>(true),
              stateOverride: const MonitorLivenessState.saved(minutesAgo: 1500),
            ),
          ),
        ),
      );

      // 1500 minutes = 25 h -> 1 day.
      expect(find.text('Saved readings · 1 day old'), findsOneWidget);
    });

    testWidgets('label hidden while the feed is live', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SavedReadingsLabel(
              savedMode: ValueNotifier<bool>(true),
              stateOverride: const MonitorLivenessState.fresh(),
            ),
          ),
        ),
      );

      expect(find.byType(SavedReadingsChip), findsNothing);
    });
  });
}
