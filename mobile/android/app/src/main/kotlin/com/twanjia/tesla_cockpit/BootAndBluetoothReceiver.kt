package com.twanjia.tesla_cockpit

import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Dedicated Android spare-phone boot & Tesla Bluetooth reconnection auto-wake receiver.
 * Automatically brings MainActivity (in Cockpit Kiosk Mode) to the foreground on boot or vehicle Bluetooth ACL connect.
 */
class BootAndBluetoothReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED ||
            action == BluetoothDevice.ACTION_ACL_CONNECTED ||
            action == Intent.ACTION_POWER_CONNECTED
        ) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val mode = prefs.getString("flutter.device_app_mode", "companionMain")
            if (mode == "spareCockpit") {
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                }
                context.startActivity(launchIntent)
            }
        }
    }
}
