import 'package:flutter_test/flutter_test.dart';
import 'package:shift42/ftms.dart';

void main() {
  group('command builders', () {
    test('request control and start are single opcodes', () {
      expect(requestControlCommand(), [0x00]);
      expect(startOrResumeCommand(), [0x07]);
    });

    test('ERG target power encodes int16 little-endian watts', () {
      expect(setTargetPowerCommand(150), [0x05, 0x96, 0x00]);
      expect(setTargetPowerCommand(1000), [0x05, 0xE8, 0x03]);
    });

    test('ERG target power clamps out-of-range watts', () {
      expect(setTargetPowerCommand(-50), [0x05, 0x00, 0x00]);
      expect(setTargetPowerCommand(5000), [0x05, 0xD0, 0x07]); // 2000 W
    });

    test('simulation encodes grade, Crr and Cw', () {
      // Grade 2.5 % -> 250 = 0x00FA, Crr 0.004 -> 40, Cw 0.32 -> 32.
      expect(setSimulationCommand(gradePercent: 2.5), [
        0x11,
        0x00,
        0x00,
        0xFA,
        0x00,
        40,
        32,
      ]);
    });

    test('simulation encodes negative grade as int16', () {
      // Grade -5 % -> -500 = 0xFE0C.
      expect(setSimulationCommand(gradePercent: -5), [
        0x11,
        0x00,
        0x00,
        0x0C,
        0xFE,
        40,
        32,
      ]);
    });

    test('simulation clamps grade to -10..+16 percent', () {
      expect(setSimulationCommand(gradePercent: 99)[3], 0x40); // 1600 = 0x0640
      expect(setSimulationCommand(gradePercent: 99)[4], 0x06);
      expect(
        setSimulationCommand(gradePercent: -99)[3],
        0x18,
      ); // -1000 = 0xFC18
      expect(setSimulationCommand(gradePercent: -99)[4], 0xFC);
    });
  });

  group('control point response parser', () {
    test('parses success indication', () {
      final response = parseControlPointResponse([0x80, 0x05, 0x01]);
      expect(response, isNotNull);
      expect(response!.requestOpcode, 0x05);
      expect(response.isSuccess, isTrue);
      expect(response.isControlNotPermitted, isFalse);
    });

    test('parses control-not-permitted indication', () {
      final response = parseControlPointResponse([0x80, 0x11, 0x05]);
      expect(response!.isControlNotPermitted, isTrue);
    });

    test('rejects malformed payloads', () {
      expect(parseControlPointResponse([]), isNull);
      expect(parseControlPointResponse([0x80, 0x05]), isNull);
      expect(parseControlPointResponse([0x05, 0x96, 0x00]), isNull);
    });
  });

  group('indoor bike data parser', () {
    test('parses speed, cadence and power', () {
      // Flags: bit0 clear (speed present), bit2 cadence, bit6 power.
      // flags = 0x0044. Speed 25.50 km/h -> 2550 = 0x09F6.
      // Cadence 90 rpm -> 180 = 0x00B4. Power 200 W = 0x00C8.
      final data = parseIndoorBikeData([
        0x44, 0x00, // flags
        0xF6, 0x09, // speed
        0xB4, 0x00, // cadence
        0xC8, 0x00, // power
      ]);
      expect(data.speedKmh, 25.5);
      expect(data.cadenceRpm, 90);
      expect(data.powerWatts, 200);
    });

    test('skips average speed, distance and resistance fields', () {
      // Flags: speed present (bit0 clear), avg speed (bit1), cadence (bit2),
      // distance (bit4), resistance (bit5), power (bit6) -> 0x0076.
      final data = parseIndoorBikeData([
        0x76, 0x00, // flags
        0xE8, 0x03, // speed 10.00 km/h
        0x00, 0x00, // avg speed (skipped)
        0xA0, 0x00, // cadence 80 rpm
        0x01, 0x02, 0x03, // distance (skipped)
        0x05, 0x00, // resistance (skipped)
        0x2C, 0x01, // power 300 W
      ]);
      expect(data.speedKmh, 10);
      expect(data.cadenceRpm, 80);
      expect(data.powerWatts, 300);
    });

    test('speed absent when bit 0 is set', () {
      // Flags: bit0 set (no speed), bit6 power -> 0x0041.
      final data = parseIndoorBikeData([0x41, 0x00, 0x64, 0x00]);
      expect(data.speedKmh, isNull);
      expect(data.powerWatts, 100);
    });

    test('negative power decodes as signed int16', () {
      final data = parseIndoorBikeData([0x41, 0x00, 0xF6, 0xFF]); // -10 W
      expect(data.powerWatts, -10);
    });

    test('truncated packets do not throw', () {
      expect(parseIndoorBikeData([]).powerWatts, isNull);
      expect(parseIndoorBikeData([0x44]).powerWatts, isNull);
      final partial = parseIndoorBikeData([0x44, 0x00, 0xF6]);
      expect(partial.speedKmh, isNull);
      expect(partial.powerWatts, isNull);
    });
  });

  group('gear ladder', () {
    test('gear 12 is flat, steps scale with difficulty', () {
      expect(gradeForGear(12, 0.7), 0);
      expect(gradeForGear(13, 0.7), closeTo(0.7, 1e-9));
      expect(gradeForGear(1, 0.7), closeTo(-7.7, 1e-9));
      expect(gradeForGear(24, 0.7), closeTo(8.4, 1e-9));
    });

    test('grade clamps at trainer limits and gear clamps to 1..24', () {
      expect(gradeForGear(24, 1.2), closeTo(14.4, 1e-9));
      expect(gradeForGear(99, 1.2), closeTo(14.4, 1e-9));
      expect(gradeForGear(-3, 1.2), closeTo(-10, 1e-9));
    });
  });

  test('hexDump formats bytes', () {
    expect(hexDump([0x05, 0x96, 0x00]), '05 96 00');
    expect(hexDump([]), '');
  });
}
