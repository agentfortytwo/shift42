// Virtual (road) speed from power, grade and rider weight.
//
// The trainer only measures power and cadence; its own speed value comes
// from flywheel rpm and does not react to virtual gear changes. Like
// Zwift, we instead solve the road-cycling power equation for speed:
//
//   P * eta = m * g * (grade + Crr) * v + 0.5 * rho * CdA * v^3
//
// with v in m/s and grade as a fraction (0.05 = 5 % uphill).

const double bikeMassKg = 8;
const double _gravity = 9.81;
const double _rollingResistance = 0.004; // Crr
const double _dragArea = 0.32; // CdA in m^2, typical road position
const double _airDensity = 1.225; // rho in kg/m^3
const double _drivetrainEfficiency = 0.97;
const double _maxSpeedMs = 30; // 108 km/h sanity clamp

/// Steady-state road speed in m/s for [powerWatts] on [gradePercent]
/// (percent, negative = downhill) with a rider of [riderWeightKg].
///
/// Returns 0 when the rider produces no power on flat or uphill ground.
/// Downhill with no power returns the coasting terminal speed.
double virtualSpeedMs({
  required double powerWatts,
  required double gradePercent,
  required double riderWeightKg,
}) {
  final mass = riderWeightKg + bikeMassKg;
  final grade = gradePercent / 100;
  final gravityAndRolling = mass * _gravity * (grade + _rollingResistance);
  final aero = 0.5 * _airDensity * _dragArea;
  final target = powerWatts * _drivetrainEfficiency;

  double required(double v) => gravityAndRolling * v + aero * v * v * v;

  // No power and gravity does not overcome rolling resistance: standstill.
  if (target <= 0 && gravityAndRolling >= 0) return 0;
  if (required(_maxSpeedMs) <= target) return _maxSpeedMs;

  // Bisection: required(v) is monotonic for v >= 0 in the cases that
  // reach here (downhill coasting has exactly one positive root).
  var lo = 0.0;
  var hi = _maxSpeedMs;
  for (var i = 0; i < 80; i++) {
    final mid = (lo + hi) / 2;
    if (required(mid) < target) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return (lo + hi) / 2;
}

/// Same as [virtualSpeedMs], in km/h.
double virtualSpeedKmh({
  required double powerWatts,
  required double gradePercent,
  required double riderWeightKg,
}) =>
    virtualSpeedMs(
      powerWatts: powerWatts,
      gradePercent: gradePercent,
      riderWeightKg: riderWeightKg,
    ) *
    3.6;

/// Longest interval counted towards the session distance. After a data
/// pause (connection hiccup, app backgrounded) the gap must not be
/// counted in full at the old speed.
const double maxDistanceDtSeconds = 5;

/// Adds the distance covered at [speedKmh] over [dtSeconds] to
/// [distanceKm], counting at most [maxDistanceDtSeconds] of the
/// interval. Pure helper so the integration is unit-testable.
double integrateDistanceKm(
  double distanceKm,
  double speedKmh,
  double dtSeconds,
) {
  if (speedKmh <= 0 || dtSeconds <= 0) return distanceKm;
  final counted = dtSeconds > maxDistanceDtSeconds
      ? maxDistanceDtSeconds
      : dtSeconds;
  return distanceKm + speedKmh * counted / 3600;
}
