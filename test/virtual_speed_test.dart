import 'package:flutter_test/flutter_test.dart';
import 'package:shift42/virtual_speed.dart';

void main() {
  group('virtualSpeedKmh', () {
    test('flat road sanity: 200 W, 75 kg rider', () {
      final kmh = virtualSpeedKmh(
        powerWatts: 200,
        gradePercent: 0,
        riderWeightKg: 75,
      );
      expect(kmh, closeTo(33.9, 0.5));
    });

    test('flat road: 150 W, 75 kg rider', () {
      final kmh = virtualSpeedKmh(
        powerWatts: 150,
        gradePercent: 0,
        riderWeightKg: 75,
      );
      expect(kmh, closeTo(30.4, 0.5));
    });

    test('uphill is slower at the same power', () {
      final flat = virtualSpeedKmh(
        powerWatts: 200,
        gradePercent: 0,
        riderWeightKg: 75,
      );
      final uphill = virtualSpeedKmh(
        powerWatts: 200,
        gradePercent: 5,
        riderWeightKg: 75,
      );
      expect(uphill, closeTo(14.8, 0.5));
      expect(uphill, lessThan(flat));
    });

    test('no power on flat or uphill means standstill', () {
      expect(
        virtualSpeedKmh(powerWatts: 0, gradePercent: 0, riderWeightKg: 75),
        0,
      );
      expect(
        virtualSpeedKmh(powerWatts: 0, gradePercent: 5, riderWeightKg: 75),
        0,
      );
    });

    test('downhill coasting at 0 W rolls', () {
      final kmh = virtualSpeedKmh(
        powerWatts: 0,
        gradePercent: -5,
        riderWeightKg: 75,
      );
      expect(kmh, greaterThan(30));
      expect(kmh, closeTo(49.8, 1.0));
    });

    test('heavier rider is slower uphill at the same power', () {
      final light = virtualSpeedKmh(
        powerWatts: 200,
        gradePercent: 5,
        riderWeightKg: 60,
      );
      final heavy = virtualSpeedKmh(
        powerWatts: 200,
        gradePercent: 5,
        riderWeightKg: 100,
      );
      expect(heavy, lessThan(light));
    });

    test('speed grows monotonically with power', () {
      var previous = -1.0;
      for (final watts in [0, 50, 100, 150, 200, 300, 500]) {
        final kmh = virtualSpeedKmh(
          powerWatts: watts.toDouble(),
          gradePercent: 2,
          riderWeightKg: 75,
        );
        expect(kmh, greaterThan(previous));
        previous = kmh;
      }
    });

    test('distance integration: constant speed over time', () {
      // 30 km/h for 10 minutes = 5 km, integrated in 1 s steps.
      var distance = 0.0;
      for (var i = 0; i < 600; i++) {
        distance = integrateDistanceKm(distance, 30, 1);
      }
      expect(distance, closeTo(5.0, 0.001));
      // Standstill and invalid steps add nothing.
      expect(integrateDistanceKm(distance, 0, 60), distance);
      expect(integrateDistanceKm(distance, 30, 0), distance);
    });

    test('result is clamped to a sane maximum', () {
      final kmh = virtualSpeedKmh(
        powerWatts: 5000,
        gradePercent: -10,
        riderWeightKg: 75,
      );
      expect(kmh, lessThanOrEqualTo(108));
    });
  });
}
