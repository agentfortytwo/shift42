import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'ftms.dart';
import 'power_line.dart';
import 'virtual_speed.dart' as vspeed;

enum RideMode { gears, erg }

const String _savedTrainerHint =
    'Searching for your saved trainer… other trainers found are listed '
    'below; tap one to connect to it instead.';

/// Decides which candidate (if any) may be connected automatically.
///
/// If a trainer was used before ([lastDeviceId] stored), only that exact
/// device auto-connects; other trainers found nearby (e.g. in a gym) are
/// listed for a manual tap instead of being taken over. On first run,
/// a single candidate or one with a clearly strongest signal (>= 10 dBm
/// ahead) auto-connects. Returns the device id to connect, or null.
String? autoConnectCandidateId({
  required String? lastDeviceId,
  required List<({String id, int rssi})> candidates,
  bool manualSelection = false,
}) {
  // "Switch trainer" scan: the user picks from the list, nothing
  // auto-connects — not even a single or clearly strongest candidate.
  if (manualSelection || candidates.isEmpty) return null;
  if (lastDeviceId != null) {
    return candidates.any((c) => c.id == lastDeviceId) ? lastDeviceId : null;
  }
  final sorted = [...candidates]..sort((a, b) => b.rssi.compareTo(a.rssi));
  if (sorted.length == 1) return sorted.first.id;
  return sorted.first.rssi - sorted[1].rssi >= 10 ? sorted.first.id : null;
}

/// Maximum length of a user-chosen trainer name (alias).
const int maxTrainerAliasLength = 24;

/// Normalizes a trainer alias: trims, caps the length, and maps an
/// empty result to null (meaning "use the Bluetooth name").
String? normalizeTrainerAlias(String? alias) {
  final trimmed = alias?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  // The limit counts grapheme clusters (what the user sees as one
  // character), matching the text field's maxLength. Truncating by
  // UTF-16 code units could cut an emoji in half.
  return truncateToGraphemes(trimmed, maxTrainerAliasLength).trimRight();
}

/// Truncates [value] to at most [maxClusters] grapheme clusters,
/// keeping emoji sequences (ZWJ, skin tones, flags, keycaps,
/// variation selectors, combining marks) intact.
String truncateToGraphemes(String value, int maxClusters) {
  if (maxClusters <= 0) return '';
  final runes = value.runes.toList();
  var clusters = 0;
  var regionalIndicators = 0;
  var previousWasZwj = false;
  for (var i = 0; i < runes.length; i++) {
    final rune = runes[i];
    final isRegional = rune >= 0x1F1E6 && rune <= 0x1F1FF;
    final joinsPrevious =
        previousWasZwj ||
        rune == 0x200D || // zero-width joiner
        (rune >= 0x0300 && rune <= 0x036F) || // combining marks
        (rune >= 0x1AB0 && rune <= 0x1AFF) ||
        (rune >= 0x20D0 && rune <= 0x20FF) || // incl. keycap U+20E3
        (rune >= 0xFE00 && rune <= 0xFE0F) || // variation selectors
        (rune >= 0x1F3FB && rune <= 0x1F3FF) || // skin tones
        (isRegional && regionalIndicators.isOdd); // flag = RI pair
    if (!joinsPrevious) {
      clusters++;
      if (clusters > maxClusters) {
        return String.fromCharCodes(runes.sublist(0, i));
      }
    }
    regionalIndicators = isRegional ? regionalIndicators + 1 : 0;
    previousWasZwj = rune == 0x200D;
  }
  return value;
}

/// Serializes control-point commands and binds them to a session.
///
/// Every connection gets a session number via [beginSession];
/// [invalidateSession] (disconnect, failed setup, trainer switch)
/// discards all still-queued commands so a stale command can never
/// reach the next trainer. A command already running cannot be
/// unsent, but its session is stale afterwards, so callers can tell
/// its result apart from the current session's.
class SerialCommandQueue {
  int _session = 0;
  bool _running = false;
  final List<_QueuedCommand> _pending = [];

  int get session => _session;
  bool isCurrent(int session) => session == _session;

  /// Starts a new session, discarding queued commands of the old one.
  int beginSession() {
    _session++;
    _discardPending();
    return _session;
  }

  /// Ends the current session, discarding queued commands.
  void invalidateSession() {
    _session++;
    _discardPending();
  }

  void _discardPending() {
    for (final job in _pending) {
      job.complete(null);
    }
    _pending.clear();
  }

  /// Queues [task] for the current session. If the session ends
  /// before the task starts, it never runs and the future completes
  /// with null.
  Future<T?> enqueue<T>(Future<T?> Function(int session) task) {
    final completer = Completer<T?>();
    _pending.add(
      _QueuedCommand(
        _session,
        (session) async {
          try {
            completer.complete(await task(session));
          } catch (_) {
            if (!completer.isCompleted) completer.complete(null);
          }
        },
        () {
          if (!completer.isCompleted) completer.complete(null);
        },
      ),
    );
    unawaited(_pump());
    return completer.future;
  }

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    while (_pending.isNotEmpty) {
      final job = _pending.removeAt(0);
      if (!isCurrent(job.session)) {
        job.complete(null);
        continue;
      }
      await job.run(job.session);
    }
    _running = false;
  }
}

class _QueuedCommand {
  _QueuedCommand(this.session, this.run, this._discard);

  final int session;
  final Future<void> Function(int session) run;
  final void Function() _discard;

  void complete(Object? _) => _discard();
}

/// Display name for a trainer: the user's alias if set, otherwise the
/// Bluetooth name the trainer broadcasts (e.g. "KICKR CORE 86F0").
String trainerDisplayName({String? alias, required String bluetoothName}) =>
    normalizeTrainerAlias(alias) ?? bluetoothName;

/// Formats a ride duration as m:ss below one hour, h:mm:ss above.
String formatRideTime(Duration duration) {
  final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final ss = seconds.toString().padLeft(2, '0');
  if (hours == 0) return '$minutes:$ss';
  return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
}

