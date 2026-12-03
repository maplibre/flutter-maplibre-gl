import 'dart:ui' show Offset;

import 'package:maplibre_gl_native/src/map_host.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// Style images, feature state, feature queries, snapshots, and the taps and
/// drags on features that annotations rely on, on the FFI engine.
mixin FfiFeatureApi on MapLibrePlatform implements FfiMapHost {
  /// The widget's `dragEnabled`, from the creation parameters.
  void configureFeatureDrag({required bool dragEnabled}) {}

  /// The feature keys of a maplibre_gl options map (at creation and on every
  /// update), such as `featureTapsTriggersMapClick`.
  void applyFeatureOptions(Map<String, dynamic> options) {}

  /// A tap at [point]. Reports the tapped feature through
  /// [onFeatureTappedPlatform], and answers whether the map click should be
  /// reported too.
  Future<bool> handleTap(Offset point) async => true;

  /// Whether dragging features is on (the widget's `dragEnabled`).
  bool get featureDragEnabled => false;

  /// A one-finger drag starts at [point]. Answers true when it grabbed a
  /// draggable feature, in which case the map must not pan until [dragEnd].
  Future<bool> dragStart(Offset point) async => false;

  /// The grabbed feature follows the finger to [point].
  void dragUpdate(Offset point) {}

  /// The drag ends at [point].
  void dragEnd(Offset point) {}
}
