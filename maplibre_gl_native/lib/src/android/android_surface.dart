import 'dart:ffi';
import 'dart:ui' show PlatformDispatcher;

import 'package:jni/jni.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

/// The Kotlin `MapLibreGlNativeApi`, reached through package:jni.
final JClass _api = JClass.forName(
  'org/maplibre/maplibreglnative/MapLibreGlNativeApi',
);

final JStaticMethodId _applicationContext = _api.staticMethodId(
  'applicationContext',
  '()Landroid/content/Context;',
);
final JStaticMethodId _filesDir = _api.staticMethodId(
  'filesDir',
  '()Ljava/lang/String;',
);
final JStaticMethodId _createTexture = _api.staticMethodId(
  'createTexture',
  '(JJJ)J',
);
final JStaticMethodId _surface = _api.staticMethodId(
  'surface',
  '(JJ)Landroid/view/Surface;',
);
final JStaticMethodId _resizeTexture = _api.staticMethodId(
  'resizeTexture',
  '(JJJJ)Z',
);
final JStaticMethodId _disposeTexture = _api.staticMethodId(
  'disposeTexture',
  '(JJ)V',
);

final DynamicLibrary _android = DynamicLibrary.open('libandroid.so');

/// `ANativeWindow_fromSurface` of the NDK.
final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) _windowFromSurface =
    _android.lookupFunction<
      Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>, Pointer<Void>)
    >('ANativeWindow_fromSurface');

/// `ANativeWindow_release` of the NDK.
final void Function(Pointer<Void>) _releaseWindow = _android
    .lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
      'ANativeWindow_release',
    );

int get _engineId => PlatformDispatcher.instance.engineId!;

var _initialized = false;

/// Hands the C library the calling thread's JNI environment and the app
/// context, once per process, before the first runtime.
void initializeAndroid() {
  if (_initialized) return;
  final context = _applicationContext.call(_api, JObject.type, const []);
  try {
    initAndroid(_jniEnv, _pointer(context));
  } finally {
    context.release();
  }
  _initialized = true;
}

/// The `jobject` of [object]. package:jni has no public accessor for it.
NativePointer _pointer(JObject object) =>
    // The reference is internal to package:jni, which offers no other way to
    // hand a jobject to native code.
    // ignore: invalid_use_of_internal_member
    NativePointer(object.reference.pointer.address);

/// The `JNIEnv*` of the calling thread. JNI's invocation interface puts
/// `GetEnv` at index 6 of the Java VM's function table; package:jni exposes
/// neither.
NativePointer get _jniEnv => using((arena) {
  final vm = arena<Pointer<Void>>();
  // Jni.env is internal to package:jni, which has no public GetJavaVM.
  // ignore: invalid_use_of_internal_member
  if (Jni.env.GetJavaVM(vm.cast()) != 0) {
    throw StateError('JNI has no Java VM.');
  }
  final getEnv = vm.value
      .cast<
        Pointer<
          Pointer<
            NativeFunction<
              Int32 Function(Pointer<Void>, Pointer<Pointer<Void>>, Int32)
            >
          >
        >
      >()
      .value[6]
      .asFunction<int Function(Pointer<Void>, Pointer<Pointer<Void>>, int)>();
  final env = arena<Pointer<Void>>();
  const jniVersion1_6 = 0x00010006;
  if (getEnv(vm.value, env, jniVersion1_6) != 0) {
    throw StateError('This thread is not attached to the Java VM.');
  }
  return NativePointer(env.value.address);
});

/// A Flutter SurfaceProducer texture that a map presents to.
final class AndroidSurfaceTexture {
  AndroidSurfaceTexture(int width, int height)
    : textureId = _createTexture.call(_api, jlong.type, [
        _engineId,
        width,
        height,
      ]);

  /// The Flutter texture id, for a `Texture` widget.
  final int textureId;

  /// Runs [use] with the `ANativeWindow*` of the current Surface, and
  /// releases the window after: the C library takes its own reference.
  T withWindow<T>(T Function(NativePointer window) use) {
    final surface = _surface.call(_api, JObject.type, [_engineId, textureId]);
    try {
      final window = _windowFromSurface(
        Pointer.fromAddress(_jniEnv.address),
        // See _pointer: the jobject of the Surface.
        // ignore: invalid_use_of_internal_member
        surface.reference.pointer,
      );
      if (window == nullptr) {
        throw StateError('The Surface has no native window.');
      }
      try {
        return use(NativePointer(window.address));
      } finally {
        _releaseWindow(window);
      }
    } finally {
      surface.release();
    }
  }

  /// Sizes the texture. Returns whether Flutter handed out a new Surface.
  bool resize(int width, int height) => _resizeTexture.call(
    _api,
    jboolean.type,
    [_engineId, textureId, width, height],
  );

  void dispose() =>
      _disposeTexture.call(_api, jvoid.type, [_engineId, textureId]);
}

/// The app's files directory, where MapLibre Android keeps its database.
String androidFilesDir() {
  final dir = _filesDir.call(_api, JString.type, const []);
  try {
    return dir.toDartString();
  } finally {
    dir.release();
  }
}
