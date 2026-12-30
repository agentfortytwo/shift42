import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'ftms.dart';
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
  return trimmed.length <= maxTrainerAliasLength
      ? trimmed
      : trimmed.substring(0, maxTrainerAliasLength).trimRight();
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
  DateTime? _rideTimerStartedAt;
  Timer? _rideTick;

  bool get rideTimerRunning => _rideTimerStartedAt != null;

  Duration get rideTime {
    final startedAt = _rideTimerStartedAt;
    if (startedAt == null) return _rideTimeAccumulated;
    return _rideTimeAccumulated + DateTime.now().difference(startedAt);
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
  int _connectGeneration = 0;

  /// True once the BLE link is up during setup, so a disconnect event
  /// before that (initial stream state) is not mistaken for a drop.
  bool _linkEstablished = false;

  /// Set when the link drops during setup; checked after each await so
  /// setup fails fast instead of leaking listeners.
  bool _setupAborted = false;
  DateTime? _lastSpeedUpdate;
  bool _userDisconnect = false;

  /// True during a "Switch trainer" scan: candidates are only listed,
  /// nothing auto-connects until the user taps one.
  bool _manualSelectionScan = false;
  bool _disposed = false;

  /// Serializes control point writes; each command waits for its indication.
  Future<void> _commandChain = Future.value();
  Completer<ControlPointResponse?>? _pendingResponse;
  int? _pendingOpcode;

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
    riderWeightKg = (_prefs!.getDouble('riderWeightKg') ?? 75).clamp(40, 150);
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
    if (scanning || connecting || connected) return;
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
    _manualSelectionScan = manualSelection;
    _setStatus(
      manualSelection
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

    if (_manualSelectionScan) {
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
    if (connecting || connected) return;
    _manualSelectionScan = false;
    final generation = ++_connectGeneration;
    connecting = true;
    _userDisconnect = false;
    _linkEstablished = false;
    _setupAborted = false;
    _device = device;
    deviceId = device.deviceId;
    deviceName = device.name ?? device.rawName ?? 'Trainer';
    _setStatus('Connecting to $deviceName…');
    await _stopScan();

    void throwIfAborted() {
      if (generation != _connectGeneration || _setupAborted) {
        throw StateError('Connection lost during setup');
      }
    }

    try {
      // Watch the link from the start: a drop during setup (after the
      // link came up) aborts setup instead of leaking listeners. Events
      // before the link is established are the stream's initial state.
      _connectionSub = device.connectionStream.listen((isConnected) {
        if (isConnected || generation != _connectGeneration) return;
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
      await _prefs?.setString('lastDeviceId', device.deviceId);
      await _prefs?.setString('lastDeviceName', deviceName!);
      try {
        await WakelockPlus.enable();
      } catch (_) {}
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
      if (generation != _connectGeneration) return;
      _cleanupConnection();
      // Best effort: do not leave a half-open link behind.
      try {
        await device.disconnect().timeout(const Duration(seconds: 5));
      } catch (_) {}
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
    connected = false;
    connecting = false;
    _linkEstablished = false;
    _setupAborted = false;
    _device = null;
    _controlPoint = null;
    deviceName = null;
    deviceId = null;
    powerWatts = null;
    cadenceRpm = null;
    speedKmh = null;
    virtualSpeedKmh = null;
    _lastSpeedUpdate = null;
    _pauseRideTimer();
    if (_pendingResponse != null && !_pendingResponse!.isCompleted) {
      _pendingResponse!.complete(null);
    }
    _pendingResponse = null;
    _pendingOpcode = null;
    unawaited(_dataSub?.cancel());
    unawaited(_responseSub?.cancel());
    unawaited(_connectionSub?.cancel());
    _dataSub = null;
    _responseSub = null;
    _connectionSub = null;
    try {
      unawaited(WakelockPlus.disable());
    } catch (_) {}
  }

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
    if (!connected || _device == null) return;
    _userDisconnect = true;
    // Best effort: leave the trainer at a neutral grade.
    try {
      await _sendCommand(
        setSimulationCommand(gradePercent: 0),
        'Neutral grade before disconnect',
      ).timeout(const Duration(seconds: 3));
    } catch (_) {}
    try {
      await _device!.disconnect().timeout(const Duration(seconds: 5));
    } catch (_) {
      // State is cleared below either way.
    }
    // The connection stream normally reports this; if it does not,
    // clear the state here instead of staying "connected" forever.
    if (connected) _onDisconnected();
  }

  Future<void> reconnect() async {
    if (connected || connecting) return;
    candidates = [];
    await startScan();
  }

  /// For households with two trainers: disconnects, forgets the saved
  /// trainer and scans with auto-connect suppressed, so the user can
  /// tap the right trainer from the list in peace. The tapped trainer
  /// becomes the new saved one (see [connectTo]).
  Future<void> switchTrainer() async {
    if (connecting) return;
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
      _lastSpeedUpdate = null;
      return;
    }
    final target = vspeed.virtualSpeedKmh(
      powerWatts: powerWatts ?? 0,
      gradePercent: 0,
      riderWeightKg: riderWeightKg,
    );
    final now = DateTime.now();
    final last = _lastSpeedUpdate;
    _lastSpeedUpdate = now;
    if (virtualSpeedKmh == null || last == null) {
      virtualSpeedKmh = target;
      return;
    }
    final dtSeconds = now.difference(last).inMilliseconds / 1000;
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
    if (response != null &&
        _pendingResponse != null &&
        !_pendingResponse!.isCompleted &&
        response.requestOpcode == _pendingOpcode) {
      _pendingResponse!.complete(response);
    }
  }

  void _onIndoorBikeData(Uint8List data) {
    final parsed = parseIndoorBikeData(data);
    if (parsed.powerWatts != null) powerWatts = parsed.powerWatts!.toDouble();
    if (parsed.cadenceRpm != null) cadenceRpm = parsed.cadenceRpm;
    if (parsed.speedKmh != null) speedKmh = parsed.speedKmh;
    if (connected && (powerWatts ?? 0) > 0) _startRideTimer();
    _updateVirtualSpeed();
    notifyListeners();
  }

  /// Queues a control point write and waits for its indication.
  /// Returns the response, or null on timeout / write failure.
  Future<ControlPointResponse?> _sendCommand(Uint8List command, String label) {
    final result = _commandChain.then((_) => _sendCommandNow(command, label));
    _commandChain = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Runs inside the command queue; retries call this directly so they do
  /// not deadlock waiting for the queue slot they already hold.
  Future<ControlPointResponse?> _sendCommandNow(
    Uint8List command,
    String label, {
    bool isRetry = false,
  }) async {
    final controlPoint = _controlPoint;
    if (!connected || controlPoint == null) {
      return null;
    }
    final completer = Completer<ControlPointResponse?>();
    _pendingResponse = completer;
    _pendingOpcode = command[0];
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
    }
    if (response != null && response.isControlNotPermitted && !isRetry) {
      // Another app may have held control; take it back once and retry.
      final request = await _sendCommandNow(
        requestControlCommand(),
        'Request control (retry)',
        isRetry: true,
      );
      if (request?.isSuccess ?? false) {
        return _sendCommandNow(command, label, isRetry: true);
      }
      _setStatus(
        'Trainer refused control. Close Zwift/Wahoo apps and reconnect.',
      );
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
    if (!connected) return;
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
    targetWatts = watts.clamp(50, 1000);
    resistanceOff = false;
    unawaited(_prefs?.setInt('targetWatts', targetWatts));
    _updateVirtualSpeed();
    notifyListeners();
    _ergDebounce?.cancel();
    _ergDebounce = Timer(const Duration(milliseconds: 300), () {
      unawaited(_applyCurrentMode());
    });
  }

  void setMode(RideMode newMode) {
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

  void _startRideTimer() {
    if (_rideTimerStartedAt != null) return;
    _rideTimerStartedAt = DateTime.now();
    // One rebuild per second so the displayed time counts up; no tick
    // (and no rebuilds) while the timer is paused or not started.
    _rideTick?.cancel();
    _rideTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_disposed) notifyListeners();
    });
  }

  void _pauseRideTimer() {
    final startedAt = _rideTimerStartedAt;
    if (startedAt == null) return;
    _rideTimeAccumulated += DateTime.now().difference(startedAt);
    _rideTimerStartedAt = null;
    _rideTick?.cancel();
    _rideTick = null;
  }

  /// Resets session distance and ride time together. If the timer is
  /// running it restarts from zero immediately.
  void resetSession() {
    distanceKm = 0;
    // Drop the time base so the interval before the reset is not
    // counted into the fresh distance on the next data packet.
    _lastSpeedUpdate = null;
    _rideTimeAccumulated = Duration.zero;
    if (_rideTimerStartedAt != null) {
      _rideTimerStartedAt = DateTime.now();
    }
    notifyListeners();
  }

  void setRiderWeightKg(double value) {
    riderWeightKg = value.clamp(40, 150);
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
