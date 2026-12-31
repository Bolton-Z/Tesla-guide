package com.twanjia.tesla_cockpit

import android.Manifest
import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import com.amap.api.location.AMapLocationClient
import com.amap.api.maps.AMapException
import com.amap.api.maps.MapsInitializer
import com.amap.api.maps.model.LatLng
import com.amap.api.navi.AMapNavi
import com.amap.api.navi.AMapNaviView
import com.amap.api.navi.AMapNaviViewListener
import com.amap.api.navi.AMapNaviViewOptions
import com.amap.api.navi.AmapPageType
import com.amap.api.navi.NaviSetting
import com.amap.api.navi.SimpleNaviListener
import com.amap.api.navi.enums.AimLessMode
import com.amap.api.navi.enums.NaviType
import com.amap.api.navi.enums.PathPlanningStrategy
import com.amap.api.navi.model.AMapCalcRouteResult
import com.amap.api.navi.model.NaviLatLng
import com.amap.api.navi.model.NaviPoi
import com.amap.api.services.core.ServiceSettings
import com.amap.api.services.help.Inputtips
import com.amap.api.services.help.InputtipsQuery
import com.amap.api.services.help.Tip
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * Native Android Cockpit bridge wiring:
 * 1. Full-screen Amap Lane-Level AMapNaviView + AMapNavi + Inputtips POI search (`com.twanjia.teslacockpit/amap_navi_view` & `amap_navi`).
 * 2. Real Android Bluetooth car scanning, pairing, reconnect & live state (`com.twanjia.teslacockpit/bluetooth` & `bluetooth_stream`).
 * 3. Dedicated spare-phone screen wake (`WakeLock` + `setTurnScreenOn` + `setShowWhenLocked`) & system screen-off (`DevicePolicyManager.lockNow()`).
 * 4. Hardened offline-preferred Chinese voice command recognition via Android SpeechRecognizer with partial-result keyword matching & dedupe.
 */
