import 'dart:math' as math;

/// Horizontal layout of the power line head: dot at [headX], watt
/// label starting at [labelX]. The reserve right of the dot is
/// derived from the widest possible label ([labelWidth], measured
/// for "1000 W" at the current text scale), so dot and label keep
/// a clear gap from the very first frame — at 0 W flat, with a
/// three-digit label, and at any text scale — and the head does
/// not jump when the label gains a digit.
({double headX, double labelX}) powerLineHeadGeometry({
  required double width,
  required double labelWidth,
  double gap = 18,
  double rightMargin = 6,
}) {
  final labelX = width - rightMargin - labelWidth;
  return (headX: labelX - gap, labelX: labelX);
}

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
/// covers what is there. This is the first stage of the smoothing
/// that keeps the power line flowing instead of jittering with
/// every pedal stroke.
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
/// Two smoothing stages: a 3 s time-weighted mean of the raw
/// readings, then an EMA (tau ~1.2 s) over that mean. Together the
/// line and its watt label follow effort over ~2-3 s instead of
/// wobbling with every pedal stroke. The smoothed samples are what
/// the line draws; the label shows the same value.
class PowerHistory {
  PowerHistory({
    this.window = const Duration(seconds: 60),
    this.smoothing = const Duration(seconds: 3),
  });

  final Duration window;
  final Duration smoothing;

  final List<PowerSample> _raw = [];
  final List<PowerSample> _smoothed = [];
  double? _ema;
  double _scaleMax = 200;
  Duration? _scaleAt;

  /// Smoothed samples, oldest first.
  List<PowerSample> get samples => List.unmodifiable(_smoothed);

  double get currentWatts => _smoothed.isEmpty ? 0 : _smoothed.last.watts;

  /// Head value at [now]: the last smoothed sample, held steady
  /// between packets. Only after a real data gap (> 1.5 s, e.g.
  /// disconnect) does it sink to zero over the next 3 s — decaying
  /// between normal packets made the head saw-tooth up and down.
  double currentWattsAt(Duration now) {
    if (_smoothed.isEmpty) return 0;
    final ageSeconds = (now - _smoothed.last.at).inMicroseconds / 1000000;
    if (ageSeconds <= 1.5) return currentWatts;
    return currentWatts * (1 - (ageSeconds - 1.5) / 3).clamp(0.0, 1.0);
  }

  bool get isEmpty => _smoothed.isEmpty;

  /// Age of the newest sample at [now]; null when empty.
  Duration? ageAt(Duration now) =>
      _smoothed.isEmpty ? null : now - _smoothed.last.at;

  /// Sticky scale: moves toward the window peak's scale at most
  /// 60 W/s up and 15 W/s down, so the line does not jump when a
  /// peak enters or leaves the minute window. Frozen [now] (auto-
  /// pause) means a frozen scale.
  double scaleMaxAt(Duration now) {
    final target = powerScaleMax(
      _smoothed
          .where((s) => s.at <= now && now - s.at <= window)
          .map((s) => s.watts),
    );
    final last = _scaleAt;
    _scaleAt = now;
    if (last == null) {
      _scaleMax = math.max(_scaleMax, target);
      return _scaleMax;
    }
    final dt = ((now - last).inMicroseconds / 1000000).clamp(0.0, 5.0);
    final rate = target > _scaleMax ? 60.0 : 15.0;
    final step = (target - _scaleMax).clamp(-rate * dt, rate * dt);
    _scaleMax += step;
    return _scaleMax;
  }

  void add(Duration at, double watts) {
    _scaleAt ??= at;
    _raw.add(PowerSample(at, watts));
    // Keep one sample before the smoothing window so its segment
    // still covers the window start.
    while (_raw.length > 2 && at - _raw[1].at > smoothing) {
      _raw.removeAt(0);
    }
    final mean = rollingMeanPower(_raw, at, window: smoothing);
    final previousAt = _smoothed.isEmpty ? null : _smoothed.last.at;
    if (_ema == null || previousAt == null) {
      _ema = mean;
    } else {
      final dt = math.max(0, (at - previousAt).inMicroseconds) / 1000000;
      final alpha = 1 - math.exp(-dt / 1.2);
      _ema = _ema! + (mean - _ema!) * alpha;
    }
    _smoothed.add(PowerSample(at, _ema!));
    while (_smoothed.length > 1 && at - _smoothed.first.at > window) {
      _smoothed.removeAt(0);
    }
  }

  void clear() {
    _raw.clear();
    _smoothed.clear();
    _ema = null;
    _scaleMax = 200;
    _scaleAt = null;
  }
}
