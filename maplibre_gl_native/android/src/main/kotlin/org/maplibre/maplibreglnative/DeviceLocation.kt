package org.maplibre.maplibreglnative

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Criteria
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Looper
import android.os.Process
import android.util.Log

/**
 * What Dart implements to receive the device location. Dart declares both
 * methods asynchronous, so Kotlin never waits for it.
 */
interface DeviceLocationListener {
    /**
     * A new location: latitude, longitude, altitude, bearing, speed,
     * horizontal and vertical accuracy, and the time in milliseconds since the
     * epoch. A missing vertical accuracy is NaN.
     */
    fun onLocation(values: DoubleArray)

    /** A new compass heading, in degrees clockwise from north. */
    fun onHeading(heading: Double)
}

/** A source of locations, which delivers on the main thread. */
internal interface LocationSource {
    fun start(
        intervalMs: Long,
        displacement: Float,
        deliver: (Location) -> Unit,
    )

    fun stop()
}

/**
 * Creates sources on Google's fused location provider.
 *
 * The only implementation, `GmsFusedLocation`, is in the `gms` source set, which the build
 * compiles with play-services-location unless the app sets
 * `maplibre_gl.playServicesLocation=false`, as maplibre_gl does (#1014).
 */
internal interface FusedLocationProvider {
    /** A source on the fused provider, or null when the device can't use it. */
    fun create(context: Context): LocationSource?

    companion object {
        // Kept by consumer-rules.pro, so the name survives R8.
        private const val IMPLEMENTATION = "org.maplibre.maplibreglnative.GmsFusedLocation"

        val instance: FusedLocationProvider? by lazy {
            try {
                Class.forName(IMPLEMENTATION).getDeclaredConstructor().newInstance()
                    as FusedLocationProvider
            } catch (e: ClassNotFoundException) {
                null
            } catch (e: ReflectiveOperationException) {
                Log.w(TAG, "fused location unavailable, using the platform location", e)
                null
            }
        }
    }
}

private const val TAG = "MapLibreGlNative"

/** The order of `LocationPriority` in Dart. */
private const val PRIORITY_HIGH_ACCURACY = 0
private const val PRIORITY_BALANCED = 1
private const val PRIORITY_LOW_POWER = 2
private const val PRIORITY_NO_POWER = 3

/**
 * The device location of the FFI engine, with the providers that maplibre_gl picks for the
 * MapLibre Android location component: Google's fused provider for high accuracy when the build
 * and the device have it, and the platform's LocationManager otherwise.
 *
 * Dart calls it from its UI thread, the main thread.
 */
object DeviceLocationApi {
    private var source: LocationSource? = null
    private var compass: Compass? = null

    private val context: Context
        get() = MapLibreGlNativeApi.applicationContext()

    /**
     * Starts the updates, or restarts them with new settings. Returns false without the location
     * permission, as the location component of maplibre_gl does nothing then.
     */
    @JvmStatic
    fun start(
        listener: DeviceLocationListener,
        intervalMs: Long,
        priority: Int,
        displacement: Double,
    ): Boolean {
        stop()
        if (!hasPermission()) {
            Log.e(TAG, "missing location permissions")
            return false
        }
        val fused =
            if (priority == PRIORITY_HIGH_ACCURACY) {
                FusedLocationProvider.instance?.create(context)
            } else {
                null
            }
        val next = fused ?: PlatformLocation(context, priority)
        return try {
            next.start(intervalMs, displacement.toFloat()) { listener.onLocation(values(it)) }
            source = next
            true
        } catch (e: SecurityException) {
            Log.e(TAG, "missing location permissions", e)
            false
        } catch (e: IllegalArgumentException) {
            Log.e(TAG, "no location provider", e)
            false
        }
    }

    /** Stops the updates. */
    @JvmStatic
    fun stop() {
        source?.stop()
        source = null
    }

    /** Starts the compass. Does nothing on a device without one. */
    @JvmStatic
    fun startCompass(listener: DeviceLocationListener) {
        stopCompass()
        compass = Compass.create(context) { listener.onHeading(it.toDouble()) }
    }

    /** Stops the compass. */
    @JvmStatic
    fun stopCompass() {
        compass?.stop()
        compass = null
    }

