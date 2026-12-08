package org.maplibre.maplibregl

import com.google.gson.Gson
import com.google.gson.JsonElement
import com.google.gson.JsonParseException
import com.google.gson.stream.JsonReader
import com.google.gson.stream.JsonToken
import java.io.IOException
import java.io.StringReader
import org.maplibre.android.camera.CameraPosition
import org.maplibre.android.camera.CameraUpdate
import org.maplibre.android.camera.CameraUpdateFactory
import org.maplibre.android.geometry.LatLng
import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.geometry.LatLngQuad
import org.maplibre.android.location.engine.LocationEngineRequest
import org.maplibre.android.maps.MapLibreMap
import org.maplibre.android.style.expressions.Expression

/**
 * Converts the typed map messages into MapLibre types, and the map options into calls of a
 * [MapLibreMapOptionsSink]. Screen values arrive in logical pixels and become physical pixels at
 * `density` pixels per logical pixel.
 */
internal object PigeonConvert {
    @JvmStatic
    fun toLatLng(latLng: PgLatLng) = LatLng(latLng.latitude, latLng.longitude)

    @JvmStatic
    fun toLatLngBounds(bounds: PgLatLngBounds): LatLngBounds =
        LatLngBounds.Builder()
            .include(toLatLng(bounds.southwest))
            .include(toLatLng(bounds.northeast))
            .build()

    @JvmStatic
    fun toLatLngQuad(quad: PgLatLngQuad) =
        LatLngQuad(
            toLatLng(quad.topLeft),
            toLatLng(quad.topRight),
            toLatLng(quad.bottomRight),
            toLatLng(quad.bottomLeft),
        )

    @JvmStatic
    fun toCameraPosition(position: PgCameraPosition): CameraPosition =
        CameraPosition.Builder()
            .bearing(position.bearing)
            .target(toLatLng(position.target))
            .tilt(position.tilt)
            .zoom(position.zoom)
            .build()

    /** Whether both coordinates of [latLng] are finite. */
    @JvmStatic
    fun isFinite(latLng: PgLatLng) = StyleChecks.isFinite(latLng.latitude, latLng.longitude)

    /** Whether the four corners of [quad] are finite. */
    @JvmStatic
    fun isFinite(quad: PgLatLngQuad) =
        listOf(quad.topLeft, quad.topRight, quad.bottomRight, quad.bottomLeft).all(::isFinite)

    /**
     * Why [update] cannot move the camera, or null when it can: a NaN or infinite value, which
     * MapLibre cannot place and may crash on. iOS checks the same values.
     */
    @JvmStatic
    fun nonFiniteReason(update: PgCameraUpdate): String? {
        val coordinates = when (update) {
            is PgCameraUpdateNewCameraPosition -> listOf(update.cameraPosition.target)
            is PgCameraUpdateNewLatLng -> listOf(update.latLng)
            is PgCameraUpdateNewLatLngBounds -> listOf(update.bounds.southwest, update.bounds.northeast)
            is PgCameraUpdateNewLatLngZoom -> listOf(update.latLng)
            else -> emptyList()
        }
        if (!coordinates.all(::isFinite)) {
            return StyleChecks.NON_FINITE_COORDINATES
        }
        val values = when (update) {
            is PgCameraUpdateNewCameraPosition ->
                update.cameraPosition.let { listOf(it.bearing, it.tilt, it.zoom) }
            is PgCameraUpdateNewLatLngBounds ->
                update.padding.let { listOf(it.top, it.left, it.bottom, it.right) }
            is PgCameraUpdateNewLatLngZoom -> listOf(update.zoom)
            is PgCameraUpdateScrollBy -> listOf(update.dx, update.dy)
            is PgCameraUpdateZoomBy -> listOfNotNull(update.amount, update.focus?.x, update.focus?.y)
            is PgCameraUpdateZoomTo -> listOf(update.zoom)
            is PgCameraUpdateBearingTo -> listOf(update.bearing)
            is PgCameraUpdateTiltTo -> listOf(update.tilt)
            is PgCameraUpdateZoomIn, is PgCameraUpdateZoomOut, is PgCameraUpdateNewLatLng ->
                emptyList()
        }
        return if (values.all { it.isFinite() }) null else StyleChecks.NON_FINITE_CAMERA_VALUES
    }

