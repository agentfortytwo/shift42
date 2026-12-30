import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'trainer_controller.dart';

/// Keep in sync with `version:` in pubspec.yaml (guarded by a test).
/// Bump [appBuildNumber] on every push so the running build is
/// identifiable in Settings and About.
const String appVersion = '1.3.0';
const int appBuildNumber = 11;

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
                title: const Text(
                  'Shift42',
                  style: TextStyle(fontWeight: FontWeight.w800),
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
                    _StatusBar(controller: c),
                    const SizedBox(height: 8),
                    _ModeSwitch(controller: c),
                    Expanded(
                      child: c.mode == RideMode.gears
                          ? _GearsView(controller: c)
                          : _ErgView(controller: c),
                    ),
                    _LiveData(controller: c),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: SizedBox(
                        width: double.infinity,
                        height: 56,
                        child: FilledButton.tonal(
                          onPressed: c.connected && !c.resistanceOff
                              ? c.turnResistanceOff
                              : null,
                          child: Text(
                            c.resistanceOff
                                ? 'Resistance off — shift to re-engage'
                                : 'Resistance off',
                            style: const TextStyle(fontSize: 18),
                          ),
                        ),
                      ),
                    ),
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

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final color = c.connected
        ? Colors.greenAccent
        : (c.scanning || c.connecting)
        ? Colors.amberAccent
        : Colors.redAccent;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.circle, size: 14, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(c.status, style: const TextStyle(fontSize: 16)),
              ),
              if (c.connected)
                TextButton(
                  onPressed: () => unawaited(c.disconnect()),
                  child: const Text('Disconnect'),
                )
              else if (!c.scanning && !c.connecting)
                TextButton(
                  onPressed: () => unawaited(c.reconnect()),
                  child: const Text('Reconnect'),
                ),
            ],
          ),
          if (c.connected)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => unawaited(c.switchTrainer()),
                icon: const Icon(Icons.swap_horiz, size: 18),
                label: const Text('Switch trainer'),
              ),
            ),
          if (!c.connected && c.candidates.isNotEmpty) ...[
            const SizedBox(height: 4),
            // Scrollable with a height cap so many nearby trainers
            // cannot overflow the screen.
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 240),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: c.candidates.length,
                itemBuilder: (context, index) {
                  final device = c.candidates[index];
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.directions_bike),
                      title: Text(
                        device.name ?? device.rawName ?? 'Unknown trainer',
                      ),
                      subtitle: Text('Signal ${device.rssi ?? '–'} dBm'),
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

class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<RideMode>(
      segments: const [
        ButtonSegment(
          value: RideMode.gears,
          label: Text('Gears', style: TextStyle(fontSize: 18)),
          icon: Icon(Icons.swap_vert),
        ),
        ButtonSegment(
          value: RideMode.erg,
          label: Text('ERG', style: TextStyle(fontSize: 18)),
          icon: Icon(Icons.bolt),
        ),
      ],
      selected: {controller.mode},
      onSelectionChanged: (selection) => controller.setMode(selection.first),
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

class _GearsView extends StatelessWidget {
  const _GearsView({required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _BigButton(symbol: '−', onTap: () => c.shift(-1)),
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
                FittedBox(
                  child: Text(
                    '${c.gear}',
                    style: const TextStyle(
                      fontSize: 160,
                      fontWeight: FontWeight.w800,
                      height: 1,
                    ),
                  ),
                ),
                Text(
                  'of 24 · grade ${c.currentGrade.toStringAsFixed(1)} %',
                  style: const TextStyle(fontSize: 16, color: Colors.white60),
                ),
              ],
            ),
          ),
          Expanded(
            child: _BigButton(symbol: '+', onTap: () => c.shift(1)),
          ),
        ],
      ),
    );
  }
}

class _ErgView extends StatelessWidget {
  const _ErgView({required this.controller});

  final TrainerController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _BigButton(
              symbol: '−',
              repeat: true,
              onTap: () => c.setTargetWatts(c.targetWatts - 5),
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
                FittedBox(
                  child: Text(
                    '${c.targetWatts}',
                    style: const TextStyle(
                      fontSize: 160,
                      fontWeight: FontWeight.w800,
                      height: 1,
                    ),
                  ),
                ),
                const Text(
                  'watts · hold − / + for bigger jumps',
                  style: TextStyle(fontSize: 16, color: Colors.white60),
                ),
              ],
            ),
          ),
          Expanded(
            child: _BigButton(
              symbol: '+',
              repeat: true,
              onTap: () => c.setTargetWatts(c.targetWatts + 5),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveData extends StatelessWidget {
  const _LiveData({required this.controller});

  final TrainerController controller;

  String _format(double? value, int digits) =>
      value == null ? '–' : value.toStringAsFixed(digits);

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final items = [
      ('${_format(c.powerWatts, 0)} W', 'power'),
      ('${_format(c.cadenceRpm, 0)} rpm', 'cadence'),
      ('${_format(c.virtualSpeedKmh, 1)} km/h', 'virtual speed'),
    ];
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final (value, label) in items)
              Column(
                children: [
                  Text(
                    value,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(label, style: const TextStyle(color: Colors.white60)),
                ],
              ),
          ],
        ),
        const SizedBox(height: 8),
        GestureDetector(
          onLongPress: c.resetSession,
          child: Text(
            '${c.distanceKm.toStringAsFixed(1)} km · '
            '${formatRideTime(c.rideTime)} · distance & time '
            '(long-press to reset)',
            style: const TextStyle(color: Colors.white60, fontSize: 16),
          ),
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
                'calculate the virtual speed from your power and the '
                'current grade, like Zwift. The trainer itself only '
                'measures power and cadence.',
                style: const TextStyle(color: Colors.white60),
              ),
              Slider(
                value: c.riderWeightKg,
                min: 40,
                max: 150,
                divisions: 110,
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
                    ? 'Connected to ${c.deviceName ?? 'trainer'}.'
                    : c.savedTrainerName != null
                    ? 'Saved trainer: ${c.savedTrainerName}. '
                          'Shift42 reconnects to it automatically.'
                    : 'No trainer saved yet.',
                style: const TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 8),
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
              const Divider(height: 32),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Diagnostics log',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy),
                    tooltip: 'Copy log',
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: c.logText));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Log copied')),
                        );
                      }
                    },
                  ),
                ],
              ),
              Container(
                height: 320,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF161C26),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: SingleChildScrollView(
                  reverse: true,
                  child: SelectableText(
                    c.logText.isEmpty ? '(empty)' : c.logText,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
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
