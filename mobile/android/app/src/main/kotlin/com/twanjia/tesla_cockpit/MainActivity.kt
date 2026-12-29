package com.twanjia.tesla_cockpit

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var cockpitPlugin: CockpitNativePlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        cockpitPlugin = CockpitNativePlugin.register(flutterEngine, this)
    }

    override fun onResume() {
        super.onResume()
        cockpitPlugin?.onHostResume()
    }

    override fun onPause() {
        cockpitPlugin?.onHostPause()
        super.onPause()
    }

    override fun onDestroy() {
        cockpitPlugin?.onHostDestroy()
        cockpitPlugin = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        cockpitPlugin?.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }
}
