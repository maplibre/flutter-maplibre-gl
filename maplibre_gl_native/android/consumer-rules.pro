# Dart calls these through JNI, which R8 cannot see.
-keep class org.maplibre.maplibreglnative.MapLibreGlNativeApi { *; }

# Dart implements this interface and calls this object through JNI.
-keep interface org.maplibre.maplibreglnative.DeviceLocationListener { *; }
-keep class org.maplibre.maplibreglnative.DeviceLocationApi { *; }

# FusedLocationProvider looks GmsFusedLocation up by name, and the class is missing altogether
# in builds with maplibre_gl.playServicesLocation=false.
-keep class org.maplibre.maplibreglnative.GmsFusedLocation { <init>(); }
