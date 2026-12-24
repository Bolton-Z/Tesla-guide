import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

class AmapLaneNaviBridge {
  static const MethodChannel _channel = MethodChannel('com.twanjia.teslacockpit/amap_navi');

  Future<void> startLaneNavigation({
    required double gcjLat,
    required double gcjLng,
    required String name,
  }) async {
    try {
      await _channel.invokeMethod<void>('startLaneNavigation', {
        'gcjLat': gcjLat,
        'gcjLng': gcjLng,
        'name': name,
        'enableLaneLevel': true,
        'enableTrafficLightCountdown': true,
        'enableIntersection3dZoom': true,
      });
    } on MissingPluginException {
      // Safe no-op in headless widget tests or desktop preview
    }
  }

  Future<void> stopToCruise() async {
    try {
      await _channel.invokeMethod<void>('stopToCruise', {
        'enableCruiseElectronicEye': true,
      });
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    }
  }

  Future<void> setShowMode(String mode) async {
    try {
      await _channel.invokeMethod<void>('setShowMode', {'mode': mode});
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    }
  }

  Future<void> setBroadcastMuted(bool muted) async {
    try {
      await _channel.invokeMethod<void>('setBroadcastMuted', {'muted': muted});
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    }
  }

  Future<void> recalculateRoute() async {
    try {
      await _channel.invokeMethod<void>('recalculateRoute', {'avoidCongestion': true});
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    }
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
    try {
      await _channel.invokeMethod<void>('openExternalUri', {'uri': uri});
    } on MissingPluginException {
      // Safe no-op in headless widget tests
    }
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
      if (defaultTargetPlatform == TargetPlatform.android) {
        return const AndroidView(
          viewType: 'com.twanjia.teslacockpit/amap_navi_view',
          creationParamsCodec: StandardMessageCodec(),
        );
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return const UiKitView(
          viewType: 'com.twanjia.teslacockpit/amap_navi_view',
          creationParamsCodec: StandardMessageCodec(),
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
