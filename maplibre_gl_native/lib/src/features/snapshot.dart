import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maplibre_gl_native/src/features/feature_codec.dart';
import 'package:maplibre_gl_native/src/features/image_codec.dart';
import 'package:maplibre_gl_native/src/native_runtimes.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The size, in logical pixels, of a snapshot asked for at [width] by
/// [height]: the view's size for a side left out, as on Android.
({int width, int height}) snapshotSize(
  int? width,
  int? height,
  mln.LogicalExtent view,
) => (width: width ?? view.width, height: height ?? view.height);

/// The `takeSnapshot` call still running, so that a newer call or a dispose
/// answers it, as on Android: the call fails, and the work behind it ends
/// without an answer.
final class SnapshotCalls {
  Completer<Uint8List>? _pending;

  /// Runs [work] as the current call. [work] asks `isCurrent` after each step
  /// and stops when it answers false.
  Future<Uint8List> run(
    Future<Uint8List> Function(bool Function() isCurrent) work,
  ) {
    cancel(
      FeatureErrors.snapshotError,
      'A newer takeSnapshot call cancelled this one.',
    );
    final answer = _pending = Completer<Uint8List>();
    bool isCurrent() => identical(_pending, answer);
    unawaited(
      work(isCurrent).then(
        (bytes) {
          if (!isCurrent()) return;
          _pending = null;
          answer.complete(bytes);
        },
        onError: (Object error, StackTrace stack) {
          if (!isCurrent()) return;
          _pending = null;
          answer.completeError(error, stack);
        },
      ),
    );
    return answer.future;
  }

  /// Fails the running call, if any, with [code] and [message].
  void cancel(String code, String message) {
    final pending = _pending;
    _pending = null;
    pending?.completeError(PlatformException(code: code, message: message));
  }
}

/// The style a snapshot renders: the URL the map loaded, or the JSON it was
/// given. Like Android, changes made to the style after it loaded are left
/// out.
typedef SnapshotStyle = ({String? url, Object? json});

/// The OpenGL ES device of the snapshots, for the life of the process, as the
/// maps use. A device of its own: the maps' device is private to their
/// renderer.
final mln.GpuDeviceHandle _snapshotDevice = mln.GpuDeviceHandle.create(
  options: mln.GpuDeviceOptions(backend: mln.RenderBackend.openGl),
);

/// Renders [style] seen from [camera] offscreen, at [width] by [height]
/// logical pixels and [scaleFactor], once every resource it needs has
/// loaded, and answers it as PNG bytes. This is what Android's
/// `MapSnapshotter` does.
///
/// It stops after the step where [isCurrent] answers false. Fails with
/// `SNAPSHOT_ERROR` and the library's message.
Future<Uint8List> renderSnapshot({
  required SnapshotStyle style,
  required mln.CameraOptions camera,
  required int width,
  required int height,
  required double scaleFactor,
  required bool Function() isCurrent,
}) async {
  // The shared database and headers, as MapLibre Android's snapshotter.
  final runtime = await NativeRuntimes.create();
  mln.MapHandle? map;
  mln.RenderSessionHandle? session;
  try {
    final created = map = runtime.createMap(
      mln.MapOptions(
        initialExtent: mln.LogicalExtent(
          width: width,
          height: height,
          scaleFactor: scaleFactor,
        ),
        mapMode: mln.MapMode.static,
      ),
    );
    await created.ready;
    if (!isCurrent()) throw const _Cancelled();
    if (style.url case final url?) {
      created.discarding.setStyleUrl(url);
    } else {
      created.discarding.setStyleJson(style.json);
    }
    created.discarding.updateCamera(mln.CameraUpdate(camera: camera));
    final attached = session = created.attach(
      mln.RenderTarget.offscreen(
        mln.OffscreenTarget(
          logicalSize: mln.LogicalSize(width: width, height: height),
        ),
      ),
      const mln.RenderSessionAttachOptions(
        driver: mln.RenderDriverKind.coreWorker,
      ),
      device: _snapshotDevice,
    );
    await attached.ready;
    if (!isCurrent()) throw const _Cancelled();
    await created.requestStillImage();
    if (!isCurrent()) throw const _Cancelled();
    final image = await attached.readTexture();
    if (!isCurrent()) throw const _Cancelled();
    return await encodePng(
      image.data,
      width: image.info.width,
      height: image.info.height,
      stride: image.info.stride,
    );
  } on PlatformException {
    rethrow;
  } on Exception catch (error) {
    throw PlatformException(
      code: FeatureErrors.snapshotError,
      message: switch (error) {
        mln.MaplibreException(:final diagnostic) when diagnostic.isNotEmpty =>
          diagnostic,
        _ => '$error',
      },
    );
  } finally {
    await _release(runtime, map, session);
  }
}

Future<void> _release(
  mln.RuntimeHandle runtime,
  mln.MapHandle? map,
  mln.RenderSessionHandle? session,
) async {
  try {
    await session?.release();
    await map?.release();
    await NativeRuntimes.release(runtime);
  } on Exception catch (error) {
    debugPrint('maplibre_gl_native: snapshot release failed: $error');
  }
}

/// A snapshot whose call was answered already. Nothing sees it.
final class _Cancelled implements Exception {
  const _Cancelled();
}
