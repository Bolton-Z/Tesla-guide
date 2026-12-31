import AVFoundation
import CoreBluetooth
import Flutter
import MapKit
import Speech
import UIKit
#if canImport(AMapFoundationKit)
import AMapFoundationKit
#endif
#if canImport(AMapNaviKit)
import AMapNaviKit
#endif

public class CockpitNativePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {
  private struct PendingDestination {
    let gcjLat: Double
    let gcjLng: Double
    let name: String
  }

  private static let voiceDedupeInterval: TimeInterval = 1.5
  private static let voiceKeywords: [String] = [
    "查看全程",
    "全览路线",
    "看全程",
    "继续导航",
    "退出全览",
    "回到当前",
    "静音播报",
    "关闭声音",
    "静音",
    "开启播报",
    "恢复声音",
    "刷新路线",
    "重新规划",
  ]

  private var previousBrightness: CGFloat = 0.75
  private var kwsEventSink: FlutterEventSink?
  private var kwsActive = false
  private var broadcastMuted = false
  private var desiredOverviewMode = false
  private var isNavigating = false
  private var pendingDestination: PendingDestination?
  private var lastEmittedPhrase = ""
  private var lastEmittedAt: TimeInterval = 0

  private let bluetoothManager = CockpitIosBluetoothManager()
  private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
  private let audioEngine = AVAudioEngine()
  private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
  private var recognitionTask: SFSpeechRecognitionTask?
  private var speechRestartWorkItem: DispatchWorkItem?

  #if canImport(AMapNaviKit)
  private var driveManager: AMapNaviDriveManager?
  private weak var activeDriveView: AMapNaviDriveView?
  #endif

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = CockpitNativePlugin()
    let messenger = registrar.messenger()

    let amapChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/amap_navi", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: amapChannel)

    let powerChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/power", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: powerChannel)

    let kwsChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/sherpa_kws", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(instance, channel: kwsChannel)

    let btChannel = FlutterMethodChannel(name: "com.twanjia.teslacockpit/bluetooth", binaryMessenger: messenger)
    btChannel.setMethodCallHandler(instance.bluetoothManager.handle)

    let btStreamChannel = FlutterEventChannel(name: "com.twanjia.teslacockpit/bluetooth_stream", binaryMessenger: messenger)
    btStreamChannel.setStreamHandler(instance.bluetoothManager)

    let streamChannel = FlutterEventChannel(name: "com.twanjia.teslacockpit/sherpa_kws_stream", binaryMessenger: messenger)
    streamChannel.setStreamHandler(instance)

