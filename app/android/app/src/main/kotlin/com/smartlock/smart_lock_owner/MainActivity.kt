package com.smartlock.smart_lock_owner

import android.Manifest
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Channel `smart_lock_owner/ble_ready`: what the app checks before a BLE
 * scan (Bluetooth on, Nearby devices or location permission, location on)
 * and the settings pages it opens when one is missing.
 */
class MainActivity : FlutterActivity() {
    private var pendingPermissions: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    "bluetoothState" -> result.success(bluetoothState())
                    "requestScanPermissions" -> requestScanPermissions(result)
                    "isLocationEnabled" -> result.success(isLocationEnabled())
                    "openSettings" -> {
                        openSettings(call.arguments as? String ?: "app")
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** "on", "off" or "unsupported" (no Bluetooth LE adapter). */
    private fun bluetoothState(): String {
        val manager = getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        val adapter = manager?.adapter ?: return "unsupported"
        return try {
            if (adapter.isEnabled) "on" else "off"
        } catch (e: SecurityException) {
            "off"
        }
    }

    /** Android 12+: Nearby devices; Android 11 and older: location. */
    private fun scanPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    /** Answers "granted", "denied" or "blocked" (denied for good). */
    private fun requestScanPermissions(result: MethodChannel.Result) {
        val missing = scanPermissions().filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success("granted")
            return
        }
        if (pendingPermissions != null) {
            result.error("busy", "A permission request is already open", null)
            return
        }
        pendingPermissions = result
        requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST) return
        val result = pendingPermissions ?: return
        pendingPermissions = null
        val denied = permissions.indices.filter {
            it >= grantResults.size || grantResults[it] != PackageManager.PERMISSION_GRANTED
        }
        result.success(
            when {
                permissions.isEmpty() -> "denied" // Dialog dismissed.
                denied.isEmpty() -> "granted"
                // No rationale after a refusal: Android shows no dialog
                // again, only Settings can grant it.
                denied.any { !shouldShowRequestPermissionRationale(permissions[it]) } -> "blocked"
                else -> "denied"
            },
        )
    }

    private fun isLocationEnabled(): Boolean {
        val manager = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            manager.isLocationEnabled
        } else {
            manager.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
        }
    }

    private fun openSettings(page: String) {
        val intent = when (page) {
            "bluetooth" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
            "location" -> Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            else -> Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null),
            )
        }
        try {
            startActivity(intent)
        } catch (e: Exception) {
            startActivity(Intent(Settings.ACTION_SETTINGS))
        }
    }

    private companion object {
        const val CHANNEL = "smart_lock_owner/ble_ready"
        const val PERMISSION_REQUEST = 0x5107
    }
}
