# Example

Apps use this package through [`maplibre_gl`](https://pub.dev/packages/maplibre_gl): add that one to `pubspec.yaml`, and the web implementation comes with it.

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

Nothing needs to be added to `web/index.html`: the plugin loads MapLibre GL JS itself.

For a complete app, see the [example app](https://github.com/maplibre/flutter-maplibre-gl/tree/main/maplibre_gl_example) and the [documentation](https://maplibre.org/flutter-maplibre-gl/).
