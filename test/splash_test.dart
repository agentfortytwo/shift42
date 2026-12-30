import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';

void main() {
  testWidgets('splash shows logo, then fades away', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Stack(children: [Text('home'), SplashOverlay()])),
    );
    expect(find.byType(Shift42Mark), findsOneWidget);

    // Mid-animation: still visible (chevron clicks happen here).
    await tester.pump(const Duration(milliseconds: 1100));
    expect(find.byType(Shift42Mark), findsOneWidget);

    // After the full animation the overlay is gone.
    await tester.pump(const Duration(milliseconds: 1000));
    expect(find.byType(Shift42Mark), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('tap skips the splash', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Stack(children: [SplashOverlay()])),
    );
    await tester.tap(find.byType(SplashOverlay));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(Shift42Mark), findsNothing);
  });
}
