import Flutter
import UIKit
#if canImport(AMapFoundationKit)
import AMapFoundationKit
#endif
#if canImport(AMapNaviKit)
import AMapNaviKit
#endif

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    #if canImport(AMapNaviKit)
    AMapNaviManagerConfig.shared().updatePrivacyShow(.didShow, privacyInfo: .didContain)
    AMapNaviManagerConfig.shared().updatePrivacyAgree(.didAgree)
    #endif
    #if canImport(AMapFoundationKit)
    if let apiKey = Bundle.main.object(forInfoDictionaryKey: "AMapApiKey") as? String,
       !apiKey.isEmpty,
       !apiKey.contains("$(") {
      AMapServices.shared().apiKey = apiKey
    }
    #endif
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CockpitNativePlugin") {
      CockpitNativePlugin.register(with: registrar)
    }
  }
}
