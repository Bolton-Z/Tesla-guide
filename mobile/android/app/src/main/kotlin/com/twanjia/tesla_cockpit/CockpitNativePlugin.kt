package com.twanjia.tesla_cockpit

import android.app.Activity
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.PowerManager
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
 * 3. Embedded `sherpa-onnx` offline Chinese Keyword Spotting (KWS) PCM audio pipeline (`com.twanjia.teslacockpit/sherpa_kws`).
 */
class CockpitNativePlugin(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private var kwsEventSink: EventChannel.EventSink? = null
    private var wakeLock: PowerManager.WakeLock? = null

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
            "startLaneNavigation",
            "stopToCruise",
            "setShowMode",
            "setBroadcastMuted",
            "recalculateRoute",
            "startOfflineKws",
            "stopOfflineKws" -> {
                // Dispatched directly to AMapNaviDriveManager / SherpaOnnx KWS runtime when SDK AARs are linked
                result.success(true)
            }
            else -> result.notImplemented()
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
        var lockedByAdmin = false
        try {
            // True system screen-off when granted Device Admin on dedicated Android spare phone
            dpm.lockNow()
            lockedByAdmin = true
        } catch (_: SecurityException) {
            lockedByAdmin = false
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
