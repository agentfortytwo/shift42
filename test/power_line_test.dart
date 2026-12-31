import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shift42/main.dart';
import 'package:shift42/power_line.dart';
import 'package:shift42/trainer_controller.dart';

void main() {
  group('rollingMeanPower', () {
    test('averages the last two seconds, time-weighted', () {
      final raw = [
        const PowerSample(Duration.zero, 100),
        const PowerSample(Duration(seconds: 1), 200),
      ];
      // 100 W for 1 s, then 200 W for 1 s.
      expect(rollingMeanPower(raw, const Duration(seconds: 2)), 150);
    });

    test('old spikes fall out of the window', () {
      final raw = [
        const PowerSample(Duration.zero, 400),
        const PowerSample(Duration(seconds: 1), 100),
      ];
      expect(rollingMeanPower(raw, const Duration(seconds: 3)), 100);
    });

    test('empty is zero', () {
      expect(rollingMeanPower([], Duration.zero), 0);
    });
  });

  group('powerScaleMax', () {
    test('floor of 200 W for gentle riding', () {
      expect(powerScaleMax([0, 80, 120]), 200);
    });

    test('peak rounded up to the next 50 W', () {
      expect(powerScaleMax([212]), 250);
      expect(powerScaleMax([300]), 300);
    });
  });

  group('PowerHistory', () {
    test('smooths and prunes to the last minute', () {
      final h = PowerHistory();
      h.add(Duration.zero, 0);
      h.add(const Duration(seconds: 1), 200);
      // 2 s mean at t=1: 0 W held 1 s, 200 W just arrived.
      expect(h.currentWatts, 0);
      h.add(const Duration(seconds: 2), 200);
      expect(h.currentWatts, 100);
      h.add(const Duration(seconds: 70), 200);
      expect(h.samples.first.at, const Duration(seconds: 70));
      expect(h.scaleMaxAt(const Duration(seconds: 70)), 200);
    });
  });

  group('PowerLine widget', () {
    testWidgets('logo next to title, line under gear number', (tester) async {
      final c = TrainerController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              title: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Shift42Mark(size: 32),
                  SizedBox(width: 10),
                  Text('Shift42'),
                ],
              ),
            ),
            body: GearsView(controller: c),
          ),
        ),
      );
      expect(find.byType(Shift42Mark), findsOneWidget);
      expect(find.text('Shift42'), findsOneWidget);
      expect(find.byType(PowerLine), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pulse only while pedalling with timer running', (
      tester,
    ) async {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed)
        ..connected = true;
      expect(c.powerPulseActive, isFalse);
      c.debugSimulatePower(180);
      expect(c.powerPulseActive, isTrue);
      expect(c.smoothedPowerWatts, greaterThanOrEqualTo(0));
      c.debugSimulatePower(0);
      expect(c.powerPulseActive, isFalse);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ErgView(controller: c)),
        ),
      );
      expect(find.byType(PowerLine), findsOneWidget);
      elapsed += const Duration(seconds: 5);
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      c.dispose();
    });
  });
}
