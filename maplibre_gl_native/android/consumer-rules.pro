# Dart calls these through JNI, which R8 cannot see.
-keep class org.maplibre.maplibreglnative.MapLibreGlNativeApi { *; }