    /**
     * Converts [update] into a [CameraUpdate]. Only scrollBy, zoomBy with a focus and
     * newLatLngBounds read the current camera of [map].
     */
    @JvmStatic
    fun toCameraUpdate(update: PgCameraUpdate, map: MapLibreMap?, density: Float): CameraUpdate =
        when (update) {
            is PgCameraUpdateNewCameraPosition ->
                CameraUpdateFactory.newCameraPosition(toCameraPosition(update.cameraPosition))
            is PgCameraUpdateNewLatLng -> CameraUpdateFactory.newLatLng(toLatLng(update.latLng))
            is PgCameraUpdateNewLatLngBounds -> {
                val padding = update.padding
                Convert.toBoundsCameraUpdate(
                    map,
                    toLatLngBounds(update.bounds),
                    padding.left,
                    padding.top,
                    padding.right,
                    padding.bottom,
                    density,
                )
            }
            is PgCameraUpdateNewLatLngZoom ->
                CameraUpdateFactory.newLatLngZoom(toLatLng(update.latLng), update.zoom)
            is PgCameraUpdateScrollBy -> Convert.scrollBy(map, update.dx, update.dy, density)
            is PgCameraUpdateZoomBy -> {
                val focus = update.focus
                if (focus == null) {
                    CameraUpdateFactory.zoomBy(update.amount)
                } else {
                    Convert.zoomBy(map, update.amount, focus.x, focus.y, density)
                }
            }
            is PgCameraUpdateZoomIn -> CameraUpdateFactory.zoomIn()
            is PgCameraUpdateZoomOut -> CameraUpdateFactory.zoomOut()
            is PgCameraUpdateZoomTo -> CameraUpdateFactory.zoomTo(update.zoom)
            is PgCameraUpdateBearingTo -> CameraUpdateFactory.bearingTo(update.bearing)
            is PgCameraUpdateTiltTo -> CameraUpdateFactory.tiltTo(update.tilt)
        }

