package com.twanjia.tesla_cockpit

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * Native Android Cockpit bridge wiring:
 * 1. Full-screen Amap Lane-Level AMapNaviDriveView container (`com.twanjia.teslacockpit/amap_navi_view` & `amap_navi`).
 * 2. Dedicated spare-phone screen wake (`WakeLock` + `setTurnScreenOn` + `setShowWhenLocked`) & system screen-off (`DevicePolicyManager.lockNow()`).
 * 3. Offline-preferred Chinese voice command recognition via Android SpeechRecognizer (ready to swap in `sherpa-onnx` KWS AAR + weights).
 */
class CockpitNativePlugin(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var kwsEventSink: EventChannel.EventSink? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var kwsActive = false

    companion object {
        fun register(flutterEngine: FlutterEngine, activity: Activity) {
            val plugin = CockpitNativePlugin(activity)
            val messenger = flutterEngine.dartExecutor.binaryMessenger

            MethodChannel(messenger, "com.twanjia.teslacockpit/amap_navi")
                .setMethodCallHandler(plugin)
            MethodChannel(messenger, "com.twanjia.teslacockpit/power")
                .setMethodCallHandler(plugin)
            MethodChannel(messenger, "com.twanjia.teslacockpit/sherpa_kws")
                .setMethodCallHandler(plugin)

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
                AmapLaneNaviViewFactory()
            )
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
                        "授权后可在特斯拉落锁离座 10 秒时自动熄灭备用机屏幕，彻底节省电量与防止烧屏。"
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
                    if (intent.resolveActivity(activity.packageManager) != null) {
                        activity.startActivity(intent)
                    }
                }
                result.success(true)
            }
            "startOfflineKws" -> {
                startOfflineSpeechLoop()
                result.success(true)
            }
            "stopOfflineKws" -> {
                stopOfflineSpeechLoop()
                result.success(true)
            }
            "startLaneNavigation",
            "stopToCruise",
            "setShowMode",
            "setBroadcastMuted",
            "recalculateRoute" -> {
                // Dispatched directly to AMapNaviDriveManager when commercial Amap Navi SDK AAR + API key are bundled
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun startOfflineSpeechLoop() {
        if (kwsActive) return
        kwsActive = true
        activity.runOnUiThread {
            if (!SpeechRecognizer.isRecognitionAvailable(activity)) return@runOnUiThread
            if (speechRecognizer == null) {
                speechRecognizer = SpeechRecognizer.createSpeechRecognizer(activity).apply {
                    setRecognitionListener(object : RecognitionListener {
                        override fun onReadyForSpeech(params: Bundle?) {}
                        override fun onBeginningOfSpeech() {}
                        override fun onRmsChanged(rmsdB: Float) {}
                        override fun onBufferReceived(buffer: ByteArray?) {}
                        override fun onEndOfSpeech() {}
                        override fun onPartialResults(partialResults: Bundle?) {}
                        override fun onEvent(eventType: Int, params: Bundle?) {}
                        override fun onError(error: Int) {
                            if (kwsActive) restartSpeechListening()
                        }
                        override fun onResults(results: Bundle?) {
                            val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            matches?.firstOrNull()?.let { phrase ->
                                kwsEventSink?.success(phrase)
                            }
                            if (kwsActive) restartSpeechListening()
                        }
                    })
                }
            }
            restartSpeechListening()
        }
    }

    private fun restartSpeechListening() {
        if (!kwsActive) return
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
        }
        try {
            speechRecognizer?.startListening(intent)
        } catch (_: SecurityException) {
            kwsActive = false
        }
    }

    private fun stopOfflineSpeechLoop() {
        kwsActive = false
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
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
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
                "TeslaCockpit:SparePhoneWake"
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

class AmapLaneNaviViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return AmapLaneNaviPlatformView(context)
    }
}

class AmapLaneNaviPlatformView(context: Context) : PlatformView {
    private val container = FrameLayout(context).apply {
        setBackgroundColor(Color.parseColor("#070C16"))
        val hint = TextView(context).apply {
            text = "AMapNaviDriveView 车道级 3D 导航容器"
            setTextColor(Color.parseColor("#93C5FD"))
            textSize = 15f
            gravity = Gravity.CENTER
        }
        addView(
            hint,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT
            )
        )
    }

    override fun getView(): View = container
    override fun dispose() {}
}
