# Example

Apps use this package through [`maplibre_gl`](https://pub.dev/packages/maplibre_gl): add that one to `pubspec.yaml`, and this package comes with it.

```yaml
dependencies:
  maplibre_gl: ^0.28.2
```

```dart
import 'package:maplibre_gl/maplibre_gl.dart';

MapLibreMap(
  initialCameraPosition: const CameraPosition(target: LatLng(0, 0), zoom: 2),
  styleString: 'https://demotiles.maplibre.org/style.json',
);
```

Depend on this package directly only to write a platform package, or a fake `MapLibrePlatform` for tests: see [Tests and platform packages](https://maplibre.org/flutter-maplibre-gl/migration/#tests-and-platform-packages).

For a complete app, see the [example app](https://github.com/maplibre/flutter-maplibre-gl/tree/main/maplibre_gl_example).
