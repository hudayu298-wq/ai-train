package com.liftlab.liftlab

import android.annotation.TargetApi
import android.content.Context
import android.content.pm.PackageManager
import android.health.connect.HealthConnectException
import android.health.connect.HealthConnectManager
import android.health.connect.HealthPermissions
import android.health.connect.ReadRecordsRequestUsingFilters
import android.health.connect.ReadRecordsResponse
import android.health.connect.TimeInstantRangeFilter
import android.health.connect.datatypes.Device
import android.health.connect.datatypes.HeartRateVariabilityRmssdRecord
import android.health.connect.datatypes.Metadata
import android.health.connect.datatypes.Record
import android.health.connect.datatypes.RestingHeartRateRecord
import android.health.connect.datatypes.SleepSessionRecord
import android.health.connect.datatypes.WeightRecord
import android.os.OutcomeReceiver
import java.time.Duration
import java.time.Instant

@TargetApi(34)
internal object HealthConnectReader {
    private const val PAGE_SIZE = 250
    private const val MAX_PAGES = 8
    val recoveryMetrics = setOf("sleep_hours", "resting_hr_bpm", "hrv_rmssd_ms")
    val weightPermission = HealthPermissions.READ_WEIGHT
    val recoveryPermissions = listOf(
        HealthPermissions.READ_SLEEP,
        HealthPermissions.READ_RESTING_HEART_RATE,
        HealthPermissions.READ_HEART_RATE_VARIABILITY,
    )
    private val wearables = setOf(Device.DEVICE_TYPE_WATCH, Device.DEVICE_TYPE_FITNESS_BAND, Device.DEVICE_TYPE_RING)

    private class Source<T : Record>(
        val permission: String,
        val type: Class<T>,
        val convert: (T) -> Map<String, Any>?,
    ) {
        fun read(reader: Reader, next: () -> Unit) = reader.read(type, convert, next)
    }

    fun available(context: Context): Boolean =
        context.getSystemService(HealthConnectManager::class.java) != null

    fun read(context: Context, metrics: Set<String>, done: (List<Map<String, Any>>?, String?) -> Unit) {
        val manager = context.getSystemService(HealthConnectManager::class.java)
        if (manager == null) {
            done(null, "unavailable")
            return
        }
        val sources = listOf(
            Source(weightPermission, WeightRecord::class.java) {
                observation("weight_kg", "kg", it.weight.inGrams / 1000.0, 20.0, 350.0, it.time, it.metadata)
            },
            Source(HealthPermissions.READ_SLEEP, SleepSessionRecord::class.java, ::sleep),
            Source(HealthPermissions.READ_RESTING_HEART_RATE, RestingHeartRateRecord::class.java) {
                observation("resting_hr_bpm", "bpm", it.beatsPerMinute.toDouble(), 25.0, 220.0, it.time, it.metadata)
            },
            Source(HealthPermissions.READ_HEART_RATE_VARIABILITY, HeartRateVariabilityRmssdRecord::class.java) {
                observation("hrv_rmssd_ms", "ms", it.heartRateVariabilityMillis, 1.0, 500.0, it.time, it.metadata)
            },
        ).filter {
            val metric = when (it.permission) {
                weightPermission -> "weight_kg"
                HealthPermissions.READ_SLEEP -> "sleep_hours"
                HealthPermissions.READ_RESTING_HEART_RATE -> "resting_hr_bpm"
                else -> "hrv_rmssd_ms"
            }
            metric in metrics &&
                context.checkSelfPermission(it.permission) == PackageManager.PERMISSION_GRANTED
        }
        if (sources.isEmpty()) {
            done(null, "permission_denied")
            return
        }
        val reader = Reader(manager, context, done)
        fun next(index: Int) {
            if (index == sources.size) done(reader.records, null)
            else sources[index].read(reader) { next(index + 1) }
        }
        next(0)
    }

    private class Reader(
        private val manager: HealthConnectManager,
        private val context: Context,
        private val done: (List<Map<String, Any>>?, String?) -> Unit,
    ) {
        val records = mutableListOf<Map<String, Any>>()
        private val now = Instant.now()
        private val range = TimeInstantRangeFilter.Builder().setStartTime(now.minus(Duration.ofDays(28)))
            .setEndTime(now).build()

        fun <T : Record> read(type: Class<T>, convert: (T) -> Map<String, Any>?, next: () -> Unit) {
            fun page(token: Long?, count: Int) {
                val request = ReadRecordsRequestUsingFilters.Builder(type)
                    .setTimeRangeFilter(range).setPageSize(PAGE_SIZE)
                if (token != null) request.setPageToken(token)
                try {
                    manager.readRecords(request.build(), context.mainExecutor, object :
                        OutcomeReceiver<ReadRecordsResponse<T>, HealthConnectException> {
                        override fun onResult(response: ReadRecordsResponse<T>) {
                            records.addAll(response.records.mapNotNull(convert))
                            val remaining = response.nextPageToken
                            when {
                                remaining == -1L -> next()
                                count < MAX_PAGES -> page(remaining, count + 1)
                                else -> done(null, "too_many_records")
                            }
                        }
                        override fun onError(error: HealthConnectException) = done(null, "read_failed")
                    })
                } catch (_: SecurityException) {
                    done(null, "permission_denied")
                } catch (_: RuntimeException) {
                    done(null, "read_failed")
                }
            }
            page(null, 1)
        }
    }

    private val asleep = setOf(
        SleepSessionRecord.StageType.STAGE_TYPE_SLEEPING,
        SleepSessionRecord.StageType.STAGE_TYPE_SLEEPING_LIGHT,
        SleepSessionRecord.StageType.STAGE_TYPE_SLEEPING_DEEP,
        SleepSessionRecord.StageType.STAGE_TYPE_SLEEPING_REM,
    )

    private fun sleep(record: SleepSessionRecord): Map<String, Any>? {
        val duration = Duration.between(record.startTime, record.endTime)
        if (duration.isNegative || duration.isZero || duration > Duration.ofDays(1)) return null
        val sleeping = record.stages.filter { it.type in asleep }
            .sumOf { Duration.between(it.startTime, it.endTime).toMillis() }
        if (sleeping <= 0 || sleeping > duration.toMillis()) return null
        return observation("sleep_hours", "h", sleeping / 3600000.0, 0.0, 24.0,
            record.startTime, record.metadata)?.plus(mapOf("end_at" to record.endTime.toString()))
    }

    private fun observation(
        metric: String, unit: String, value: Double, minimum: Double, maximum: Double,
        time: Instant, metadata: Metadata,
    ): Map<String, Any>? {
        if (value !in minimum..maximum || metadata.id.isBlank()) return null
        val device = metadata.device
        val method = when {
            metadata.recordingMethod == Metadata.RECORDING_METHOD_MANUAL_ENTRY -> "self_report"
            metric == "weight_kg" && device.type == Device.DEVICE_TYPE_SCALE -> "scale"
            device.type in wearables -> "wearable"
            else -> "unknown"
        }
        return mapOf(
            "metric" to metric, "unit" to unit, "value" to value,
            "observed_at" to time.toString(), "source_updated_at" to metadata.lastModifiedTime.toString(),
            "provider" to "health_connect", "external_id" to "hc-$metric-${metadata.id}",
            "source_app" to metadata.dataOrigin.packageName.take(100),
            "device" to listOfNotNull(device.manufacturer, device.model).joinToString(" ").take(100),
            "method" to method, "estimated" to (metric == "sleep_hours"),
            "conditions" to "hc-recording-${metadata.recordingMethod}-device-${device.type}",
        )
    }

}