class CockpitNativePlugin(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private data class PendingDestination(
        val gcjLat: Double,
        val gcjLng: Double,
        val name: String,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val bluetoothManager = CockpitBluetoothManager(activity)
    private var kwsEventSink: EventChannel.EventSink? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var kwsActive = false
    private var lastEmittedPhrase = ""
    private var lastEmittedAtMs = 0L

    private var privacyInitialized = false
    private var permissionsRequested = false
    private var aMapNavi: AMapNavi? = null
    private var activeNaviView: AMapNaviView? = null
    private var naviViewResumed = false
    private var naviInitialized = false
    private var isNavigating = false
    private var broadcastMuted = false
    private var desiredOverviewMode = false
    private var pendingDestination: PendingDestination? = null
    private var lastStartedRequestId = -1

    private val restartSpeechRunnable = Runnable {
        if (kwsActive) restartSpeechListening()
    }

    private val naviListener = object : SimpleNaviListener() {
        override fun onInitNaviSuccess() {
            naviInitialized = true
            Log.i(TAG, "AMapNavi initialized successfully")
            if (pendingDestination != null) {
                calculatePendingDestination()
            } else {
                startElectronicEyeCruise()
            }
        }

        override fun onInitNaviFailure() {
            naviInitialized = false
            Log.w(TAG, "AMapNavi initialization failed (check API key, SHA1, and network)")
        }

        override fun onCalculateRouteSuccess(calcRouteResult: AMapCalcRouteResult?) {
            val navi = aMapNavi ?: return
            val reqId = calcRouteResult?.routeRequestId ?: -1
            if (reqId != -1 && reqId == lastStartedRequestId && isNavigating) {
                return
            }
            lastStartedRequestId = reqId

            val firstRouteId = calcRouteResult?.routeid?.firstOrNull()
            if (firstRouteId != null) {
                navi.selectRouteId(firstRouteId)
            }
            navi.stopAimlessMode()
            navi.startNavi(NaviType.GPS)
            isNavigating = true
            applyBroadcastMuteState(navi)
            if (desiredOverviewMode) {
                activeNaviView?.displayOverview()
            } else {
                activeNaviView?.recoverLockMode()
                activeNaviView?.naviMode = AMapNaviView.CAR_UP_MODE
            }
            Log.i(TAG, "AMapNavi started GPS lane guidance (routeId=$firstRouteId)")
        }

        override fun onCalculateRouteFailure(calcRouteResult: AMapCalcRouteResult?) {
            Log.w(
                TAG,
                "AMapNavi calculate route failed: code=${calcRouteResult?.errorCode} detail=${calcRouteResult?.errorDetail}",
            )
        }

        override fun onArriveDestination() {
            isNavigating = false
            pendingDestination = null
            lastStartedRequestId = -1
            aMapNavi?.stopNavi()
            startElectronicEyeCruise()
            Log.i(TAG, "Arrived destination; resumed cruise mode")
        }
    }

    companion object {
        private const val TAG = "CockpitNativePlugin"
        private const val REQ_COCKPIT_PERMISSIONS = 2049
        private const val VOICE_DEDUPE_MS = 1500L
        private const val SPEECH_RESTART_DELAY_MS = 650L

        private val VOICE_COMMAND_KEYWORDS = listOf(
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
        )

        fun register(flutterEngine: FlutterEngine, activity: Activity): CockpitNativePlugin {
            val plugin = CockpitNativePlugin(activity)
            val messenger = flutterEngine.dartExecutor.binaryMessenger

            MethodChannel(messenger, "com.twanjia.teslacockpit/amap_navi")
                .setMethodCallHandler(plugin)
            MethodChannel(messenger, "com.twanjia.teslacockpit/power")
                .setMethodCallHandler(plugin)
            MethodChannel(messenger, "com.twanjia.teslacockpit/sherpa_kws")
                .setMethodCallHandler(plugin)
            MethodChannel(messenger, "com.twanjia.teslacockpit/bluetooth")
                .setMethodCallHandler(plugin.bluetoothManager)

            val btStreamChannel = EventChannel(messenger, "com.twanjia.teslacockpit/bluetooth_stream")
            plugin.bluetoothManager.attachStreamHandler(btStreamChannel)

            EventChannel(messenger, "com.twanjia.teslacockpit/sherpa_kws_stream")
                .setStreamHandler(object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        plugin.kwsEventSink = events
                    }

                    override fun onCancel(arguments: Any?) {
                        plugin.kwsEventSink = null
                    }
                })

            flutterEngine.platformViewsController.registry.registerViewFactory(
                "com.twanjia.teslacockpit/amap_navi_view",
                AmapLaneNaviViewFactory(activity, plugin),
            )
            return plugin
        }
    }

    fun ensureAmapPrivacyCompliance(context: Context) {
        if (privacyInitialized) return
        val appCtx = context.applicationContext
        try {
            NaviSetting.updatePrivacyShow(appCtx, true, true)
            NaviSetting.updatePrivacyAgree(appCtx, true)
            MapsInitializer.updatePrivacyShow(appCtx, true, true)
            MapsInitializer.updatePrivacyAgree(appCtx, true)
            AMapLocationClient.updatePrivacyShow(appCtx, true, true)
            AMapLocationClient.updatePrivacyAgree(appCtx, true)
            ServiceSettings.updatePrivacyShow(appCtx, true, true)
            ServiceSettings.updatePrivacyAgree(appCtx, true)
            privacyInitialized = true
        } catch (e: Throwable) {
            Log.w(TAG, "Failed updating Amap privacy flags: ${e.message}")
        }
    }

    private fun ensureRuntimePermissions() {
        val needed = mutableListOf<String>()
        if (activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (activity.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.RECORD_AUDIO)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.BLUETOOTH_CONNECT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            activity.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) != PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.BLUETOOTH_SCAN)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }

        if (needed.isNotEmpty() && !permissionsRequested) {
            permissionsRequested = true
            activity.requestPermissions(needed.toTypedArray(), REQ_COCKPIT_PERMISSIONS)
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        bluetoothManager.onRequestPermissionsResult(requestCode)
        if (requestCode != REQ_COCKPIT_PERMISSIONS) return
        var audioGranted = false
        var locationGranted = false
        for (i in permissions.indices) {
            val granted = i < grantResults.size && grantResults[i] == PackageManager.PERMISSION_GRANTED
            if (permissions[i] == Manifest.permission.RECORD_AUDIO && granted) {
                audioGranted = true
            }
            if ((permissions[i] == Manifest.permission.ACCESS_FINE_LOCATION ||
                    permissions[i] == Manifest.permission.ACCESS_COARSE_LOCATION) && granted
            ) {
                locationGranted = true
            }
        }
        if (audioGranted && kwsActive) {
            startOfflineSpeechLoop()
        }
        if (locationGranted && pendingDestination != null && naviInitialized) {
            calculatePendingDestination()
        }
    }

    private fun ensureAmapNavi(): AMapNavi? {
        aMapNavi?.let { return it }
        ensureAmapPrivacyCompliance(activity)
        return try {
            AMapNavi.getInstance(activity.applicationContext).also { navi ->
                navi.setUseInnerVoice(!broadcastMuted, true)
                navi.setTrafficInfoUpdateEnabled(true)
                navi.setCameraInfoUpdateEnabled(true)
                navi.addAMapNaviListener(naviListener)
                aMapNavi = navi
            }
        } catch (e: AMapException) {
            Log.e(TAG, "AMapNavi.getInstance AMapException: ${e.errorMessage}")
            null
        } catch (e: Throwable) {
            Log.e(TAG, "AMapNavi.getInstance failed: ${e.message}")
            null
        }
    }

    private fun startElectronicEyeCruise() {
        try {
            aMapNavi?.startAimlessMode(AimLessMode.CAMERA_AND_SPECIALROAD_DETECTED)
        } catch (e: Throwable) {
            Log.w(TAG, "startAimlessMode failed: ${e.message}")
        }
    }

    private fun applyBroadcastMuteState(navi: AMapNavi) {
        navi.setUseInnerVoice(!broadcastMuted, true)
        if (broadcastMuted) {
            navi.stopSpeak()
        } else {
            navi.startSpeak()
        }
    }

    private fun calculatePendingDestination() {
        val dest = pendingDestination ?: return
        val navi = ensureAmapNavi() ?: return
        val strategy = PathPlanningStrategy.DRIVING_MULTIPLE_ROUTES_AVOID_CONGESTION
        try {
            navi.stopNavi()
            navi.stopAimlessMode()
            isNavigating = false
            lastStartedRequestId = -1

            val endPoi = NaviPoi(dest.name, LatLng(dest.gcjLat, dest.gcjLng), "")
            val requested = navi.calculateDriveRoute(null, endPoi, emptyList(), strategy)
            if (!requested) {
                val fallbackPoints = listOf(NaviLatLng(dest.gcjLat, dest.gcjLng))
                navi.calculateDriveRoute(fallbackPoints, emptyList(), strategy)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "calculateDriveRoute failed: ${e.message}")
        }
    }

    fun attachNaviView(view: AMapNaviView, initialOverviewMode: Boolean) {
        activeNaviView = view
        naviViewResumed = true
        desiredOverviewMode = initialOverviewMode
        ensureAmapNavi()
        if (desiredOverviewMode) {
            view.displayOverview()
        } else {
            view.recoverLockMode()
            view.naviMode = AMapNaviView.CAR_UP_MODE
        }
        if (pendingDestination != null && naviInitialized && !isNavigating) {
            calculatePendingDestination()
        }
    }

    fun detachNaviView(view: AMapNaviView) {
        if (activeNaviView === view) {
            activeNaviView = null
            naviViewResumed = false
        }
    }

    fun onHostResume() {
        activity.runOnUiThread {
            if (activeNaviView != null && !naviViewResumed) {
                activeNaviView?.onResume()
                naviViewResumed = true
            }
        }
    }

    fun onHostPause() {
        activity.runOnUiThread {
            if (activeNaviView != null && naviViewResumed) {
                activeNaviView?.onPause()
                naviViewResumed = false
            }
        }
    }

    fun onHostDestroy() {
        bluetoothManager.dispose()
        stopOfflineSpeechLoop()
        wakeLock?.let {
            if (it.isHeld) {
                it.release()
            }
        }
        wakeLock = null

        aMapNavi?.removeAMapNaviListener(naviListener)
        activeNaviView?.let { view ->
            if (naviViewResumed) {
                view.onPause()
                naviViewResumed = false
            }
            view.onDestroy()
        }
        activeNaviView = null
        aMapNavi = null
        naviInitialized = false
        isNavigating = false
        try {
            AMapNavi.destroy()
        } catch (e: Throwable) {
            Log.w(TAG, "AMapNavi.destroy failed: ${e.message}")
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "wakeScreen" -> {
                wakeAndKeepScreenOn()
                result.success(true)
            }
            "lockOrDimScreen" -> {
                lockOrDimSparePhone()
                result.success(true)
            }
            "requestDeviceAdmin" -> {
                val adminComponent = ComponentName(activity, CockpitDeviceAdminReceiver::class.java)
                val intent = Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN).apply {
                    putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, adminComponent)
                    putExtra(
                        DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                        "授权后可在特斯拉落锁离座 10 秒时自动熄灭备用机屏幕，彻底节省电量与防止烧屏。",
                    )
                }
                activity.startActivity(intent)
                result.success(true)
            }
            "openExternalUri" -> {
                val uriStr = call.argument<String>("uri")
                if (!uriStr.isNullOrBlank()) {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uriStr)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    try {
                        activity.startActivity(intent)
                        result.success(true)
                    } catch (e: Throwable) {
                        Log.w(TAG, "openExternalUri failed for $uriStr: ${e.message}")
                        result.success(false)
                    }
                } else {
                    result.success(false)
                }
            }
            "searchDestination" -> {
                val keyword = (call.argument<String>("keyword") ?: "").trim()
                val city = (call.argument<String>("city") ?: "").trim()
                if (keyword.isEmpty()) {
                    result.success(emptyList<Map<String, Any>>())
                    return
                }
                ensureAmapPrivacyCompliance(activity)
                try {
                    val query = InputtipsQuery(keyword, city)
                    val inputtips = Inputtips(activity.applicationContext, query)
                    var replied = false
                    inputtips.setInputtipsListener { tipList: List<Tip>?, rCode: Int ->
                        if (replied) return@setInputtipsListener
                        replied = true
                        val items = mutableListOf<Map<String, Any>>()
                        if (rCode == 1000 && tipList != null) {
                            for (tip in tipList) {
                                val pt = tip.point ?: continue
                                items.add(
                                    mapOf(
                                        "name" to (tip.name ?: keyword),
                                        "address" to (tip.address ?: tip.district ?: ""),
                                        "district" to (tip.district ?: ""),
                                        "lat" to pt.latitude,
                                        "lng" to pt.longitude,
                                    ),
                                )
                                if (items.size >= 10) break
                            }
                        }
                        activity.runOnUiThread {
                            result.success(items)
                        }
                    }
                    inputtips.requestInputtipsAsyn()
                } catch (e: Throwable) {
                    Log.w(TAG, "Amap Inputtips search failed: ${e.message}")
                    result.success(emptyList<Map<String, Any>>())
                }
            }
            "startOfflineKws" -> {
                startOfflineSpeechLoop()
                result.success(true)
            }
            "stopOfflineKws" -> {
                stopOfflineSpeechLoop()
                result.success(true)
            }
            "startLaneNavigation" -> {
                val gcjLat = call.argument<Double>("gcjLat")
                val gcjLng = call.argument<Double>("gcjLng")
                val name = call.argument<String>("name") ?: "目的地"
                if (gcjLat != null && gcjLng != null) {
                    activity.runOnUiThread {
                        ensureRuntimePermissions()
                        pendingDestination = PendingDestination(gcjLat, gcjLng, name)
                        desiredOverviewMode = false
                        ensureAmapNavi()
                        if (naviInitialized) {
                            calculatePendingDestination()
                        }
                    }
                }
                result.success(true)
            }
            "stopToCruise" -> {
                activity.runOnUiThread {
                    pendingDestination = null
                    isNavigating = false
                    lastStartedRequestId = -1
                    aMapNavi?.stopNavi()
                    startElectronicEyeCruise()
                }
                result.success(true)
            }
            "setShowMode" -> {
                val mode = call.argument<String>("mode") ?: "follow"
                activity.runOnUiThread {
                    if (mode == "overview") {
                        desiredOverviewMode = true
                        activeNaviView?.displayOverview()
                    } else {
                        desiredOverviewMode = false
                        activeNaviView?.recoverLockMode()
                        activeNaviView?.naviMode = AMapNaviView.CAR_UP_MODE
                    }
                }
                result.success(true)
            }
            "setBroadcastMuted" -> {
                val muted = call.argument<Boolean>("muted") ?: false
                activity.runOnUiThread {
                    broadcastMuted = muted
                    aMapNavi?.let { applyBroadcastMuteState(it) }
                }
                result.success(true)
            }
            "recalculateRoute" -> {
                activity.runOnUiThread {
                    if (isNavigating) {
                        lastStartedRequestId = -1
                        aMapNavi?.reCalculateRoute(
                            PathPlanningStrategy.DRIVING_MULTIPLE_ROUTES_AVOID_CONGESTION,
                        )
                    } else if (pendingDestination != null) {
                        calculatePendingDestination()
                    }
                }
                result.success(true)
            }
            "onHostLifecycle" -> {
                when (call.argument<String>("state")) {
                    "resumed" -> onHostResume()
                    "paused" -> onHostPause()
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun maybeEmitVoicePhrase(rawPhrase: String, onlyIfKeywordMatched: Boolean) {
        val trimmed = rawPhrase.trim()
        if (trimmed.isEmpty()) return
        if (onlyIfKeywordMatched && VOICE_COMMAND_KEYWORDS.none { trimmed.contains(it) }) {
            return
        }
        val matchedKey = VOICE_COMMAND_KEYWORDS.firstOrNull { trimmed.contains(it) } ?: trimmed
        val now = SystemClock.elapsedRealtime()
        if (matchedKey == lastEmittedPhrase && (now - lastEmittedAtMs) < VOICE_DEDUPE_MS) {
            return
        }
        lastEmittedPhrase = matchedKey
        lastEmittedAtMs = now
        kwsEventSink?.success(trimmed)
    }

    private fun startOfflineSpeechLoop() {
        kwsActive = true
        activity.runOnUiThread {
            if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                ensureRuntimePermissions()
                return@runOnUiThread
            }
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) return@runOnUiThread
            mainHandler.removeCallbacks(restartSpeechRunnable)
            if (speechRecognizer == null) {
                speechRecognizer = SpeechRecognizer.createSpeechRecognizer(activity).apply {
                    setRecognitionListener(object : RecognitionListener {
                        override fun onReadyForSpeech(params: Bundle?) {}
                        override fun onBeginningOfSpeech() {}
                        override fun onRmsChanged(rmsdB: Float) {}
                        override fun onBufferReceived(buffer: ByteArray?) {}
                        override fun onEndOfSpeech() {}
                        override fun onEvent(eventType: Int, params: Bundle?) {}

                        override fun onPartialResults(partialResults: Bundle?) {
                            val matches =
                                partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            matches?.firstOrNull()?.let { phrase ->
                                maybeEmitVoicePhrase(phrase, onlyIfKeywordMatched = true)
                            }
                        }

                        override fun onError(error: Int) {
                            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                                kwsActive = false
                                return
                            }
                            if (kwsActive) {
                                mainHandler.removeCallbacks(restartSpeechRunnable)
                                mainHandler.postDelayed(restartSpeechRunnable, SPEECH_RESTART_DELAY_MS)
                            }
                        }

                        override fun onResults(results: Bundle?) {
                            val matches =
                                results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            matches?.firstOrNull()?.let { phrase ->
                                maybeEmitVoicePhrase(phrase, onlyIfKeywordMatched = false)
                            }
                            if (kwsActive) {
                                mainHandler.removeCallbacks(restartSpeechRunnable)
                                mainHandler.postDelayed(restartSpeechRunnable, SPEECH_RESTART_DELAY_MS)
                            }
                        }
                    })
                }
            }
            restartSpeechListening()
        }
    }

    private fun restartSpeechListening() {
        if (!kwsActive) return
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return
        }
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        }
        try {
            speechRecognizer?.startListening(intent)
        } catch (_: SecurityException) {
            kwsActive = false
        } catch (e: Throwable) {
            Log.w(TAG, "SpeechRecognizer startListening failed: ${e.message}")
        }
    }

    private fun stopOfflineSpeechLoop() {
        kwsActive = false
        mainHandler.removeCallbacks(restartSpeechRunnable)
        activity.runOnUiThread {
            speechRecognizer?.stopListening()
            speechRecognizer?.destroy()
            speechRecognizer = null
        }
    }

    private fun wakeAndKeepScreenOn() {
        activity.runOnUiThread {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                activity.setShowWhenLocked(true)
                activity.setTurnScreenOn(true)
            } else {
                @Suppress("DEPRECATION")
                activity.window.addFlags(
                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
                )
            }
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            val lp = activity.window.attributes
            lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            activity.window.attributes = lp
        }

        val pm = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
        if (wakeLock?.isHeld != true) {
            @Suppress("DEPRECATION")
            wakeLock = pm.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                "TeslaCockpit:SparePhoneWake",
            ).apply {
                acquire(3000L)
            }
        }
    }

    private fun lockOrDimSparePhone() {
        val dpm = activity.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        val adminComponent = ComponentName(activity, CockpitDeviceAdminReceiver::class.java)
        var lockedByAdmin = false
        if (dpm.isAdminActive(adminComponent)) {
            try {
                // True system screen-off when granted Device Admin on dedicated Android spare phone
                dpm.lockNow()
                lockedByAdmin = true
            } catch (_: SecurityException) {
                lockedByAdmin = false
            }
        }

        if (!lockedByAdmin) {
            // Graceful zero-brightness fallback when Device Admin is not yet granted
            activity.runOnUiThread {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                val lp = activity.window.attributes
                lp.screenBrightness = 0.0f
                activity.window.attributes = lp
            }
        }
    }
}

