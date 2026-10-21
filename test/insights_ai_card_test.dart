import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_crop/screens/insights_tab.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('AI card shows no hardcoded crop or match score (item k)',
      (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: InsightsTab(sensorData: null, crop: 'ricewater'),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // A fictitious crop name: any "Wheat" or "92%" left on the AI card
    // would now be impossible to explain away as wheat's real result.
    expect(find.text('AI Crop Prediction'), findsOneWidget);
    expect(find.textContaining('Wheat ·'), findsNothing);
    expect(find.textContaining('92%'), findsNothing);
    expect(find.text('Tap to get a suggestion'), findsOneWidget);
  });
}
