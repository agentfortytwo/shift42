import 'dart:math' as math;

/// One power reading on the monotonic clock.
class PowerSample {
  const PowerSample(this.at, this.watts);

  final Duration at;
  final double watts;
}

/// Time-weighted mean of [raw] over the last [window] ending at [now].
///
/// Each reading holds until the next one, so uneven packet rates do
/// not skew the result. With less than a full window of data the mean
/// covers what is there. This is the ~2 s smoothing that keeps the
/// power line flowing instead of jittering with every pedal stroke.
double rollingMeanPower(
  List<PowerSample> raw,
  Duration now, {
  Duration window = const Duration(seconds: 2),
}) {
  if (raw.isEmpty) return 0;
  final start = now - window;
  var weighted = 0.0;
  var covered = Duration.zero;
  for (var i = 0; i < raw.length; i++) {
    final segStart = raw[i].at;
    final segEnd = i + 1 < raw.length ? raw[i + 1].at : now;
    final from = segStart > start ? segStart : start;
    final to = segEnd < now ? segEnd : now;
    if (to > from) {
      weighted += raw[i].watts * (to - from).inMicroseconds;
      covered += to - from;
    }
  }
  if (covered == Duration.zero) return raw.last.watts;
  return weighted / covered.inMicroseconds;
}

/// Vertical scale for the power line: the minute's peak, rounded up
/// to the next 50 W so the line does not rescale on every watt, with
/// a 200 W floor so gentle riding does not look like a sprint.
double powerScaleMax(Iterable<double> values) {
  var peak = 0.0;
  for (final v in values) {
    peak = math.max(peak, v);
  }
  return math.max(200, (peak / 50).ceil() * 50).toDouble();
}

/// Smoothed power history for the last minute, fed with raw readings.
///
/// Raw readings are kept just long enough for the 2 s mean; the
/// smoothed samples are what the line draws.
class PowerHistory {
  PowerHistory({
    this.window = const Duration(seconds: 60),
    this.smoothing = const Duration(seconds: 2),
  });

  final Duration window;
  final Duration smoothing;

  final List<PowerSample> _raw = [];
  final List<PowerSample> _smoothed = [];

  /// Smoothed samples, oldest first.
  List<PowerSample> get samples => List.unmodifiable(_smoothed);

  double get currentWatts => _smoothed.isEmpty ? 0 : _smoothed.last.watts;

  bool get isEmpty => _smoothed.isEmpty;

  /// Age of the newest sample at [now]; null when empty.
  Duration? ageAt(Duration now) =>
      _smoothed.isEmpty ? null : now - _smoothed.last.at;

  double scaleMaxAt(Duration now) => powerScaleMax(
    _smoothed.where((s) => now - s.at <= window).map((s) => s.watts),
  );

  void add(Duration at, double watts) {
    _raw.add(PowerSample(at, watts));
    // Keep one sample before the smoothing window so its segment
    // still covers the window start.
    while (_raw.length > 2 && at - _raw[1].at > smoothing) {
      _raw.removeAt(0);
    }
    final mean = rollingMeanPower(_raw, at, window: smoothing);
    _smoothed.add(PowerSample(at, mean));
    while (_smoothed.length > 1 && at - _smoothed.first.at > window) {
      _smoothed.removeAt(0);
    }
  }

  void clear() {
    _raw.clear();
    _smoothed.clear();
  }
}
