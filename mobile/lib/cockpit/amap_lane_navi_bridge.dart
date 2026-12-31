import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class DestinationSearchItem {
  final String name;
  final String address;
  final String district;
  final double lat;
  final double lng;

  const DestinationSearchItem({
    required this.name,
    required this.address,
    required this.district,
    required this.lat,
    required this.lng,
  });

  factory DestinationSearchItem.fromMap(Map<dynamic, dynamic> map) {
    return DestinationSearchItem(
      name: (map['name'] as String?) ?? '',
      address: (map['address'] as String?) ?? '',
      district: (map['district'] as String?) ?? '',
      lat: (map['lat'] as num?)?.toDouble() ?? 0,
      lng: (map['lng'] as num?)?.toDouble() ?? 0,
    );
  }
}

class AmapLaneNaviBridge {
  static const MethodChannel _channel = MethodChannel('com.twanjia.teslacockpit/amap_navi');

  static bool get _isFlutterTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgetsFlutterBinding');

  Future<void> _invokeSafely(String method, [Map<String, dynamic>? args]) async {
    final callFuture = _channel
        .invokeMethod<void>(method, args)
        .catchError((_) {}, test: (e) => e is MissingPluginException);
    if (_isFlutterTest) {
      await Future.any<void>([callFuture, Future<void>.value()]);
      return;
    }
    await callFuture;
  }

  Future<void> startLaneNavigation({
    required double gcjLat,
    required double gcjLng,
    required String name,
  }) async {
    await _invokeSafely('startLaneNavigation', {
      'gcjLat': gcjLat,
      'gcjLng': gcjLng,
      'name': name,
      'enableLaneLevel': true,
      'enableTrafficLightCountdown': true,
      'enableIntersection3dZoom': true,
    });
  }

  Future<void> stopToCruise() async {
    await _invokeSafely('stopToCruise', {
      'enableCruiseElectronicEye': true,
    });
  }

  Future<void> setShowMode(String mode) async {
    await _invokeSafely('setShowMode', {'mode': mode});
  }

  Future<void> setBroadcastMuted(bool muted) async {
    await _invokeSafely('setBroadcastMuted', {'muted': muted});
  }

  Future<void> recalculateRoute() async {
    await _invokeSafely('recalculateRoute', {'avoidCongestion': true});
  }

  Future<void> onHostLifecycle(String state) async {
    await _invokeSafely('onHostLifecycle', {'state': state});
  }

  Future<List<DestinationSearchItem>> searchDestination(
    String keyword, {
    String city = '',
  }) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return const [];
    final callFuture = _channel
        .invokeMethod<dynamic>('searchDestination', {
          'keyword': trimmed,
          'city': city,
        })
        .catchError((_) => const <dynamic>[], test: (e) => e is MissingPluginException);
    final raw = _isFlutterTest
        ? await Future.any<dynamic>([callFuture, Future<dynamic>.value(const <dynamic>[])])
        : await callFuture;
    if (raw is! List) return const [];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map(DestinationSearchItem.fromMap)
        .where((item) => item.name.isNotEmpty && item.lat != 0 && item.lng != 0)
        .toList();
  }

  Future<void> openExternalUrl(String url) async {
    await _invokeSafely('openExternalUri', {'uri': url});
  }

  Future<void> openOfficialAmapUriFallback({
    required double gcjLat,
    required double gcjLng,
    required String name,
  }) async {
    final encodedName = Uri.encodeQueryComponent(name);
    final scheme = defaultTargetPlatform == TargetPlatform.iOS ? 'iosamap' : 'androidamap';
    final uri =
        '$scheme://navi?sourceApplication=TeslaCockpit&poiname=$encodedName&lat=$gcjLat&lon=$gcjLng&dev=0&style=2';
    await _invokeSafely('openExternalUri', {'uri': uri});
  }
}

class AmapLanePlatformSurface extends StatelessWidget {
  final String? destinationName;
  final int speedKmh;
  final bool overviewMode;
  final bool useNativePlatformView;

  const AmapLanePlatformSurface({
    super.key,
    required this.destinationName,
    required this.speedKmh,
    required this.overviewMode,
    this.useNativePlatformView = false,
  });

  @override
  Widget build(BuildContext context) {
    if (useNativePlatformView && !kIsWeb) {
      final creationParams = <String, dynamic>{
        'destinationName': destinationName ?? '',
        'overviewMode': overviewMode,
      };
      if (defaultTargetPlatform == TargetPlatform.android) {
        return PlatformViewLink(
          viewType: 'com.twanjia.teslacockpit/amap_navi_view',
          surfaceFactory: (context, controller) {
            return AndroidViewSurface(
              controller: controller as AndroidViewController,
              gestureRecognizers:
                  const <Factory<OneSequenceGestureRecognizer>>{},
              hitTestBehavior: PlatformViewHitTestBehavior.opaque,
            );
          },
          onCreatePlatformView: (params) {
            return PlatformViewsService.initExpensiveAndroidView(
              id: params.id,
              viewType: 'com.twanjia.teslacockpit/amap_navi_view',
              layoutDirection: TextDirection.ltr,
              creationParams: creationParams,
              creationParamsCodec: const StandardMessageCodec(),
              onFocus: () {
                params.onFocusChanged(true);
              },
            )
              ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
              ..create();
          },
        );
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return UiKitView(
          viewType: 'com.twanjia.teslacockpit/amap_navi_view',
          layoutDirection: TextDirection.ltr,
          creationParams: creationParams,
          creationParamsCodec: const StandardMessageCodec(),
        );
      }
    }

    // Pure full-screen lane-level navigation canvas (with native speed sign & lane guidance bar)
    return Container(
      width: double.infinity,
      height: double.infinity,
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0.0, 0.35),
          radius: 1.1,
          colors: [Color(0xFF162338), Color(0xFF070C16)],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xE60D131F),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          destinationName != null
                              ? (overviewMode ? '全程路线总览' : '180m 靠右进入匝道')
                              : '电子眼车道巡航就绪',
                          style: const TextStyle(
                            color: Color(0xFF93C5FD),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          destinationName ?? '等待车机设定导航目的地…',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        if (destinationName != null) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: const [
                              _LaneChip(label: '⬆️', active: false),
                              SizedBox(width: 6),
                              _LaneChip(label: '⬆️', active: false),
                              SizedBox(width: 6),
                              _LaneChip(label: '↗️ 推荐', active: true),
                              SizedBox(width: 6),
                              _LaneChip(label: '↗️ 匝道', active: true),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: const Color(0xE60D131F),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          children: [
                            Text(
                              '$speedKmh',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 26,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const Text(
                              'km/h',
                              style: TextStyle(color: Colors.white54, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        width: 56,
                        height: 56,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFFEF4444), width: 5),
                        ),
                        child: const Text(
                          '100',
                          style: TextStyle(
                            color: Colors.black,
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox.shrink(),
            ],
          ),
        ),
      ),
    );
  }
}

class _LaneChip extends StatelessWidget {
  final String label;
  final bool active;

  const _LaneChip({required this.label, required this.active});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: active ? const Color(0x473B82F6) : Colors.white10,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: active ? const Color(0xFF3B82F6) : Colors.transparent),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: active ? const Color(0xFF60A5FA) : Colors.white60,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