/// Owns the Bluetooth connection to the trainer and all ride state.
///
/// The UI only reads state and calls intent methods (shift, setMode, ...);
/// every FTMS command goes through a serialized queue here.
class TrainerController extends ChangeNotifier {
  // --- Ride state (persisted) ---
  RideMode mode = RideMode.gears;
  int gear = 12;
  int targetWatts = 150;

  /// Simulation grade change per gear step, in percent.
  double difficulty = 0.7;

  /// Rider weight in kg, used for the virtual speed calculation.
  double riderWeightKg = 75;
  bool resistanceOff = false;

  // --- Connection state ---
  bool scanning = false;
  bool connecting = false;
  bool connected = false;

  /// True while a user disconnect is in flight (neutral-grade
  /// command, then link teardown). No new commands may be issued
  /// in this window; they would race the teardown.
  bool disconnecting = false;
  String status = 'Starting…';
  String? deviceName;

  /// Id of the trainer currently connecting/connected, if any.
  String? deviceId;
  List<BleDevice> candidates = [];

  /// User-chosen trainer names by device id, persisted locally. The
  /// Bluetooth name itself cannot be changed; the alias is only how
  /// Shift42 displays the trainer (status pill, candidate list).
  final Map<String, String> _trainerAliases = {};

  // --- Live data ---
  double? powerWatts;
  double? cadenceRpm;

  /// Smoothed (~3 s mean + EMA) power history of the last minute
  /// for the power line under the gear number. Fed on the power-
  /// line clock (see [powerLineNow]); on disconnect the line runs
  /// out to the left and goes flat.
  final PowerHistory _powerHistory = PowerHistory();

  List<PowerSample> get powerSamples => _powerHistory.samples;
  double get smoothedPowerWatts => _powerHistory.currentWattsAt(powerLineNow);
  double get powerScaleMaxWatts => _powerHistory.scaleMaxAt(powerLineNow);

  /// Clock for the power line: monotonic elapsed minus auto-paused
  /// time. While auto-paused it stands still, so the line freezes
  /// with the ride timer instead of wandering on; on resume it
  /// continues where it froze, with no gap or jump.
  Duration get powerLineNow {
    var now = _elapsed() - _powerLinePausedTotal;
    final since = _powerLinePausedSinceElapsed;
    if (since != null) now -= _elapsed() - since;
    return now.isNegative ? Duration.zero : now;
  }

  bool get isAutoPaused => _powerLinePausedSinceElapsed != null;
  Duration _powerLinePausedTotal = Duration.zero;
  Duration? _powerLinePausedSinceElapsed;
  bool get isRideTimerRunning => _rideTimerStartedElapsed != null;

  /// The power line's dot pings while the rider pedals and the ride
  /// timer runs.
  bool get powerPulseActive =>
      connected && (powerWatts ?? 0) > 0 && isRideTimerRunning;

  /// Test hook: feeds one power reading like a trainer packet would.
  @visibleForTesting
  void debugSimulatePower(double watts) {
    _lastDataPacketElapsed = _elapsed();
    powerWatts = watts;
    _trackPowerForTimer(watts);
    if (!isAutoPaused) _powerHistory.add(powerLineNow, watts);
    notifyListeners();
  }

  /// Flywheel speed reported by the trainer (not displayed; it does
  /// not react to virtual gear changes with a single-sprocket cog).
  double? speedKmh;

  /// Virtual road speed in km/h, calculated from power, grade and rider
  /// weight, smoothed for display. Null while disconnected.
  double? virtualSpeedKmh;

  /// Session distance in km, integrated from the smoothed virtual
  /// speed while connected. Starts at 0 on app launch, not persisted.
  double distanceKm = 0;

  /// Accumulated ride time from finished running stretches. The timer
  /// starts at the first power > 0 after connecting, keeps running
  /// while coasting, pauses on disconnect and resumes on reconnect.
  /// Not persisted; reset together with the distance.
  Duration _rideTimeAccumulated = Duration.zero;
  Duration? _rideTimerStartedElapsed;
  Timer? _rideTick;

  /// Auto-pause: when power stays at 0 for more than this while
  /// connected, the ride timer pauses (short coasting still counts).
  /// It resumes as soon as power > 0 again.
  static const autoPauseAfter = Duration(seconds: 10);
  Duration? _zeroPowerSinceElapsed;

  /// Last packet of any kind / last packet with power > 0, on the
  /// monotonic clock. Auto-pause must also fire when data simply
  /// stops arriving (trainer asleep, link silent) instead of
  /// packets reporting 0 W.
  Duration? _lastDataPacketElapsed;
  Duration? _lastPositivePowerElapsed;

  /// Monotonic clock for ride time and distance integration. Wall
  /// clock changes (NTP, timezone, manual) must not invent or erase
  /// kilometres or minutes. Injectable for tests.
  final Stopwatch _stopwatch = Stopwatch()..start();
  final Duration Function()? _elapsedProvider;

  /// Injectable for tests; default to the platform wakelock.
  final Future<void> Function() _wakelockEnable;
  final Future<void> Function() _wakelockDisable;

  TrainerController({
    this._elapsedProvider,
    Future<void> Function()? wakelockEnable,
    Future<void> Function()? wakelockDisable,
  }) : _wakelockEnable = wakelockEnable ?? WakelockPlus.enable,
       _wakelockDisable = wakelockDisable ?? WakelockPlus.disable;

  void _disableWakelock() {
    try {
      unawaited(_wakelockDisable().catchError((_) {}));
    } catch (_) {}
  }

  /// Enables the wakelock for [session]. If the link dropped while
  /// enabling was in flight, the cleanup's disable may already have
  /// run — disable again so no wakelock survives a dead connection.
  @visibleForTesting
  Future<void> enableWakelockForSession(int session) async {
    try {
      await _wakelockEnable();
    } catch (_) {
      return;
    }
    if (!connected || !_commandQueue.isCurrent(session)) {
      _disableWakelock();
    }
  }

  Duration _elapsed() => _elapsedProvider?.call() ?? _stopwatch.elapsed;

