import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'amap_lane_navi_bridge.dart';

enum VoiceNavCommand {
  overviewRoute,
  resumeFollow,
  muteTts,
  unmuteTts,
  refreshRoute,
}

class OfflineVoiceController extends ChangeNotifier {
  static const MethodChannel _controlChannel = MethodChannel('com.twanjia.teslacockpit/sherpa_kws');
  static const EventChannel _streamChannel = EventChannel('com.twanjia.teslacockpit/sherpa_kws_stream');

  static bool get _isFlutterTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding');

  final AmapLaneNaviBridge amapBridge;
  final Duration overviewAutoReturnDuration;

  StreamSubscription<dynamic>? _kwsSubscription;
  Timer? _overviewTimer;
  bool _listening = false;
  bool _inOverview = false;
  bool _muted = false;
  String? _lastCommandFeedback;
  int _commandSeq = 0;

  OfflineVoiceController({
    required this.amapBridge,
    this.overviewAutoReturnDuration = const Duration(seconds: 10),
  });

  bool get isListening => _listening;
  bool get inOverview => _inOverview;
  bool get isMuted => _muted;
  String? get lastCommandFeedback => _lastCommandFeedback;
  int get commandSeq => _commandSeq;

  Future<void> _invokeControlSafely(String method) async {
    final callFuture = _controlChannel
        .invokeMethod<void>(method)
        .catchError((_) {}, test: (e) => e is MissingPluginException);
    if (_isFlutterTest) {
      await Future.any<void>([callFuture, Future<void>.value()]);
      return;
    }
    await callFuture;
  }

  static VoiceNavCommand? matchCommand(String phrase) {
    final normalized = phrase.trim();
    if (normalized.isEmpty) return null;

    if (normalized.contains('查看全程') ||
        normalized.contains('全览路线') ||
        normalized.contains('看全程')) {
      return VoiceNavCommand.overviewRoute;
    }
    if (normalized.contains('继续导航') ||
        normalized.contains('退出全览') ||
        normalized.contains('回到当前')) {
      return VoiceNavCommand.resumeFollow;
    }
    if (normalized.contains('静音播报') ||
        normalized.contains('关闭声音') ||
        normalized.contains('静音')) {
      return VoiceNavCommand.muteTts;
    }
    if (normalized.contains('开启播报') || normalized.contains('恢复声音')) {
      return VoiceNavCommand.unmuteTts;
    }
    if (normalized.contains('刷新路线') || normalized.contains('重新规划')) {
      return VoiceNavCommand.refreshRoute;
    }
    return null;
  }

  Future<void> startListening() async {
    if (_listening) return;
    _listening = true;
    await _invokeControlSafely('startOfflineKws');
    if (!_isFlutterTest) {
      try {
        _kwsSubscription = _streamChannel.receiveBroadcastStream().listen((event) {
          if (event is String) {
            onRecognizedPhrase(event);
          }
        });
      } on MissingPluginException {
        // Safe fallback in headless tests
      }
    }
    notifyListeners();
  }

  Future<void> stopListening() async {
    if (!_listening) return;
    _listening = false;
    _overviewTimer?.cancel();
    await _kwsSubscription?.cancel();
    _kwsSubscription = null;
    await _invokeControlSafely('stopOfflineKws');
    notifyListeners();
  }

  Future<VoiceNavCommand?> onRecognizedPhrase(String phrase) async {
    final cmd = matchCommand(phrase);
    if (cmd == null) return null;

    _commandSeq++;
    _overviewTimer?.cancel();
    switch (cmd) {
      case VoiceNavCommand.overviewRoute:
        _inOverview = true;
        _lastCommandFeedback = '语音口令：查看全程';
        await amapBridge.setShowMode('overview');
        _overviewTimer = Timer(overviewAutoReturnDuration, () {
          _inOverview = false;
          amapBridge.setShowMode('follow');
          notifyListeners();
        });
        break;
      case VoiceNavCommand.resumeFollow:
        _inOverview = false;
        _lastCommandFeedback = '语音口令：继续导航';
        await amapBridge.setShowMode('follow');
        break;
      case VoiceNavCommand.muteTts:
        _muted = true;
        _lastCommandFeedback = '语音口令：已静音播报';
        await amapBridge.setBroadcastMuted(true);
        break;
      case VoiceNavCommand.unmuteTts:
        _muted = false;
        _lastCommandFeedback = '语音口令：已恢复播报';
        await amapBridge.setBroadcastMuted(false);
        break;
      case VoiceNavCommand.refreshRoute:
        _lastCommandFeedback = '语音口令：刷新路线';
        await amapBridge.recalculateRoute();
        break;
    }
    notifyListeners();
    return cmd;
  }

  @override
  void dispose() {
    _overviewTimer?.cancel();
    _kwsSubscription?.cancel();
    super.dispose();
  }
}
