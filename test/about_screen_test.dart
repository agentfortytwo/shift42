import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';

void main() {
  testWidgets('About screen shows name, version and links', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AboutScreen()));
    expect(find.text('Shift42'), findsOneWidget);
    expect(
      find.text('Version $appVersion · Build $appBuildNumber'),
      findsOneWidget,
    );
    expect(find.textContaining('Michael Jordan'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Made by AgentFortyTwo'), 100);
    expect(find.text('Made by AgentFortyTwo'), findsOneWidget);
    for (final link in ['Website', 'GitHub / Support', 'Privacy Policy']) {
      await tester.scrollUntilVisible(find.text(link), 100);
      expect(find.text(link), findsOneWidget);
    }
    await tester.scrollUntilVisible(
      find.text('Not affiliated with Wahoo or Zwift.'),
      100,
    );
    expect(find.text('Not affiliated with Wahoo or Zwift.'), findsOneWidget);
  });
}
