/// Pure Dart helpers for the Bluetooth Fitness Machine Service (FTMS).
///
/// No Flutter or Bluetooth dependencies in this file, so everything here is
/// unit-testable without hardware.
///
/// UUIDs (16-bit short forms):
/// - Fitness Machine Service: 0x1826
/// - Fitness Machine Feature: 0x2ACC (read)
/// - Indoor Bike Data: 0x2AD2 (notify)
/// - Fitness Machine Control Point: 0x2AD9 (write + indicate)
library;

import 'dart:typed_data';

const String ftmsServiceUuid = '1826';
const String ftmsFeatureUuid = '2ACC';
const String indoorBikeDataUuid = '2AD2';
const String controlPointUuid = '2AD9';

/// Control point op codes we use.
abstract final class FtmsOpcode {
  static const int requestControl = 0x00;
  static const int setTargetPower = 0x05;
  static const int startOrResume = 0x07;
  static const int setIndoorBikeSimulation = 0x11;
}

/// Result codes in a control point indication (0x80, opcode, result).
abstract final class FtmsResult {
  static const int success = 0x01;
  static const int opcodeNotSupported = 0x02;
  static const int invalidParameter = 0x03;
  static const int operationFailed = 0x04;
  static const int controlNotPermitted = 0x05;

  static String describe(int result) => switch (result) {
    success => 'success',
    opcodeNotSupported => 'op code not supported',
    invalidParameter => 'invalid parameter',
    operationFailed => 'operation failed',
    controlNotPermitted => 'control not permitted',
    _ => 'unknown result 0x${result.toRadixString(16)}',
  };
}

Uint8List _bytes(List<int> values) => Uint8List.fromList(values);

List<int> _int16Le(int value) {
  final v = value & 0xFFFF;
  return [v & 0xFF, (v >> 8) & 0xFF];
}

/// Request Control (0x00). Must be sent before any target-setting command.
Uint8List requestControlCommand() => _bytes([FtmsOpcode.requestControl]);

/// Start or Resume (0x07).
Uint8List startOrResumeCommand() => _bytes([FtmsOpcode.startOrResume]);

/// Set Target Power (0x05) for ERG mode: opcode + int16 LE watts.
/// Watts are clamped to 0..2000 so a UI bug can never send nonsense.
Uint8List setTargetPowerCommand(int watts) {
  final clamped = watts.clamp(0, 2000);
  return _bytes([FtmsOpcode.setTargetPower, ..._int16Le(clamped)]);
}

/// Set Indoor Bike Simulation Parameters (0x11):
/// opcode + wind speed int16 LE (0.001 m/s) + grade int16 LE (0.01 %)
/// + rolling resistance coefficient uint8 (0.0001)
/// + wind resistance coefficient uint8 (0.01 kg/m).
///
/// Grade is clamped to -10..+16 % (the KICKR CORE 2 range).
///
/// The default wind resistance coefficient is 0.20 kg/m so the trainer
/// resistance matches the virtual-speed physics in virtual_speed.dart:
/// 0.5 * rho * CdA = 0.5 * 1.225 * 0.32 = 0.196 kg/m.
Uint8List setSimulationCommand({
  required double gradePercent,
  double windSpeedMs = 0,
  double rollingResistance = 0.004,
  double windResistance = 0.20,
}) {
  final grade = gradePercent.clamp(-10.0, 16.0);
  final windRaw = (windSpeedMs * 1000).round().clamp(-32768, 32767);
  final gradeRaw = (grade * 100).round();
  final crrRaw = (rollingResistance * 10000).round().clamp(0, 255);
  final cwRaw = (windResistance * 100).round().clamp(0, 255);
  return _bytes([
    FtmsOpcode.setIndoorBikeSimulation,
    ..._int16Le(windRaw),
    ..._int16Le(gradeRaw),
    crrRaw,
    cwRaw,
  ]);
}

