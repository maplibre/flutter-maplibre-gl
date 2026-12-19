// Copyright 2018 The Chromium Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
package org.maplibre.maplibregl

import org.maplibre.android.geometry.LatLngBounds
import org.maplibre.android.location.engine.LocationEngineRequest

/** Receiver of MapLibreMap configuration options.  */
internal interface MapLibreMapOptionsSink {
    /** Null lifts the restriction. */
    fun setCameraTargetBounds(bounds: LatLngBounds?)

    fun setCompassEnabled(compassEnabled: Boolean)

    // TODO: styleString is not actually a part of options. consider moving
    fun setStyleString(styleString: String)

    fun setMinMaxZoomPreference(min: Float?, max: Float?)

    fun setRotateGesturesEnabled(rotateGesturesEnabled: Boolean)

    fun setScrollGesturesEnabled(scrollGesturesEnabled: Boolean)

    fun setTiltGesturesEnabled(tiltGesturesEnabled: Boolean)

    fun setTrackCameraPosition(trackCameraPosition: Boolean)

    fun setZoomGesturesEnabled(zoomGesturesEnabled: Boolean)

    fun setDoubleClickZoomEnabled(doubleClickZoomEnabled: Boolean)

    /** Index of the Dart `PanInertia` value: 0 none, 1 short, 2 normal. */
    fun setPanInertia(panInertia: Int)

    fun setMyLocationEnabled(myLocationEnabled: Boolean)

    fun setMyLocationTrackingMode(myLocationTrackingMode: Int)

    fun setMyLocationRenderMode(myLocationRenderMode: Int)

    /** Colors of the user-location puck, from the Dart `MyLocationStyle`. */
    fun setMyLocationStyle(style: LocationPuckStyle)

    fun setLogoEnabled(logoEnabled: Boolean)

    fun setLogoViewGravity(gravity: Int)

    fun setLogoViewMargins(x: Int, y: Int)

    fun setCompassGravity(gravity: Int)

    fun setCompassViewMargins(x: Int, y: Int)

    fun setAttributionEnabled(attributionEnabled: Boolean)

    fun setAttributionButtonGravity(gravity: Int)

    fun setAttributionButtonMargins(x: Int, y: Int)

    fun setAttributionButtonColor(color: Int)

    fun setLocationEngineProperties(locationEngineRequest: LocationEngineRequest)

    fun setLocationSource(token: String)

    fun setForegroundLoadColor(loadColor: Int)

    fun setTranslucentTextureSurface(translucentTextureSurface: Boolean)

    fun setFeatureTapsTriggersMapClick(triggers: Boolean)

    /** Whether MapLibre fades symbols in and out as it places them; kept across style loads. */
    fun setSymbolPlacementTransitionsEnabled(enabled: Boolean)

    /** How many zoom levels above its own zoom the map loads its tiles. */
    fun setTileZoomShift(shift: Double)
}