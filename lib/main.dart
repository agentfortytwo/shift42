import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'power_line.dart';
import 'trainer_controller.dart';

/// Keep in sync with `version:` in pubspec.yaml (guarded by a test).
/// Bump [appBuildNumber] on every push so the running build is
/// identifiable in Settings and About.
const String appVersion = '1.3.0';
const int appBuildNumber = 23;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Shift42App());
}

class Shift42App extends StatelessWidget {
  const Shift42App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Shift42',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0B0E13),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFFFF7A1A),
          surface: Color(0xFF161C26),
        ),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TrainerController _controller = TrainerController();

  @override
  void initState() {
    super.initState();
    unawaited(_controller.init());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        return Stack(
          children: [
            Scaffold(
              appBar: AppBar(
                title: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Shift42Mark(size: 32),
                    SizedBox(width: 10),
                    Text(
                      'Shift42',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.settings, size: 28),
                    tooltip: 'Settings',
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SettingsScreen(controller: c),
                      ),
                    ),
                  ),
                ],
              ),
              body: SafeArea(
                child: Column(
                  children: [
                    StatusBar(controller: c),
                    const SizedBox(height: 8),
                    Expanded(
                      child: c.mode == RideMode.gears
                          ? GearsView(controller: c)
                          : ErgView(controller: c),
                    ),
                    DataPanel(controller: c),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
            const SplashOverlay(),
          ],
        );
      },
    );
  }
}

/// Brief start animation over the home screen: the app-icon logo fades
/// in with a slight zoom, the upper chevron "clicks" twice like shifting
/// up twice, then everything fades into the main screen. Trainer scan
/// runs behind it; a tap skips straight to the fade-out.
class SplashOverlay extends StatefulWidget {
  const SplashOverlay({super.key});

  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1900),
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _phase(double t, double start, double end) =>
      ((t - start) / (end - start)).clamp(0.0, 1.0);

  /// Smooth bump peaking at [center] — one chevron "click".
  double _click(double t, double center) {
    final x = (t - center) / 0.07;
    if (x.abs() >= 1) return 0;
    return math.sin((1 - x.abs()) * math.pi / 2);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        if (t >= 1) return const SizedBox.shrink();
        final fadeIn = Curves.easeOut.transform(_phase(t, 0, 0.35));
        final fadeOut = 1 - Curves.easeIn.transform(_phase(t, 0.85, 1));
        final scale =
            0.88 + 0.12 * Curves.easeOut.transform(_phase(t, 0, 0.45));
        final press = math.max(_click(t, 0.55), _click(t, 0.72));
        return GestureDetector(
          onTap: () {
            if (_controller.value < 0.85) {
              _controller.animateTo(
                1,
                duration: const Duration(milliseconds: 250),
              );
            }
          },
          child: Opacity(
            opacity: fadeOut,
            child: Container(
              color: const Color(0xFF0B0E13),
              alignment: Alignment.center,
              child: Opacity(
                opacity: fadeIn,
                child: Transform.scale(
                  scale: scale,
                  child: Shift42Mark(size: 128, upPress: press),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Compact status pill: colored dot + Bluetooth icon + trainer name
/// (or the status text while searching / on error), with the
/// switch-trainer button inside the pill. Disconnect lives in Settings;
/// Reconnect appears next to the pill only while disconnected.
class StatusBar extends StatelessWidget {
  const StatusBar({super.key, required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final color = c.connected
        ? Colors.greenAccent
        : (c.scanning || c.connecting)
        ? Colors.amberAccent
        : Colors.redAccent;
    // Plain connected state shows just the trainer name; every other
    // status (searching, errors, hints) stays readable as text.
    final label = c.hasPlainConnectedStatus ? c.connectedDisplayName : c.status;
    final showSwitch = c.connected || c.savedTrainerName != null;
    final maxListHeight = (MediaQuery.sizeOf(context).height * 0.3).clamp(
      96.0,
      240.0,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161C26),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.circle, size: 10, color: color),
                      const SizedBox(width: 8),
                      Icon(Icons.bluetooth, size: 18, color: color),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15),
                        ),
                      ),
                      if (showSwitch)
                        IconButton(
                          icon: const Icon(Icons.swap_horiz, size: 20),
                          tooltip: 'Switch trainer',
                          visualDensity: VisualDensity.compact,
                          onPressed: c.connecting
                              ? null
                              : () => unawaited(c.switchTrainer()),
                        ),
                    ],
                  ),
                ),
              ),
              if (!c.connected && !c.scanning && !c.connecting)
                TextButton(
                  onPressed: () => unawaited(c.reconnect()),
                  child: const Text('Reconnect'),
                ),
            ],
          ),
          if (!c.connected && c.candidates.isNotEmpty) ...[
            const SizedBox(height: 4),
            // Scrollable with a height cap so many nearby trainers
            // cannot overflow the screen.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxListHeight),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: c.candidates.length,
                itemBuilder: (context, index) {
                  final device = c.candidates[index];
                  final bluetoothName =
                      device.name ?? device.rawName ?? 'Unknown trainer';
                  final alias = c.trainerAlias(device.deviceId);
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.directions_bike),
                      title: Text(alias ?? bluetoothName),
                      subtitle: Text(
                        alias == null
                            ? 'Signal ${device.rssi ?? '–'} dBm'
                            : '$bluetoothName · Signal '
                                  '${device.rssi ?? '–'} dBm',
                      ),
                      trailing: const Icon(Icons.bluetooth),
                      onTap: c.connecting
                          ? null
                          : () => unawaited(c.connectTo(device)),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

enum _ModeSegment { gears, erg }

/// Mode switch Gears | ERG, at the top of Settings (the home screen
/// stays clean for riding). Resistance off is its own button below
/// it in Settings; tapping Gears/ERG re-engages the resistance, as
/// does shifting.
class ModeSwitch extends StatelessWidget {
  const ModeSwitch({super.key, required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    // While resistance is off neither segment is selected, so
    // tapping Gears/ERG always re-engages (a tap on the already
    // selected segment would not fire onSelectionChanged).
    final selected = c.resistanceOff
        ? <_ModeSegment>{}
        : {c.mode == RideMode.gears ? _ModeSegment.gears : _ModeSegment.erg};
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<_ModeSegment>(
        segments: [
          const ButtonSegment(
            value: _ModeSegment.gears,
            label: Text('Gears', style: TextStyle(fontSize: 17)),
            icon: Icon(Icons.swap_vert),
          ),
          const ButtonSegment(
            value: _ModeSegment.erg,
            label: Text('ERG', style: TextStyle(fontSize: 17)),
            icon: Icon(Icons.bolt),
          ),
        ],
        selected: selected,
        emptySelectionAllowed: true,
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          backgroundColor: const Color(0xFF161C26),
          foregroundColor: Colors.white70,
          selectedBackgroundColor: const Color(0xFFFF7A1A),
          selectedForegroundColor: const Color(0xFF14100C),
          side: const BorderSide(color: Color(0xFF232B38)),
        ),
        onSelectionChanged: (selection) {
          switch (selection.first) {
            case _ModeSegment.gears:
              c.setMode(RideMode.gears);
            case _ModeSegment.erg:
              c.setMode(RideMode.erg);
          }
        },
      ),
    );
  }
}

