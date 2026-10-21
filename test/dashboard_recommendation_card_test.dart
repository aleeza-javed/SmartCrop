import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_crop/screens/dashboard_screen.dart';

void main() {
  testWidgets('recommend-crop card shows a call to action, not a made-up '
      'result', (WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: AiRecommendationCard(crop: 'wheat'),
      ),
    ));

    // The card names the active crop (that is real app state), but the
    // suggestion score must not pretend to exist before a prediction ran.
    expect(find.text('92% Match'), findsNothing);
    expect(find.textContaining('Match'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    expect(find.text('View suggestions'), findsOneWidget);
  });
}
