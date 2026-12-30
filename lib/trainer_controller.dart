import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_ble/universal_ble.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'ftms.dart';
import 'virtual_speed.dart' as vspeed;

enum RideMode { gears, erg }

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
  List<BleDevice> candidates = [];

  // --- Live data ---
  double? powerWatts;
  double? cadenceRpm;

  /// Flywheel speed reported by the trainer (diagnostics only; it does
  /// not react to virtual gear changes with a single-sprocket cog).
  double? speedKmh;

  /// Virtual road speed in km/h, calculated from power, grade and rider
  /// weight, smoothed for display. Null while disconnected.
  double? virtualSpeedKmh;

  /// Session distance in km, integrated from the smoothed virtual
  /// speed while connected. Starts at 0 on app launch, not persisted.
  double distanceKm = 0;

  // --- Diagnostics ---
  final List<String> logLines = [];

  SharedPreferences? _prefs;
  BleDevice? _device;
  BleCharacteristic? _controlPoint;
  StreamSubscription<BleDevice>? _scanSub;
  StreamSubscription<AvailabilityState>? _availabilitySub;
  StreamSubscription<bool>? _connectionSub;
  StreamSubscription<Uint8List>? _dataSub;
  StreamSubscription<Uint8List>? _responseSub;
  Timer? _candidateTimer;
  Timer? _ergDebounce;
  DateTime _lastDataLog = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _lastSpeedUpdate;
  bool _userDisconnect = false;
  bool _disposed = false;

  /// Serializes control point writes; each command waits for its indication.
  Future<void> _commandChain = Future.value();
  Completer<ControlPointResponse?>? _pendingResponse;
  int? _pendingOpcode;

  String get logText => logLines.join('\n');

  double get currentGrade => gradeForGear(gear, difficulty);

  /// Grade the virtual speed calculation uses: resistance-off counts as
  /// -5 % downhill, ERG as flat road, gears as the current gear grade.
  double get effectiveGradePercent {
    if (resistanceOff) return -5;
    return mode == RideMode.erg ? 0 : currentGrade;
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    mode = _prefs!.getString('mode') == 'erg' ? RideMode.erg : RideMode.gears;
    gear = (_prefs!.getInt('gear') ?? 12).clamp(1, 24);
    targetWatts = (_prefs!.getInt('targetWatts') ?? 150).clamp(50, 1000);
    difficulty = (_prefs!.getDouble('difficulty') ?? 0.7).clamp(0.3, 1.2);
    riderWeightKg = (_prefs!.getDouble('riderWeightKg') ?? 75).clamp(40, 150);
    log(
      'Shift42 started, mode=${mode.name}, gear=$gear, '
      'target=$targetWatts W, difficulty=$difficulty %/gear, '
      'riderWeight=$riderWeightKg kg',
    );
    _availabilitySub = UniversalBle.availabilityStream.listen((state) {
      log('Bluetooth availability: ${state.name}');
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

  Future<void> startScan() async {
    if (scanning || connecting || connected) return;
    candidates = [];
    try {
      await UniversalBle.requestPermissions(withAndroidFineLocation: false);
    } catch (e) {
      log('Permission request failed: $e');
      _setStatus('Bluetooth permission denied. Allow it, then tap Reconnect.');
      return;
    }
    final availability = await UniversalBle.getBluetoothAvailabilityState();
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
    _setStatus('Searching for trainer… pedal to wake it up.');
    log('Scan started');
    _scanSub ??= UniversalBle.scanStream.listen(_onScanResult);
    try {
      // No platform scan filter: we match FTMS / KICKR ourselves so a
      // trainer that does not advertise the service still shows up by name.
      await UniversalBle.startScan();
    } catch (e) {
      scanning = false;
      log('Scan failed: $e');
      _setStatus('Scan failed: $e');
    }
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
      log(
        'Found ${name.isEmpty ? '(unnamed)' : name} '
        '[${device.deviceId}] rssi=${device.rssi} ftms=$advertisesFtms',
      );
    }
    candidates.sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
    notifyListeners();

    // Prefer the trainer we used last time, connect as soon as it appears.
    final lastId = _prefs?.getString('lastDeviceId');
    if (lastId != null && device.deviceId == lastId) {
      unawaited(connectTo(device));
      return;
    }
    // Otherwise collect candidates briefly, then decide.
    _candidateTimer ??= Timer(const Duration(milliseconds: 2500), () {
      _candidateTimer = null;
      if (!scanning || connecting || connected || candidates.isEmpty) return;
      if (candidates.length == 1) {
        unawaited(connectTo(candidates.first));
        return;
      }
      final strongest = candidates.first.rssi ?? -999;
      final second = candidates[1].rssi ?? -999;
      if (strongest - second >= 10) {
        unawaited(connectTo(candidates.first));
      } else {
        _setStatus('Several trainers found. Tap yours to connect.');
      }
    });
  }

  Future<void> _stopScan() async {
    _candidateTimer?.cancel();
    _candidateTimer = null;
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
    connecting = true;
    _userDisconnect = false;
    deviceName = device.name ?? device.rawName ?? 'Trainer';
    _setStatus('Connecting to $deviceName…');
    await _stopScan();
    try {
      await device.connect(timeout: const Duration(seconds: 20));
      _device = device;
      log('Connected to $deviceName [${device.deviceId}]');

      final services = await device.discoverServices();
      for (final service in services) {
        log(
          'Service ${service.uuid}: '
          '${service.characteristics.map((c) => c.uuid).join(', ')}',
        );
      }

      final feature = await device.getCharacteristic(
        ftmsFeatureUuid,
        service: ftmsServiceUuid,
      );
      final featureBytes = await feature.read();
      log('FTMS feature flags: ${hexDump(featureBytes)}');

      final dataChar = await device.getCharacteristic(
        indoorBikeDataUuid,
        service: ftmsServiceUuid,
      );
      _controlPoint = await device.getCharacteristic(
        controlPointUuid,
        service: ftmsServiceUuid,
      );

      // Listen before subscribing so no early packet is missed.
      _dataSub = dataChar.onValueReceived.listen(_onIndoorBikeData);
      _responseSub = _controlPoint!.onValueReceived.listen(_onIndication);
      await _controlPoint!.indications.subscribe();
      await dataChar.notifications.subscribe();
      log('Subscribed to Indoor Bike Data and Control Point indications');

      _connectionSub = device.connectionStream.listen((isConnected) {
        if (!isConnected && connected) _onDisconnected();
      });

      connected = true;
      connecting = false;
      resistanceOff = false;
      await _prefs?.setString('lastDeviceId', device.deviceId);
      await _prefs?.setString('lastDeviceName', deviceName!);
      try {
        await WakelockPlus.enable();
      } catch (_) {}
      _setStatus('Connected to $deviceName');

      await _sendCommand(requestControlCommand(), 'Request control');
      await _sendCommand(startOrResumeCommand(), 'Start/resume');
      await _applyCurrentMode();
    } catch (e) {
      log('Connect failed: $e');
      connecting = false;
      connected = false;
      _device = null;
      _controlPoint = null;
      _setStatus(
        'Connection failed. Pedal to wake the trainer, '
        'close Zwift/Wahoo apps, then tap Reconnect.',
      );
      notifyListeners();
    }
  }

  void _onDisconnected() {
    log('Trainer disconnected${_userDisconnect ? ' (by user)' : ''}');
    connected = false;
    connecting = false;
    _device = null;
    _controlPoint = null;
    powerWatts = null;
    cadenceRpm = null;
    speedKmh = null;
    virtualSpeedKmh = null;
    _lastSpeedUpdate = null;
    _pendingResponse?.complete(null);
    _pendingResponse = null;
    unawaited(_dataSub?.cancel());
    unawaited(_responseSub?.cancel());
    unawaited(_connectionSub?.cancel());
    _dataSub = null;
    _responseSub = null;
    _connectionSub = null;
    try {
      unawaited(WakelockPlus.disable());
    } catch (_) {}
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
      await _device!.disconnect();
    } catch (e) {
      log('Disconnect failed: $e');
      _onDisconnected();
    }
  }

  Future<void> reconnect() async {
    if (connected || connecting) return;
    candidates = [];
    await startScan();
  }

  /// Recomputes the smoothed virtual speed from live power, the
  /// effective grade and the rider weight (EMA, ~2.5 s time constant,
  /// so power spikes do not make the display jump).
  void _updateVirtualSpeed() {
    if (!connected) {
      virtualSpeedKmh = null;
      _lastSpeedUpdate = null;
      return;
    }
    final target = vspeed.virtualSpeedKmh(
      powerWatts: powerWatts ?? 0,
      gradePercent: effectiveGradePercent,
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
    // Trapezoid over the smoothed speed; counts pedalling and downhill
    // coasting alike, only while connected (this method returns early
    // when disconnected).
    distanceKm = vspeed.integrateDistanceKm(
      distanceKm,
      (previous + virtualSpeedKmh!) / 2,
      dtSeconds,
    );
  }

  // -------------------------------------------------------------- commands

  void _onIndication(Uint8List data) {
    final response = parseControlPointResponse(data);
    log(
      'Indication: ${hexDump(data)}'
      '${response != null ? ' ($response)' : ''}',
    );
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
    _updateVirtualSpeed();
    final now = DateTime.now();
    if (now.difference(_lastDataLog) > const Duration(seconds: 5)) {
      _lastDataLog = now;
      log(
        'Data ${hexDump(data)} -> $parsed '
        '(flywheel ${speedKmh?.toStringAsFixed(1)} km/h, '
        'virtual ${virtualSpeedKmh?.toStringAsFixed(1)} km/h)',
      );
    }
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
      log('Skip "$label": not connected');
      return null;
    }
    final completer = Completer<ControlPointResponse?>();
    _pendingResponse = completer;
    _pendingOpcode = command[0];
    log('Send $label: ${hexDump(command)}');
    try {
      await controlPoint.write(command);
    } catch (e) {
      log('Write failed for "$label": $e');
      if (!completer.isCompleted) completer.complete(null);
    }
    final response = await completer.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        log('No indication for "$label" within 2 s');
        return null;
      },
    );
    if (identical(_pendingResponse, completer)) {
      _pendingResponse = null;
      _pendingOpcode = null;
    }
    if (response != null && response.isControlNotPermitted && !isRetry) {
      // Another app may have held control; take it back once and retry.
      log('Control not permitted, re-requesting control and retrying');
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

  Future<void> _applyCurrentMode() async {
    if (!connected) return;
    if (resistanceOff) {
      await _sendCommand(
        setSimulationCommand(gradePercent: -5),
        'Resistance off (grade -5 %)',
      );
    } else if (mode == RideMode.gears) {
      await _sendCommand(
        setSimulationCommand(gradePercent: currentGrade),
        'Gear $gear (grade ${currentGrade.toStringAsFixed(2)} %)',
      );
    } else {
      await _sendCommand(
        setTargetPowerCommand(targetWatts),
        'ERG target $targetWatts W',
      );
    }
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
    if (mode == newMode) return;
    mode = newMode;
    resistanceOff = false;
    unawaited(_prefs?.setString('mode', mode.name));
    _updateVirtualSpeed();
    notifyListeners();
    unawaited(_applyCurrentMode());
  }

  void resetDistance() {
    distanceKm = 0;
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

  void log(String message) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${now.millisecond.toString().padLeft(3, '0')}';
    logLines.add('$stamp  $message');
    if (logLines.length > 500) logLines.removeRange(0, logLines.length - 500);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _candidateTimer?.cancel();
    _ergDebounce?.cancel();
    unawaited(_scanSub?.cancel());
    unawaited(_availabilitySub?.cancel());
    unawaited(_connectionSub?.cancel());
    unawaited(_dataSub?.cancel());
    unawaited(_responseSub?.cancel());
    super.dispose();
  }
}
