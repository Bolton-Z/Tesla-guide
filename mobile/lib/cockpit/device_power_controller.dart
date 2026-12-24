import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../models/cockpit_models.dart';

class DevicePowerController extends ChangeNotifier {
  static const MethodChannel _powerChannel = MethodChannel('com.twanjia.teslacockpit/power');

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
    try {
      await _powerChannel.invokeMethod<void>('lockOrDimScreen');
    } on MissingPluginException {
      // Safe fallback in headless tests
    }
  }

  Future<void> wakeNow() async {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (!_isSleeping) return;
    _isSleeping = false;
    notifyListeners();
    try {
      await _powerChannel.invokeMethod<void>('wakeScreen');
    } on MissingPluginException {
      // Safe fallback in headless tests
    }
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    super.dispose();
  }
}