    /**
     * The best location that the platform's providers know, or null without one. Throws a
     * SecurityException without the location permission.
     */
    @JvmStatic
    @SuppressLint("MissingPermission")
    fun lastKnown(): DoubleArray? {
        val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        var best: Location? = null
        for (provider in manager.allProviders) {
            val location =
                try {
                    manager.getLastKnownLocation(provider)
                } catch (e: IllegalArgumentException) {
                    null
                } ?: continue
            if (isBetterLocation(location, best)) best = location
        }
        return best?.let(::values)
    }

    private fun hasPermission(): Boolean =
        listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
            .any {
                context.checkPermission(it, Process.myPid(), Process.myUid()) ==
                    PackageManager.PERMISSION_GRANTED
            }

    private fun values(location: Location): DoubleArray =
        doubleArrayOf(
            location.latitude,
            location.longitude,
            location.altitude,
            location.bearing.toDouble(),
            location.speed.toDouble(),
            location.accuracy.toDouble(),
            // Absent before API 26, as with the location component.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                location.verticalAccuracyMeters.toDouble()
            } else {
                Double.NaN
            },
            location.time.toDouble(),
        )
}

/**
 * The platform's LocationManager, as MapLibre Android's engines use it: for high accuracy
 * without Google Play Services, the platform's own fused provider on Android 12 and later and GPS
 * before; for the other priorities, the best provider for the priority, with the network provider
 * next to GPS, keeping the better of their locations.
 */
@SuppressLint("MissingPermission")
internal class PlatformLocation(
    context: Context,
    private val priority: Int,
) : LocationSource {
    private val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private var listener: LocationListener? = null

    override fun start(
        intervalMs: Long,
        displacement: Float,
        deliver: (Location) -> Unit,
    ) {
        var best: Location? = null
        val listener =
            LocationListener { location ->
                if (priority == PRIORITY_HIGH_ACCURACY) {
                    deliver(location)
                } else {
                    if (isBetterLocation(location, best)) best = location
                    best?.let(deliver)
                }
            }
        this.listener = listener
        val provider = provider()
        val looper = Looper.getMainLooper()
        manager.requestLocationUpdates(provider, intervalMs, displacement, listener, looper)
        if (priority != PRIORITY_HIGH_ACCURACY &&
            priority != PRIORITY_NO_POWER &&
            provider == LocationManager.GPS_PROVIDER &&
            manager.allProviders.contains(LocationManager.NETWORK_PROVIDER)
        ) {
            manager.requestLocationUpdates(
                LocationManager.NETWORK_PROVIDER,
                intervalMs,
                displacement,
                listener,
                looper,
            )
        }
    }

    override fun stop() {
        listener?.let(manager::removeUpdates)
        listener = null
    }

    @Suppress("DEPRECATION")
    private fun provider(): String {
        if (priority == PRIORITY_NO_POWER) return LocationManager.PASSIVE_PROVIDER
        if (priority == PRIORITY_HIGH_ACCURACY) {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                manager.hasProvider(LocationManager.FUSED_PROVIDER)
            ) {
                LocationManager.FUSED_PROVIDER
            } else {
                LocationManager.GPS_PROVIDER
            }
        }
        val criteria =
            Criteria().apply {
                accuracy =
                    if (priority == PRIORITY_BALANCED) Criteria.ACCURACY_FINE else Criteria.ACCURACY_COARSE
                isCostAllowed = true
                powerRequirement =
                    if (priority == PRIORITY_BALANCED) Criteria.POWER_MEDIUM else Criteria.POWER_LOW
            }
        return manager.getBestProvider(criteria, true) ?: LocationManager.PASSIVE_PROVIDER
    }
}

private const val TWO_MINUTES = 2 * 60 * 1000L
private const val ACCURACY_THRESHOLD_METERS = 200

/** Whether [location] is better than [current], as MapLibre Android decides. */
internal fun isBetterLocation(
    location: Location,
    current: Location?,
): Boolean {
    if (current == null) return true
    val timeDelta = location.time - current.time
    if (timeDelta > TWO_MINUTES) return true
    if (timeDelta < -TWO_MINUTES) return false
    val accuracyDelta = (location.accuracy - current.accuracy).toInt()
    val isNewer = timeDelta > 0
    return when {
        accuracyDelta < 0 -> true
        isNewer && accuracyDelta <= 0 -> true
        isNewer && accuracyDelta <= ACCURACY_THRESHOLD_METERS && location.provider == current.provider -> true
        else -> false
    }
}
