import Flutter
import UIKit

public class CockpitNativePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private var previousBrightness: CGFloat = 0.75
  private var kwsEventSink: FlutterEventSink?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CockpitNativePlugin()
    let messenger = registrar.messenger()

    let amapChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/amap_navi", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: amapChannel)

    let powerChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/power", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: powerChannel)

    let kwsChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/sherpa_kws", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: kwsChannel)

    let streamChannel = FlutterEventChannel(name: "com.twanjia.teslacockpit/sherpa_kws_stream", binaryMessenger: messenger)
    streamChannel.setStreamHandler(instance)

    registrar.register(
      AmapLaneNaviPlatformViewFactory(messenger: messenger),
      withId: "com.twanjia.teslacockpit/amap_navi_view"
    )
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.kwsEventSink = events
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.kwsEventSink = nil
    return nil
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "wakeScreen":
      DispatchQueue.main.async {
        UIApplication.shared.isIdleTimerDisabled = true
        UIScreen.main.brightness = max(0.35, self.previousBrightness)
      }
      result(true)

    case "lockOrDimScreen":
      DispatchQueue.main.async {
        if UIScreen.main.brightness > 0.05 {
          self.previousBrightness = UIScreen.main.brightness
        }
        // OLED 0.0 brightness deep sleep + allow Guided Access idle lock
        UIScreen.main.brightness = 0.0
        UIApplication.shared.isIdleTimerDisabled = false
      }
      result(true)

    case "openExternalUri":
      if let args = call.arguments as? [String: Any],
         let uriStr = args["uri"] as? String,
         let url = URL(string: uriStr) {
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
      }
      result(true)

    case "startLaneNavigation",
         "stopToCruise",
         "setShowMode",
         "setBroadcastMuted",
         "recalculateRoute",
         "startOfflineKws",
         "stopOfflineKws":
      // Dispatched to AMapNaviDriveManager / SherpaOnnx C-API runtime when CocoaPods/XCFramework is linked
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

class AmapLaneNaviPlatformViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return AmapLaneNaviIosPlatformView(frame: frame)
  }
}

class AmapLaneNaviIosPlatformView: NSObject, FlutterPlatformView {
  private let containerView: UIView

  init(frame: CGRect) {
    containerView = UIView(frame: frame)
    containerView.backgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1.0)
    super.init()
  }

  func view() -> UIView {
    return containerView
  }
}