  Duration get rideTime {
    final startedAt = _rideTimerStartedElapsed;
    if (startedAt == null) return _rideTimeAccumulated;
    final running = _elapsed() - startedAt;
    return _rideTimeAccumulated +
        (running.isNegative ? Duration.zero : running);
  }

  SharedPreferences? _prefs;
  BleDevice? _device;
  BleCharacteristic? _controlPoint;
  StreamSubscription<BleDevice>? _scanSub;
  StreamSubscription<AvailabilityState>? _availabilitySub;
  StreamSubscription<bool>? _connectionSub;
  StreamSubscription<Uint8List>? _dataSub;
  StreamSubscription<Uint8List>? _responseSub;
  Timer? _candidateTimer;
  Timer? _scanTimer;
  Timer? _ergDebounce;

  /// Incremented for every connect attempt; stale attempts must not
  /// touch state after a newer attempt (or a cleanup) took over.
  int _connectAttempt = 0;

  /// Commands are bound to the session that queued them; ending a
  /// session discards everything still queued (see [SerialCommandQueue]).
  final SerialCommandQueue _commandQueue = SerialCommandQueue();

  /// A device teardown (disconnect after a failed setup) still in
  /// flight. A new connect attempt waits for it, so the old
  /// disconnect cannot kill the new connection to the same trainer.
  Future<void>? _pendingTeardown;

  /// True while a scan is being set up (permission/availability
  /// checks), so a double tap cannot start two scans.
  bool _scanStarting = false;

  /// True once the BLE link is up during setup, so a disconnect event
  /// before that (initial stream state) is not mistaken for a drop.
  bool _linkEstablished = false;

  /// Set when the link drops during setup; checked after each await so
  /// setup fails fast instead of leaking listeners.
  bool _setupAborted = false;
  Duration? _lastSpeedElapsed;
  bool _userDisconnect = false;

  /// True after "Switch trainer" until a trainer was actually chosen
  /// and connected: candidates are only listed, nothing auto-connects
  /// — not even via "Reconnect" after a scan timed out without a
  /// selection. Cleared only by a successful connection.
  bool _manualSelectionRequired = false;

  bool get manualSelectionRequired => _manualSelectionRequired;
  bool _disposed = false;

  /// The single command currently waiting for its indication. FTMS
  /// responses carry no sequence number, only the opcode, so at most
  /// one response may be outstanding and anything else is discarded.
  Completer<ControlPointResponse?>? _pendingResponse;
  int? _pendingOpcode;
  int? _pendingSession;

  /// After a response timeout, a late indication for that opcode may
  /// still arrive and must not be mistaken for the next command's
  /// answer. The next command with the same opcode waits out this
  /// quarantine, discarding whatever arrives meanwhile.
  int? _quarantinedOpcode;
  Duration _quarantineUntilElapsed = Duration.zero;

  /// True when connected and the status is the plain connected message,
  /// so the UI can show just the trainer name in the status pill. Any
  /// other status (e.g. a command error) must stay visible as text.
  bool get hasPlainConnectedStatus =>
      connected && status == 'Connected to $deviceName';

  /// Simulation grade the trainer is set to for the current gear. This
  /// is resistance, not a road: the virtual speed is always calculated
  /// on a flat road (see [_updateVirtualSpeed]).
  double get currentGrade => gradeForGear(gear, difficulty);

  Future<void> init() async {
    try {
      await _init();
    } catch (e) {
      _setStatus('Startup failed. Restart the app or tap Reconnect.');
    }
  }

  Future<void> _init() async {
    _prefs = await SharedPreferences.getInstance();
    mode = _prefs!.getString('mode') == 'erg' ? RideMode.erg : RideMode.gears;
    gear = (_prefs!.getInt('gear') ?? 12).clamp(1, 24);
    targetWatts = (_prefs!.getInt('targetWatts') ?? 150).clamp(50, 1000);
    difficulty = (_prefs!.getDouble('difficulty') ?? 0.7).clamp(0.3, 1.2);
    riderWeightKg = (_prefs!.getDouble('riderWeightKg') ?? 75).clamp(20, 150);
    _loadTrainerAliases();
    _availabilitySub = UniversalBle.availabilityStream.listen((state) {
      if (state == AvailabilityState.poweredOff && !connected) {
        _setStatus('Bluetooth is off. Turn it on, then tap Reconnect.');
      } else if (state == AvailabilityState.unauthorized && !connected) {
        _setStatus(
          'Bluetooth permission denied. Allow it in system settings, '
          'then tap Reconnect.',
        );
      }
    });
    notifyListeners();
    await startScan();
  }

  // ------------------------------------------------------------------ scan

  Future<void> startScan({bool manualSelection = false}) async {
    if (scanning || _scanStarting || connecting || connected) return;
    _scanStarting = true;
    try {
      await _startScan(manualSelection: manualSelection);
    } finally {
      _scanStarting = false;
    }
  }

