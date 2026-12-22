package org.maplibre.maplibreglnative

import android.annotation.SuppressLint
import android.content.Context
import android.location.Location
import android.os.Looper
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.LocationListener
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority

/**
 * The only place that touches Google Play Services, compiled with play-services-location unless
 * the app sets `maplibre_gl.playServicesLocation=false`. [FusedLocationProvider] finds it by name.
 */
internal class GmsFusedLocation : FusedLocationProvider {
    @Volatile
    private var unusable = false

    override fun create(context: Context): LocationSource? {
        if (unusable) return null
        return try {
            if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) !=
                ConnectionResult.SUCCESS
            ) {
                // Missing or outdated on the device, as on a Huawei device with HMS only.
                null
            } else {
                // LocationRequest.Builder came in 21.0.0: an app that forces an older version
                // falls back to the platform location here, not on the first request.
                LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 1000).build()
                Source(LocationServices.getFusedLocationProviderClient(context))
            }
        } catch (e: LinkageError) {
            unusable = true
            Log.w("MapLibreGlNative", "play-services-location is older than 21.0.0", e)
            null
        } catch (e: Exception) {
            Log.w("MapLibreGlNative", "Google Play Services location unavailable", e)
            null
        }
    }

    @SuppressLint("MissingPermission")
    private class Source(
        private val client: FusedLocationProviderClient,
    ) : LocationSource {
        private var listener: LocationListener? = null

        override fun start(
            intervalMs: Long,
            displacement: Float,
            deliver: (Location) -> Unit,
        ) {
            val request =
                LocationRequest
                    .Builder(Priority.PRIORITY_HIGH_ACCURACY, intervalMs)
                    .setMinUpdateDistanceMeters(displacement)
                    .build()
            val listener = LocationListener { deliver(it) }
            this.listener = listener
            client.requestLocationUpdates(request, listener, Looper.getMainLooper())
        }

        override fun stop() {
            listener?.let(client::removeLocationUpdates)
            listener = null
        }
    }
}
