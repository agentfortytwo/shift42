import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shift42/main.dart';
import 'package:shift42/trainer_controller.dart';
import 'package:shift42/virtual_speed.dart';

void main() {
  group('autoConnectCandidateId', () {
    test('saved trainer auto-connects when present', () {
      expect(
        autoConnectCandidateId(
          lastDeviceId: 'mine',
          candidates: [(id: 'foreign', rssi: -40), (id: 'mine', rssi: -80)],
        ),
        'mine',
      );
    });

    test('foreign trainer never auto-connects when one is saved', () {
      expect(
        autoConnectCandidateId(
          lastDeviceId: 'mine',
          candidates: [(id: 'foreign', rssi: -40)],
        ),
        isNull,
      );
      expect(
        autoConnectCandidateId(
          lastDeviceId: 'mine',
          candidates: [(id: 'a', rssi: -40), (id: 'b', rssi: -90)],
        ),
        isNull,
      );
    });

    test('first run: single candidate auto-connects', () {
      expect(
        autoConnectCandidateId(
          lastDeviceId: null,
          candidates: [(id: 'only', rssi: -70)],
        ),
        'only',
      );
    });

    test('first run: clear strongest auto-connects, close call does not', () {
      expect(
        autoConnectCandidateId(
          lastDeviceId: null,
          candidates: [(id: 'weak', rssi: -80), (id: 'strong', rssi: -55)],
        ),
        'strong',
      );
      expect(
        autoConnectCandidateId(
          lastDeviceId: null,
          candidates: [(id: 'a', rssi: -60), (id: 'b', rssi: -65)],
        ),
        isNull,
      );
    });

    test('manual selection (switch trainer) never auto-connects', () {
      // Not the saved trainer, not a single candidate, not the
      // clearly strongest one: the user taps from the list.
      expect(
        autoConnectCandidateId(
          lastDeviceId: 'mine',
          candidates: [(id: 'mine', rssi: -50)],
          manualSelection: true,
        ),
        isNull,
      );
      expect(
        autoConnectCandidateId(
          lastDeviceId: null,
          candidates: [(id: 'only', rssi: -40)],
          manualSelection: true,
        ),
        isNull,
      );
      expect(
        autoConnectCandidateId(
          lastDeviceId: null,
          candidates: [(id: 'a', rssi: -40), (id: 'b', rssi: -90)],
          manualSelection: true,
        ),
        isNull,
      );
    });

    test('no candidates means no auto-connect', () {
      expect(
        autoConnectCandidateId(lastDeviceId: null, candidates: []),
        isNull,
      );
      expect(
        autoConnectCandidateId(lastDeviceId: 'mine', candidates: []),
        isNull,
      );
    });
  });

  group('distance integration', () {
    test('normal interval counts in full', () {
      // 36 km/h for 10 s would be 0.1 km, but dt is capped at 5 s.
      expect(integrateDistanceKm(0, 36, 2), closeTo(0.02, 1e-9));
    });

    test('long data pause is capped, not counted at old speed', () {
      final capped = integrateDistanceKm(10, 36, 600);
      expect(capped, closeTo(10 + 36 * maxDistanceDtSeconds / 3600, 1e-9));
    });

    test('reset then integrate starts from zero', () {
      var distance = integrateDistanceKm(0, 30, 5);
      distance = 0; // resetSession()
      distance = integrateDistanceKm(distance, 30, 5);
      expect(distance, closeTo(30 * 5 / 3600, 1e-9));
    });
  });

  group('formatRideTime', () {
    test('m:ss below one hour', () {
      expect(formatRideTime(Duration.zero), '0:00');
      expect(formatRideTime(const Duration(seconds: 9)), '0:09');
      expect(formatRideTime(const Duration(minutes: 32, seconds: 15)), '32:15');
      expect(formatRideTime(const Duration(minutes: 59, seconds: 59)), '59:59');
    });

    test('h:mm:ss from one hour', () {
      expect(formatRideTime(const Duration(hours: 1)), '1:00:00');
      expect(
        formatRideTime(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
      expect(
        formatRideTime(const Duration(hours: 12, minutes: 34, seconds: 56)),
        '12:34:56',
      );
    });

    test('sub-second and negative durations clamp to whole seconds', () {
      expect(formatRideTime(const Duration(milliseconds: 1999)), '0:01');
      expect(formatRideTime(const Duration(seconds: -5)), '0:00');
    });
  });

  group('disconnect / wakelock robustness', () {
    test('no intents take effect while disconnecting', () {
      final c = TrainerController()
        ..connected = true
        ..gear = 12
        ..targetWatts = 150
        ..disconnecting = true;
      c.shift(1);
      c.setTargetWatts(200);
      c.setMode(RideMode.erg);
      c.turnResistanceOff();
      expect(c.gear, 12);
      expect(c.targetWatts, 150);
      expect(c.mode, RideMode.gears);
      expect(c.resistanceOff, isFalse);
      c.dispose();
    });

    test('wakelock enable finishing after drop disables again', () async {
      var disables = 0;
      final enableGate = Completer<void>();
      final c = TrainerController(
        wakelockEnable: () => enableGate.future,
        wakelockDisable: () async => disables++,
      )..connected = true;
      // Session 0 is current; enabling hangs in flight...
      final enabling = c.enableWakelockForSession(0);
      // ...the link drops and cleanup runs (disable #1)...
      c.debugCleanupConnection();
      await Future<void>.delayed(Duration.zero);
      expect(c.connected, isFalse);
      final afterCleanup = disables;
      expect(afterCleanup, greaterThanOrEqualTo(1));
      // ...then enable finally completes: must disable again.
      enableGate.complete();
      await enabling;
      expect(disables, afterCleanup + 1);
      c.dispose();
    });

    test('wakelock stays on while session is alive', () async {
      var disables = 0;
      final c = TrainerController(
        wakelockEnable: () async {},
        wakelockDisable: () async => disables++,
      )..connected = true;
      await c.enableWakelockForSession(0);
      expect(disables, 0);
      c.dispose();
    });
  });

  test('appVersion and appBuildNumber match pubspec version', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull);
    expect(match!.group(1), appVersion);
    expect(int.parse(match.group(2)!), appBuildNumber);
  });
}