/// Parsed control point indication: 0x80, request opcode, result code.
class ControlPointResponse {
  const ControlPointResponse(this.requestOpcode, this.result);

  final int requestOpcode;
  final int result;

  bool get isSuccess => result == FtmsResult.success;
  bool get isControlNotPermitted => result == FtmsResult.controlNotPermitted;

  @override
  String toString() =>
      'response to 0x${requestOpcode.toRadixString(16).padLeft(2, '0')}: '
      '${FtmsResult.describe(result)}';
}

/// Parses an indication payload. Returns null if it is not a well-formed
/// control point response.
ControlPointResponse? parseControlPointResponse(List<int> data) {
  if (data.length < 3 || data[0] != 0x80) return null;
  return ControlPointResponse(data[1], data[2]);
}

/// Live values from an Indoor Bike Data notification. Fields are null when
/// the packet does not carry them.
class IndoorBikeData {
  const IndoorBikeData({this.speedKmh, this.cadenceRpm, this.powerWatts});

  final double? speedKmh;
  final double? cadenceRpm;
  final int? powerWatts;

  @override
  String toString() =>
      'IndoorBikeData(speed: $speedKmh km/h, cadence: $cadenceRpm rpm, '
      'power: $powerWatts W)';
}

/// Parses an Indoor Bike Data (0x2AD2) packet.
///
/// Layout: flags uint16 LE, then the fields whose flag bits are set, in bit
/// order. Note the inverted first bit: instantaneous speed is present when
/// bit 0 is *clear*. Truncated packets yield whatever could be read safely.
IndoorBikeData parseIndoorBikeData(List<int> data) {
  if (data.length < 2) return const IndoorBikeData();
  final flags = data[0] | (data[1] << 8);
  var offset = 2;

  int? readUint16() {
    if (offset + 2 > data.length) return null;
    final v = data[offset] | (data[offset + 1] << 8);
    offset += 2;
    return v;
  }

  int? readInt16() {
    final v = readUint16();
    if (v == null) return null;
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  void skip(int count) => offset += count;

  double? speedKmh;
  double? cadenceRpm;
  int? powerWatts;

  // Bit 0 clear: instantaneous speed, uint16, 0.01 km/h.
  if (flags & 0x0001 == 0) {
    final raw = readUint16();
    if (raw != null) speedKmh = raw / 100;
  }
  // Bit 1: average speed, uint16.
  if (flags & 0x0002 != 0) skip(2);
  // Bit 2: instantaneous cadence, uint16, 0.5 rpm.
  if (flags & 0x0004 != 0) {
    final raw = readUint16();
    if (raw != null) cadenceRpm = raw / 2;
  }
  // Bit 3: average cadence, uint16.
  if (flags & 0x0008 != 0) skip(2);
  // Bit 4: total distance, 3 bytes.
  if (flags & 0x0010 != 0) skip(3);
  // Bit 5: resistance level, int16.
  if (flags & 0x0020 != 0) skip(2);
  // Bit 6: instantaneous power, int16, 1 W.
  if (flags & 0x0040 != 0) powerWatts = readInt16();
  // Remaining fields (avg power, energy, heart rate, ...) are not needed.

  return IndoorBikeData(
    speedKmh: speedKmh,
    cadenceRpm: cadenceRpm,
    powerWatts: powerWatts,
  );
}

/// Gear ladder: gears 1..24 mapped to simulation grades.
///
/// Gear 12 is flat (0 % grade); every gear step changes the grade by
/// [gradePerGear] percent. The result is clamped to the trainer-safe
/// -10..+16 % range.
double gradeForGear(int gear, double gradePerGear) {
  final clampedGear = gear.clamp(1, 24);
  return ((clampedGear - 12) * gradePerGear).clamp(-10.0, 16.0);
}

/// Human-readable hex dump for the diagnostics log, e.g. "05 96 00".
String hexDump(List<int> data) => data
    .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
    .join(' ');
