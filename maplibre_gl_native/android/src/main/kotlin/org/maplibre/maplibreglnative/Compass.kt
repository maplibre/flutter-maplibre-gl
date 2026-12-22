package org.maplibre.maplibreglnative

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import android.os.SystemClock
import android.view.Display
import android.view.Surface
import kotlin.math.PI
import kotlin.math.abs

/**
 * The device's compass, as MapLibre Android's compass engine reads it: the rotation vector
 * sensor, or the accelerometer with the magnetometer, smoothed, with the axes remapped for the
 * display's rotation and for a device held upright or face down.
 */
internal class Compass private constructor(
    private val sensors: SensorManager,
    private val display: Display?,
    private val rotation: Sensor?,
    private val gravity: Sensor?,
    private val magnetic: Sensor?,
    private val onHeading: (Float) -> Unit,
) : SensorEventListener {
    private val matrix = FloatArray(9)
    private var rotationValues: FloatArray? = null
    private var gravityValues: FloatArray? = null
    private var magneticValues: FloatArray? = null
    private var nextUpdate = 0L
    private var lastHeading: Float? = null

    private fun start() {
        val sensorsToUse = if (rotation != null) listOf(rotation) else listOfNotNull(gravity, magnetic)
        sensorsToUse.forEach { sensors.registerListener(this, it, SENSOR_DELAY_MICROS) }
    }

    fun stop() = sensors.unregisterListener(this)

    override fun onAccuracyChanged(
        sensor: Sensor,
        accuracy: Int,
    ) {}

    override fun onSensorChanged(event: SensorEvent) {
        when (event.sensor.type) {
            Sensor.TYPE_ROTATION_VECTOR -> rotationValues = vector(event)
            Sensor.TYPE_ACCELEROMETER -> gravityValues = smooth(vector(event), gravityValues)
            Sensor.TYPE_MAGNETIC_FIELD -> magneticValues = smooth(vector(event), magneticValues)
        }
        update()
    }

    private fun update() {
        val now = SystemClock.elapsedRealtime()
        if (now < nextUpdate) return
        val rotationValues = rotationValues
        if (rotationValues != null) {
            SensorManager.getRotationMatrixFromVector(matrix, rotationValues)
        } else {
            val gravityValues = gravityValues ?: return
            val magneticValues = magneticValues ?: return
            if (!SensorManager.getRotationMatrix(matrix, null, gravityValues, magneticValues)) return
        }
        val turn = display?.rotation ?: Surface.ROTATION_0
        val adjusted = FloatArray(9)
        val orientation = FloatArray(3)
        var (x, y) = flatAxes(turn)
        SensorManager.remapCoordinateSystem(matrix, x, y, adjusted)
        SensorManager.getOrientation(adjusted, orientation)
        when {
            orientation[1] < -PI / 4 -> uprightAxes(turn)
            orientation[1] > PI / 4 -> upsideDownAxes(turn)
            abs(orientation[2]) > PI / 2 -> faceDownAxes(turn)
            else -> null
        }?.let { (remappedX, remappedY) ->
            x = remappedX
            y = remappedY
            SensorManager.remapCoordinateSystem(matrix, x, y, adjusted)
            SensorManager.getOrientation(adjusted, orientation)
        }
        val heading = (Math.toDegrees(orientation[0].toDouble()).toFloat() + 360) % 360
        nextUpdate = now + UPDATE_INTERVAL_MS
        val last = lastHeading
        // Turns smaller than a degree would only redraw the map.
        if (last != null && abs(((heading - last + 540) % 360) - 180) < 1) return
        lastHeading = heading
        onHeading(heading)
    }

    companion object {
        private const val SENSOR_DELAY_MICROS = 100 * 1000
        private const val UPDATE_INTERVAL_MS = 100L
        private const val ALPHA = 0.45f

        /** The compass, started, or null on a device without its sensors. */
        fun create(
            context: Context,
            onHeading: (Float) -> Unit,
        ): Compass? {
            val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
            val rotation = sensors.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            val gravity = sensors.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            val magnetic = sensors.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)
            if (rotation == null && (gravity == null || magnetic == null)) return null
            val displays = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
            return Compass(
                sensors,
                displays.getDisplay(Display.DEFAULT_DISPLAY),
                rotation,
                gravity,
                magnetic,
                onHeading,
            ).also { it.start() }
        }

        private fun vector(event: SensorEvent): FloatArray =
            // Some Samsung devices fail on rotation vectors longer than 4.
            if (event.values.size > 4) event.values.copyOf(4) else event.values.clone()

        private fun smooth(
            values: FloatArray,
            smoothed: FloatArray?,
        ): FloatArray {
            if (smoothed == null) return values
            for (i in values.indices) smoothed[i] += ALPHA * (values[i] - smoothed[i])
            return smoothed
        }

        /** The device screen parallel to the ground. */
        private fun flatAxes(turn: Int) =
            when (turn) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Y to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Y
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_Y
            }

        /** The device screen as an instrument panel, pitched below -45 degrees. */
        private fun uprightAxes(turn: Int) =
            when (turn) {
                Surface.ROTATION_90 -> SensorManager.AXIS_Z to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_MINUS_Z
                Surface.ROTATION_270 -> SensorManager.AXIS_MINUS_Z to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_Z
            }

        /** The device screen upside down and facing back, pitched above 45 degrees. */
        private fun upsideDownAxes(turn: Int) =
            when (turn) {
                Surface.ROTATION_90 -> SensorManager.AXIS_MINUS_Z to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_Z
                Surface.ROTATION_270 -> SensorManager.AXIS_Z to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_MINUS_Z
            }

        /** The device screen face down, rolled past 90 degrees. */
        private fun faceDownAxes(turn: Int) =
            when (turn) {
                Surface.ROTATION_90 -> SensorManager.AXIS_MINUS_Y to SensorManager.AXIS_MINUS_X
                Surface.ROTATION_180 -> SensorManager.AXIS_MINUS_X to SensorManager.AXIS_Y
                Surface.ROTATION_270 -> SensorManager.AXIS_Y to SensorManager.AXIS_X
                else -> SensorManager.AXIS_X to SensorManager.AXIS_MINUS_Y
            }
    }
}
