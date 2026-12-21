package com.liftlab.liftlab

import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val backgroundPermission = "android.permission.health.READ_HEALTH_DATA_IN_BACKGROUND"
    private var backgroundRequest: MethodChannel.Result? = null
    private var pending: MethodChannel.Result? = null
    private var waitingForPermission = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "lianban/private_video", PrivateVideoFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lianban/health_connect")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enableBackground" -> {
                        if (Build.VERSION.SDK_INT < 34 || backgroundRequest != null || pending != null) {
                            result.success(false)
                        } else if (checkSelfPermission(backgroundPermission) == PackageManager.PERMISSION_GRANTED) {
                            result.success(true)
                        } else {
                            backgroundRequest = result
                            try {
                                requestPermissions(arrayOf(backgroundPermission), HEALTH_REQUEST + 1)
                            } catch (_: RuntimeException) {
                                backgroundRequest = null
                                result.success(false)
                            }
                        }
                    }
                    "backgroundAllowed" -> result.success(Build.VERSION.SDK_INT >= 34 &&
                        checkSelfPermission(backgroundPermission) == PackageManager.PERMISSION_GRANTED)
                    "readGranted" -> {
                        if (Build.VERSION.SDK_INT < 34 || checkSelfPermission(backgroundPermission) != PackageManager.PERMISSION_GRANTED) {
                            result.error("permission_denied", null, null)
                        } else {
                            HealthConnectReader.read(this, call.arguments<List<String>>().orEmpty().intersect(HealthConnectReader.recoveryMetrics)) { rows, error ->
                                if (error == null) result.success(rows) else result.error(error, null, null)
                            }
                        }
                    }
                    "available" -> result.success(Build.VERSION.SDK_INT >= 34 && HealthConnectReader.available(this))
                    "read" -> requestHealthRecords(result)
                    "readWeight" -> requestHealthRecords(result, weightOnly = true)
                    "canRead" -> {
                        val metrics = call.arguments<List<String>>().orEmpty()
                        val permissions = mapOf(
                            "weight_kg" to "android.permission.health.READ_WEIGHT",
                            "sleep_hours" to "android.permission.health.READ_SLEEP",
                            "resting_hr_bpm" to "android.permission.health.READ_RESTING_HEART_RATE",
                            "hrv_rmssd_ms" to "android.permission.health.READ_HEART_RATE_VARIABILITY",
                        )
                        result.success(Build.VERSION.SDK_INT >= 34 && metrics.isNotEmpty() && metrics.all {
                            permissions[it]?.let { permission ->
                                checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
                            } == true
                        })
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private var requestedMetrics = emptySet<String>()

    private fun requestHealthRecords(result: MethodChannel.Result, weightOnly: Boolean = false) {
        if (Build.VERSION.SDK_INT < 34 || !HealthConnectReader.available(this)) {
            result.error("unavailable", "此设备没有可用的 Health Connect", null)
            return
        }
        if (pending != null) {
            result.error("busy", "正在读取设备记录", null)
            return
        }
        pending = result
        requestedMetrics = if (weightOnly) setOf("weight_kg") else HealthConnectReader.recoveryMetrics
        val permissions = if (weightOnly) listOf(HealthConnectReader.weightPermission) else HealthConnectReader.recoveryPermissions
        val missing = permissions.filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            readHealthRecords()
        } else {
            waitingForPermission = true
            try {
                requestPermissions(missing.toTypedArray(), HEALTH_REQUEST)
            } catch (_: RuntimeException) {
                waitingForPermission = false
                pending = null
                result.error("permission_denied", null, null)
            }
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == HEALTH_REQUEST + 1) {
            backgroundRequest?.success(results.firstOrNull() == PackageManager.PERMISSION_GRANTED)
            backgroundRequest = null
        }
        if (code == HEALTH_REQUEST && waitingForPermission) {
            waitingForPermission = false
            readHealthRecords()
        }
    }

    private fun readHealthRecords() {
        if (Build.VERSION.SDK_INT < 34 || pending == null) return
        HealthConnectReader.read(this, requestedMetrics) { records, error ->
            val result = pending
            pending = null
            if (error != null) result?.error(error, null, null)
            else result?.success(records)
        }
    }

    companion object {
        private const val HEALTH_REQUEST = 17261
    }
}
