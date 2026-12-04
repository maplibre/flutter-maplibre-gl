import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// How the frames of one map reach Flutter: the Flutter texture, the render
/// target the session draws into, and what each platform does with a frame.
///
/// The renderer calls [attach], [resize], [present], [beforeRelease] and
/// [dispose] one at a time, in order.
abstract base class FrameTarget {
  /// The Flutter texture id, for a `Texture` widget. May change after
  /// [restoreTexture].
  int get textureId;

  /// Whether the target takes frames now.
  bool get acceptsFrames => true;

  /// Attaches a render session of [map] at [extent], with [options], which
  /// carry the session's frame wake.
  RenderSessionHandle attach(
    MapHandle map,
    LogicalExtent extent,
    RenderSessionAttachOptions options,
  );

  /// Sizes the texture and [session] to [extent].
  Future<void> resize(RenderSessionHandle session, LogicalExtent extent);

  /// Hands the frame [session] rendered last to Flutter, before the next
  /// frame is demanded. Answers false when there was nothing to hand over.
  /// A target whose session presents by itself, as Android's window target,
  /// has nothing to do.
  Future<bool> present(RenderSessionHandle session) async => true;

  /// Gives back what the target holds of [session] (acquired frames), right
  /// before the session is released.
  Future<void> beforeRelease(RenderSessionHandle session) async {}

  /// Gives up the texture while the map sleeps, where the platform keeps
  /// memory for it, and gets a new one on wake.
  void releaseTexture() {}
  void restoreTexture() {}

  /// Releases the texture once the session, map and runtime are closed.
  void dispose();
}
