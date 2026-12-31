import 'package:flutter_test/flutter_test.dart';
import 'package:shift42/trainer_controller.dart';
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

  group('controller virtual speed (flat road)', () {
    // A connected controller whose speed display has settled on the
    // given power. setRiderWeightKg triggers the speed recompute.
    TrainerController settled({
      required double watts,
      int gear = 12,
      RideMode mode = RideMode.gears,
      bool resistanceOff = false,
    }) {
      final c = TrainerController()
        ..connected = true
        ..gear = gear
        ..mode = mode
        ..resistanceOff = resistanceOff
        ..powerWatts = watts
        ..riderWeightKg = 75;
      c.setRiderWeightKg(75);
      return c;
    }

    test('same watts, same speed in gear 1, 12, 24, ERG and Off', () {
      final speeds = [
        settled(watts: 200, gear: 1).virtualSpeedKmh,
        settled(watts: 200, gear: 12).virtualSpeedKmh,
        settled(watts: 200, gear: 24).virtualSpeedKmh,
        settled(watts: 200, mode: RideMode.erg).virtualSpeedKmh,
        settled(watts: 200, resistanceOff: true).virtualSpeedKmh,
      ];
      for (final speed in speeds) {
        expect(speed, closeTo(33.9, 0.5));
        expect(speed, speeds.first);
      }
    });

    test('shifting at constant watts does not change the speed', () async {
      final c = settled(watts: 200, gear: 12);
      final before = c.virtualSpeedKmh;
      c.shift(5);
      expect(c.virtualSpeedKmh, before);
      c.shift(-10);
      expect(c.virtualSpeedKmh, before);
      c.turnResistanceOff();
      expect(c.virtualSpeedKmh, before);
      // Let the queued (failing, no trainer) commands finish before
      // disposing, so their status update does not hit a disposed
      // controller.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      c.dispose();
    });

    test('0 W is standstill in every gear and Off, distance frozen', () async {
      for (final gear in [1, 12, 24]) {
        final c = settled(watts: 0, gear: gear)..distanceKm = 1.5;
        expect(c.virtualSpeedKmh, 0, reason: 'gear $gear');
        // Repeated updates over real time must not count kilometres.
        for (var i = 0; i < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          c.setRiderWeightKg(75);
        }
        expect(c.virtualSpeedKmh, 0, reason: 'gear $gear');
        expect(c.distanceKm, 1.5, reason: 'gear $gear');
        c.dispose();
      }
      final off = settled(watts: 0, resistanceOff: true)..distanceKm = 1.5;
      expect(off.virtualSpeedKmh, 0);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      off.setRiderWeightKg(75);
      expect(off.virtualSpeedKmh, 0);
      expect(off.distanceKm, 1.5);
      off.dispose();
    });

    test('rider weight goes down to 20 kg for children', () {
      final c = TrainerController();
      c.setRiderWeightKg(25);
      expect(c.riderWeightKg, 25);
      c.setRiderWeightKg(20);
      expect(c.riderWeightKg, 20);
      c.setRiderWeightKg(10);
      expect(c.riderWeightKg, 20);
      c.dispose();
    });
  });
}