    registrar.register(
      AmapLaneNaviPlatformViewFactory(messenger: messenger, plugin: instance),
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

  #if canImport(AMapNaviKit)
  fileprivate func ensureDriveManager() -> AMapNaviDriveManager {
    AMapNaviManagerConfig.shared().updatePrivacyShow(.didShow, privacyInfo: .didContain)
    AMapNaviManagerConfig.shared().updatePrivacyAgree(.didAgree)
    if let existing = driveManager {
      return existing
    }
    let manager = AMapNaviDriveManager.sharedInstance()
    manager.delegate = self
    manager.isUseInternalTTS = !broadcastMuted
    manager.laneNaviEnabled = true
    manager.detectedMode = .cameraAndSpecialRoad
    driveManager = manager
    return manager
  }

  fileprivate func attachDriveView(_ view: AMapNaviDriveView, initialOverviewMode: Bool) {
    let manager = ensureDriveManager()
    activeDriveView = view
    desiredOverviewMode = initialOverviewMode
    view.delegate = self
    manager.addDataRepresentative(view)
    view.showMode = desiredOverviewMode ? .overview : .carPositionLocked
    if pendingDestination != nil && !isNavigating {
      calculatePendingDestination()
    }
  }

  fileprivate func detachDriveView(_ view: AMapNaviDriveView) {
    driveManager?.removeDataRepresentative(view)
    if activeDriveView === view {
      activeDriveView = nil
    }
  }

  private func calculatePendingDestination() {
    guard let dest = pendingDestination else { return }
    let manager = ensureDriveManager()
    manager.stopNavi()
    manager.detectedMode = .none
    isNavigating = false
    guard let endPoint = AMapNaviPoint.location(
      withLatitude: CGFloat(dest.gcjLat),
      longitude: CGFloat(dest.gcjLng)
    ) else { return }
    manager.calculateDriveRoute(
      withEnd: [endPoint],
      wayPoints: nil,
      drivingStrategy: .drivingStrategyMultipleAvoidCongestion
    )
  }

  private func applyBroadcastMuteState() {
    guard let manager = driveManager else { return }
    manager.isUseInternalTTS = !broadcastMuted
    if broadcastMuted {
      manager.interrupt()
    }
  }
  #endif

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

    case "searchDestination":
      let args = call.arguments as? [String: Any]
      let keyword = ((args?["keyword"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if keyword.isEmpty {
        result([])
        return
      }
      let request = MKLocalSearch.Request()
      request.naturalLanguageQuery = keyword
      let search = MKLocalSearch(request: request)
      search.start { response, _ in
        var items: [[String: Any]] = []
        if let mapItems = response?.mapItems {
          for item in mapItems.prefix(10) {
            let coord = item.placemark.coordinate
            let address = item.placemark.title ?? item.placemark.locality ?? ""
            items.append([
              "name": item.name ?? keyword,
              "address": address,
              "district": item.placemark.locality ?? "",
              "lat": coord.latitude,
              "lng": coord.longitude,
            ])
          }
        }
        DispatchQueue.main.async {
          result(items)
        }
      }

    case "startLaneNavigation":
      if let args = call.arguments as? [String: Any],
         let gcjLat = args["gcjLat"] as? Double,
         let gcjLng = args["gcjLng"] as? Double {
        let name = (args["name"] as? String) ?? "目的地"
        DispatchQueue.main.async {
          self.pendingDestination = PendingDestination(gcjLat: gcjLat, gcjLng: gcjLng, name: name)
          self.desiredOverviewMode = false
          #if canImport(AMapNaviKit)
          self.calculatePendingDestination()
          #endif
        }
      }
      result(true)

    case "stopToCruise":
      DispatchQueue.main.async {
        self.pendingDestination = nil
        self.isNavigating = false
        #if canImport(AMapNaviKit)
        let manager = self.ensureDriveManager()
        manager.stopNavi()
        manager.detectedMode = .cameraAndSpecialRoad
        #endif
      }
      result(true)

    case "setShowMode":
      let args = call.arguments as? [String: Any]
      let mode = (args?["mode"] as? String) ?? "follow"
      DispatchQueue.main.async {
        self.desiredOverviewMode = (mode == "overview")
        #if canImport(AMapNaviKit)
        self.activeDriveView?.showMode = self.desiredOverviewMode ? .overview : .carPositionLocked
        #endif
      }
      result(true)

    case "setBroadcastMuted":
      let args = call.arguments as? [String: Any]
      let muted = (args?["muted"] as? Bool) ?? false
      DispatchQueue.main.async {
        self.broadcastMuted = muted
        #if canImport(AMapNaviKit)
        self.applyBroadcastMuteState()
        #endif
      }
      result(true)

    case "recalculateRoute":
      DispatchQueue.main.async {
        #if canImport(AMapNaviKit)
        if self.isNavigating {
          self.driveManager?.recalculateDriveRoute(with: .drivingStrategyMultipleAvoidCongestion)
        } else if self.pendingDestination != nil {
          self.calculatePendingDestination()
        }
        #endif
      }
      result(true)

    case "onHostLifecycle":
      let args = call.arguments as? [String: Any]
      let state = args?["state"] as? String
      DispatchQueue.main.async {
        if state == "paused" {
          self.stopVoiceRecognitionInternal(keepActiveFlag: false)
          #if canImport(AMapNaviKit)
          if self.broadcastMuted {
            self.driveManager?.interrupt()
          }
          #endif
        } else if state == "resumed", self.kwsActive {
          self.startSpeechSessionIfAuthorized()
        }
      }
      result(true)

    case "startOfflineKws":
      startOfflineVoiceRecognition()
      result(true)

    case "stopOfflineKws":
      stopOfflineVoiceRecognition()
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startOfflineVoiceRecognition() {
    kwsActive = true
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      guard let self = self, status == .authorized, self.kwsActive else { return }
      DispatchQueue.main.async {
        self.startSpeechSessionIfAuthorized()
      }
    }
  }

  private func stopOfflineVoiceRecognition() {
    kwsActive = false
    DispatchQueue.main.async {
      self.stopVoiceRecognitionInternal(keepActiveFlag: false)
    }
  }

  private func stopVoiceRecognitionInternal(keepActiveFlag: Bool) {
    if !keepActiveFlag {
      speechRestartWorkItem?.cancel()
      speechRestartWorkItem = nil
    }
    if audioEngine.isRunning {
      audioEngine.stop()
      audioEngine.inputNode.removeTap(onBus: 0)
    }
    recognitionRequest?.endAudio()
    recognitionRequest = nil
    recognitionTask?.cancel()
    recognitionTask = nil
  }

  private func scheduleSpeechRestart() {
    guard kwsActive else { return }
    speechRestartWorkItem?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.kwsActive else { return }
      self.startSpeechSessionIfAuthorized()
    }
    speechRestartWorkItem = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
  }

  private func maybeEmitVoicePhrase(_ rawPhrase: String, onlyIfKeywordMatched: Bool) {
    let trimmed = rawPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let matchedKey = Self.voiceKeywords.first(where: { trimmed.contains($0) })
    if onlyIfKeywordMatched && matchedKey == nil {
      return
    }
    let key = matchedKey ?? trimmed
    let now = Date().timeIntervalSince1970
    if key == lastEmittedPhrase && (now - lastEmittedAt) < Self.voiceDedupeInterval {
      return
    }
    lastEmittedPhrase = key
    lastEmittedAt = now
    kwsEventSink?(trimmed)
  }

  private func startSpeechSessionIfAuthorized() {
    guard kwsActive,
          SFSpeechRecognizer.authorizationStatus() == .authorized,
          let recognizer = speechRecognizer,
          recognizer.isAvailable else {
      return
    }

    stopVoiceRecognitionInternal(keepActiveFlag: true)

    do {
      let audioSession = AVAudioSession.sharedInstance()
      try audioSession.setCategory(
        .playAndRecord,
        mode: .measurement,
        options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth]
      )
      try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
    } catch {
      return
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    if #available(iOS 13.0, *) {
      request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
    }
    recognitionRequest = request

    let inputNode = audioEngine.inputNode
    let recordingFormat = inputNode.outputFormat(forBus: 0)
    inputNode.removeTap(onBus: 0)
    inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
      self?.recognitionRequest?.append(buffer)
    }

    audioEngine.prepare()
    do {
      try audioEngine.start()
    } catch {
      stopVoiceRecognitionInternal(keepActiveFlag: true)
      return
    }

    recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
      guard let self = self else { return }
      if let result = result {
        let phrase = result.bestTranscription.formattedString
        self.maybeEmitVoicePhrase(phrase, onlyIfKeywordMatched: !result.isFinal)
      }
      if error != nil || (result?.isFinal ?? false) {
        self.stopVoiceRecognitionInternal(keepActiveFlag: true)
        self.scheduleSpeechRestart()
      }
    }
  }
}

