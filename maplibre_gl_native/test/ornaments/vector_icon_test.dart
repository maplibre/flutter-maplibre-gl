import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/ornaments/logo_ornament.dart';
import 'package:maplibre_gl_native/src/ornaments/vector_icon.dart';

void main() {
  group('parseSvgPathData', () {
    test('absolute and relative lines and closepath', () {
      final path = parseSvgPathData('M1,1h4v4H1zm2,2l1,0 0,1z');
      expect(path.getBounds(), const Rect.fromLTRB(1, 1, 5, 5));
    });

    test('implicit lineto after moveto and compact numbers', () {
      final path = parseSvgPathData('M0 0 10 0 10-5.5.5.5z');
      expect(path.getBounds(), const Rect.fromLTRB(0, -5.5, 10, 0.5));
    });

    test('smooth curves and arcs stay within their control points', () {
      final path = parseSvgPathData(
        'M0,0C0,10 10,10 10,0s10,-10 10,0Q25,5 30,0t10,0 '
        'a5,5 0,0 1,10 0A5,5 0 1 0 60 0z',
      );
      final bounds = path.getBounds();
      expect(bounds.left, 0);
      expect(bounds.right, 60);
    });

    test('throws on malformed data', () {
      expect(() => parseSvgPathData('10,10'), throwsFormatException);
      expect(() => parseSvgPathData('M10'), throwsFormatException);
      expect(
        () => parseSvgPathData('M0,0A5,5 0 2 0 10 0'),
        throwsFormatException,
      );
    });
  });

  testWidgets('the logo paints at the Android SDK size', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Center(child: LogoOrnament()),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(LogoOrnament)), const Size(88, 23));
  });
}
