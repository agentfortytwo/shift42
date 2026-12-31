import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';
import 'package:shift42/trainer_controller.dart';

Widget wrap(Widget child) => MaterialApp(
  home: Scaffold(body: Column(children: [child])),
);

void main() {
  group('ModeSwitch (in Settings)', () {
    testWidgets('shows Gears and ERG, no Off segment', (tester) async {
      final c = TrainerController();
      await tester.pumpWidget(wrap(ModeSwitch(controller: c)));
      expect(find.text('Gears'), findsOneWidget);
      expect(find.text('ERG'), findsOneWidget);
      expect(find.text('Off'), findsNothing);
    });

    testWidgets('Settings has mode switch on top and Resistance off button, '
        'disabled while disconnected', (tester) async {
      final c = TrainerController();
      await tester.pumpWidget(MaterialApp(home: SettingsScreen(controller: c)));
      expect(find.byType(ModeSwitch), findsOneWidget);
      expect(find.text('Resistance off'), findsOneWidget);
      await tester.tap(find.text('Resistance off'));
      await tester.pump();
      expect(c.resistanceOff, isFalse);
    });

    testWidgets('Resistance off button works connected, Gears re-engages', (
      tester,
    ) async {
      final c = TrainerController()
        ..connected = true
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      await tester.pumpWidget(MaterialApp(home: SettingsScreen(controller: c)));
      await tester.tap(find.text('Resistance off'));
      await tester.pump();
      expect(c.resistanceOff, isTrue);
      expect(find.text('Resistance off (active)'), findsOneWidget);

      // Same underlying mode (gears): tapping Gears must re-engage.
      await tester.tap(find.text('Gears'));
      await tester.pump();
      expect(c.resistanceOff, isFalse);
      expect(c.mode, RideMode.gears);
    });

    testWidgets('resistance off is visible on the home views', (tester) async {
      final c = TrainerController()
        ..connected = true
        ..resistanceOff = true;
      // Like HomeScreen: the view rebuilds on controller changes.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: c,
              builder: (_, _) => GearsView(controller: c),
            ),
          ),
        ),
      );
      expect(find.textContaining('Resistance off'), findsOneWidget);
      expect(find.textContaining('of 24'), findsNothing);
      // Shifting re-engages and the normal caption returns.
      c.shift(1);
      await tester.pump();
      expect(c.resistanceOff, isFalse);
      expect(find.textContaining('Resistance off'), findsNothing);
      expect(find.textContaining('of 24'), findsOneWidget);

      c.resistanceOff = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ErgView(controller: c)),
        ),
      );
      expect(find.textContaining('Resistance off'), findsOneWidget);
      c.dispose();
    });

    testWidgets('power line spans the full width under the gear row', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = TrainerController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GearsView(controller: c)),
        ),
      );
      expect(tester.getSize(find.byType(PowerLine)).width, 360);
    });
  });

  group('StatusBar pill', () {
    testWidgets('connected shows only the trainer name plus switch icon', (
      tester,
    ) async {
      final c = TrainerController()
        ..connected = true
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      await tester.pumpWidget(wrap(StatusBar(controller: c)));
      expect(find.text('KICKR CORE 86F0'), findsOneWidget);
      expect(find.textContaining('Connected to'), findsNothing);
      expect(find.byIcon(Icons.swap_horiz), findsOneWidget);
      expect(find.text('Disconnect'), findsNothing);
    });

    testWidgets('error status stays visible while connected', (tester) async {
      final c = TrainerController()
        ..connected = true
        ..deviceName = 'KICKR CORE 86F0'
        ..status =
            'Trainer did not accept the change. Check the connection '
            'and try again.';
      await tester.pumpWidget(wrap(StatusBar(controller: c)));
      expect(find.textContaining('Trainer did not accept'), findsOneWidget);
    });

    testWidgets('disconnected shows status text and Reconnect', (tester) async {
      final c = TrainerController()
        ..status = 'Disconnected. Tap Reconnect to ride again.';
      await tester.pumpWidget(wrap(StatusBar(controller: c)));
      expect(find.textContaining('Disconnected'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
    });
  });

  group('DataPanel', () {
    testWidgets('shows power, cadence, speed, distance and time', (
      tester,
    ) async {
      final c = TrainerController()
        ..connected = true
        ..powerWatts = 212
        ..cadenceRpm = 88
        ..virtualSpeedKmh = 34.2
        ..distanceKm = 12.4;
      await tester.pumpWidget(wrap(DataPanel(controller: c)));
      for (final label in ['POWER', 'CADENCE', 'SPEED', 'DISTANCE', 'TIME']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.textContaining('212'), findsOneWidget);
      expect(find.textContaining('12.4'), findsOneWidget);
      expect(find.textContaining('0:00'), findsOneWidget);
    });

    testWidgets('narrow width with large text scale does not overlap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = TrainerController()
        ..connected = true
        ..powerWatts = 212
        ..cadenceRpm = 88
        ..virtualSpeedKmh = 34.2
        ..distanceKm = 12.4;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 700),
              textScaler: TextScaler.linear(1.6),
            ),
            child: Scaffold(
              body: Column(children: [DataPanel(controller: c)]),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      // Every value cell stays inside the panel width.
      final panel = tester.getRect(find.byType(DataPanel));
      for (final text in ['34.2', '212', '12.4']) {
        final rect = tester.getRect(find.textContaining(text));
        expect(rect.left, greaterThanOrEqualTo(panel.left));
        expect(rect.right, lessThanOrEqualTo(panel.right));
      }
    });

    testWidgets('long-press resets distance', (tester) async {
      final c = TrainerController()..distanceKm = 12.4;
      await tester.pumpWidget(wrap(DataPanel(controller: c)));
      await tester.longPress(find.byType(DataPanel));
      await tester.pump();
      expect(c.distanceKm, 0);
    });
  });

  group('hasPlainConnectedStatus', () {
    test('true only for the plain connected status', () {
      final c = TrainerController()
        ..connected = true
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      expect(c.hasPlainConnectedStatus, isTrue);
      c.status = 'Trainer did not accept the change.';
      expect(c.hasPlainConnectedStatus, isFalse);
      c
        ..connected = false
        ..status = 'Connected to KICKR CORE 86F0';
      expect(c.hasPlainConnectedStatus, isFalse);
    });
  });

  group('GearsView / ErgView layout', () {
    // Narrow Android width: the big number must stay centred between
    // the buttons with a visible gap on both sides, never touching
    // the + button.
    Future<void> pumpNarrow(WidgetTester tester, Widget view) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SizedBox(height: 320, child: view)),
        ),
      );
    }

    void expectCentredWithGap(WidgetTester tester) {
      final number = tester.getRect(find.byType(RollingNumber));
      final minus = tester.getRect(
        find.ancestor(
          of: find.text('−'),
          matching: find.byType(GestureDetector),
        ),
      );
      final plus = tester.getRect(
        find.ancestor(
          of: find.text('+'),
          matching: find.byType(GestureDetector),
        ),
      );
      // Centre of the middle column of the 360-wide row.
      expect(number.center.dx, closeTo(180, 1));
      expect(number.left - minus.right, greaterThanOrEqualTo(8));
      expect(plus.left - number.right, greaterThanOrEqualTo(8));
      // Equal gaps: the number is not pushed to one side.
      expect(
        (number.left - minus.right) - (plus.left - number.right),
        closeTo(0, 1),
      );
    }

    testWidgets('gear 24 is centred with a gap to both buttons', (
      tester,
    ) async {
      final c = TrainerController()..gear = 24;
      await pumpNarrow(tester, GearsView(controller: c));
      expectCentredWithGap(tester);
    });

    testWidgets('single-digit gear is centred too', (tester) async {
      final c = TrainerController()..gear = 9;
      await pumpNarrow(tester, GearsView(controller: c));
      expectCentredWithGap(tester);
    });

    testWidgets('ERG 1000 watts is centred with a gap', (tester) async {
      final c = TrainerController()..targetWatts = 1000;
      await pumpNarrow(tester, ErgView(controller: c));
      expectCentredWithGap(tester);
    });
  });

  group('RollingNumber', () {
    Widget number(int value) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: RollingNumber(
            value: value,
            style: const TextStyle(fontSize: 80),
          ),
        ),
      ),
    );

    testWidgets('rolls to the new value and settles on it', (tester) async {
      await tester.pumpWidget(number(14));
      expect(find.bySemanticsLabel('14'), findsOneWidget);

      await tester.pumpWidget(number(15));
      await tester.pump(const Duration(milliseconds: 100));
      // Mid-roll both ones digits are visible (odometer effect), the
      // unchanged tens digit exists exactly once.
      expect(find.text('1'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('15'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('4'), findsNothing);

      // Rapid repeated shifts end on the latest value.
      await tester.pumpWidget(number(16));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(number(17));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(number(18));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('18'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('8'), findsOneWidget);
    });

    testWidgets('15 -> 16 rolls only the ones digit', (tester) async {
      await tester.pumpWidget(number(15));
      await tester.pumpWidget(number(16));
      await tester.pump(const Duration(milliseconds: 100));
      // The tens "1" stands still: it is in the tree exactly once, not
      // as an outgoing plus an incoming copy.
      expect(find.text('1'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('6'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('16'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('6'), findsOneWidget);
      expect(find.text('5'), findsNothing);
    });

    testWidgets('19 -> 20 rolls both digits', (tester) async {
      await tester.pumpWidget(number(19));
      await tester.pumpWidget(number(20));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('1'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('9'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('20'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(find.text('9'), findsNothing);
    });

    testWidgets('150 -> 155 rolls only the ones digit (ERG)', (tester) async {
      await tester.pumpWidget(number(150));
      await tester.pumpWidget(number(155));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('1'), findsOneWidget);
      // Tens "5" standing plus ones "5" rolling in.
      expect(find.text('5'), findsNWidgets(2));
      expect(find.text('0'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('155'), findsOneWidget);
      expect(find.text('0'), findsNothing);
    });

    testWidgets('9 -> 10 rolls the new tens place in, 10 -> 9 out', (
      tester,
    ) async {
      await tester.pumpWidget(number(9));
      final width9 = tester.getSize(find.byType(RollingNumber)).width;

      await tester.pumpWidget(number(10));
      await tester.pump(const Duration(milliseconds: 100));
      // New tens digit is rolling in, ones drum shows both digits.
      expect(find.text('1'), findsOneWidget);
      expect(find.text('9'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('10'), findsOneWidget);
      final width10 = tester.getSize(find.byType(RollingNumber)).width;
      expect(width10, greaterThan(width9));

      await tester.pumpWidget(number(9));
      await tester.pump(const Duration(milliseconds: 100));
      // Tens digit is still there, rolling out to blank.
      expect(find.text('1'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      expect(find.text('9'), findsOneWidget);

      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.bySemanticsLabel('9'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(find.text('0'), findsNothing);
      // Back to the single-digit width.
      expect(tester.getSize(find.byType(RollingNumber)).width, width9);
    });
  });
}
