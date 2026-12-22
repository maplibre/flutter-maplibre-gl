// A Kotlin interface implemented in Dart takes the internal API that jnigen's
// generated code uses, and its naming.
// ignore_for_file: invalid_use_of_internal_member, library_prefixes

import 'package:jni/_internal.dart' as jni$_;
import 'package:jni/jni.dart';
import 'package:maplibre_gl_native/src/location/device_location.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// The Kotlin `DeviceLocationApi`, reached through package:jni.
final JClass _api = JClass.forName(
  'org/maplibre/maplibreglnative/DeviceLocationApi',
);

const _listener = 'Lorg/maplibre/maplibreglnative/DeviceLocationListener;';

final JStaticMethodId _start = _api.staticMethodId(
  'start',
  '(${_listener}JID)Z',
);
final JStaticMethodId _stop = _api.staticMethodId('stop', '()V');
final JStaticMethodId _startCompass = _api.staticMethodId(
  'startCompass',
  '($_listener)V',
);
final JStaticMethodId _stopCompass = _api.staticMethodId('stopCompass', '()V');
final JStaticMethodId _lastKnown = _api.staticMethodId('lastKnown', '()[D');

const _onLocation = 'onLocation([D)V';
const _onHeading = 'onHeading(D)V';

/// The device location on Android, from the Kotlin side of the plugin.
///
/// One listener serves every start and lives as long as the backend: a
/// listener released on a restart would drop the location on its way.
final class AndroidLocationBackend implements LocationBackend {
  /// Stops the updates and the compass that a previous isolate may have
  /// left running, with a listener of that isolate.
  AndroidLocationBackend() {
    _stop.call(_api, jvoid.type, const []);
    _stopCompass.call(_api, jvoid.type, const []);
  }

  void Function(UserLocation location)? _onLocation;
  void Function(double heading)? _onHeading;

  late final JObject _listener = _implement(
    onLocation: (values) => _onLocation?.call(_location(values)),
    onHeading: (heading) => _onHeading?.call(heading),
  );

  @override
  bool start(
    LocationRequest request,
    void Function(UserLocation location) onLocation,
  ) {
    _onLocation = onLocation;
    return _start.call(_api, jboolean.type, [
      _listener,
      request.interval.inMilliseconds,
      JValueInt(request.priority.index),
      request.displacement,
    ]);
  }

  @override
  void stop() {
    _stop.call(_api, jvoid.type, const []);
    _onLocation = null;
  }

  @override
  void startCompass(void Function(double heading) onHeading) {
    _onHeading = onHeading;
    _startCompass.call(_api, jvoid.type, [_listener]);
  }

  @override
  void stopCompass() {
    _stopCompass.call(_api, jvoid.type, const []);
    _onHeading = null;
  }

  @override
  Future<UserLocation?> lastKnown() async {
    final values = _lastKnown.call(_api, JDoubleArray.type, const []);
    // A null Java reference: the platform knows no location.
    if (values.reference.isNull) return null;
    try {
      return _location([for (var i = 0; i < values.length; i++) values[i]]);
    } finally {
      values.release();
    }
  }
}

/// A location of `DeviceLocationListener.onLocation`.
UserLocation _location(List<double> values) => UserLocation(
  position: LatLng(values[0], values[1]),
  altitude: values[2],
  bearing: values[3],
  speed: values[4],
  horizontalAccuracy: values[5],
  verticalAccuracy: values[6].isNaN ? null : values[6],
  timestamp: DateTime.fromMillisecondsSinceEpoch(values[7].toInt()),
  // Android reports no compass heading with the location.
  heading: null,
);

final class _Listener {
  _Listener(this.onLocation, this.onHeading);

  final void Function(List<double>)? onLocation;
  final void Function(double)? onHeading;
}

/// The listeners by the native port of their isolate's receive port.
final Map<int, _Listener> _listeners = {};

/// A `DeviceLocationListener` whose calls run [onLocation] and [onHeading]
/// on this isolate, as the code of jnigen implements an interface.
JObject _implement({
  void Function(List<double>)? onLocation,
  void Function(double)? onHeading,
}) {
  final implementer = JImplementer();
  late final jni$_.RawReceivePort port;
  port = jni$_.RawReceivePort((Object? message) {
    if (message == null) {
      _listeners.remove(port.sendPort.nativePort);
      port.close();
      return;
    }
    final invocation = jni$_.MethodInvocation.fromMessage(
      message as List<dynamic>,
    );
    final result = _invokeMethod(port.sendPort.nativePort, invocation);
    invocation.args?.release();
    jni$_.ProtectedJniExtensions.returnResult(invocation.result, result);
  });
  implementer.add(
    'org.maplibre.maplibreglnative.DeviceLocationListener',
    port,
    _invokePointer,
    const [_onLocation, _onHeading],
  );
  _listeners[port.sendPort.nativePort] = _Listener(onLocation, onHeading);
  return implementer.implement<JObject>();
}

jni$_.JObjectPtr _invoke(
  int port,
  jni$_.JObjectPtr descriptor,
  jni$_.JObjectPtr args,
) => _invokeMethod(
  port,
  jni$_.MethodInvocation.fromAddresses(0, descriptor.address, args.address),
);

final jni$_.Pointer<
  jni$_.NativeFunction<
    jni$_.JObjectPtr Function(jni$_.Int64, jni$_.JObjectPtr, jni$_.JObjectPtr)
  >
>
_invokePointer = jni$_.Pointer.fromFunction(_invoke);

jni$_.Pointer<jni$_.Void> _invokeMethod(
  int port,
  jni$_.MethodInvocation invocation,
) {
  try {
    final listener = _listeners[port];
    final descriptor = invocation.methodDescriptor.toDartString(
      releaseOriginal: true,
    );
    final args = invocation.args!;
    if (descriptor == _onLocation) {
      final values = args[0]!.as(JDoubleArray.type);
      listener?.onLocation?.call([
        for (var i = 0; i < values.length; i++) values[i],
      ]);
    } else if (descriptor == _onHeading) {
      listener?.onHeading?.call(args[0]!.as(JDouble.type).doubleValue());
    }
  } on Object catch (e) {
    return jni$_.ProtectedJniExtensions.newDartException(e);
  }
  return jni$_.nullptr;
}