class AmapLaneNaviViewFactory(
    private val activity: Activity,
    private val plugin: CockpitNativePlugin,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val overviewMode = params?.get("overviewMode") as? Boolean ?: false
        return AmapLaneNaviPlatformView(activity, plugin, overviewMode)
    }
}

class AmapLaneNaviPlatformView(
    activity: Activity,
    private val plugin: CockpitNativePlugin,
    initialOverviewMode: Boolean,
) : PlatformView, AMapNaviViewListener {
    private val container = FrameLayout(activity).apply {
        setBackgroundColor(Color.parseColor("#070C16"))
    }
    private val naviView: AMapNaviView

    init {
        plugin.ensureAmapPrivacyCompliance(activity)
        naviView = AMapNaviView(activity).apply {
            val options = (viewOptions ?: AMapNaviViewOptions()).apply {
                setLayoutVisible(true)
                setLaneInfoShow(true)
                setRealCrossDisplayShow(true)
                setModeCrossDisplayShow(true)
                setEyrieCrossDisplay(true)
                setCameraBubbleShow(true)
                setShowCameraDistance(true)
                setTrafficBarEnabled(true)
                setTrafficLayerEnabled(true)
                setTrafficLine(true)
                setAutoChangeZoom(true)
                setAutoLockCar(true)
                setAutoNaviViewNightMode(true)
                setSettingMenuEnabled(false)
                setTilt(50)
            }
            viewOptions = options
            setAMapNaviViewListener(this@AmapLaneNaviPlatformView)
        }
        container.addView(
            naviView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )
        naviView.onCreate(null)
        naviView.onResume()
        plugin.attachNaviView(naviView, initialOverviewMode)
    }

    override fun getView(): View = container

    override fun dispose() {
        plugin.detachNaviView(naviView)
        naviView.onPause()
        naviView.onDestroy()
    }

    override fun onNaviSetting() {}
    override fun onNaviCancel() {}
    override fun onNaviBackClick(): Boolean = true
    override fun onNaviMapMode(naviMode: Int) {}
    override fun onNaviTurnClick() {}
    override fun onNextRoadClick() {}
    override fun onScanViewButtonClick() {}
    override fun onLockMap(isLock: Boolean) {}
    override fun onNaviViewLoaded() {}
    override fun onMapTypeChanged(mapType: Int) {}
    override fun onNaviViewShowMode(showMode: Int) {}
    override fun onStopSpeaking() {}
    override fun onViewTypeChanged(type: AmapPageType?) {}
    override fun onAMapNaviViewExit() {}
    override fun onStrategyChanged(strategy: Int) {}
    override fun onBroadcastModeChanged(mode: Int) {}
    override fun onDayAndNightModeChanged(mode: Int) {}
    override fun onScaleAutoChanged(isAuto: Boolean) {}
    override fun onListenToVoiceDuringCallChanged(isListen: Boolean) {}
    override fun onControlMusicVolumeModeChanged(mode: Int) {}
    override fun onEagleChanged(isShow: Boolean) {}
    override fun onNaviRouteHighlightChange(pathId: Long, state: Int) {}
}