#if canImport(AMapNaviKit)
extension CockpitNativePlugin: AMapNaviDriveManagerDelegate, AMapNaviDriveViewDelegate {
  public func driveManager(
    _ driveManager: AMapNaviDriveManager,
    onCalculateRouteSuccessWith type: AMapNaviRoutePlanType
  ) {
    driveManager.detectedMode = .none
    driveManager.startGPSNavi()
    isNavigating = true
    applyBroadcastMuteState()
    activeDriveView?.showMode = desiredOverviewMode ? .overview : .carPositionLocked
  }

  public func driveManagerDidEndEmulatorNavi(_ driveManager: AMapNaviDriveManager) {
    isNavigating = false
    pendingDestination = nil
    driveManager.detectedMode = .cameraAndSpecialRoad
  }

  public func driveManager(onArrivedDestination driveManager: AMapNaviDriveManager) {
    isNavigating = false
    pendingDestination = nil
    driveManager.stopNavi()
    driveManager.detectedMode = .cameraAndSpecialRoad
  }

  public func driveViewMoreButtonClicked(_ driveView: AMapNaviDriveView) {
    // Hidden kiosk controls live in the double-tap Flutter overlay
  }
}
#endif

class AmapLaneNaviPlatformViewFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private weak var plugin: CockpitNativePlugin?

  init(messenger: FlutterBinaryMessenger, plugin: CockpitNativePlugin) {
    self.messenger = messenger
    self.plugin = plugin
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
    let params = args as? [String: Any]
    let overviewMode = (params?["overviewMode"] as? Bool) ?? false
    return AmapLaneNaviIosPlatformView(frame: frame, plugin: plugin, overviewMode: overviewMode)
  }
}

