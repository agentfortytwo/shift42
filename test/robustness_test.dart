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
      distance = 0; // resetDistance()
      distance = integrateDistanceKm(distance, 30, 5);
      expect(distance, closeTo(30 * 5 / 3600, 1e-9));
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
