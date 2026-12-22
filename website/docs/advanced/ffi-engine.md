# Experimental FFI Engine

`maplibre_gl_native` is a second engine for `maplibre_gl` on Android and iOS,
and the first one on macOS, Windows and Linux. It draws the map with MapLibre
Native through `dart:ffi`, using the
[`maplibre_native_ffi`](https://pub.dev/packages/maplibre_native_ffi) binding,
instead of the MapLibre Android and iOS SDKs. You turn it on with one line; the
`maplibre_gl` API stays the same.

On Android and iOS the SDK engine stays the default and is maintained as
before, and this engine is an option you can pick. The web keeps MapLibre GL
JS.

!!! warning "Experimental"
    The engine and the C library it uses are new, and some calls are not
    implemented yet. Try it in development builds and keep the SDK engine, the
    default, for production.

## Why it exists

With the SDK engine, every call goes from Dart to the platform thread as a
message, and the map is a native view composed with your widgets. The FFI
engine calls MapLibre Native directly from Dart, and the map is a Flutter
`Texture` like any other widget:

- Every platform runs the same Dart code, so they behave the same, errors
  included.
- Screen projections such as `toScreenLocation` and `toLatLng` answer without a
  round trip to the platform thread.
- There is no platform view to compose with your widgets.
- The same path brings the map to desktop: macOS, Windows and Linux.

Measured on an Android emulator, so these are ratios rather than device numbers
(median of 5 runs; details in `maplibre_gl_example/tool/bench/RESULTS.md`):

| Scenario | SDK engine | FFI engine |
| --- | --- | --- |
| `queryRenderedFeatures` over the whole view, p50 | 39 ms | 0.7 ms |
| `queryRenderedFeatures` at a point, p50 | 0.28 ms | 0.16 ms |
| 20,000 point GeoJSON, from the call to the map idle | 122 ms | 84 ms |
| Peak memory while loading those points | 581 MB | 453 MB |

<!-- Camera and live update numbers wait for a new run: the runs above used
maplibre_native_ffi 0.202612.0, which drew no labels on this emulator
(mln-rs#1347, fixed in 0.202612.1). -->

## Turn it on

Add the package next to `maplibre_gl`. Until it is published on pub.dev, use it
from GitHub:

```yaml title="pubspec.yaml"
dependencies:
  maplibre_gl: ^0.28.1
  maplibre_gl_native:
    git:
      url: https://github.com/maplibre/flutter-maplibre-gl
      ref: main
      path: maplibre_gl_native
```

Then call `MapLibreGlNative.use()` before `runApp()`:

```dart
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_native/maplibre_gl_native.dart';

void main() {
  MapLibreGlNative.use();
  runApp(const MyApp());
}
```

Every map built after the call uses the FFI engine, and so do the offline,
cache and HTTP header functions. To go back, remove the line.

| Platform | Engine with `MapLibreGlNative.use()` |
| --- | --- |
| Android | MapLibre Native through FFI, drawn with OpenGL ES |
| iOS | MapLibre Native through FFI, drawn with Metal |
| macOS | MapLibre Native through FFI, drawn with Metal |
| Windows, Linux | MapLibre Native through FFI, drawn with Vulkan |
| Web | Unchanged: MapLibre GL JS |

On web the call does nothing, so it is safe in code shared by every platform.
On macOS, Windows and Linux there is no SDK engine, so this one turns on by
itself: adding the package is enough.

### Requirements

- **Android**: minSdk 24 and a device with OpenGL ES 3.0.
- **iOS**: iOS 15.5 or later (the minimum of `maplibre_gl`), built with Swift Package Manager. CocoaPods is not
  supported. The iOS simulator runs only on Apple silicon Macs (arm64).
- **macOS**: macOS 14.3 or later, built with Swift Package Manager. Set the
  app's deployment target to 14.3, and give a sandboxed app the
  `com.apple.security.network.client` entitlement, or it can't download
  tiles.
- **Windows**: a GPU with a Vulkan driver.
- **Linux**: a GPU with a Vulkan driver. The map reaches the screen without a
  copy when the OpenGL driver has `GL_EXT_memory_object_fd`; otherwise each
  frame is copied through the CPU, which is slower.
- The first build downloads the MapLibre Native library from the
  [maplibre-native-ffi releases](https://github.com/maplibre/maplibre-native-ffi/releases)
  and checks its digest, so that build needs network access.

## What changes for your app

Nothing in your code: the widget, the controller, the annotation managers, the
offline functions and the error codes are the same. The differences are in how
the map reaches the screen:

- The map is a Flutter `Texture`. `androidView` has no effect, and Android
  always draws with OpenGL ES, whatever
  [`maplibre_gl.renderer`](performance.md#rendering-backend-android) says.
- The compass, attribution, scale bar and logo are Flutter widgets drawn over
  the map. They take the same options as before.
- The app ships both engines, because `maplibre_gl` still bundles the SDKs, so
  it grows by the size of the C library.

The calls listed in [Differences from the SDK engine](#differences-from-the-sdk-engine)
are the exception.

## Mouse and trackpad

On macOS, Windows and Linux the map follows the mouse and the trackpad:

| Input | Camera |
| --- | --- |
| Drag | Pans |
| Mouse wheel | Zooms around the cursor |
| Double click | Zooms in |
| Trackpad scroll | Pans |
| Trackpad pinch and twist | Zooms and rotates |

`scrollGesturesEnabled`, `zoomGesturesEnabled` and the other gesture options
apply to these too. There is no mouse gesture for tilt yet: set it through the
camera.

## Easing on desktop

On macOS, Windows and Linux, `easeCamera` eases along each
`CameraAnimationInterpolation` curve exactly, as on web. Without one it eases
along MapLibre Native's own ease out, as on Android and iOS.

## Cache and offline regions are shared

The FFI engine opens the same database file as the SDK engine, with the same
schema. The ambient cache and the [offline regions](offline-regions.md) stay
when you switch engine in either direction: a region downloaded with one
engine shows offline with the other.

Windows and Linux have no SDK engine, so the file lives in the user's
application data directory: `%LOCALAPPDATA%\<executable name>\mbgl-offline.db`
on Windows, and `~/.local/share/<application id>/mbgl-offline.db` on Linux
(under `$XDG_DATA_HOME` when it is set).

## Differences from the SDK engine

### HTTP headers

`setHttpHeaders` sends your headers with every request, as before, except the
ones the C library manages itself: `Host`, `Accept-Encoding`, `Connection`,
`Content-Length`, `If-Modified-Since`, `If-None-Match`, `Range`,
`Proxy-Authorization` and the other hop-by-hop headers. Those are left out with
a warning in the log, and the rest are sent. A `User-Agent` replaces the
library's own, as with the SDK engine.

`setCustomHeaders` works as with the SDK engine: its headers go with the
requests whose URL matches the filter, for every map, and replace a header of
the same name from `setHttpHeaders`.

### Offline downloads

- `setOfflineTileCountLimit` is emulated, because the C library has no such
  limit. It counts every tile a region needs, from any URL, while the SDK
  counts only tiles from `maplibre://` URLs. A download that needs more tiles
  than the limit stops with `TILE_COUNT_LIMIT_EXCEEDED` and its region is
  deleted, as with the SDK; here it stops as soon as the tile count is known.
  There is no limit until you set one.
- `setOfflineMaxConcurrentRequests` checks its arguments and has no effect: the
  C library keeps its own request limits.
- `setOffline` works on Android and desktop. On iOS it throws
  `UnsupportedError`, as with the SDK.

### Sky, terrain and projection

`setSky`, `setTerrain` and `setProjection` throw `UnsupportedError`, as with
the SDK engine. See [Globe, Terrain and Sky](globe-terrain-sky.md).

The FFI engine adds no API of its own. A call the SDK engine lacks stays out
even when the C library supports it, as with the globe, so your code runs the
same on either engine.

### User location

The device location comes from the same services as with the SDK engine:
Android's location providers, or Google's fused location for
`LocationPriority.highAccuracy` when the app has Play Services, and Core
Location on iOS. The permissions are the same as well, and so are the
[user location](user-location.md) calls, the tracking modes and their errors.
`ManualLocationSource` works too.

On macOS the location comes from Core Location as well, without a compass. Add
`NSLocationUsageDescription` and `NSLocationWhenInUseUsageDescription` to the
app's `Info.plist`, and give a sandboxed app the
`com.apple.security.personal-information.location` entitlement. Windows and
Linux have no location service the engine reads: the puck shows only with
`ManualLocationSource`.

Flutter draws the puck over the map, as the web does with markers, and it
glides from one location to the next. In the compass render and tracking
modes, the arrow and the camera follow the device compass, or the `bearing` of
each update on a device without one.

## Frame pacing

By default Dart asks for each new frame, at most once per display refresh.
`FramePacing.library` lets the C library follow the display instead:

```dart
MapLibreGlNative.use(pacing: FramePacing.library);
```

On Android the library waits for the display refresh on the main thread, which
in Flutter also runs Dart, so the map drops frames while your Dart code is
busy. Keep the default unless you are comparing the two.

## Report a problem

Open an [issue](https://github.com/maplibre/flutter-maplibre-gl/issues) and say
that the app uses `maplibre_gl_native`. Include the platform, the device or
emulator, and whether the same code works with the SDK engine: remove the
`MapLibreGlNative.use()` line to check.

To try the example app on this engine, run it with `--dart-define=FFI=true`.
