import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/features/feature_hit_test.dart';
import 'package:maplibre_gl_native/src/features/polygon_hit_test.dart';

/// A feature at [at] on the screen, which a box finds when it holds the
/// point, edges included.
typedef _Placed = ({Offset at, Map<String, dynamic> feature});

void main() {
  const touch = Offset(100, 100);
  final holes = PolygonHitTest(0, 0, 10);

  _Placed placed(Object id, Offset at, {bool draggable = false}) => (
    at: at,
    feature: {
      'id': id,
      'type': 'Feature',
      'properties': {'draggable': draggable},
      'geometry': {
        'type': 'Point',
        'coordinates': [0, 0],
      },
    },
  );

  /// A query over [layers], each a list of features, that records the
  /// boxes it was asked for.
  LayerQuery queryOf(
    Map<String, List<_Placed>> layers, [
    List<(Rect, String)>? asked,
  ]) => (box, layerId) async {
    asked?.add((box, layerId));
    return [
      for (final placed in layers[layerId] ?? const <_Placed>[])
        if (placed.at.dx >= box.left &&
            placed.at.dx <= box.right &&
            placed.at.dy >= box.top &&
            placed.at.dy <= box.bottom)
          placed.feature,
    ];
  };

  Future<FeatureHit?> find(
    Map<String, List<_Placed>> layers, {
    bool draggableOnly = false,
    List<(Rect, String)>? asked,
  }) => nearestFeature(
    point: touch,
    layers: layers.keys.toList(),
    query: queryOf(layers, asked),
    holes: holes,
    draggableOnly: draggableOnly,
  );

  test('interactiveLayersTopFirst keeps the interactive layers, top first', () {
    expect(
      interactiveLayersTopFirst(['a', 'b', 'c', 'd'], {'d', 'b', 'x'}),
      ['d', 'b'],
    );
  });

  test('finds nothing without a feature in reach', () async {
    expect(
      await find({
        'top': [placed('far', const Offset(120, 100))],
      }),
      isNull,
    );
  });

  test('a lone hit needs one query per layer', () async {
    final asked = <(Rect, String)>[];
    final hit = await find({
      'top': <_Placed>[],
      'bottom': [placed('a', const Offset(105, 100))],
    }, asked: asked);
    expect(hit?.feature['id'], 'a');
    expect(hit?.layerId, 'bottom');
    expect(asked, [
      (const Rect.fromLTRB(92, 92, 108, 108), 'top'),
      (const Rect.fromLTRB(92, 92, 108, 108), 'bottom'),
    ]);
  });

  test('the nearest feature wins over the top-most layer', () async {
    final hit = await find({
      'top': [placed('far', const Offset(107, 100))],
      'bottom': [placed('near', const Offset(102, 100))],
    });
    expect(hit?.feature['id'], 'near');
    expect(hit?.layerId, 'bottom');
  });

  test('at the same distance the top-most layer wins', () async {
    final hit = await find({
      'top': [placed('top', const Offset(103, 100))],
      'bottom': [placed('bottom', const Offset(100, 103))],
    });
    expect(hit?.feature['id'], 'top');
  });

  test('within one layer, the first feature found at a distance wins', () {
    expect(
      find({
        'only': [
          placed('first', const Offset(104, 100)),
          placed('second', const Offset(101, 100)),
        ],
      }).then((hit) => hit?.feature['id']),
      completion('second'),
    );
  });

  test('draggableOnly leaves out features that cannot be dragged', () async {
    final hit = await find({
      'top': [placed('fixed', const Offset(100, 100))],
      'bottom': [
        placed('handle', const Offset(106, 100), draggable: true),
      ],
    }, draggableOnly: true);
    expect(hit?.feature['id'], 'handle');
    expect(
      await find({
        'top': [placed('fixed', const Offset(100, 100))],
      }, draggableOnly: true),
      isNull,
    );
  });

  test('a polygon whose hole holds the touch is left out', () async {
    final ring = [
      [-1, -1],
      [1, -1],
      [1, 1],
      [-1, 1],
      [-1, -1],
    ];
    final hole = [
      [-0.5, -0.5],
      [0.5, -0.5],
      [0.5, 0.5],
      [-0.5, 0.5],
      [-0.5, -0.5],
    ];
    final donut = (
      at: touch,
      feature: <String, dynamic>{
        'id': 'donut',
        'properties': <String, dynamic>{},
        'geometry': {
          'type': 'Polygon',
          'coordinates': [ring, hole],
        },
      },
    );
    expect(
      await find({
        'top': [donut],
      }),
      isNull,
    );
  });
}