  Future<void> _startScan({required bool manualSelection}) async {
    // A pending manual selection (switch trainer) survives scan
    // timeouts and Reconnect taps; only a successful connection
    // clears it. A plain scan must never silently re-enable
    // auto-connect to whichever trainer answers first.
    if (manualSelection) _manualSelectionRequired = true;
    final manual = manualSelection || _manualSelectionRequired;
    candidates = [];
    try {
      await UniversalBle.requestPermissions(withAndroidFineLocation: false);
    } catch (e) {
      _setStatus('Bluetooth permission denied. Allow it, then tap Reconnect.');
      return;
    }
    final AvailabilityState availability;
    try {
      availability = await UniversalBle.getBluetoothAvailabilityState();
    } catch (e) {
      _setStatus('Bluetooth check failed. Tap Reconnect to try again.');
      return;
    }
    if (availability == AvailabilityState.poweredOff) {
      _setStatus('Bluetooth is off. Turn it on, then tap Reconnect.');
      return;
    }
    if (availability == AvailabilityState.unauthorized) {
      _setStatus(
        'Bluetooth permission denied. Allow it in system settings, '
        'then tap Reconnect.',
      );
      return;
    }
    scanning = true;
    _setStatus(
      manual
          ? 'Tap your trainer to connect.'
          : 'Searching for trainer… pedal to wake it up.',
    );
    _scanSub ??= UniversalBle.scanStream.listen(_onScanResult);
    try {
      // No platform scan filter: we match FTMS / KICKR ourselves so a
      // trainer that does not advertise the service still shows up by name.
      await UniversalBle.startScan();
    } catch (e) {
      scanning = false;
      _setStatus('Scan failed: $e');
      notifyListeners();
      return;
    }
    // Do not scan forever: after 30 s without an auto-connect, stop and
    // tell the user what to do. Found candidates stay listed for a tap.
    _scanTimer?.cancel();
    _scanTimer = Timer(const Duration(seconds: 30), () {
      _scanTimer = null;
      if (!scanning || connecting || connected) return;
      unawaited(_stopScan());
      _setStatus(
        candidates.isEmpty
            ? 'No trainer found. Pedal to wake it, then tap Reconnect.'
            : 'Tap your trainer to connect, or tap Reconnect to search '
                  'again.',
      );
    });
    notifyListeners();
  }

  void _onScanResult(BleDevice device) {
    if (!scanning || connecting || connected) return;
    final name = device.name ?? device.rawName ?? '';
    final advertisesFtms = device.services.any(
      (s) => s.toLowerCase().contains('1826'),
    );
    final isKickr = name.toUpperCase().contains('KICKR');
    if (!advertisesFtms && !isKickr) return;

    final existing = candidates.indexWhere(
      (d) => d.deviceId == device.deviceId,
    );
    if (existing >= 0) {
      candidates[existing] = device;
    } else {
      candidates.add(device);
    }
    candidates.sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
    notifyListeners();

    if (_manualSelectionRequired) {
      // Switch-trainer scan: list only, the user taps their trainer.
      if (status != 'Tap your trainer to connect.') {
        _setStatus('Tap your trainer to connect.');
      }
      return;
    }
    final lastId = _prefs?.getString('lastDeviceId');
    if (lastId != null) {
      // A saved trainer exists: auto-connect only that one, never a
      // foreign trainer that happens to be nearby. Others stay listed
      // for a manual tap.
      if (device.deviceId == lastId) {
        unawaited(connectTo(device));
      } else if (status != _savedTrainerHint) {
        _setStatus(_savedTrainerHint);
      }
      return;
    }
    // First run: collect candidates briefly, then decide.
    _candidateTimer ??= Timer(const Duration(milliseconds: 2500), () {
      _candidateTimer = null;
      if (!scanning || connecting || connected || candidates.isEmpty) return;
      final targetId = autoConnectCandidateId(
        lastDeviceId: null,
        candidates: [
          for (final d in candidates) (id: d.deviceId, rssi: d.rssi ?? -999),
        ],
      );
      if (targetId != null) {
        unawaited(
          connectTo(candidates.firstWhere((d) => d.deviceId == targetId)),
        );
      } else {
        _setStatus('Several trainers found. Tap yours to connect.');
      }
    });
  }

  Future<void> _stopScan() async {
    _candidateTimer?.cancel();
    _candidateTimer = null;
    _scanTimer?.cancel();
    _scanTimer = null;
    if (!scanning) return;
    scanning = false;
    try {
      await UniversalBle.stopScan();
    } catch (_) {
      // Scan may already be stopped by the platform.
    }
  }

  // -------------------------------------------------------------- connect

  Future<void> connectTo(BleDevice device) async {
    if (connecting || connected || disconnecting) return;
    // Claim the attempt synchronously, before any await, so a second
    // tap cannot start a competing attempt.
    connecting = true;
    final attempt = ++_connectAttempt;
    // New session: queued commands of any previous connection are
    // discarded and can never reach this trainer.
    final session = _commandQueue.beginSession();
    _ergDebounce?.cancel();
    _ergDebounce = null;
    _userDisconnect = false;
    _linkEstablished = false;
    _setupAborted = false;
    _device = device;
    deviceId = device.deviceId;
    deviceName = device.name ?? device.rawName ?? 'Trainer';
    _setStatus('Connecting to $deviceName…');
    await _stopScan();
    // Wait out a still-running teardown of the previous connection:
    // its disconnect must finish before this attempt connects, or it
    // could tear down the new link to the same trainer.
    final teardown = _pendingTeardown;
    if (teardown != null) {
      await teardown;
      if (attempt != _connectAttempt) return;
    }

    void throwIfAborted() {
      if (attempt != _connectAttempt ||
          !_commandQueue.isCurrent(session) ||
          _setupAborted) {
        throw StateError('Connection lost during setup');
      }
    }

    try {
      // Watch the link from the start: a drop during setup (after the
      // link came up) aborts setup instead of leaking listeners. Events
      // before the link is established are the stream's initial state.
      _connectionSub = device.connectionStream.listen((isConnected) {
        if (isConnected || attempt != _connectAttempt) return;
        if (connected) {
          _onDisconnected();
        } else if (_linkEstablished) {
          _setupAborted = true;
        }
      });

      await device.connect(timeout: const Duration(seconds: 20));
      _linkEstablished = true;
      throwIfAborted();

      await device.discoverServices().timeout(const Duration(seconds: 10));
      throwIfAborted();

      final feature = await device
          .getCharacteristic(ftmsFeatureUuid, service: ftmsServiceUuid)
          .timeout(const Duration(seconds: 10));
      await feature.read().timeout(const Duration(seconds: 10));
      throwIfAborted();

      final dataChar = await device
          .getCharacteristic(indoorBikeDataUuid, service: ftmsServiceUuid)
          .timeout(const Duration(seconds: 10));
      _controlPoint = await device
          .getCharacteristic(controlPointUuid, service: ftmsServiceUuid)
          .timeout(const Duration(seconds: 10));
      throwIfAborted();

      // Listen before subscribing so no early packet is missed.
      _dataSub = dataChar.onValueReceived.listen(_onIndoorBikeData);
      _responseSub = _controlPoint!.onValueReceived.listen(_onIndication);
      await _controlPoint!.indications.subscribe().timeout(
        const Duration(seconds: 10),
      );
      await dataChar.notifications.subscribe().timeout(
        const Duration(seconds: 10),
      );
      throwIfAborted();

      connected = true;
      connecting = false;
      resistanceOff = false;
      // A trainer was chosen and connected: manual selection ends.
      _manualSelectionRequired = false;
      await _prefs?.setString('lastDeviceId', device.deviceId);
      // The link can drop during these awaits; cleanup has then
      // already run and this attempt must not resurrect state,
      // status, wakelock or commands for a dead connection.
      if (attempt != _connectAttempt || !_commandQueue.isCurrent(session)) {
        return;
      }
      await _prefs?.setString('lastDeviceName', deviceName!);
      if (attempt != _connectAttempt || !_commandQueue.isCurrent(session)) {
        return;
      }
      await enableWakelockForSession(session);
      if (attempt != _connectAttempt || !_commandQueue.isCurrent(session)) {
        return;
      }
      _setStatus('Connected to $deviceName');

      _reportCommandResult(
        await _sendCommand(requestControlCommand(), 'Request control'),
        'request control',
      );
      _reportCommandResult(
        await _sendCommand(startOrResumeCommand(), 'Start/resume'),
        'start the trainer',
      );
      await _applyCurrentMode();
    } catch (e) {
      if (attempt != _connectAttempt) return;
      _cleanupConnection();
      // Best effort: do not leave a half-open link behind. Registered
      // as pending teardown so a new attempt waits for it instead of
      // being killed by this disconnect.
      final teardown = () async {
        try {
          await device.disconnect().timeout(const Duration(seconds: 5));
        } catch (_) {}
      }();
      _pendingTeardown = teardown;
      await teardown;
      if (identical(_pendingTeardown, teardown)) _pendingTeardown = null;
      // A newer attempt took over meanwhile; its status wins.
      if (attempt != _connectAttempt) return;
      _setStatus(
        'Connection failed. Pedal to wake the trainer, '
        'close Zwift/Wahoo apps, then tap Reconnect.',
      );
      notifyListeners();
    }
  }

