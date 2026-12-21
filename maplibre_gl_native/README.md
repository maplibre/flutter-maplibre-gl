# maplibre_gl_native

An experimental engine for [`maplibre_gl`](https://pub.dev/packages/maplibre_gl).
It draws the map with MapLibre Native through `dart:ffi`, using the
[`maplibre_native_ffi`](https://pub.dev/packages/maplibre_native_ffi) binding,
instead of the MapLibre Android and iOS SDKs. It also brings `maplibre_gl` to
macOS, Windows and Linux.

Your app keeps the same `maplibre_gl` API: widgets, controller, offline calls
and errors. Only the engine underneath changes. On Android and iOS the SDK
engine stays the default: this package is an option next to it, not its
replacement.

## Get started

Add the package next to `maplibre_gl`. Until it is published on pub.dev, use it
from GitHub:

```yaml
dependencies:
  maplibre_gl: ^0.28.1
  maplibre_gl_native:
    git:
      url: https://github.com/maplibre/flutter-maplibre-gl
      ref: main
      path: maplibre_gl_native
```

Then switch the engine with one line, before `runApp()`:

```dart
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl_native/maplibre_gl_native.dart';

void main() {
  MapLibreGlNative.use();
  runApp(const MyApp());
}
```

Every map built after that call uses the new engine. Remove the line to go
back to the SDK engine.

## Platforms

| Platform | Engine with `MapLibreGlNative.use()` |
| --- | --- |
| Android | MapLibre Native through FFI (OpenGL ES) |
| iOS | MapLibre Native through FFI (Metal) |
| macOS | MapLibre Native through FFI (Metal), the only engine there |
| Windows, Linux | MapLibre Native through FFI (Vulkan), the only engine there |
| Web | Unchanged: MapLibre GL JS |

On macOS, Windows and Linux the engine turns on by itself, since there is no
other. On web the call does nothing, so it is safe in shared code.

## Requirements

- **Android**: minSdk 24 and a device with OpenGL ES 3.0.
- **iOS**: iOS 15.5 or later (the minimum of `maplibre_gl`), built with Swift Package Manager (CocoaPods is
  not supported). The iOS simulator runs only on Apple silicon Macs (arm64).
- **macOS**: macOS 14.3 or later, built with Swift Package Manager. A
  sandboxed app needs the `com.apple.security.network.client` entitlement to
  download tiles.
- **Windows**: a GPU with a Vulkan driver.
- **Linux**: a GPU with a Vulkan driver. The map reaches the screen without a
  copy when the OpenGL driver has `GL_EXT_memory_object_fd`; otherwise each
  frame is copied through the CPU, which is slower.
- The first build downloads the MapLibre Native library from the
  [maplibre-native-ffi releases](https://github.com/maplibre/maplibre-native-ffi/releases)
  and checks its digest.

## Known limits

- User location shows only with `ManualLocationSource`: the engine reads no
  device location.
- `setCustomHeaders`, `getCustomHeaders` and `invalidateAmbientCache` throw
  `UnimplementedError`.
- `setOfflineMaxConcurrentRequests` checks its arguments and has no effect.
- `setSky`, `setTerrain` and `setProjection` are not supported, as with the
  SDK engine.

The guide has the full list, what changes for your app and how to report a
problem: [Experimental FFI engine](https://maplibre.org/flutter-maplibre-gl/advanced/ffi-engine/).

## Credits

The iOS, macOS, Windows and Linux plugins and parts of their rendering code
are adapted from
[flutter-maplibre](https://github.com/maplibre/flutter-maplibre) (BSD-3-Clause).
See [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES).
