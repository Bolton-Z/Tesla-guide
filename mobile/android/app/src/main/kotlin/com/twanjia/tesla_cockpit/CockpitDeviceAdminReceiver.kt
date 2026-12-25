package com.twanjia.tesla_cockpit

import android.app.admin.DeviceAdminReceiver
import android.content.Context
import android.content.Intent

/**
 * Grants DevicePolicyManager.lockNow() permission on dedicated Android cockpit spare phones
 * so the screen shuts off completely 10 seconds after the Tesla locks with no driver seated.
 */
class CockpitDeviceAdminReceiver : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {
        super.onEnabled(context, intent)
    }

    override fun onDisabled(context: Context, intent: Intent) {
        super.onDisabled(context, intent)
    }
}
