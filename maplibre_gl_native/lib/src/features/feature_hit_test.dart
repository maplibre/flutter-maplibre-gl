import 'dart:ui' show Offset, Rect;

import 'package:maplibre_gl_native/src/features/feature_codec.dart';
import 'package:maplibre_gl_native/src/features/polygon_hit_test.dart';

/// Half the side, in logical pixels, of the square around a touch where taps
/// and drags look for a feature, as on Android (in dp) and iOS (in points).
const featureHitTolerance = 8;

/// The features that a layer drew in a box of the screen, as GeoJSON.
typedef LayerQuery =
    Future<List<Map<String, dynamic>>> Function(Rect box, String layerId);

/// A feature under a touch, and the layer that drew it.
typedef FeatureHit = ({Map<String, dynamic> feature, String layerId});

/// The interactive layers among the style's [layers] (bottom first), top
/// first.
List<String> interactiveLayersTopFirst(
  Iterable<String> layers,
  Set<String> interactive,
) => [
  for (final id in layers)
    if (interactive.contains(id)) id,
].reversed.toList();

/// The interactive feature nearest to [point], as Android picks it, looking
/// up to [featureHitTolerance] around it on [layers] (top first).
///
/// Nearness is measured to what the feature draws: the square around the
/// point grows one pixel at a time and the first feature it touches wins.
/// When several are reached at the same distance, the top-most layer wins.
/// With [draggableOnly], features that cannot be dragged are left out, so
/// they never hide one that can. [holes] drops polygons whose hole holds the
/// touch.
Future<FeatureHit?> nearestFeature({
  required Offset point,
  required List<String> layers,
  required LayerQuery query,
  required PolygonHitTest holes,
  required bool draggableOnly,
}) async {
  Future<List<Map<String, dynamic>>> featuresIn(
    int radius,
    String layerId,
  ) async {
    final box = Rect.fromCenter(
      center: point,
      width: radius * 2.0,
      height: radius * 2.0,
    );
    return [
      for (final feature in await query(box, layerId))
        if ((!draggableOnly || isDraggable(feature)) &&
            holes.keeps(feature, radius.toDouble()))
          feature,
    ];
  }

  // One query over the whole area keeps only the layers with something in
  // reach.
  final candidates = <String>[];
  FeatureHit? onlyHit;
  var hits = 0;
  for (final id in layers) {
    final features = await featuresIn(featureHitTolerance, id);
    if (features.isEmpty) continue;
    candidates.add(id);
    hits += features.length;
    onlyHit = (feature: features.first, layerId: id);
  }
  if (hits <= 1) return onlyHit;

  for (var radius = 1; radius <= featureHitTolerance; radius++) {
    for (final id in candidates) {
      final features = await featuresIn(radius, id);
      if (features.isNotEmpty) return (feature: features.first, layerId: id);
    }
  }
  return null;
}