  /// Shared teardown for failed setup and lost connections: cancels all
  /// per-connection listeners, releases the wakelock and clears live
  /// data, so no stale "connected" state can survive.
  void _cleanupConnection() {
    // End the session first: queued commands are discarded and a
    // still-running command's result is recognisably stale.
    _commandQueue.invalidateSession();
    _ergDebounce?.cancel();
    _ergDebounce = null;
    connected = false;
    connecting = false;
    _linkEstablished = false;
    _setupAborted = false;
    _device = null;
    _controlPoint = null;
    deviceName = null;
    deviceId = null;
    // Disconnect ends any auto-pause freeze: the line clock runs
    // again from where it froze, so the line runs out normally.
    final pausedSince = _powerLinePausedSinceElapsed;
    if (pausedSince != null) {
      _powerLinePausedTotal += _elapsed() - pausedSince;
      _powerLinePausedSinceElapsed = null;
    }
    if (powerWatts != null) _powerHistory.add(powerLineNow, 0);
    powerWatts = null;
    cadenceRpm = null;
    speedKmh = null;
    virtualSpeedKmh = null;
    _lastSpeedElapsed = null;
    _zeroPowerSinceElapsed = null;
    _lastDataPacketElapsed = null;
    _lastPositivePowerElapsed = null;
    _pauseRideTimer();
    if (_pendingResponse != null && !_pendingResponse!.isCompleted) {
      _pendingResponse!.complete(null);
    }
    _pendingResponse = null;
    _pendingOpcode = null;
    _pendingSession = null;
    _quarantinedOpcode = null;
    unawaited(_dataSub?.cancel());
    unawaited(_responseSub?.cancel());
    unawaited(_connectionSub?.cancel());
    _dataSub = null;
    _responseSub = null;
    _connectionSub = null;
    _disableWakelock();
  }

  /// Test hook for the shared teardown.
  @visibleForTesting
  void debugCleanupConnection() => _cleanupConnection();

  void _onDisconnected() {
    if (!connected && !connecting) return;
    _cleanupConnection();
    _setStatus(
      _userDisconnect
          ? 'Disconnected. Tap Reconnect to ride again.'
          : 'Connection lost. Tap Reconnect.',
    );
    notifyListeners();
  }

  Future<void> disconnect() async {
    if (!connected || _device == null || disconnecting) return;
    final session = _commandQueue.session;
    final device = _device!;
    _userDisconnect = true;
    // From here on no new commands: shifting etc. during teardown
    // must not race the neutral-grade command or the link drop.
    disconnecting = true;
    notifyListeners();
    _ergDebounce?.cancel();
    _ergDebounce = null;
    try {
      // Best effort: leave the trainer at a neutral grade. This is
      // the one command allowed while disconnecting; anything
      // queued behind it belongs to the ending session and is
      // discarded by the cleanup, never sent afterwards.
      try {
        await _sendCommand(
          setSimulationCommand(gradePercent: 0),
          'Neutral grade before disconnect',
          allowWhileDisconnecting: true,
        ).timeout(const Duration(seconds: 3));
      } catch (_) {}
      final teardown = () async {
        try {
          await device.disconnect().timeout(const Duration(seconds: 5));
        } catch (_) {
          // State is cleared below either way.
        }
      }();
      _pendingTeardown = teardown;
      await teardown;
      if (identical(_pendingTeardown, teardown)) _pendingTeardown = null;
      // The connection stream normally reports this; if it does not,
      // clear the state here instead of staying "connected" forever.
      // Only for this session: a newer connection must not be cleared.
      if (connected && _commandQueue.isCurrent(session)) _onDisconnected();
    } finally {
      disconnecting = false;
      notifyListeners();
    }
  }