class AmapLaneNaviIosPlatformView: NSObject, FlutterPlatformView {
  private let containerView: UIView
  private weak var plugin: CockpitNativePlugin?
  #if canImport(AMapNaviKit)
  private let driveView: AMapNaviDriveView
  #endif

  init(frame: CGRect, plugin: CockpitNativePlugin?, overviewMode: Bool) {
    self.plugin = plugin
    containerView = UIView(frame: frame)
    containerView.backgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1.0)
    #if canImport(AMapNaviKit)
    AMapNaviManagerConfig.shared().updatePrivacyShow(.didShow, privacyInfo: .didContain)
    AMapNaviManagerConfig.shared().updatePrivacyAgree(.didAgree)
    driveView = AMapNaviDriveView(frame: containerView.bounds)
    driveView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    driveView.showUIElements = true
    driveView.showGreyAfterPass = true
    driveView.autoZoomMapLevel = true
    driveView.mapViewModeType = .dayNightAuto
    driveView.trackingMode = .carNorth
    driveView.showMoreButton = false
    containerView.addSubview(driveView)
    super.init()
    plugin?.attachDriveView(driveView, initialOverviewMode: overviewMode)
    #else
    super.init()
    #endif
  }

  deinit {
    #if canImport(AMapNaviKit)
    plugin?.detachDriveView(driveView)
    #endif
  }

  func view() -> UIView {
    return containerView
  }
}

class CockpitIosBluetoothManager: NSObject, FlutterStreamHandler, CBCentralManagerDelegate {
  private static let keyBoundAddr = "flutter.bound_car_bt_address"
  private static let keyBoundName = "flutter.bound_car_bt_name"

  private var central: CBCentralManager?
  private var eventSink: FlutterEventSink?
  private var scanning = false
  private var discoveredPeripherals: [String: CBPeripheral] = [:]
  private var discoveredMeta: [String: [String: Any]] = [:]
  private var activePeripheral: CBPeripheral?

  private func ensureCentral() -> CBCentralManager {
    if let existing = central {
      return existing
    }
    let mgr = CBCentralManager(delegate: self, queue: nil)
    central = mgr
    return mgr
  }

