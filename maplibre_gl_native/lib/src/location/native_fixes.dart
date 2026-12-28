import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

/// A location of the Kotlin `DeviceLocationListener.onLocation`: latitude,
/// longitude, altitude, bearing, speed, horizontal and vertical accuracy and
/// the time in milliseconds. A vertical accuracy the fix lacks comes as NaN.
UserLocation androidLocation(List<double> values) => UserLocation(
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

/// A location of the iOS plugin, in the order of [androidLocation], with
/// Core Location's values as MapLibre iOS reports them: invalid course,
/// speed and accuracies stay negative.
UserLocation iosLocation(List<double> values, UserHeading? heading) =>
    UserLocation(
      position: LatLng(values[0], values[1]),
      altitude: values[2],
      bearing: values[3],
      speed: values[4],
      horizontalAccuracy: values[5],
      verticalAccuracy: values[6],
      timestamp: DateTime.fromMillisecondsSinceEpoch(values[7].toInt()),
      heading: heading,
    );

/// A heading of the iOS plugin: true and magnetic heading, accuracy, the
/// geomagnetism on each axis and the time in milliseconds.
UserHeading iosHeading(List<double> values) => UserHeading(
  trueHeading: values[0],
  magneticHeading: values[1],
  headingAccuracy: values[2],
  x: values[3],
  y: values[4],
  z: values[5],
  timestamp: DateTime.fromMillisecondsSinceEpoch(values[6].toInt()),
);

/// The degrees the compass points to: the true heading, or the magnetic one
/// while the true heading is invalid, as it is without a location.
double compassDegrees(UserHeading heading) {
  final trueHeading = heading.trueHeading!;
  return trueHeading >= 0 ? trueHeading : heading.magneticHeading!;
}