  Future<void> reconnect() async {
    if (connected || connecting || disconnecting) return;
    candidates = [];
    // After "Switch trainer" without a selection, Reconnect searches
    // again but still connects nothing automatically.
    await startScan(manualSelection: _manualSelectionRequired);
  }

  /// For households with two trainers: disconnects, forgets the saved
  /// trainer and scans with auto-connect suppressed, so the user can
  /// tap the right trainer from the list in peace. The tapped trainer
  /// becomes the new saved one (see [connectTo]).
  Future<void> switchTrainer() async {
    if (connecting || disconnecting) return;
    // Manual from now on, until a trainer is chosen and connected —
    // even if this scan times out and the user taps Reconnect.
    _manualSelectionRequired = true;
    _ergDebounce?.cancel();
    _ergDebounce = null;
    if (connected) {
      await disconnect();
    } else if (scanning) {
      await _stopScan();
    }
    await _prefs?.remove('lastDeviceId');
    await _prefs?.remove('lastDeviceName');
    candidates = [];
    await startScan(manualSelection: true);
  }

  /// Name of the saved trainer, if any (for display in Settings).
  String? get savedTrainerName => _prefs?.getString('lastDeviceName');

  /// Id of the saved trainer, if any.
  String? get savedTrainerId => _prefs?.getString('lastDeviceId');

  // ---------------------------------------------------------- trainer alias