  private static func isTeslaLikely(_ name: String) -> Bool {
    let lower = name.lowercased()
    return lower.contains("tesla") || lower.contains("model y") || lower.contains("model 3") ||
      lower.contains("model s") || lower.contains("model x")
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    _ = ensureCentral()
    emitState()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getBluetoothState":
      _ = ensureCentral()
      result(buildStateSnapshot())

    case "requestPermissions":
      _ = ensureCentral()
      result(true)

    case "startScan":
      let mgr = ensureCentral()
      guard mgr.state == .poweredOn else {
        result(["ok": false, "needsEnable": true, "message": "请先在 iPhone 控制中心或设置中开启蓝牙并允许权限"])
        return
      }
      discoveredPeripherals.removeAll()
      discoveredMeta.removeAll()
      scanning = true
      mgr.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
      DispatchQueue.main.asyncAfter(deadline: .now() + 12.0) { [weak self] in
        self?.stopScanInternal()
      }
      emitState()
      result(["ok": true, "message": "正在扫描附近蓝牙与特斯拉车机…"])

    case "stopScan":
      stopScanInternal()
      result(true)

    case "connectDevice":
      let args = call.arguments as? [String: Any]
      let address = (args?["address"] as? String) ?? ""
      let name = (args?["name"] as? String) ?? "特斯拉车机"
      UserDefaults.standard.set(address, forKey: Self.keyBoundAddr)
      UserDefaults.standard.set(name, forKey: Self.keyBoundName)
      stopScanInternal()
      if let peripheral = discoveredPeripherals[address] {
        activePeripheral = peripheral
        ensureCentral().connect(peripheral, options: nil)
        emitState()
        result(["ok": true, "status": "connecting", "message": "已绑定并正在连接 \(name)"])
      } else {
        emitState()
        result(["ok": true, "status": "connecting", "message": "已绑定 \(name)，若需音频通话连接请在系统蓝牙点选一次"])
      }

    case "unbindDevice":
      UserDefaults.standard.removeObject(forKey: Self.keyBoundAddr)
      UserDefaults.standard.removeObject(forKey: Self.keyBoundName)
      if let p = activePeripheral {
        central?.cancelPeripheralConnection(p)
        activePeripheral = nil
      }
      emitState()
      result(true)

    case "openBluetoothSettings":
      if let url = URL(string: UIApplication.openSettingsURLString) {
        DispatchQueue.main.async {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
      }
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func stopScanInternal() {
    if !scanning { return }
    scanning = false
    central?.stopScan()
    emitState()
  }

  private func buildStateSnapshot() -> [String: Any] {
    let boundAddr = UserDefaults.standard.string(forKey: Self.keyBoundAddr)
    let boundName = UserDefaults.standard.string(forKey: Self.keyBoundName)
    let state = central?.state ?? .unknown
    let enabled = state == .poweredOn
    let permOk = state != .unauthorized

    var connectedAudioName: String?
    for output in AVAudioSession.sharedInstance().currentRoute.outputs {
      if output.portType == .bluetoothHFP || output.portType == .bluetoothA2DP || output.portType == .bluetoothLE {
        connectedAudioName = output.portName
        break
      }
    }

    let bleConnected = activePeripheral?.state == .connected
    let audioMatchesBound = connectedAudioName != nil &&
      (boundName == nil || connectedAudioName == boundName || Self.isTeslaLikely(connectedAudioName!))
    let isConnected = bleConnected || audioMatchesBound

    var pairedDevices: [[String: Any]] = []
    if let audioName = connectedAudioName {
      pairedDevices.append([
        "name": audioName,
        "address": audioName,
        "bonded": true,
        "connected": true,
        "isTeslaLikely": Self.isTeslaLikely(audioName),
        "rssi": 0,
      ])
    }

    return [
      "supported": state != .unsupported,
      "enabled": enabled,
      "permissionGranted": permOk,
      "scanning": scanning,
      "boundAddress": boundAddr ?? NSNull(),
      "boundName": (boundName ?? connectedAudioName) ?? NSNull(),
      "connected": isConnected,
      "activeConnectedName": (activePeripheral?.name ?? connectedAudioName) ?? NSNull(),
      "activeConnectedAddress": (activePeripheral?.identifier.uuidString ?? connectedAudioName) ?? NSNull(),
      "pairedDevices": pairedDevices,
      "discoveredDevices": Array(discoveredMeta.values),
    ]
  }

  private func emitState() {
    let snap = buildStateSnapshot()
    DispatchQueue.main.async {
      self.eventSink?(["type": "state", "state": snap])
    }
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {
    emitState()
  }

  func centralManager(
    _ central: CBCentralManager,
    didDiscover peripheral: CBPeripheral,
    advertisementData: [String: Any],
    rssi RSSI: NSNumber
  ) {
    let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
    let id = peripheral.identifier.uuidString
    discoveredPeripherals[id] = peripheral
    let entry: [String: Any] = [
      "name": name,
      "address": id,
      "bonded": false,
      "connected": peripheral.state == .connected,
      "isTeslaLikely": Self.isTeslaLikely(name),
      "rssi": RSSI.intValue,
    ]
    discoveredMeta[id] = entry
    DispatchQueue.main.async {
      self.eventSink?(["type": "deviceFound", "device": entry])
    }
  }

  func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
    activePeripheral = peripheral
    emitState()
  }

  func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
    emitState()
  }
}