/// One huge tap area with a symbol; repeats while held when [repeat] is set.
class _BigButton extends StatefulWidget {
  const _BigButton({
    required this.symbol,
    required this.onTap,
    this.repeat = false,
  });

  final String symbol;
  final VoidCallback onTap;
  final bool repeat;

  @override
  State<_BigButton> createState() => _BigButtonState();
}

class _BigButtonState extends State<_BigButton> {
  Timer? _repeatTimer;

  void _startRepeat() {
    if (!widget.repeat) return;
    _repeatTimer?.cancel();
    _repeatTimer = Timer.periodic(const Duration(milliseconds: 150), (_) {
      widget.onTap();
    });
  }

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  @override
  void dispose() {
    _stopRepeat();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // GestureDetector (not InkWell) so the long-press end/cancel
    // callbacks exist: the repeat must stop explicitly on release,
    // tap callbacks alone are not guaranteed after a long press.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      onLongPressStart: (_) => _startRepeat(),
      onLongPressEnd: (_) => _stopRepeat(),
      onLongPressCancel: _stopRepeat,
      onTapUp: (_) => _stopRepeat(),
      onTapCancel: _stopRepeat,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF161C26),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Center(
          child: Text(
            widget.symbol,
            style: const TextStyle(
              fontSize: 72,
              fontWeight: FontWeight.w300,
              color: Color(0xFFFF7A1A),
            ),
          ),
        ),
      ),
    );
  }
}

/// Odometer-style rolling number, one drum per decimal place like a
/// mechanical counter: only digits that actually change roll (15 -> 16
/// rolls just the ones drum, the tens digit stands still; 19 -> 20 rolls
/// both). Counting up, new digits roll in from below; counting down,
/// from above. A place that appears (9 -> 10) rolls in from blank, a
/// place that disappears (10 -> 9) rolls out to blank before the number
/// narrows. Rapid repeated changes interrupt the running roll, so the
/// display never lags behind the current value.
class RollingNumber extends StatefulWidget {
  const RollingNumber({super.key, required this.value, required this.style});

