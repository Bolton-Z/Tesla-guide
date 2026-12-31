package com.twanjia.tesla_cockpit

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Full native Android Bluetooth manager for Tesla vehicle pairing, scanning (Classic + BLE),
 * live connection tracking, A2DP/HFP/GATT active reconnect, and bound car MAC persistence.
 */
class CockpitBluetoothManager(private val activity: Activity) : MethodChannel.MethodCallHandler {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val bluetoothManager =
        activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter?
        get() = bluetoothManager?.adapter

    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false
    private var scanning = false
    private var pendingScanAfterPermission = false
    private var activeGatt: BluetoothGatt? = null
    private val discoveredMap = LinkedHashMap<String, Map<String, Any>>()

    private val stopScanRunnable = Runnable {
        stopScanInternal()
    }

    private val leScanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val advName = result.scanRecord?.deviceName
            val deviceName = safeDeviceName(device) ?: advName
            if (deviceName.isNullOrBlank()) return
            recordDiscoveredDevice(device, deviceName, result.rssi)
        }

        override fun onScanFailed(errorCode: Int) {
            Log.w(TAG, "BLE scan failed with code=$errorCode")
        }
    }

    private val btReceiver = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                BluetoothDevice.ACTION_FOUND -> {
                    @Suppress("DEPRECATION")
                    val device = intent.getParcelableExtra<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE)
                        ?: return
                    val rssi = intent.getShortExtra(BluetoothDevice.EXTRA_RSSI, Short.MIN_VALUE).toInt()
                    val name = safeDeviceName(device)
                        ?: intent.getStringExtra(BluetoothDevice.EXTRA_NAME)
                    if (!name.isNullOrBlank()) {
                        recordDiscoveredDevice(device, name, if (rssi == Short.MIN_VALUE.toInt()) -70 else rssi)
                    }
                }
                BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                    if (scanning) {
                        emitStateSnapshot()
                    }
                }
                BluetoothDevice.ACTION_ACL_CONNECTED,
                BluetoothDevice.ACTION_ACL_DISCONNECTED,
                BluetoothDevice.ACTION_BOND_STATE_CHANGED,
                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    emitStateSnapshot()
                }
            }
        }
    }

    companion object {
        private const val TAG = "CockpitBluetooth"
        const val REQ_BT_PERMISSIONS = 2055
        private const val PREFS_NAME = "FlutterSharedPreferences"
        private const val KEY_BOUND_ADDR = "flutter.bound_car_bt_address"
        private const val KEY_BOUND_NAME = "flutter.bound_car_bt_name"
        private val TESLA_BLE_REGEX = Regex("^S[0-9a-fA-F]{16}[A-Za-z0-9]$")

        fun isTeslaLikelyName(name: String): Boolean {
            val lower = name.lowercase()
            return lower.contains("tesla") ||
                lower.contains("model y") ||
                lower.contains("model 3") ||
                lower.contains("model s") ||
                lower.contains("model x") ||
                lower.contains("cybertruck") ||
                TESLA_BLE_REGEX.matches(name.trim())
        }
    }

    fun attachStreamHandler(channel: EventChannel) {
        channel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
                registerReceiverIfNeeded()
                emitStateSnapshot()
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    private fun registerReceiverIfNeeded() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(BluetoothDevice.ACTION_FOUND)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
            addAction(BluetoothDevice.ACTION_ACL_CONNECTED)
            addAction(BluetoothDevice.ACTION_ACL_DISCONNECTED)
            addAction(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activity.registerReceiver(btReceiver, filter, Context.RECEIVER_EXPORTED)
            } else {
                activity.registerReceiver(btReceiver, filter)
            }
            receiverRegistered = true
        } catch (e: Throwable) {
            Log.w(TAG, "Failed registering BT receiver: ${e.message}")
        }
    }

    fun dispose() {
        stopScanInternal()
        try {
            activeGatt?.disconnect()
            activeGatt?.close()
        } catch (_: Throwable) {
        }
        activeGatt = null
        if (receiverRegistered) {
            try {
                activity.unregisterReceiver(btReceiver)
            } catch (_: Throwable) {
            }
            receiverRegistered = false
        }
    }

    fun hasBluetoothPermissions(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED &&
                activity.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED
        } else {
            activity.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun requestBluetoothPermissions() {
        val perms = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.ACCESS_FINE_LOCATION,
            )
        } else {
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            )
        }
        activity.requestPermissions(perms, REQ_BT_PERMISSIONS)
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode != REQ_BT_PERMISSIONS) return
        emitStateSnapshot()
        if (pendingScanAfterPermission && hasBluetoothPermissions()) {
            pendingScanAfterPermission = false
            startScanInternal()
        }
    }

    @SuppressLint("MissingPermission")
    private fun safeDeviceName(device: BluetoothDevice): String? {
        return try {
            device.name
        } catch (_: SecurityException) {
            null
        }
    }

    @SuppressLint("MissingPermission")
    private fun isDeviceConnected(device: BluetoothDevice, gattConnectedAddrs: Set<String>): Boolean {
        if (gattConnectedAddrs.contains(device.address)) return true
        return try {
            val method = device.javaClass.getMethod("isConnected")
            (method.invoke(device) as? Boolean) == true
        } catch (_: Throwable) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun recordDiscoveredDevice(device: BluetoothDevice, name: String, rssi: Int) {
        val address = device.address ?: return
        val bonded = try {
            device.bondState == BluetoothDevice.BOND_BONDED
        } catch (_: SecurityException) {
            false
        }
        val entry = mapOf<String, Any>(
            "name" to name,
            "address" to address,
            "bonded" to bonded,
            "connected" to false,
            "isTeslaLikely" to isTeslaLikelyName(name),
            "rssi" to rssi,
        )
        discoveredMap[address] = entry
        activity.runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "deviceFound",
                    "device" to entry,
                ),
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun buildStateSnapshot(): Map<String, Any?> {
        val prefs = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val boundAddr = prefs.getString(KEY_BOUND_ADDR, null)
        val boundName = prefs.getString(KEY_BOUND_NAME, null)
        val btAdapter = adapter
        val supported = btAdapter != null
        val permOk = hasBluetoothPermissions()
        val enabled = try {
            btAdapter?.isEnabled == true
        } catch (_: Throwable) {
            false
        }

        val pairedList = mutableListOf<Map<String, Any>>()
        var boundConnected = false
        var activeConnectedName: String? = null
        var activeConnectedAddress: String? = null

        if (supported && enabled && permOk) {
            val gattConnectedAddrs = try {
                bluetoothManager?.getConnectedDevices(BluetoothProfile.GATT)
                    ?.mapNotNull { it.address }
                    ?.toSet()
                    ?: emptySet()
            } catch (_: Throwable) {
                emptySet()
            }

            val bonded = try {
                btAdapter?.bondedDevices ?: emptySet()
            } catch (_: SecurityException) {
                emptySet()
            }

            for (dev in bonded) {
                val name = safeDeviceName(dev) ?: dev.address ?: "蓝牙设备"
                val addr = dev.address ?: continue
                val connected = isDeviceConnected(dev, gattConnectedAddrs)
                val teslaLikely = isTeslaLikelyName(name)
                if (connected) {
                    if (activeConnectedName == null || teslaLikely) {
                        activeConnectedName = name
                        activeConnectedAddress = addr
                    }
                    if (!boundAddr.isNullOrBlank() && boundAddr.equals(addr, ignoreCase = true)) {
                        boundConnected = true
                    }
                }
                pairedList.add(
                    mapOf(
                        "name" to name,
                        "address" to addr,
                        "bonded" to true,
                        "connected" to connected,
                        "isTeslaLikely" to teslaLikely,
                        "rssi" to 0,
                    ),
                )
            }

            // Sort: bound/connected Tesla first -> other Tesla -> connected -> remaining paired
            pairedList.sortWith(
                compareByDescending<Map<String, Any>> {
                    !boundAddr.isNullOrBlank() && boundAddr.equals(it["address"] as? String, ignoreCase = true)
                }
                    .thenByDescending { it["connected"] == true }
                    .thenByDescending { it["isTeslaLikely"] == true }
                    .thenBy { (it["name"] as? String) ?: "" },
            )

            // If no specific car MAC bound yet, treat any connected Tesla device as connected!
            if (boundAddr.isNullOrBlank() && activeConnectedName != null && isTeslaLikelyName(activeConnectedName)) {
                boundConnected = true
            }
        }

        return mapOf(
            "supported" to supported,
            "enabled" to enabled,
            "permissionGranted" to permOk,
            "scanning" to scanning,
            "boundAddress" to boundAddr,
            "boundName" to (boundName ?: activeConnectedName),
            "connected" to boundConnected,
            "activeConnectedName" to activeConnectedName,
            "activeConnectedAddress" to activeConnectedAddress,
            "pairedDevices" to pairedList,
            "discoveredDevices" to discoveredMap.values.toList(),
        )
    }

    private fun emitStateSnapshot() {
        val snap = buildStateSnapshot()
        activity.runOnUiThread {
            eventSink?.success(
                mapOf(
                    "type" to "state",
                    "state" to snap,
                ),
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun startScanInternal(): Map<String, Any> {
        registerReceiverIfNeeded()
        val btAdapter = adapter
            ?: return mapOf("ok" to false, "message" to "当前设备不支持蓝牙")
        if (!hasBluetoothPermissions()) {
            pendingScanAfterPermission = true
            requestBluetoothPermissions()
            return mapOf("ok" to false, "needsPermission" to true, "message" to "请在弹窗中允许蓝牙与定位权限后重试")
        }
        if (!btAdapter.isEnabled) {
            try {
                activity.startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
            } catch (_: Throwable) {
                openSystemBluetoothSettings()
            }
            return mapOf("ok" to false, "needsEnable" to true, "message" to "请先开启手机蓝牙")
        }

        stopScanInternal()
        discoveredMap.clear()
        scanning = true
        try {
            btAdapter.startDiscovery()
        } catch (e: Throwable) {
            Log.w(TAG, "Classic BT startDiscovery failed: ${e.message}")
        }
        try {
            val scanner = btAdapter.bluetoothLeScanner
            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build()
            scanner?.startScan(null, settings, leScanCallback)
        } catch (e: Throwable) {
            Log.w(TAG, "BLE startScan failed: ${e.message}")
        }
        mainHandler.removeCallbacks(stopScanRunnable)
        mainHandler.postDelayed(stopScanRunnable, 12_000L)
        emitStateSnapshot()
        return mapOf("ok" to true, "message" to "正在扫描附近蓝牙与特斯拉车机…")
    }

    @SuppressLint("MissingPermission")
    private fun stopScanInternal() {
        mainHandler.removeCallbacks(stopScanRunnable)
        if (!scanning) return
        scanning = false
        try {
            if (hasBluetoothPermissions()) {
                adapter?.cancelDiscovery()
                adapter?.bluetoothLeScanner?.stopScan(leScanCallback)
            }
        } catch (_: Throwable) {
        }
        emitStateSnapshot()
    }

    @SuppressLint("MissingPermission")
    private fun connectDeviceInternal(address: String, name: String): Map<String, Any> {
        registerReceiverIfNeeded()
        val btAdapter = adapter
            ?: return mapOf("ok" to false, "status" to "unsupported", "message" to "当前设备不支持蓝牙")
        if (!hasBluetoothPermissions()) {
            requestBluetoothPermissions()
            return mapOf("ok" to false, "status" to "permission_required", "message" to "请先允许蓝牙连接权限")
        }
        if (!btAdapter.isEnabled) {
            openSystemBluetoothSettings()
            return mapOf("ok" to false, "status" to "disabled", "message" to "请先在系统设置开启蓝牙")
        }

        stopScanInternal()

        val prefs = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putString(KEY_BOUND_ADDR, address)
            .putString(KEY_BOUND_NAME, name)
            .apply()

        val device = try {
            btAdapter.getRemoteDevice(address)
        } catch (e: Throwable) {
            return mapOf("ok" to false, "status" to "invalid_address", "message" to "蓝牙地址无效: ${e.message}")
        }

        val gattAddrs = try {
            bluetoothManager?.getConnectedDevices(BluetoothProfile.GATT)
                ?.mapNotNull { it.address }
                ?.toSet()
                ?: emptySet()
        } catch (_: Throwable) {
            emptySet()
        }

        if (isDeviceConnected(device, gattAddrs)) {
            emitStateSnapshot()
            return mapOf("ok" to true, "status" to "connected", "message" to "已绑定并连接到 $name")
        }

        if (device.bondState != BluetoothDevice.BOND_BONDED) {
            val started = try {
                device.createBond()
            } catch (_: Throwable) {
                false
            }
            emitStateSnapshot()
            return if (started) {
                mapOf("ok" to true, "status" to "bonding", "message" to "已发起与 $name 的蓝牙配对，请在手机和车机屏幕确认")
            } else {
                mapOf("ok" to false, "status" to "open_settings", "message" to "系统限制直接配对，请点「打开系统蓝牙」完成首次配对")
            }
        }

        // Actively reconnect via A2DP and HEADSET proxies (for Classic car BT), plus BLE GATT for BLE beacons
        if (device.type == BluetoothDevice.DEVICE_TYPE_LE) {
            try {
                activeGatt?.close()
                activeGatt = device.connectGatt(
                    activity.applicationContext,
                    true,
                    object : BluetoothGattCallback() {
                        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                            emitStateSnapshot()
                        }
                    },
                )
            } catch (e: Throwable) {
                Log.w(TAG, "BLE connectGatt failed: ${e.message}")
            }
        } else {
            attemptProfileConnect(btAdapter, device, BluetoothProfile.A2DP)
            attemptProfileConnect(btAdapter, device, BluetoothProfile.HEADSET)
        }

        mainHandler.postDelayed({ emitStateSnapshot() }, 2500L)
        return mapOf(
            "ok" to true,
            "status" to "connecting",
            "message" to "已绑定 $name 并正在尝试重连；若车机未自动连上，可点击「系统蓝牙设置」点选一次",
        )
    }

    private fun attemptProfileConnect(btAdapter: BluetoothAdapter, device: BluetoothDevice, profile: Int) {
        try {
            btAdapter.getProfileProxy(
                activity.applicationContext,
                object : BluetoothProfile.ServiceListener {
                    override fun onServiceConnected(p: Int, proxy: BluetoothProfile) {
                        try {
                            val connectMethod = proxy.javaClass.getMethod("connect", BluetoothDevice::class.java)
                            connectMethod.invoke(proxy, device)
                        } catch (e: Throwable) {
                            Log.w(TAG, "Profile $p connect reflection unavailable: ${e.message}")
                        } finally {
                            try {
                                btAdapter.closeProfileProxy(p, proxy)
                            } catch (_: Throwable) {
                            }
                            mainHandler.postDelayed({ emitStateSnapshot() }, 1500L)
                        }
                    }

                    override fun onServiceDisconnected(p: Int) {}
                },
                profile,
            )
        } catch (e: Throwable) {
            Log.w(TAG, "getProfileProxy($profile) failed: ${e.message}")
        }
    }

    private fun openSystemBluetoothSettings() {
        try {
            val intent = Intent(Settings.ACTION_BLUETOOTH_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to open Bluetooth settings: ${e.message}")
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getBluetoothState" -> {
                registerReceiverIfNeeded()
                result.success(buildStateSnapshot())
            }
            "requestPermissions" -> {
                requestBluetoothPermissions()
                result.success(true)
            }
            "startScan" -> {
                result.success(startScanInternal())
            }
            "stopScan" -> {
                stopScanInternal()
                result.success(true)
            }
            "connectDevice" -> {
                val address = call.argument<String>("address") ?: ""
                val name = call.argument<String>("name") ?: "特斯拉车机"
                if (address.isBlank()) {
                    result.success(mapOf("ok" to false, "status" to "invalid_address", "message" to "未提供蓝牙地址"))
                } else {
                    result.success(connectDeviceInternal(address, name))
                }
            }
            "unbindDevice" -> {
                val prefs = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.edit().remove(KEY_BOUND_ADDR).remove(KEY_BOUND_NAME).apply()
                emitStateSnapshot()
                result.success(true)
            }
            "openBluetoothSettings" -> {
                openSystemBluetoothSettings()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }
}
