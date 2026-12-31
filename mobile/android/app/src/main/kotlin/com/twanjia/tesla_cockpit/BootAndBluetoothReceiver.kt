package com.twanjia.tesla_cockpit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * Dedicated Android spare-phone boot & Tesla Bluetooth reconnection auto-wake receiver.
 * Uses a high-priority fullScreenIntent notification on Android 10+ to comply with background activity launch restrictions,
 * alongside direct Activity launch fallback.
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
            if (action == BluetoothDevice.ACTION_ACL_CONNECTED) {
                val boundAddr = prefs.getString("flutter.bound_car_bt_address", null)
                @Suppress("DEPRECATION")
                val connectedDevice = intent.getParcelableExtra<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE)
                if (!boundAddr.isNullOrBlank() &&
                    connectedDevice != null &&
                    !boundAddr.equals(connectedDevice.address, ignoreCase = true)
                ) {
                    return
                }
            }
            if (mode == "spareCockpit") {
                val launchIntent = Intent(context, MainActivity::class.java).apply {
                    addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP
                    )
                }

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    val channelId = "tesla_cockpit_auto_wake"
                    if (nm.getNotificationChannel(channelId) == null) {
                        val channel = NotificationChannel(
                            channelId,
                            "车载专机自动唤醒",
                            NotificationManager.IMPORTANCE_HIGH
                        ).apply {
                            description = "检测到车辆蓝牙重连或通电开机时自动点亮全屏导航"
                            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                        }
                        nm.createNotificationChannel(channel)
                    }
                    val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                    val fullScreenPi = PendingIntent.getActivity(context, 1001, launchIntent, piFlags)
                    val notification = Notification.Builder(context, channelId)
                        .setSmallIcon(android.R.drawable.ic_dialog_map)
                        .setContentTitle("特玩智驾 · 车载导航已唤醒")
                        .setContentText("已检测到车机连接，正在恢复全屏车道级导航")
                        .setCategory(Notification.CATEGORY_ALARM)
                        .setPriority(Notification.PRIORITY_HIGH)
                        .setFullScreenIntent(fullScreenPi, true)
                        .setContentIntent(fullScreenPi)
                        .setAutoCancel(true)
                        .build()
                    nm.notify(1001, notification)
                }

                try {
                    context.startActivity(launchIntent)
                } catch (_: Exception) {
                    // Background launch blocked on newer Android versions; fullScreenIntent notification handles wake
                }
            }
        }
    }
}