  final int value;
  final TextStyle style;

  @override
  State<RollingNumber> createState() => _RollingNumberState();
}

class _RollingNumberState extends State<RollingNumber> {
  static const _rollDuration = Duration(milliseconds: 240);

  /// 1 = counting up (new digits from below), -1 = counting down.
  int _direction = 1;

  /// Number of digit drums currently shown. Grows immediately when the
  /// value gains a place; shrinks only after the surplus leading drum
  /// has rolled out to blank.
  late int _places = _digitCount(widget.value);

  /// False after the first build, so a drum that appears later (the
  /// value gained a place) rolls in instead of just popping up, while
  /// the initial value is shown standing still.
  bool _firstBuild = true;

  Timer? _shrinkTimer;

  static int _digitCount(int value) => '${value.abs()}'.length;

  @override
  void didUpdateWidget(RollingNumber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value == oldWidget.value) return;
    _direction = widget.value > oldWidget.value ? 1 : -1;
    final digits = _digitCount(widget.value);
    if (digits >= _places) {
      _shrinkTimer?.cancel();
      _places = digits;
    } else {
      // Keep the surplus drum(s) for now: they roll out to blank, then
      // the number narrows to the new width.
      _shrinkTimer?.cancel();
      _shrinkTimer = Timer(
        _rollDuration + const Duration(milliseconds: 20),
        () {
          if (!mounted) return;
          setState(() => _places = _digitCount(widget.value));
        },
      );
    }
  }

  @override
  void dispose() {
    _shrinkTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Tabular figures keep every drum the same width, so the number
    // never jumps sideways while digits roll.
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final digitStyle = style.copyWith(
      fontFeatures: [
        ...?style.fontFeatures,
        const FontFeature.tabularFigures(),
      ],
    );
    final painter = TextPainter(
      text: TextSpan(text: '0', style: digitStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    final digitSize = painter.size;
    painter.dispose();

    final digits = '${widget.value.abs()}'.padLeft(_places, ' ');
    final animateIn = !_firstBuild;
    _firstBuild = false;
    return Semantics(
      label: '${widget.value}',
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.value < 0) Text('-', style: digitStyle),
            for (var i = 0; i < _places; i++)
              _RollingDigit(
                // Keyed by place (0 = ones) so each drum keeps its
                // state when the number gains or loses a place.
                key: ValueKey<int>(_places - 1 - i),
                digit: digits[i] == ' ' ? '' : digits[i],
                direction: _direction,
                style: digitStyle,
                size: digitSize,
                animateIn: animateIn,
              ),
          ],
        ),
      ),
    );
  }
}

/// One drum of [RollingNumber]: rolls from the previous digit to the
/// current one, or stands still when the digit does not change. An
/// empty [digit] is a blank drum (a place that is appearing or
/// disappearing).
class _RollingDigit extends StatefulWidget {
  const _RollingDigit({
    super.key,
    required this.digit,
    required this.direction,
    required this.style,
    required this.size,
    required this.animateIn,
  });

  final String digit;
  final int direction;
  final TextStyle style;
  final Size size;
  final bool animateIn;

  @override
  State<_RollingDigit> createState() => _RollingDigitState();
}

