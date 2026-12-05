import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:exam_planner/main.dart';

void main() {
  testWidgets('renders the local exam planner workflow', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ExamPlannerApp());

    expect(find.text('Exam Planner'), findsOneWidget);
    expect(find.text('Make room for what matters.'), findsOneWidget);
    expect(find.text('Review timetable'), findsOneWidget);
    expect(
      find.text('Gemini is never used unless you enable the fallback.'),
      findsOneWidget,
    );
    expect(
      find.text('Use Gemini if local parsing can’t read the timetable'),
      findsOneWidget,
    );
    final geminiSwitch = find.byType(SwitchListTile);
    expect(tester.widget<SwitchListTile>(geminiSwitch).value, isFalse);
    await tester.ensureVisible(geminiSwitch);
    await tester.tap(geminiSwitch);
    await tester.pumpAndSettle();
    expect(find.text('Gemini opt-in'), findsOneWidget);
    expect(
      find.text('Gemini is used only if local parsing fails.'),
      findsOneWidget,
    );
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();
    expect(find.text('Gemini API'), findsOneWidget);
    expect(find.text('Gemini model'), findsOneWidget);
  });

  testWidgets('keeps the app bar title visible on a phone-sized screen', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const ExamPlannerApp());

    expect(find.text('Exam Planner'), findsOneWidget);
    expect(find.byTooltip('Local & private'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
