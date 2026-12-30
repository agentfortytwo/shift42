import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';
import 'package:shift42/trainer_controller.dart';

Widget wrap(Widget child) => MaterialApp(
  home: Scaffold(body: Column(children: [child])),
);

void main() {
  group('ModeSwitch', () {
    testWidgets('shows Gears, ERG and Off segments', (tester) async {
      final c = TrainerController();
      await tester.pumpWidget(wrap(ModeSwitch(controller: c)));
      expect(find.text('Gears'), findsOneWidget);
      expect(find.text('ERG'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
    });

    testWidgets('Off segment is disabled while disconnected', (tester) async {
      final c = TrainerController();
      await tester.pumpWidget(wrap(ModeSwitch(controller: c)));
      await tester.tap(find.text('Off'));
      await tester.pump();
      expect(c.resistanceOff, isFalse);
    });

    testWidgets('tapping Off turns resistance off, Gears re-engages', (
      tester,
    ) async {
      final c = TrainerController()
        ..connected = true
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      await tester.pumpWidget(
        wrap(
          ListenableBuilder(
            listenable: c,
            builder: (context, _) => ModeSwitch(controller: c),
          ),
        ),
      );
      await tester.tap(find.text('Off'));
      await tester.pump();
      expect(c.resistanceOff, isTrue);

      // Same underlying mode (gears): tapping Gears must re-engage.
      await tester.tap(find.text('Gears'));
      await tester.pump();
      expect(c.resistanceOff, isFalse);
      expect(c.mode, RideMode.gears);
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
      expect(find.text('14'), findsOneWidget);

      await tester.pumpWidget(number(15));
      await tester.pump(const Duration(milliseconds: 100));
      // Mid-roll both numbers are visible (odometer effect).
      expect(find.text('15'), findsOneWidget);
      expect(find.text('14'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.text('15'), findsOneWidget);
      expect(find.text('14'), findsNothing);

      // Rapid repeated shifts end on the latest value.
      await tester.pumpWidget(number(16));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(number(17));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpWidget(number(18));
      await tester.pumpAndSettle();
      expect(find.text('18'), findsOneWidget);
    });
  });
}