class _RollingDigitState extends State<_RollingDigit>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(
        vsync: this,
        duration: _RollingNumberState._rollDuration,
      )..addStatusListener((status) {
        if (status == AnimationStatus.completed && _previous != null) {
          setState(() => _previous = null);
        }
      });

  late String _current = widget.digit;
  String? _previous;
  int _rollDirection = 1;

  @override
  void initState() {
    super.initState();
    if (widget.animateIn) {
      // A place that just appeared rolls in from blank.
      _previous = '';
      _rollDirection = widget.direction;
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(_RollingDigit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.digit == _current) return;
    // Interrupt any running roll: the drum rolls from the digit it was
    // heading to straight to the new one, never queueing up.
    _previous = _current;
    _current = widget.digit;
    _rollDirection = widget.direction;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Widget _drum(String digit, double dy) {
    return Transform.translate(
      offset: Offset(0, dy),
      child: SizedBox(
        width: widget.size.width,
        height: widget.size.height,
        child: digit.isEmpty
            ? null
            : Center(child: Text(digit, style: widget.style)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final height = widget.size.height;
    return SizedBox(
      width: widget.size.width,
      height: height,
      child: ClipRect(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = Curves.easeOutCubic.transform(_controller.value);
            return Stack(
              children: [
                if (_previous != null)
                  _drum(_previous!, -_rollDirection * height * t),
                _drum(
                  _current,
                  _previous == null ? 0 : _rollDirection * height * (1 - t),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The big gear / target-watts number, centred between the − and +
/// buttons. The horizontal padding guarantees a visible gap to both
/// buttons, and [BoxFit.scaleDown] only ever shrinks the number to
/// fit narrow displays — it never scales it up into the buttons.
class _BigRollingNumber extends StatelessWidget {
  const _BigRollingNumber({required this.value});

  final int value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: RollingNumber(
          value: value,
          style: const TextStyle(
            fontSize: 120,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// Caption under the big number: centred, one line, shrinks to fit
/// the middle column so it never wraps or hides behind the buttons.
class _CenterCaption extends StatelessWidget {
  const _CenterCaption(this.text, {this.highlight = false});

  final String text;

  /// Orange instead of grey, e.g. while resistance is off so the
  /// state cannot be overlooked on the home screen.
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          text,
          maxLines: 1,
          softWrap: false,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 16,
            fontWeight: highlight ? FontWeight.w700 : FontWeight.normal,
            color: highlight ? const Color(0xFFFF7A1A) : Colors.white60,
          ),
        ),
      ),
    );
  }
}

class GearsView extends StatelessWidget {
  const GearsView({super.key, required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: 0.8,
                    child: _BigButton(symbol: '−', onTap: () => c.shift(-1)),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        'GEAR',
                        style: TextStyle(
                          fontSize: 18,
                          letterSpacing: 4,
                          color: Colors.white60,
                        ),
                      ),
                      _BigRollingNumber(value: c.gear),
                      // Resistance off must be visible here, not only
                      // in Settings: the gear number alone would
                      // claim a resistance the trainer is not set to.
                      _CenterCaption(
                        c.resistanceOff
                            ? 'Resistance off · shift to re-engage'
                            : 'of 24 · grade '
                                  '${c.currentGrade.toStringAsFixed(1)} %',
                        highlight: c.resistanceOff,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: 0.8,
                    child: _BigButton(symbol: '+', onTap: () => c.shift(1)),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Full screen width under the whole −/number/+ row.
        PowerLine(controller: c),
      ],
    );
  }
}

class ErgView extends StatelessWidget {
  const ErgView({super.key, required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: 0.8,
                    child: _BigButton(
                      symbol: '−',
                      repeat: true,
                      onTap: () => c.setTargetWatts(c.targetWatts - 5),
                    ),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text(
                        'TARGET',
                        style: TextStyle(
                          fontSize: 18,
                          letterSpacing: 4,
                          color: Colors.white60,
                        ),
                      ),
                      _BigRollingNumber(value: c.targetWatts),
                      _CenterCaption(
                        c.resistanceOff
                            ? 'Resistance off · tap −/+ to re-engage'
                            : 'watts · hold −/+ for bigger jumps',
                        highlight: c.resistanceOff,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: FractionallySizedBox(
                    heightFactor: 0.8,
                    child: _BigButton(
                      symbol: '+',
                      repeat: true,
                      onTap: () => c.setTargetWatts(c.targetWatts + 5),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        // Full screen width under the whole −/number/+ row.
        PowerLine(controller: c),
      ],
    );
  }
}

/// The "power streamer": one orange line under the big number showing
/// the last minute of smoothed (~3 s mean) watts, wandering left as
/// time passes, with a dot and the current watts at its head. No
/// axis, no scale — more pedalling, line rises; less, it sinks.
/// While pedalling with the ride timer running the dot sends a
/// sonar ping: one expanding, fading ring, then a short rest —
/// a calm ping roughly every 1.4 seconds, no permanent pulsing.
class PowerLine extends StatefulWidget {
  const PowerLine({super.key, required this.controller});

  final TrainerController controller;

  @override
  State<PowerLine> createState() => _PowerLineState();
}

class _PowerLineState extends State<PowerLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ping = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  /// Watt label value, refreshed at most twice a second from the
  /// same smoothed value the line head shows, so it does not
  /// jitter with every packet/frame.
  int? _labelWatts;
  Duration? _labelAt;

  /// Stops the ticker once a disconnected line has run out, even
  /// though no further controller notification arrives then.
  Timer? _runoutTimer;

  bool get _shouldAnimate {
    final c = widget.controller;
    // Auto-pause freezes the line with the ride timer.
    if (c.isAutoPaused) return false;
    // Pedalling: ping plus wandering line.
    if (c.powerPulseActive) return true;
    final samples = c.powerSamples;
    if (samples.isEmpty) return false;
    // Nothing of the last minute is on screen any more.
    if (c.powerLineNow - samples.last.at >= const Duration(seconds: 60)) {
      return false;
    }
    if (c.connected) {
      // Coasting with the timer running: the line still wanders.
      // Connected but idle (before the ride, 0 W, timer stopped)
      // the picture is static — no ticker burning battery; new
      // packets rebuild via the controller notification anyway.
      return c.isRideTimerRunning;
    }
    // After disconnect let a non-flat line run out to the left,
    // then rest. A flat 0 W line has nothing to animate.
    return c.smoothedPowerWatts > 0.5 || samples.any((s) => s.watts > 0.5);
  }

  void _syncAnimation() {
    _runoutTimer?.cancel();
    _runoutTimer = null;
    if (_shouldAnimate) {
      if (!_ping.isAnimating) _ping.repeat();
      final c = widget.controller;
      if (!c.connected && c.powerSamples.isNotEmpty) {
        // Wake up when the run-out ends and stop the ticker; one
        // final repaint leaves the flat line on screen.
        final remaining =
            const Duration(seconds: 60) -
            (c.powerLineNow - c.powerSamples.last.at);
        if (remaining > Duration.zero) {
          _runoutTimer = Timer(remaining, () {
            if (!mounted) return;
            _syncAnimation();
            setState(() {});
          });
        }
      }
    } else if (_ping.isAnimating) {
      _ping.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncAnimation);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(PowerLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncAnimation);
      widget.controller.addListener(_syncAnimation);
      _syncAnimation();
    }
  }

  @override
  void dispose() {
    _runoutTimer?.cancel();
    widget.controller.removeListener(_syncAnimation);
    _ping.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final compact = MediaQuery.sizeOf(context).height < 560;
    return Semantics(
      label: 'Power graph, ${c.smoothedPowerWatts.round()} watts',
      // Clear gap to the data panel below; the line used to stick
      // to it. The freed mode-switch space pays for this.
      child: Padding(
        padding: EdgeInsets.only(bottom: compact ? 12 : 20),
        child: SizedBox(
          height: compact ? 48 : 72,
          width: double.infinity,
          child: AnimatedBuilder(
            animation: _ping,
            builder: (context, _) {
              final now = c.powerLineNow;
              if (_labelWatts == null ||
                  _labelAt == null ||
                  now - _labelAt! >= const Duration(milliseconds: 500)) {
                _labelWatts = c.smoothedPowerWatts.round();
                _labelAt = now;
              }
              return CustomPaint(
                painter: PowerLinePainter(
                  samples: c.powerSamples,
                  now: now,
                  scaleMax: c.powerScaleMaxWatts,
                  headWatts: c.smoothedPowerWatts,
                  labelWatts: _labelWatts!,
                  pulseActive: c.powerPulseActive,
                  pingPhase: _ping.value,
                  textScaler: MediaQuery.textScalerOf(context),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Sonar-ping ring for a phase in [0, 1) of the 1.4 s cycle: one
/// ring expands and fades over the first ~1 s, then rests for the
/// remaining ~0.4 s (alpha 0) before the next ping.
({double radius, double alpha}) pingRing(double phase) {
  final t = (phase % 1.0) / 0.7;
  if (t >= 1) return (radius: 22, alpha: 0);
  return (radius: 6 + 16 * t, alpha: (1 - t) * 0.9);
}

class PowerLinePainter extends CustomPainter {
  PowerLinePainter({
    required this.samples,
    required this.now,
    required this.scaleMax,
    required this.headWatts,
    required this.labelWatts,
    required this.pulseActive,
    required this.pingPhase,
    this.textScaler = TextScaler.noScaling,
  });

  final List<PowerSample> samples;
  final Duration now;
  final double scaleMax;

  /// Smoothed head value (same source as [labelWatts], held steady
  /// between packets — no per-frame decay saw-tooth).
  final double headWatts;
  final int labelWatts;
  final bool pulseActive;
  final double pingPhase;
  final TextScaler textScaler;

  static const _orange = Color(0xFFFF7A1A);
  static const _window = Duration(seconds: 60);

  static const _labelStyle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w700,
    color: Color(0xFFFFB37A),
    fontFeatures: [FontFeature.tabularFigures()],
  );

  TextPainter _measureLabel(String text) => TextPainter(
    text: TextSpan(text: text, style: _labelStyle),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout();

  @override
  void paint(Canvas canvas, Size size) {
    const left = 4.0;
    // Reserve right of the dot comes from the widest label at the
    // current text scale, measured before anything is drawn, so
    // dot and label are correct from the first frame and never
    // overlap — not at 0 W flat, not with three digits.
    final widest = _measureLabel('1000 W');
    final geometry = powerLineHeadGeometry(
      width: size.width,
      labelWidth: widest.width,
    );
    widest.dispose();
    final right = geometry.headX;
    const top = 22.0;
    // Keep the plot area positive even in a very short box.
    final bottom = math.max(top + 1, size.height - 10);

    double xFor(Duration at) {
      final age = (now - at).inMicroseconds / _window.inMicroseconds;
      return right - age.clamp(0.0, 1.0) * (right - left);
    }

    double yFor(double watts) =>
        bottom - (watts / scaleMax).clamp(0.0, 1.0) * (bottom - top);

    final points = <Offset>[
      Offset(left, yFor(samples.isEmpty ? 0 : samples.first.watts)),
      for (final s in samples)
        if (now - s.at <= _window) Offset(xFor(s.at), yFor(s.watts)),
      Offset(right, yFor(headWatts)),
    ];

    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 0; i < points.length - 1; i++) {
      final p0 = points[math.max(0, i - 1)];
      final p1 = points[i];
      final p2 = points[i + 1];
      final p3 = points[math.min(points.length - 1, i + 2)];
      // Catmull-Rom segment as cubic Bezier: a flowing streamer,
      // not a polyline.
      path.cubicTo(
        p1.dx + (p2.dx - p0.dx) / 6,
        p1.dy + (p2.dy - p0.dy) / 6,
        p2.dx - (p3.dx - p1.dx) / 6,
        p2.dy - (p3.dy - p1.dy) / 6,
        p2.dx,
        p2.dy,
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = _orange
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final head = Offset(right, yFor(headWatts));
    if (pulseActive) {
      final ring = pingRing(pingPhase);
      if (ring.alpha > 0) {
        canvas.drawCircle(
          head,
          ring.radius,
          Paint()
            ..color = _orange.withValues(alpha: ring.alpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3,
        );
      }
    }
    canvas.drawCircle(head, 5, Paint()..color = _orange);

    final label = _measureLabel('$labelWatts W');
    // Label right of the dot, vertically centred on it, kept
    // inside. A dark halo behind it masks the line and the ping
    // ring, so nothing ever strikes through the text.
    final labelX = geometry.labelX;
    // At very large text scale the label can be taller than the
    // line box; clamp's upper bound must never drop below 0 or it
    // throws. The label then starts at the top and is clipped by
    // the canvas instead of crashing the paint.
    final maxLabelY = math.max(0.0, size.height - label.height);
    final labelY = (head.dy - label.height / 2).clamp(0.0, maxLabelY);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          labelX - 4,
          labelY - 2,
          label.width + 8,
          label.height + 4,
        ),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFF0B0E13),
    );
    label.paint(canvas, Offset(labelX, labelY));
    label.dispose();
  }

  @override
  bool shouldRepaint(covariant PowerLinePainter old) => true;
}

/// Bottom data panel: power / cadence / speed on top, distance / time
/// below, all values the same large size with tabular figures so the
/// digits do not jump around. Long-press resets distance and time.
class DataPanel extends StatelessWidget {
  const DataPanel({super.key, required this.controller});

  final TrainerController controller;

  String _format(double? value, int digits) =>
      value == null ? '–' : value.toStringAsFixed(digits);

  @override
  Widget build(BuildContext context) {
    final c = controller;
    // Compact variant for short (landscape) screens so the panel plus
    // status pill and mode switch never overflow the height.
    final compact = MediaQuery.sizeOf(context).height < 560;
    final valueSize = compact ? 22.0 : 30.0;

    Widget cell(String value, String unit, String label) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Scale down instead of wrapping/clipping when the cell
          // is narrow or the text scale is large, so value and
          // unit can never overlap.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: value),
                  if (unit.isNotEmpty)
                    TextSpan(
                      text: ' $unit',
                      style: TextStyle(
                        fontSize: valueSize * 0.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white60,
                      ),
                    ),
                ],
              ),
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: valueSize,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              letterSpacing: 1.2,
              color: Colors.white60,
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onLongPress: c.resetSession,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: 6,
                vertical: compact ? 8 : 14,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF121822),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0xFF232B38)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: cell(_format(c.powerWatts, 0), 'W', 'POWER'),
                      ),
                      Expanded(
                        child: cell(_format(c.cadenceRpm, 0), 'rpm', 'CADENCE'),
                      ),
                      Expanded(
                        child: cell(
                          _format(c.virtualSpeedKmh, 1),
                          'km/h',
                          'SPEED',
                        ),
                      ),
                    ],
                  ),
                  Divider(
                    height: compact ? 14 : 24,
                    indent: 10,
                    endIndent: 10,
                    color: const Color(0xFF232B38),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: cell(
                          c.distanceKm.toStringAsFixed(1),
                          'km',
                          'DISTANCE',
                        ),
                      ),
                      Expanded(
                        child: cell(formatRideTime(c.rideTime), '', 'TIME'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (!compact) ...[
            const SizedBox(height: 8),
            const Text(
              'long-press data panel to reset distance & time',
              style: TextStyle(fontSize: 12, color: Colors.white38),
            ),
          ],
        ],
      ),
    );
  }
}

/// Name field for the connected (or saved) trainer: free text plus
/// suggestion chips. The alias is only how Shift42 displays the
/// trainer; empty means the Bluetooth name is shown. Each trainer
/// keeps its own alias, also across "Switch trainer".
class TrainerNameField extends StatefulWidget {
  const TrainerNameField({super.key, required this.controller});

  final TrainerController controller;

  static const List<String> suggestions = [
    'Basement',
    'Garage',
    'Living room',
    'Office',
    'CORE 2',
  ];

  @override
  State<TrainerNameField> createState() => _TrainerNameFieldState();
}

class _TrainerNameFieldState extends State<TrainerNameField> {
  late final TextEditingController _text = TextEditingController(
    text: widget.controller.currentTrainerAlias ?? '',
  );
  String? _trainerId;

  @override
  void initState() {
    super.initState();
    _trainerId = widget.controller.currentTrainerId;
  }

  @override
  void didUpdateWidget(TrainerNameField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A different trainer (connected/switched): show its alias. While
    // typing for the same trainer the field owns the text, so saving
    // (which notifies listeners) never rewrites what is being typed.
    final id = widget.controller.currentTrainerId;
    if (id != _trainerId) {
      _trainerId = id;
      _text.text = widget.controller.currentTrainerAlias ?? '';
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save(String value) {
    widget.controller.setCurrentTrainerAlias(value);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final enabled = c.currentTrainerId != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _text,
          enabled: enabled,
          maxLength: maxTrainerAliasLength,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'Trainer name',
            hintText: c.currentTrainerBluetoothName,
            helperText: enabled
                ? 'Shown instead of the Bluetooth name. '
                      'Leave empty to use it again.'
                : 'Connect to a trainer first to name it.',
            counterText: '',
            border: const OutlineInputBorder(),
          ),
          onChanged: _save,
          onSubmitted: _save,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final suggestion in TrainerNameField.suggestions)
              ActionChip(
                label: Text(suggestion),
                onPressed: enabled
                    ? () {
                        _text.text = suggestion;
                        _text.selection = TextSelection.collapsed(
                          offset: suggestion.length,
                        );
                        _save(suggestion);
                      }
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Mode',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              ModeSwitch(controller: c),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: c.connected && !c.resistanceOff
                    ? c.turnResistanceOff
                    : null,
                icon: const Icon(Icons.power_settings_new),
                label: Text(
                  c.resistanceOff
                      ? 'Resistance off (active)'
                      : 'Resistance off',
                ),
              ),
              const Text(
                'Turns the trainer resistance off. Shifting or tapping '
                'Gears/ERG above turns it back on.',
                style: TextStyle(color: Colors.white60),
              ),
              const Divider(height: 32),
              const Text(
                'Gear difficulty',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              Text(
                'Grade change per gear step: '
                '${c.difficulty.toStringAsFixed(2)} %',
                style: const TextStyle(color: Colors.white60),
              ),
              Slider(
                value: c.difficulty,
                min: 0.3,
                max: 1.2,
                divisions: 18,
                label: c.difficulty.toStringAsFixed(2),
                onChanged: c.setDifficulty,
              ),
              const Divider(height: 32),
              const Text(
                'Rider weight',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              Text(
                '${c.riderWeightKg.toStringAsFixed(0)} kg — used to '
                'calculate the virtual speed from your power on a flat '
                'road, like Zwift. Shifting changes your watts, not the '
                'road. The trainer itself only measures power and '
                'cadence.',
                style: const TextStyle(color: Colors.white60),
              ),
              Slider(
                value: c.riderWeightKg,
                min: 20,
                max: 150,
                divisions: 130,
                label: '${c.riderWeightKg.toStringAsFixed(0)} kg',
                onChanged: c.setRiderWeightKg,
              ),
              OutlinedButton(
                onPressed: c.resetSession,
                child: Text(
                  'Reset distance & time '
                  '(${c.distanceKm.toStringAsFixed(1)} km · '
                  '${formatRideTime(c.rideTime)})',
                ),
              ),
              const Divider(height: 32),
              const Text(
                'Trainer',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              Text(
                c.connected
                    ? 'Connected to ${c.connectedDisplayName}'
                          '${c.currentTrainerAlias != null ? ' (${c.deviceName ?? 'trainer'})' : ''}.'
                    : c.savedTrainerName != null
                    ? 'Saved trainer: '
                          '${c.displayNameFor(c.savedTrainerId, c.savedTrainerName!)}'
                          '${c.trainerAlias(c.savedTrainerId) != null ? ' (${c.savedTrainerName})' : ''}. '
                          'Shift42 reconnects to it automatically.'
                    : 'No trainer saved yet.',
                style: const TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 12),
              TrainerNameField(controller: c),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: c.connecting
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        unawaited(c.switchTrainer());
                      },
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Switch trainer'),
              ),
              const Text(
                'Disconnects, forgets the saved trainer and shows all '
                'trainers nearby — tap the one you want to ride. '
                'Useful with two trainers in the house.',
                style: TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: c.connected
                    ? () {
                        Navigator.of(context).pop();
                        unawaited(c.disconnect());
                      }
                    : null,
                icon: const Icon(Icons.bluetooth_disabled),
                label: const Text('Disconnect'),
              ),
              const Divider(height: 32),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.info_outline),
                title: const Text('About'),
                subtitle: const Text(
                  'Shift42 $appVersion · Build $appBuildNumber',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const AboutScreen())),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Opens [url] in the external browser; shows a snackbar on failure.
Future<void> openExternalLink(BuildContext context, String url) async {
  var opened = false;
  try {
    opened = await launchUrl(
      Uri.parse(url),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    opened = false;
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Could not open $url')));
  }
}

/// App-icon mark (dark square, orange up-chevron, pale down-chevron —
/// shift up, shift down), drawn with widgets so no binary asset is
/// needed. Geometry and colors match tool/bootstrap.dart's icon PNGs.
class Shift42Mark extends StatelessWidget {
  const Shift42Mark({super.key, this.size = 96, this.upPress = 0});

  final double size;

  /// 0 = resting, 1 = upper chevron fully "pressed" (splash animation).
  final double upPress;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: const Color(0xFF0B0E13),
        borderRadius: BorderRadius.circular(size * 0.22),
      ),
      child: CustomPaint(painter: _ChevronPainter(upPress: upPress)),
    );
  }
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter({this.upPress = 0});

  final double upPress;

  @override
  void paint(Canvas canvas, Size size) {
    void chevron(Color color, double yEdge, double yTip, {double press = 0}) {
      final dy = press * 0.025;
      final paint = Paint()
        ..color = Color.lerp(color, const Color(0xFFFFD9B8), press * 0.7)!
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * (0.09 + 0.025 * press)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final path = Path()
        ..moveTo(size.width * 0.27, size.height * (yEdge + dy))
        ..lineTo(size.width * 0.50, size.height * (yTip + dy))
        ..lineTo(size.width * 0.73, size.height * (yEdge + dy));
      canvas.drawPath(path, paint);
    }

    chevron(const Color(0xFFFF7A1A), 0.44, 0.23, press: upPress); // up
    chevron(const Color(0xFFFFB37A), 0.56, 0.77); // down, pale
  }

  @override
  bool shouldRepaint(covariant _ChevronPainter oldDelegate) =>
      oldDelegate.upPress != upPress;
}

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Center(child: Shift42Mark()),
          const SizedBox(height: 20),
          const Center(
            child: Text(
              'Shift42',
              style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800),
            ),
          ),
          const Center(
            child: Text(
              'Version $appVersion · Build $appBuildNumber',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Minimal gear shifter for FTMS smart trainers — 24 virtual '
            'gears and ERG mode over Bluetooth. No account, no '
            'subscription, nothing else.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16),
          ),
          const SizedBox(height: 24),
          const Text(
            '“I’ve failed over and over and over again in my life. '
            'And that is why I succeed.”',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15,
              fontStyle: FontStyle.italic,
              color: Colors.white70,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '— Michael Jordan',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.white54),
          ),
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: () =>
                  openExternalLink(context, 'https://agentfortytwo.com'),
              child: const Text('Made by AgentFortyTwo'),
            ),
          ),
          const Divider(height: 40),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.language),
            title: const Text('Website'),
            subtitle: const Text('agentfortytwo.com'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => openExternalLink(context, 'https://agentfortytwo.com'),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.support_outlined),
            title: const Text('GitHub / Support'),
            subtitle: const Text('github.com/agentfortytwo/shift42'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => openExternalLink(
              context,
              'https://github.com/agentfortytwo/shift42/issues',
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('Privacy Policy'),
            subtitle: const Text(
              'No data collected — everything stays '
              'on your device',
            ),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => openExternalLink(
              context,
              'https://github.com/agentfortytwo/shift42/blob/main/'
              'PRIVACY.md',
            ),
          ),
          const Divider(height: 40),
          const Text(
            'Not affiliated with Wahoo or Zwift.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 8),
          const Text(
            '© 2026 AgentFortyTwo. All rights reserved.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white60),
          ),
        ],
      ),
    );
  }
}
