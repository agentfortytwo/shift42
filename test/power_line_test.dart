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

    test('auto-pause after 10 s at 0 W, resumes on pedalling', () {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed)
        ..connected = true;
      c.debugSimulatePower(150);
      expect(c.isRideTimerRunning, isTrue);
      elapsed += const Duration(seconds: 60);
      c.debugSimulatePower(0);
      // Short coasting still counts.
      elapsed += const Duration(seconds: 9);
      c.checkAutoPause();
      expect(c.isRideTimerRunning, isTrue);
      elapsed += const Duration(seconds: 2);
      c.checkAutoPause();
      expect(c.isRideTimerRunning, isFalse);
      expect(c.powerPulseActive, isFalse);
      final pausedAt = c.rideTime;
      elapsed += const Duration(minutes: 10);
      expect(c.rideTime, pausedAt);
      c.debugSimulatePower(120);
      expect(c.isRideTimerRunning, isTrue);
      expect(c.powerPulseActive, isTrue);
      elapsed += const Duration(seconds: 30);
      expect(c.rideTime, pausedAt + const Duration(seconds: 30));
      c.dispose();
    });

    test('ping ring expands and fades, clearly visible', () {
      final start = pingRing(0);
      final mid = pingRing(0.5);
      final end = pingRing(0.99);
      expect(start.radius, 6);
      expect(start.alpha, closeTo(0.9, 0.001));
      expect(mid.radius, greaterThan(start.radius));
      expect(end.radius, greaterThan(20));
      expect(end.alpha, lessThan(0.05));
      // Second ring half a cycle later wraps around.
      expect(pingRing(1.25).radius, pingRing(0.25).radius);
    });

    testWidgets('ping phase advances while pedalling', (tester) async {
      final c = TrainerController()..connected = true;
      c.debugSimulatePower(180);
      expect(c.powerPulseActive, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GearsView(controller: c)),
        ),
      );
      double phase() {
        final paint = tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(PowerLine),
            matching: find.byType(CustomPaint),
          ),
        );
        return (paint.painter! as PowerLinePainter).pingPhase;
      }

      final first = phase();
      await tester.pump(const Duration(milliseconds: 300));
      expect(phase(), isNot(first));
      // Taller line area after shortening the buttons.
      expect(tester.getSize(find.byType(PowerLine)).height, 72);
      c.dispose();
    });
  });
}
