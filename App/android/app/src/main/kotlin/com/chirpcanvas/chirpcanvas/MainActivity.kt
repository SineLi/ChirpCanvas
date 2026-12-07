package com.chirpcanvas.chirpcanvas

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.util.AtomicFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

class MainActivity : FlutterActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private var locationResult: MethodChannel.Result? = null
    private var stopLocation: (() -> Unit)? = null
    private var timeout: Runnable? = null
    private var locationChannel: MethodChannel? = null
    private var bleBridge: AndroidBleBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0) {
            bleBridge = AndroidBleBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        }
        locationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "chirpcanvas/phone_location"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "readCurrentLocation" -> requestLocation(result)
                    "readSavedLocation" -> readSavedLocation(result)
                    "writeSavedLocation" -> writeSavedLocation(call.arguments as? String, result)
                    else -> result.notImplemented()
                }
            }
        }
    }

    // Android 的备份与设备迁移不会带走 noBackupFilesDir 中的定位缓存。
    private fun locationFile() = AtomicFile(File(noBackupFilesDir, "frame_location"))

    private fun readSavedLocation(result: MethodChannel.Result) {
        try {
            result.success(locationFile().readFully().toString(Charsets.UTF_8))
        } catch (_: FileNotFoundException) {
            result.success(null)
        } catch (_: IOException) {
            result.error("storageUnavailable", null, null)
        }
    }

    private fun writeSavedLocation(value: String?, result: MethodChannel.Result) {
        val file = locationFile()
        try {
            val output = file.startWrite()
            try {
                // 空内容表示用户已清除位置，避免再次读取旧版的城市偏好。
                output.write((value ?: "").toByteArray(Charsets.UTF_8))
                file.finishWrite(output)
            } catch (error: IOException) {
                file.failWrite(output)
                throw error
            }
            result.success(null)
        } catch (_: IOException) {
            result.error("storageUnavailable", null, null)
        }
    }

    private fun requestLocation(result: MethodChannel.Result) {
        if (locationResult != null) {
            result.error("busy", null, null)
            return
        }
        locationResult = result
        if (checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            readLocation(result)
        } else {
            requestPermissions(arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION), LOCATION_PERMISSION)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (bleBridge?.onPermissionsResult(requestCode) == true) return
        if (requestCode != LOCATION_PERMISSION) return
        val request = locationResult ?: return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            readLocation(request)
        } else {
            finishLocation(request, error = "denied")
        }
    }

    // 这里只在用户点按后获取一次近似位置。旧 Android 的监听也会在超时或退出时移除。
    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun readLocation(request: MethodChannel.Result) {
        val manager = getSystemService(LocationManager::class.java) ?: run {
            finishLocation(request, error = "unavailable")
            return
        }
        val providers = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            listOf(LocationManager.FUSED_PROVIDER, LocationManager.NETWORK_PROVIDER)
        } else {
            listOf(LocationManager.NETWORK_PROVIDER)
        }
        val supported = manager.allProviders
        val enabled = providers.filter { it in supported && manager.isProviderEnabled(it) }
        if (enabled.isEmpty()) {
            finishLocation(request, error = "unavailable")
            return
        }
        timeout = Runnable { finishLocation(request, error = "timeout") }.also {
            handler.postDelayed(it, 20_000)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                // 不同 Android 系统的融合服务可用性不同。接受任一近似来源的首个结果。
                val cancellations = enabled.map { CancellationSignal() }
                stopLocation = { cancellations.forEach { it.cancel() } }
                var remaining = enabled.size
                fun onResult(location: Location?) {
                    if (location != null || --remaining == 0) {
                        finishLocation(request, location)
                    }
                }
                for ((index, provider) in enabled.withIndex()) {
                    try {
                        manager.getCurrentLocation(provider, cancellations[index], mainExecutor, ::onResult)
                    } catch (_: IllegalArgumentException) {
                        onResult(null)
                    }
                }
            } else {
                val listener = object : LocationListener {
                    override fun onLocationChanged(location: Location) =
                        finishLocation(request, location)

                    override fun onProviderDisabled(provider: String) =
                        finishLocation(request, error = "unavailable")

                    override fun onProviderEnabled(provider: String) = Unit
                    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
                }
                stopLocation = { manager.removeUpdates(listener) }
                manager.requestSingleUpdate(enabled.single(), listener, Looper.getMainLooper())
            }
        } catch (_: SecurityException) {
            finishLocation(request, error = "denied")
        } catch (_: IllegalArgumentException) {
            finishLocation(request, error = "unavailable")
        }
    }

    private fun finishLocation(
        request: MethodChannel.Result,
        location: Location? = null,
        error: String = "unavailable"
    ) {
        // 旧定位回调到达时不能对新请求回执。
        if (locationResult !== request) return
        locationResult = null
        timeout?.let(handler::removeCallbacks)
        timeout = null
        stopLocation?.invoke()
        stopLocation = null
        if (location == null) {
            request.error(error, null, null)
        } else {
            request.success(mapOf("latitude" to location.latitude, "longitude" to location.longitude))
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        bleBridge?.close()
        bleBridge = null
        // Activity 和 Flutter 引擎的生命周期可能不同，退出这个 Activity 时释放请求。
        locationResult?.let { request -> finishLocation(request, error = "unavailable") }
        locationChannel?.setMethodCallHandler(null)
        locationChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    companion object {
        private const val LOCATION_PERMISSION = 3721
    }
}
