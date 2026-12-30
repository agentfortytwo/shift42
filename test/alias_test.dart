import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';
import 'package:shift42/trainer_controller.dart';

void main() {
  group('normalizeTrainerAlias', () {
    test('trims and keeps a normal name', () {
      expect(normalizeTrainerAlias('  Basement '), 'Basement');
    });

    test('empty or blank means no alias', () {
      expect(normalizeTrainerAlias(null), isNull);
      expect(normalizeTrainerAlias(''), isNull);
      expect(normalizeTrainerAlias('   '), isNull);
    });

    test('caps the length', () {
      final alias = normalizeTrainerAlias('x' * 40);
      expect(alias, hasLength(maxTrainerAliasLength));
    });
  });

  group('trainerDisplayName', () {
    test('alias wins, Bluetooth name is the fallback', () {
      expect(
        trainerDisplayName(alias: 'Garage', bluetoothName: 'KICKR CORE 86F0'),
        'Garage',
      );
      expect(
        trainerDisplayName(alias: null, bluetoothName: 'KICKR CORE 86F0'),
        'KICKR CORE 86F0',
      );
      expect(
        trainerDisplayName(alias: '  ', bluetoothName: 'KICKR CORE 86F0'),
        'KICKR CORE 86F0',
      );
    });
  });

  group('controller aliases', () {
    test('each trainer keeps its own alias, clearing restores fallback', () {
      final c = TrainerController();
      c.setTrainerAliasFor('trainer-a', 'Basement');
      c.setTrainerAliasFor('trainer-b', 'Garage');
      expect(c.trainerAlias('trainer-a'), 'Basement');
      expect(c.trainerAlias('trainer-b'), 'Garage');
      expect(c.displayNameFor('trainer-a', 'KICKR CORE 86F0'), 'Basement');
      expect(
        c.displayNameFor('trainer-c', 'KICKR CORE 1234'),
        'KICKR CORE 1234',
      );

      c.setTrainerAliasFor('trainer-a', '');
      expect(c.trainerAlias('trainer-a'), isNull);
      expect(
        c.displayNameFor('trainer-a', 'KICKR CORE 86F0'),
        'KICKR CORE 86F0',
      );
      // The other trainer is untouched.
      expect(c.trainerAlias('trainer-b'), 'Garage');
    });

    test('current trainer alias follows the connected trainer', () {
      final c = TrainerController()
        ..connected = true
        ..deviceId = 'trainer-a'
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      expect(c.connectedDisplayName, 'KICKR CORE 86F0');
      c.setCurrentTrainerAlias('CORE 2');
      expect(c.currentTrainerAlias, 'CORE 2');
      expect(c.connectedDisplayName, 'CORE 2');
    });
  });

  group('TrainerNameField', () {
    Widget wrap(TrainerController c) => MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: c,
          builder: (context, _) => Column(
            children: [
              StatusBar(controller: c),
              TrainerNameField(controller: c),
            ],
          ),
        ),
      ),
    );

    testWidgets('chip sets the alias and the pill shows it', (tester) async {
      final c = TrainerController()
        ..connected = true
        ..deviceId = 'trainer-a'
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      await tester.pumpWidget(wrap(c));
      expect(
        find.descendant(
          of: find.byType(StatusBar),
          matching: find.text('KICKR CORE 86F0'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(ActionChip, 'Garage'));
      await tester.pump();
      expect(c.currentTrainerAlias, 'Garage');
      // Pill shows the alias instead of the Bluetooth name (which
      // remains only as the field's hint text).
      expect(
        find.descendant(
          of: find.byType(StatusBar),
          matching: find.text('Garage'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(StatusBar),
          matching: find.text('KICKR CORE 86F0'),
        ),
        findsNothing,
      );
    });

    testWidgets('typing a name saves it, clearing restores Bluetooth name', (
      tester,
    ) async {
      final c = TrainerController()
        ..connected = true
        ..deviceId = 'trainer-a'
        ..deviceName = 'KICKR CORE 86F0'
        ..status = 'Connected to KICKR CORE 86F0';
      await tester.pumpWidget(wrap(c));

      await tester.enterText(find.byType(TextField), 'Pain cave');
      // Debounced save.
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.currentTrainerAlias, 'Pain cave');

      await tester.enterText(find.byType(TextField), '');
      await tester.pump(const Duration(milliseconds: 500));
      expect(c.currentTrainerAlias, isNull);
      expect(
        find.descendant(
          of: find.byType(StatusBar),
          matching: find.text('KICKR CORE 86F0'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('disabled without a connected or saved trainer', (
      tester,
    ) async {
      final c = TrainerController();
      await tester.pumpWidget(wrap(c));
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isFalse);
      expect(
        find.text('Connect to a trainer first to name it.'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(ActionChip, 'Office'));
      await tester.pump();
      expect(c.currentTrainerAlias, isNull);
    });
  });
}
