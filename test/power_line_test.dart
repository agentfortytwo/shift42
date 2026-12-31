import 'dart:ui' as ui;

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

  group('powerLineHeadGeometry', () {
    test('dot keeps a clear gap to the label from t=0', () {
      // Widest label "1000 W" at 12 pt is roughly 45 px; the
      // geometry must hold for 0 W and three digits alike, since
      // the reserve never depends on the current value.
      for (final width in [320.0, 360.0, 393.0]) {
        final g = powerLineHeadGeometry(width: width, labelWidth: 45);
        expect(g.labelX - g.headX, greaterThanOrEqualTo(18));
        expect(g.labelX + 45, lessThanOrEqualTo(width));
        expect(g.headX, greaterThan(0));
      }
    });

    test('large text scale widens the reserve, gap stays', () {
      final normal = powerLineHeadGeometry(width: 360, labelWidth: 45);
      final large = powerLineHeadGeometry(width: 360, labelWidth: 90);
      expect(large.headX, lessThan(normal.headX));
      expect(large.labelX - large.headX, greaterThanOrEqualTo(18));
      expect(large.labelX + 90, lessThanOrEqualTo(360));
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
      // 3 s mean at t=1: 0 W held 1 s, 200 W just arrived.
      expect(h.currentWatts, 0);
      h.add(const Duration(seconds: 2), 200);
      // Mean is 100 W, EMA still on its way there: clearly below.
      expect(h.currentWatts, greaterThan(30));
      expect(h.currentWatts, lessThan(80));
      h.add(const Duration(seconds: 70), 200);
      expect(h.samples.first.at, const Duration(seconds: 70));
      expect(h.scaleMaxAt(const Duration(seconds: 70)), 200);
    });

    test('step response is slow: no wobble, settles in ~3 s', () {
      final h = PowerHistory();
      h.add(Duration.zero, 0);
      // Jump to 300 W, packets every 250 ms.
      for (var i = 1; i <= 4; i++) {
        h.add(Duration(milliseconds: 250 * i), 300);
      }
      // After 1 s the smoothed value is still well below target.
      expect(h.currentWatts, greaterThan(40));
      expect(h.currentWatts, lessThan(180));
      for (var i = 5; i <= 24; i++) {
        h.add(Duration(milliseconds: 250 * i), 300);
      }
      // After 6 s it has settled near 300 W.
      expect(h.currentWatts, greaterThan(270));
      expect(h.currentWatts, lessThanOrEqualTo(300));
    });

    test('head value held between packets, sinks only on real gap', () {
      final h = PowerHistory();
      for (var i = 0; i <= 12; i++) {
        h.add(Duration(milliseconds: 250 * i), 200);
      }
      final head = h.currentWatts;
      // Normal packet gap: no decay saw-tooth.
      expect(h.currentWattsAt(const Duration(milliseconds: 3400)), head);
      expect(h.currentWattsAt(const Duration(milliseconds: 4400)), head);
      // Long gap (disconnect): sinks toward zero.
      expect(
        h.currentWattsAt(const Duration(seconds: 8)),
        lessThan(head * 0.5),
      );
      expect(h.currentWattsAt(const Duration(seconds: 30)), 0);
    });

    test('scale is sticky instead of jumping with the peak', () {
      final h = PowerHistory();
      for (var i = 0; i <= 12; i++) {
        h.add(Duration(milliseconds: 250 * i), 400);
      }
      expect(h.scaleMaxAt(Duration.zero), 200);
      final first = h.scaleMaxAt(const Duration(seconds: 3));
      final later = h.scaleMaxAt(const Duration(milliseconds: 3500));
      // Rising toward the peak scale, at most 60 W per second.
      expect(later - first, lessThanOrEqualTo(30));
      expect(later, greaterThan(first));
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
      // Still pedalling at t=60 (packets kept arriving), then coast.
      c.debugSimulatePower(150);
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
      // The power line freezes with the timer.
      expect(c.isAutoPaused, isTrue);
      final frozenNow = c.powerLineNow;
      final frozenSamples = c.powerSamples.length;
      elapsed += const Duration(minutes: 10);
      expect(c.rideTime, pausedAt);
      expect(c.powerLineNow, frozenNow);
      // 0 W packets during the pause add nothing.
      c.debugSimulatePower(0);
      expect(c.powerSamples.length, frozenSamples);
      expect(c.powerLineNow, frozenNow);
      c.debugSimulatePower(120);
      expect(c.isAutoPaused, isFalse);
      // Resume continues where the line froze: no jump, no gap.
      expect(c.powerLineNow, frozenNow);
      expect(c.isRideTimerRunning, isTrue);
      expect(c.powerPulseActive, isTrue);
      elapsed += const Duration(seconds: 30);
      expect(c.rideTime, pausedAt + const Duration(seconds: 30));
      expect(c.powerLineNow, frozenNow + const Duration(seconds: 30));
      c.dispose();
    });

    test('one ping ring expands, fades, then rests', () {
      final start = pingRing(0);
      final mid = pingRing(0.35);
      final end = pingRing(0.69);
      expect(start.radius, 6);
      expect(start.alpha, closeTo(0.9, 0.001));
      expect(mid.radius, greaterThan(start.radius));
      expect(end.radius, greaterThan(20));
      expect(end.alpha, lessThan(0.05));
      // Rest of the cycle: no ring, no permanent pulsing.
      expect(pingRing(0.85).alpha, 0);
      expect(pingRing(0.99).alpha, 0);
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
      // Line area plus clear gap to the data panel below.
      expect(tester.getSize(find.byType(PowerLine)).height, 92);
      c.dispose();
    });
    testWidgets('watt label is smoothed and updates at most 2x/s', (
      tester,
    ) async {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed)
        ..connected = true;
      for (var i = 0; i < 8; i++) {
        c.debugSimulatePower(300);
        elapsed += const Duration(seconds: 1);
      }
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GearsView(controller: c)),
        ),
      );
      PowerLinePainter painter() =>
          tester
                  .widget<CustomPaint>(
                    find.descendant(
                      of: find.byType(PowerLine),
                      matching: find.byType(CustomPaint),
                    ),
                  )
                  .painter!
              as PowerLinePainter;
      // Label shows the smoothed value, not the raw 300 W.
      expect(painter().labelWatts, c.smoothedPowerWatts.round());
      expect(painter().headWatts, c.smoothedPowerWatts);
      final labelBefore = painter().labelWatts;
      // Power drops, but within 500 ms the label must not change.
      c.debugSimulatePower(0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(painter().labelWatts, labelBefore);
      // After 500 ms on the power-line clock it follows, smoothed.
      elapsed += const Duration(milliseconds: 600);
      c.debugSimulatePower(0);
      await tester.pump(const Duration(milliseconds: 100));
      expect(painter().labelWatts, c.smoothedPowerWatts.round());
      expect(painter().labelWatts, lessThan(labelBefore));
      c.dispose();
    });

    testWidgets('ERG and gear captions centred, one line, narrow width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = TrainerController()..connected = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ErgView(controller: c)),
        ),
      );
      final ergCaption = find.text('watts · hold −/+ for bigger jumps');
      expect(ergCaption, findsOneWidget);
      expect(tester.widget<Text>(ergCaption).maxLines, 1);
      expect(tester.getCenter(ergCaption).dx, closeTo(160, 1));
      // Nothing of the caption hides behind the buttons: its box
      // stays inside the middle column (buttons end/start ~88/232).
      final ergRect = tester.getRect(ergCaption);
      expect(ergRect.left, greaterThanOrEqualTo(88));
      expect(ergRect.right, lessThanOrEqualTo(232));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GearsView(controller: c)),
        ),
      );
      final gearCaption = find.textContaining('of 24');
      expect(tester.widget<Text>(gearCaption).maxLines, 1);
      expect(tester.getCenter(gearCaption).dx, closeTo(160, 1));
      expect(tester.takeException(), isNull);
      c.dispose();
    });

    test('painter survives label taller than the line box', () {
      // Very large system text scale: label height > box height
      // must not make clamp throw (lower bound above upper bound).
      final painter = PowerLinePainter(
        samples: const [PowerSample(Duration.zero, 100)],
        now: Duration.zero,
        scaleMax: 200,
        headWatts: 100,
        labelWatts: 100,
        pulseActive: true,
        pingPhase: 0.2,
        textScaler: const TextScaler.linear(10),
      );
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      expect(() => painter.paint(canvas, const Size(360, 72)), returnsNormally);
      recorder.endRecording().dispose();
    });

    testWidgets('huge text scale does not crash the power line', (
      tester,
    ) async {
      final c = TrainerController()..connected = true;
      c.debugSimulatePower(180);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 800),
              textScaler: TextScaler.linear(4),
            ),
            child: Scaffold(body: GearsView(controller: c)),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      c.dispose();
    });

    test('auto-pause when data stops arriving entirely', () {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed)
        ..connected = true;
      c.debugSimulatePower(150);
      expect(c.isRideTimerRunning, isTrue);
      // No more packets at all: the 1 s tick's check must pause.
      elapsed += const Duration(seconds: 9);
      c.checkAutoPause();
      expect(c.isRideTimerRunning, isTrue);
      elapsed += const Duration(seconds: 2);
      c.checkAutoPause();
      expect(c.isRideTimerRunning, isFalse);
      expect(c.isAutoPaused, isTrue);
      // Resume on pedalling again.
      c.debugSimulatePower(120);
      expect(c.isAutoPaused, isFalse);
      expect(c.isRideTimerRunning, isTrue);
      c.dispose();
    });

    testWidgets('animation rests while idle, disconnected, auto-paused', (
      tester,
    ) async {
      var elapsed = Duration.zero;
      final c = TrainerController(elapsedProvider: () => elapsed)
        ..connected = true;
      // Connected but idle (0 W, timer never started): static.
      c.debugSimulatePower(0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: GearsView(controller: c)),
        ),
      );
      double phase() =>
          (tester
                      .widget<CustomPaint>(
                        find.descendant(
                          of: find.byType(PowerLine),
                          matching: find.byType(CustomPaint),
                        ),
                      )
                      .painter!
                  as PowerLinePainter)
              .pingPhase;
      final idlePhase = phase();
      await tester.pump(const Duration(milliseconds: 500));
      expect(phase(), idlePhase);

      // Pedalling: phase advances.
      c.debugSimulatePower(180);
      await tester.pump(const Duration(milliseconds: 100));
      final ridingPhase = phase();
      await tester.pump(const Duration(milliseconds: 300));
      expect(phase(), isNot(ridingPhase));

      // Auto-pause freezes animation with the line.
      c.debugSimulatePower(0);
      elapsed += const Duration(seconds: 11);
      c.checkAutoPause();
      expect(c.isAutoPaused, isTrue);
      await tester.pump(const Duration(milliseconds: 100));
      final pausedPhase = phase();
      await tester.pump(const Duration(milliseconds: 500));
      expect(phase(), pausedPhase);
      c.dispose();
    });
  });
}
