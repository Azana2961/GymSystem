import 'package:flutter_test/flutter_test.dart';
import 'package:tablet_app/main.dart';

void main() {
  testWidgets('Tablet Kiosk App smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const GymWindowsTabletKioskApp());
    expect(find.byType(GymWindowsTabletKioskApp), findsOneWidget);
  });
}
