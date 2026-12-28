import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// How the frames of one map reach Flutter: the Flutter texture, the render
/// target the map draws into, and what each platform does with a frame.
///
/// The renderer calls [attach], [resize], [present], [beforeDetach] and
/// [dispose] one at a time, in order.
abstract base class FrameTarget {
  /// The Flutter texture id, for a `Texture` widget. May change after
  /// [restoreTexture].
  int get textureId;

  /// Whether the target takes frames now.
  bool get acceptsFrames => true;

  /// Attaches a render target to [map] at [extent], with [options], which
  /// carry the map's frame wake.
  Future<void> attach(
    MapHandle map,
    LogicalExtent extent,
    RenderAttachOptions options,
  );

  /// Sizes the texture and [map] to [extent].
  Future<void> resize(MapHandle map, LogicalExtent extent);

  /// Hands the frame [map] rendered last to Flutter, before the next frame
  /// is demanded. Answers false when there was nothing to hand over. A
  /// target that presents by itself, as Android's window target, has nothing
  /// to do.
  Future<bool> present(MapHandle map) async => true;

  /// Gives back what the target holds of [map] (acquired frames), right
  /// before the map's target detaches or the map is released.
  Future<void> beforeDetach(MapHandle map) async {}

  /// Gives up the texture while the map sleeps, where the platform keeps
  /// memory for it, and gets a new one on wake.
  void releaseTexture() {}
  void restoreTexture() {}

  /// Releases the texture once the map and runtime are closed.
  void dispose();
}
