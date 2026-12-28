import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/map_gestures.dart';

void main() {
  test('the flags notify only when a double tap stops or starts zooming', () {
    final flags = GestureFlags();
    addTearDown(flags.dispose);
    var notified = 0;
    flags.addListener(() => notified++);

    expect(flags.doubleTapZooms, isTrue);
    flags.apply({'scrollGesturesEnabled': false});
    expect(notified, 0);

    flags.apply({'doubleClickZoomEnabled': false});
    expect(flags.doubleTapZooms, isFalse);
    expect(notified, 1);

    // Zoom gestures off keep double taps off: nothing changes.
    flags.apply({'zoomGesturesEnabled': false});
    expect(notified, 1);

    flags.apply({'doubleClickZoomEnabled': true, 'zoomGesturesEnabled': true});
    expect(flags.doubleTapZooms, isTrue);
    expect(notified, 2);
  });
}