    /**
     * Hands [sink] the options set in [options]. A null option is skipped, so the sink keeps its
     * default or current value. Margins become physical pixels.
     */
    @JvmStatic
    fun applyMapOptions(options: PgMapOptions, sink: MapLibreMapOptionsSink, density: Float) {
        fun pixels(value: Double) = Convert.toPixels(value, density)

        // Order matters: the location source before the location component is enabled, and each
        // ornament position before its margins, which are laid out for the ornament's corner.
        options.locationEngineProperties?.let { properties ->
            toLocationEngineRequest(properties)?.let { sink.setLocationEngineProperties(it) }
        }
        options.locationSource?.let {
            sink.setLocationSource(
                when (it) {
                    PgLocationSource.PLATFORM -> "platform"
                    PgLocationSource.MANUAL -> "manual"
                },
            )
        }
        options.cameraTargetBounds?.let {
            sink.setCameraTargetBounds(it.bounds?.let(::toLatLngBounds))
        }
        options.compassEnabled?.let { sink.setCompassEnabled(it) }
        options.styleString?.let { sink.setStyleString(it) }
        options.minMaxZoomPreference?.let {
            sink.setMinMaxZoomPreference(it.minZoom?.toFloat(), it.maxZoom?.toFloat())
        }
        options.rotateGesturesEnabled?.let { sink.setRotateGesturesEnabled(it) }
        options.scrollGesturesEnabled?.let { sink.setScrollGesturesEnabled(it) }
        options.tiltGesturesEnabled?.let { sink.setTiltGesturesEnabled(it) }
        options.panInertia?.let { sink.setPanInertia(it.raw) }
        options.trackCameraPosition?.let { sink.setTrackCameraPosition(it) }
        options.zoomGesturesEnabled?.let { sink.setZoomGesturesEnabled(it) }
        options.doubleClickZoomEnabled?.let { sink.setDoubleClickZoomEnabled(it) }
        options.myLocationEnabled?.let { sink.setMyLocationEnabled(it) }
        options.myLocationTrackingMode?.let { sink.setMyLocationTrackingMode(it.raw) }
        options.myLocationRenderMode?.let { sink.setMyLocationRenderMode(it.raw) }
        options.myLocationStyle?.let { sink.setMyLocationStyle(LocationPuckStyle.from(it)) }
        options.logoEnabled?.let { sink.setLogoEnabled(it) }
        options.logoViewPosition?.let { sink.setLogoViewGravity(it.raw) }
        options.logoViewMargins?.let { sink.setLogoViewMargins(pixels(it.x), pixels(it.y)) }
        options.compassViewPosition?.let { sink.setCompassGravity(it.raw) }
        options.compassViewMargins?.let { sink.setCompassViewMargins(pixels(it.x), pixels(it.y)) }
        options.attributionEnabled?.let { sink.setAttributionEnabled(it) }
        options.attributionButtonPosition?.let { sink.setAttributionButtonGravity(it.raw) }
        options.attributionButtonMargins?.let {
            sink.setAttributionButtonMargins(pixels(it.x), pixels(it.y))
        }
        // ARGB colors above Int.MAX_VALUE keep their bits as a negative Int.
        options.attributionButtonColor?.let { sink.setAttributionButtonColor(it.toInt()) }
        options.foregroundLoadColor?.let { sink.setForegroundLoadColor(it.toInt()) }
        options.translucentTextureSurface?.let { sink.setTranslucentTextureSurface(it) }
        options.featureTapsTriggersMapClick?.let { sink.setFeatureTapsTriggersMapClick(it) }
        options.symbolPlacementTransitionsEnabled?.let {
            sink.setSymbolPlacementTransitionsEnabled(it)
        }
        options.tileZoomShift?.let { sink.setTileZoomShift(it) }
    }

    /**
     * The location request of [properties], or null without an interval. On Android Dart sends
     * the interval, the priority and the displacement together.
     */
    @JvmStatic
    fun toLocationEngineRequest(properties: PgLocationEngineProperties): LocationEngineRequest? {
        val interval = properties.interval ?: return null
        val builder = LocationEngineRequest.Builder(interval)
        properties.priority?.let { builder.setPriority(it.raw) }
        properties.displacement?.let { builder.setDisplacement(it.toFloat()) }
        return builder.build()
    }

    /**
     * Parses the filter of a feature query, the JSON text of an expression. Only an expression
     * array filters: null, the text `null` and any other JSON value give null. Numbers stay exact.
     *
     * @throws IllegalArgumentException, saying why, for text that is not JSON and for an array
     *   that is not an expression. Whether the engine accepts the expression is not checked here.
     */
    @JvmStatic
    fun toQueryFilter(filter: String?): Expression? {
        if (filter == null) {
            return null
        }
        val json = parseFilterJson(filter)
        return if (json.isJsonArray) MapLibreMapController.toFilterExpression(json) else null
    }

    /** The reason given for filter text that is not JSON. */
    const val FILTER_NOT_JSON = "Not valid JSON."

    /**
     * Parses [filter] as strict JSON. Lenient Gson would read text such as `n == 3` as a string,
     * which filters nothing.
     *
     * @throws IllegalArgumentException with [FILTER_NOT_JSON] for text that is not JSON.
     */
    @JvmStatic
    fun parseFilterJson(filter: String): JsonElement {
        try {
            val reader = JsonReader(StringReader(filter))
            val json = jsonElementAdapter.read(reader)
            if (reader.peek() == JsonToken.END_DOCUMENT) {
                return json
            }
        } catch (e: IOException) {
            // Below: the text is not JSON.
        } catch (e: JsonParseException) {
            // Below: the text is not JSON.
        }
        throw IllegalArgumentException(FILTER_NOT_JSON)
    }

    // Reads with the leniency of the reader it is given; JsonParser makes every reader lenient.
    private val jsonElementAdapter = Gson().getAdapter(JsonElement::class.java)
}