  void _loadTrainerAliases() {
    _trainerAliases.clear();
    final raw = _prefs?.getString('trainerAliases');
    if (raw == null) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((id, alias) {
          final normalized = normalizeTrainerAlias(alias?.toString());
          if (normalized != null) _trainerAliases['$id'] = normalized;
        });
      }
    } catch (_) {
      // Corrupt stored aliases must not break startup; Bluetooth
      // names are shown instead.
    }
  }

  /// The user's name for the trainer with [id], or null.
  String? trainerAlias(String? id) => id == null ? null : _trainerAliases[id];

  /// Alias if set, otherwise the Bluetooth name.
  String displayNameFor(String? id, String bluetoothName) =>
      trainerDisplayName(alias: trainerAlias(id), bluetoothName: bluetoothName);

  /// Trainer the Settings name field edits: the connected/connecting
  /// one, or the saved one when disconnected.
  String? get currentTrainerId => deviceId ?? savedTrainerId;

  /// Bluetooth name of [currentTrainerId], if known.
  String? get currentTrainerBluetoothName => deviceName ?? savedTrainerName;

  /// Alias of [currentTrainerId], if set.
  String? get currentTrainerAlias => trainerAlias(currentTrainerId);

  /// Display name of the connected trainer (alias wins).
  String get connectedDisplayName =>
      displayNameFor(deviceId, deviceName ?? 'Trainer');

  /// Sets or clears (empty/null) the alias for one trainer and
  /// persists all aliases. Aliases survive "Switch trainer" — only
  /// the saved-trainer pointer is forgotten there.
  void setTrainerAliasFor(String id, String? alias) {
    final normalized = normalizeTrainerAlias(alias);
    if (normalized == null) {
      _trainerAliases.remove(id);
    } else {
      _trainerAliases[id] = normalized;
    }
    unawaited(_prefs?.setString('trainerAliases', jsonEncode(_trainerAliases)));
    notifyListeners();
  }

  /// Sets or clears the alias of [currentTrainerId]; no-op when there
  /// is no connected or saved trainer yet.
  void setCurrentTrainerAlias(String? alias) {
    final id = currentTrainerId;
    if (id == null) return;
    setTrainerAliasFor(id, alias);
  }

  /// Recomputes the smoothed virtual speed from live power and rider
  /// weight on a flat road (EMA, ~2.5 s time constant, so power spikes
  /// do not make the display jump).
  ///
  /// The gear is resistance, not terrain: like in Zwift, shifting must
  /// not change the speed calculation itself, only the watts the rider
  /// produces. There is no virtual route here, so the road grade is
  /// always 0 — in gears, ERG and resistance-off alike. That also means
  /// 0 W is standstill everywhere, so the session distance never counts
  /// up without pedalling.
  void _updateVirtualSpeed() {
    if (!connected) {
      virtualSpeedKmh = null;
      _lastSpeedElapsed = null;
      return;
    }
    final target = vspeed.virtualSpeedKmh(
      powerWatts: powerWatts ?? 0,
      gradePercent: 0,
      riderWeightKg: riderWeightKg,
    );
    final now = _elapsed();
    final last = _lastSpeedElapsed;
    _lastSpeedElapsed = now;
    if (virtualSpeedKmh == null || last == null) {
      virtualSpeedKmh = target;
      return;
    }
    final dtSeconds = math.max(0, (now - last).inMicroseconds) / 1000000;
    final alpha = 1 - math.exp(-dtSeconds / 2.5);
    final previous = virtualSpeedKmh!;
    virtualSpeedKmh = previous + (target - previous) * alpha;
    // Trapezoid over the smoothed speed, only while connected (this
    // method returns early when disconnected). The EMA uses the real
    // dt (a long gap simply
    // snaps the display to the current speed), while the distance
    // integration caps dt so a data pause is not counted in full.
    distanceKm = vspeed.integrateDistanceKm(
      distanceKm,
      (previous + virtualSpeedKmh!) / 2,
      dtSeconds,
    );
  }

  // -------------------------------------------------------------- commands

  void _onIndication(Uint8List data) {
    final response = parseControlPointResponse(data);
    // Accept only the answer to the one outstanding command of the
    // current session. Late, duplicate or foreign-session indications
    // are discarded, never handed to a later command.
    if (response != null &&
        _pendingResponse != null &&
        !_pendingResponse!.isCompleted &&
        response.requestOpcode == _pendingOpcode &&
        _pendingSession != null &&
        _commandQueue.isCurrent(_pendingSession!)) {
      _pendingResponse!.complete(response);
    }
  }

  void _onIndoorBikeData(Uint8List data) {
    _lastDataPacketElapsed = _elapsed();
    final parsed = parseIndoorBikeData(data);
    if (parsed.cadenceRpm != null) cadenceRpm = parsed.cadenceRpm;
    if (parsed.speedKmh != null) speedKmh = parsed.speedKmh;
    if (parsed.powerWatts != null) {
      powerWatts = parsed.powerWatts!.toDouble();
      // Track first: pedalling resumes timer and power line, then
      // the reading lands on the (unfrozen) power-line clock. While
      // auto-paused, 0 W packets add nothing — the line is frozen.
      _trackPowerForTimer(powerWatts!);
      if (!isAutoPaused) _powerHistory.add(powerLineNow, powerWatts!);
    } else if (powerWatts == null || powerWatts == 0) {
      _trackPowerForTimer(0);
    }
    // Packets without a power field prove the link is alive but
    // not that the rider pedals: the stale power value must not
    // keep the timer (or auto-pause) alive — checkAutoPause sees
    // the ageing last-positive timestamp on the 1 s tick.
    _updateVirtualSpeed();
    notifyListeners();
  }

  /// Queues a control point write in the current session and waits
  /// for its indication. Returns the response, or null on timeout,
  /// write failure, or when the session ended before it ran.
  Future<ControlPointResponse?> _sendCommand(
    Uint8List command,
    String label, {
    bool allowWhileDisconnecting = false,
  }) {
    // While disconnecting, only the neutral-grade command may go
    // out; everything else is dropped instead of racing teardown.
    if (disconnecting && !allowWhileDisconnecting) {
      return Future<ControlPointResponse?>.value(null);
    }
    return _commandQueue.enqueue(
      (session) => _sendCommandNow(command, label, session: session),
    );
  }

  /// Runs inside the command queue; retries call this directly so they do
  /// not deadlock waiting for the queue slot they already hold.
  Future<ControlPointResponse?> _sendCommandNow(
    Uint8List command,
    String label, {
    required int session,
    bool isRetry = false,
  }) async {
    final controlPoint = _controlPoint;
    if (!connected ||
        controlPoint == null ||
        !_commandQueue.isCurrent(session)) {
      return null;
    }
    // A previous command with this opcode timed out: its late
    // indication may still be in flight. Wait out the quarantine
    // (discarding whatever arrives) so it cannot be mistaken for
    // this command's answer — FTMS responses have no sequence number.
    if (_quarantinedOpcode == command[0]) {
      final wait = _quarantineUntilElapsed - _elapsed();
      if (!wait.isNegative && wait > Duration.zero) {
        await Future<void>.delayed(wait);
      }
      _quarantinedOpcode = null;
      if (!connected || !_commandQueue.isCurrent(session)) return null;
    }
    final completer = Completer<ControlPointResponse?>();
    _pendingResponse = completer;
    _pendingOpcode = command[0];
    _pendingSession = session;
    try {
      // A hanging write must not block the command queue forever.
      await controlPoint.write(command).timeout(const Duration(seconds: 3));
    } catch (e) {
      if (!completer.isCompleted) completer.complete(null);
    }
    final response = await completer.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        return null;
      },
    );
    if (identical(_pendingResponse, completer)) {
      _pendingResponse = null;
      _pendingOpcode = null;
      _pendingSession = null;
    }
    if (!_commandQueue.isCurrent(session)) return null;
    if (response == null) {
      // Timed out or write failed: a late indication is possible.
      _quarantinedOpcode = command[0];
      _quarantineUntilElapsed = _elapsed() + const Duration(milliseconds: 1000);
      return null;
    }
    if (response.isControlNotPermitted && !isRetry) {
      // Another app may have held control; take it back once and retry.
      final request = await _sendCommandNow(
        requestControlCommand(),
        'Request control (retry)',
        session: session,
        isRetry: true,
      );
      if (request?.isSuccess ?? false) {
        return _sendCommandNow(command, label, session: session, isRetry: true);
      }
      if (_commandQueue.isCurrent(session)) {
        _setStatus(
          'Trainer refused control. Close Zwift/Wahoo apps and reconnect.',
        );
      }
    }
    return response;
  }

  /// Makes command failures visible in the status line instead of only
  /// in the log. The displayed gear/watts are not reverted (the trainer
  /// state is unknown), but the status must not claim success. The next
  /// successful command restores the plain "Connected to …" status.
  void _reportCommandResult(ControlPointResponse? response, String what) {
    if (!connected) return;
    if (response?.isSuccess ?? false) {
      if (status.startsWith('Trainer did not') ||
          status.startsWith('Trainer refused')) {
        _setStatus('Connected to $deviceName');
      }
      return;
    }
    // The control-not-permitted path already set its specific status.
    if (status.startsWith('Trainer refused')) return;
    _setStatus(
      'Trainer did not accept the change. Check the connection '
      'and try again.',
    );
  }

  Future<void> _applyCurrentMode() async {
    if (!connected || disconnecting) return;
    final ControlPointResponse? response;
    final String what;
    if (resistanceOff) {
      what = 'turn resistance off';
      response = await _sendCommand(
        setSimulationCommand(gradePercent: -5),
        'Resistance off (grade -5 %)',
      );
    } else if (mode == RideMode.gears) {
      what = 'change gear';
      response = await _sendCommand(
        setSimulationCommand(gradePercent: currentGrade),
        'Gear $gear (grade ${currentGrade.toStringAsFixed(2)} %)',
      );
    } else {
      what = 'set ERG target';
      response = await _sendCommand(
        setTargetPowerCommand(targetWatts),
        'ERG target $targetWatts W',
      );
    }
    _reportCommandResult(response, what);
  }

  // ---------------------------------------------------------------- intents

  void shift(int delta) {
    if (disconnecting) return;
    final newGear = (gear + delta).clamp(1, 24);
    if (newGear == gear && !resistanceOff) return;
    gear = newGear;
    resistanceOff = false;
    unawaited(_prefs?.setInt('gear', gear));
    _updateVirtualSpeed();
    notifyListeners();
    unawaited(_applyCurrentMode());
  }

  void setTargetWatts(int watts) {
    if (disconnecting) return;
    targetWatts = watts.clamp(50, 1000);
    resistanceOff = false;
    unawaited(_prefs?.setInt('targetWatts', targetWatts));
    _updateVirtualSpeed();
    notifyListeners();
    _ergDebounce?.cancel();
    final session = _commandQueue.session;
    _ergDebounce = Timer(const Duration(milliseconds: 300), () {
      // Never apply a debounced ERG change to a later session/trainer.
      if (!_commandQueue.isCurrent(session)) return;
      unawaited(_applyCurrentMode());
    });
  }

  void setMode(RideMode newMode) {
    if (disconnecting) return;
    // Tapping the current mode while resistance is off (the "Off"
    // segment) must re-engage it, not be a no-op.
    if (mode == newMode && !resistanceOff) return;
    mode = newMode;
    resistanceOff = false;
    unawaited(_prefs?.setString('mode', mode.name));
    _updateVirtualSpeed();
    notifyListeners();
    unawaited(_applyCurrentMode());
  }

  void _trackPowerForTimer(double watts) {
    if (!connected) return;
    if (watts > 0) {
      _zeroPowerSinceElapsed = null;
      _lastPositivePowerElapsed = _elapsed();
      _startRideTimer();
    } else {
      _zeroPowerSinceElapsed ??= _elapsed();
      checkAutoPause();
    }
  }

  /// Pauses the ride timer when there has been no power for more
  /// than [autoPauseAfter]: packets reporting 0 W, packets without
  /// a power field, or no packets at all (trainer asleep, silent
  /// link). Called on data packets and the 1 s tick; the tick is
  /// what fires it when data stops arriving entirely. Resumes on
  /// the next power > 0 (see [_trackPowerForTimer]).
  @visibleForTesting
  void checkAutoPause() {
    if (_rideTimerStartedElapsed == null) return;
    final now = _elapsed();
    bool stale(Duration? since) =>
        since != null && now - since > autoPauseAfter;
    // Zero-power packets: count from the first 0 W. Silence (or
    // power-less packets) after pedalling: count from the last
    // positive reading / last packet, whichever is older evidence
    // that pedalling stopped. A fresh 0 W packet after a long
    // silence does not restart the clock — the pause was already
    // due during the silence.
    final zeroStale = stale(_zeroPowerSinceElapsed);
    final positiveStale =
        stale(_lastPositivePowerElapsed) &&
        (_zeroPowerSinceElapsed == null ||
            _lastPositivePowerElapsed!.compareTo(_zeroPowerSinceElapsed!) <= 0);
    final dataStale = stale(_lastDataPacketElapsed);
    if (zeroStale || positiveStale || dataStale) {
      // Final sample at the freeze point, then the power line
      // freezes together with the ride timer.
      _powerHistory.add(powerLineNow, 0);
      _powerLinePausedSinceElapsed = _elapsed();
      _pauseRideTimer();
      // Freeze UI/animation now, not at the next packet/tick.
      if (!_disposed) notifyListeners();
    }
  }

  void _startRideTimer() {
    final pausedSince = _powerLinePausedSinceElapsed;
    if (pausedSince != null) {
      _powerLinePausedTotal += _elapsed() - pausedSince;
      _powerLinePausedSinceElapsed = null;
    }
    if (_rideTimerStartedElapsed != null) return;
    _rideTimerStartedElapsed = _elapsed();
    // One rebuild per second so the displayed time counts up; no tick
    // (and no rebuilds) while the timer is paused or not started.
    _rideTick?.cancel();
    _rideTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed) return;
      checkAutoPause();
      notifyListeners();
    });
  }

  void _pauseRideTimer() {
    final startedAt = _rideTimerStartedElapsed;
    if (startedAt == null) return;
    final running = _elapsed() - startedAt;
    if (!running.isNegative) _rideTimeAccumulated += running;
    _rideTimerStartedElapsed = null;
    _rideTick?.cancel();
    _rideTick = null;
  }

  /// Resets session distance and ride time together. If the timer is
  /// running it restarts from zero immediately.
  void resetSession() {
    distanceKm = 0;
    // Drop the time base so the interval before the reset is not
    // counted into the fresh distance on the next data packet.
    _lastSpeedElapsed = null;
    _rideTimeAccumulated = Duration.zero;
    _zeroPowerSinceElapsed = null;
    if (_rideTimerStartedElapsed != null) {
      _rideTimerStartedElapsed = _elapsed();
      // Grace period: auto-pause must not fire immediately after a
      // reset just because the last positive reading is old.
      _lastPositivePowerElapsed = _elapsed();
      _lastDataPacketElapsed = _elapsed();
    }
    notifyListeners();
  }

  void setRiderWeightKg(double value) {
    riderWeightKg = value.clamp(20, 150);
    unawaited(_prefs?.setDouble('riderWeightKg', riderWeightKg));
    _updateVirtualSpeed();
    notifyListeners();
  }

  void setDifficulty(double value) {
    difficulty = value.clamp(0.3, 1.2);
    unawaited(_prefs?.setDouble('difficulty', difficulty));
    notifyListeners();
    if (mode == RideMode.gears && !resistanceOff) {
      unawaited(_applyCurrentMode());
    }
  }

  void turnResistanceOff() {
    if (disconnecting) return;
    resistanceOff = true;
    _updateVirtualSpeed();
    notifyListeners();
    unawaited(_applyCurrentMode());
  }

  // ------------------------------------------------------------------- misc

  void _setStatus(String value) {
    status = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _commandQueue.invalidateSession();
    _disableWakelock();
    _candidateTimer?.cancel();
    _scanTimer?.cancel();
    _ergDebounce?.cancel();
    _rideTick?.cancel();
    unawaited(_scanSub?.cancel());
    unawaited(_availabilitySub?.cancel());
    unawaited(_connectionSub?.cancel());
    unawaited(_dataSub?.cancel());
    unawaited(_responseSub?.cancel());
    super.dispose();
  }
}
