import 'package:flutter_test/flutter_test.dart';
import 'package:nudge/main.dart';

void main() {
  testWidgets('Nudge smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const NudgeApp());
  });
}