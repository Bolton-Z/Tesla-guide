import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import '../models/cockpit_models.dart';

class DevicePowerController extends ChangeNotifier {
  static const MethodChannel _powerChannel = MethodChannel('com.twanjia.teslacockpit/power');

  static bool get _isFlutterTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding');

  final Duration lockSleepDelay;
  Timer? _sleepTimer;
  bool _isSleeping = false;
  bool _prevBleConnected = false;
  bool _prevUsbCharging = false;
  bool _initialized = false;

  DevicePowerController({
    this.lockSleepDelay = const Duration(seconds: 10),
  });

  bool get isSleeping => _isSleeping;

  Future<void> _invokePowerSafely(String method) async {
    final callFuture = _powerChannel
        .invokeMethod<void>(method)
        .catchError((_) {}, test: (e) => e is MissingPluginException);
    if (_isFlutterTest) {
      await Future.any<void>([callFuture, Future<void>.value()]);
      return;
    }
    await callFuture;
  }

  void evaluateVehicleSignal(VehicleTelemetryTick tick) {
    final bleRising = _initialized && tick.bleConnected && !_prevBleConnected;
    final usbRising = _initialized && tick.usbCharging && !_prevUsbCharging;
    _prevBleConnected = tick.bleConnected;
    _prevUsbCharging = tick.usbCharging;
    _initialized = true;

    final activeGear = tick.gear == 'D' || tick.gear == 'R' || tick.gear == 'N';

    if (_isSleeping) {
      if (bleRising || usbRising || tick.doorOpen || tick.driverSeatOccupied || activeGear || !tick.locked) {
        wakeNow();
      }
      return;
    }

    // Ignore usbCharging when checking lock-sleep so Tesla Sentry Mode never keeps spare phone awake!
    final parkedOrIdle = tick.gear == 'P' || tick.gear == null;
    final shouldScheduleSleep =
        parkedOrIdle && tick.locked && !tick.doorOpen && !tick.driverSeatOccupied && !bleRising;

    if (shouldScheduleSleep) {
      _sleepTimer ??= Timer(lockSleepDelay, () {
        sleepNow();
      });
    } else {
      _sleepTimer?.cancel();
      _sleepTimer = null;
    }
  }

  Future<void> sleepNow() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (_isSleeping) return;
    _isSleeping = true;
    notifyListeners();
    await _invokePowerSafely('lockOrDimScreen');
  }

  Future<void> wakeNow() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (!_isSleeping) return;
    _isSleeping = false;
    notifyListeners();
    await _invokePowerSafely('wakeScreen');
  }

  Future<void> requestDeviceAdmin() async {
    await _invokePowerSafely('requestDeviceAdmin');
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    super.dispose();
  }
}
