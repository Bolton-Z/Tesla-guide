import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class BluetoothDeviceItem {
  final String name;
  final String address;
  final bool bonded;
  final bool connected;
  final bool isTeslaLikely;
  final int rssi;

  const BluetoothDeviceItem({
    required this.name,
    required this.address,
    this.bonded = false,
    this.connected = false,
    this.isTeslaLikely = false,
    this.rssi = 0,
  });

  factory BluetoothDeviceItem.fromMap(Map<dynamic, dynamic> map) {
    return BluetoothDeviceItem(
      name: (map['name'] as String?) ?? '蓝牙设备',
      address: (map['address'] as String?) ?? '',
      bonded: map['bonded'] == true,
      connected: map['connected'] == true,
      isTeslaLikely: map['isTeslaLikely'] == true,
      rssi: (map['rssi'] as num?)?.toInt() ?? 0,
    );
  }
}

class BluetoothConnectResult {
  final bool ok;
  final String status;
  final String message;

  const BluetoothConnectResult({
    required this.ok,
    required this.status,
    required this.message,
  });
}

class BluetoothCarController extends ChangeNotifier {
  static const MethodChannel _channel = MethodChannel('com.twanjia.teslacockpit/bluetooth');
  static const EventChannel _streamChannel = EventChannel('com.twanjia.teslacockpit/bluetooth_stream');

  static bool get _isFlutterTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding');

  StreamSubscription<dynamic>? _streamSub;
  bool supported = true;
  bool enabled = false;
  bool permissionGranted = false;
  bool scanning = false;
  bool connected = false;
  String? boundName;
  String? boundAddress;
  String? activeConnectedName;
  String? statusMessage;
  List<BluetoothDeviceItem> pairedDevices = const [];
  List<BluetoothDeviceItem> discoveredDevices = const [];

  BluetoothCarController() {
    if (!_isFlutterTest) {
      _attachStream();
      unawaited(refreshState());
    }
  }

  void _attachStream() {
    try {
      _streamSub = _streamChannel.receiveBroadcastStream().listen((event) {
        if (event is! Map) return;
        final type = event['type'] as String?;
        if (type == 'state' && event['state'] is Map) {
          _applySnapshot(event['state'] as Map);
        } else if (type == 'deviceFound' && event['device'] is Map) {
          final item = BluetoothDeviceItem.fromMap(event['device'] as Map);
          if (item.address.isEmpty) return;
          final next = List<BluetoothDeviceItem>.from(discoveredDevices);
          final idx = next.indexWhere((d) => d.address == item.address);
          if (idx >= 0) {
            next[idx] = item;
          } else {
            next.add(item);
          }
          next.sort((a, b) {
            if (a.isTeslaLikely != b.isTeslaLikely) return a.isTeslaLikely ? -1 : 1;
            return b.rssi.compareTo(a.rssi);
          });
          discoveredDevices = next;
          notifyListeners();
        }
      }, onError: (_) {});
    } on MissingPluginException {
      // Safe fallback in non-mobile/test environments
    }
  }

  void _applySnapshot(Map<dynamic, dynamic> map) {
    supported = map['supported'] != false;
    enabled = map['enabled'] == true;
    permissionGranted = map['permissionGranted'] == true;
    scanning = map['scanning'] == true;
    connected = map['connected'] == true;
    boundName = map['boundName'] as String?;
    boundAddress = map['boundAddress'] as String?;
    activeConnectedName = map['activeConnectedName'] as String?;

    final rawPaired = map['pairedDevices'] as List<dynamic>? ?? const [];
    pairedDevices = rawPaired
        .whereType<Map<dynamic, dynamic>>()
        .map(BluetoothDeviceItem.fromMap)
        .toList();

    final rawDiscovered = map['discoveredDevices'] as List<dynamic>? ?? const [];
    if (rawDiscovered.isNotEmpty || !scanning) {
      discoveredDevices = rawDiscovered
          .whereType<Map<dynamic, dynamic>>()
          .map(BluetoothDeviceItem.fromMap)
          .toList();
    }
    notifyListeners();
  }

  Future<T?> _invokeSafely<T>(String method, [Map<String, dynamic>? args]) async {
    final callFuture = _channel
        .invokeMethod<T>(method, args)
        .catchError((_) => null, test: (e) => e is MissingPluginException);
    if (_isFlutterTest) {
      return Future.any<T?>([callFuture, Future<T?>.value(null)]);
    }
    return callFuture;
  }

  Future<void> refreshState() async {
    final res = await _invokeSafely<dynamic>('getBluetoothState');
    if (res is Map) {
      _applySnapshot(res);
    }
  }

  Future<String> startScan() async {
    final res = await _invokeSafely<dynamic>('startScan');
    if (res is Map) {
      final msg = (res['message'] as String?) ?? '正在扫描附近蓝牙…';
      statusMessage = msg;
      await refreshState();
      return msg;
    }
    return '当前环境不支持原生蓝牙扫描';
  }

  Future<void> stopScan() async {
    await _invokeSafely<void>('stopScan');
    scanning = false;
    notifyListeners();
  }

  Future<BluetoothConnectResult> connectDevice(BluetoothDeviceItem device) async {
    final res = await _invokeSafely<dynamic>('connectDevice', {
      'address': device.address,
      'name': device.name,
    });
    if (res is Map) {
      final result = BluetoothConnectResult(
        ok: res['ok'] == true,
        status: (res['status'] as String?) ?? 'connecting',
        message: (res['message'] as String?) ?? '正在连接 ${device.name}',
      );
      statusMessage = result.message;
      await refreshState();
      return result;
    }
    return BluetoothConnectResult(
      ok: false,
      status: 'unavailable',
      message: '当前设备暂不支持直接蓝牙连接',
    );
  }

  Future<void> unbindDevice() async {
    await _invokeSafely<void>('unbindDevice');
    boundName = null;
    boundAddress = null;
    connected = false;
    statusMessage = '已解除车机蓝牙绑定';
    notifyListeners();
  }

  Future<void> openBluetoothSettings() async {
    await _invokeSafely<void>('openBluetoothSettings');
  }

  @override
  void dispose() {
    _streamSub?.cancel();
    super.dispose();
  }
}
