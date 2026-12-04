import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/ornaments/ornaments.dart';
import 'package:maplibre_gl_platform_interface/maplibre_gl_platform_interface.dart';

const _mapSize = Size(400, 300);

/// The ornament options `MapLibreMapOptions.toMap()` sends by default.
Map<String, dynamic> _defaultOptions() => {
  'compassEnabled': true,
  'logoEnabled': false,
  'attributionEnabled': true,
  'attributionButtonPosition': AttributionButtonPosition.bottomRight.index,
  'scaleControlEnabled': false,
  'scaleControlPosition': ScaleControlPosition.bottomLeft.index,
  'scaleControlUnit': ScaleControlUnit.metric.index,
};

void main() {
  late ValueNotifier<OrnamentCamera> camera;

  setUp(() => camera = ValueNotifier(const OrnamentCamera(zoom: 10)));
  tearDown(() => camera.dispose());

  Future<void> pumpOverlay(
    WidgetTester tester,
    OrnamentConfig config, {
    VoidCallback? onCompassTap,
  }) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: _mapSize,
          child: Stack(
            fit: StackFit.expand,
            children: [
              OrnamentsOverlay(
                config: config,
                camera: camera,
                attributions: const ['© Example'],
                onCompassTap: onCompassTap,
              ),
            ],
          ),
        ),
      ),
    ),
  );

  bool compassIgnoresTaps(WidgetTester tester) => tester
      .widget<IgnorePointer>(
        find
            .ancestor(
              of: find.byType(FadeTransition),
              matching: find.byType(IgnorePointer),
            )
            .first,
      )
      .ignoring;

  double compassOpacity(WidgetTester tester) =>
      tester.widget<FadeTransition>(find.byType(FadeTransition)).opacity.value;

  group('positioning', () {
    testWidgets('maplibre_gl defaults pin like the Android SDK', (
      tester,
    ) async {
      camera.value = const OrnamentCamera(bearing: 30, zoom: 10);
      await pumpOverlay(tester, OrnamentConfig(_defaultOptions()));

      expect(
        tester.getTopRight(find.byType(CompassOrnament)),
        const Offset(396, 4),
      );
      expect(
        tester.getBottomRight(find.byType(AttributionOrnament)),
        const Offset(396, 296),
      );
      expect(find.byType(LogoOrnament), findsNothing);
      expect(find.byType(ScaleBarOrnament), findsNothing);
    });

    testWidgets('logo and attribution share the bottom left corner', (
      tester,
    ) async {
      await pumpOverlay(tester, OrnamentConfig());

      expect(
        tester.getBottomLeft(find.byType(LogoOrnament)),
        const Offset(4, 296),
      );
      expect(tester.getSize(find.byType(LogoOrnament)), LogoOrnament.size);
      expect(
        tester.getBottomLeft(find.byType(AttributionOrnament)),
        const Offset(92, 296),
      );
    });

    testWidgets('options move ornaments with their margins', (tester) async {
      final config = OrnamentConfig(_defaultOptions());
      camera.value = const OrnamentCamera(bearing: 30, zoom: 10);
      await pumpOverlay(tester, config);

      config.applyOptions({
        'compassViewPosition': CompassViewPosition.bottomLeft.index,
        'compassViewMargins': [10, 20],
        'logoEnabled': true,
        'logoViewPosition': LogoViewPosition.topRight.index,
      });
      await tester.pump();

      expect(
        tester.getBottomLeft(find.byType(CompassOrnament)),
        const Offset(10, 280),
      );
      expect(
        tester.getTopRight(find.byType(LogoOrnament)),
        const Offset(396, 4),
      );
    });

    testWidgets('the scale bar sits above a logo in its corner', (
      tester,
    ) async {
      await pumpOverlay(
        tester,
        OrnamentConfig({'scaleControlEnabled': true, 'logoEnabled': true}),
      );

      final logoTop = tester.getTopLeft(find.byType(LogoOrnament)).dy;
      final scaleBar = tester.getRect(find.byType(ScaleBarOrnament));
      expect(scaleBar.left, 4);
      expect(scaleBar.bottom, lessThan(logoTop));
    });

    testWidgets('disabled ornaments are not built', (tester) async {
      await pumpOverlay(
        tester,
        OrnamentConfig({
          'compassEnabled': false,
          'logoEnabled': false,
          'attributionEnabled': false,
        }),
      );
      expect(find.byType(CompassOrnament), findsNothing);
      expect(find.byType(LogoOrnament), findsNothing);
      expect(find.byType(AttributionOrnament), findsNothing);
    });
  });

  group('compass', () {
    testWidgets('is hidden facing north', (tester) async {
      await pumpOverlay(tester, OrnamentConfig());
      expect(compassOpacity(tester), 0);
      expect(compassIgnoresTaps(tester), isTrue);
    });

    testWidgets('shows when rotated and reports taps', (tester) async {
      var taps = 0;
      await pumpOverlay(tester, OrnamentConfig(), onCompassTap: () => taps++);

      camera.value = const OrnamentCamera(bearing: 45, zoom: 10);
      await tester.pump();
      expect(compassOpacity(tester), 1);
      expect(compassIgnoresTaps(tester), isFalse);

      await tester.tap(find.byType(CompassOrnament));
      expect(taps, 1);
    });

    testWidgets('fades out after returning north', (tester) async {
      camera.value = const OrnamentCamera(bearing: 90, zoom: 10);
      await pumpOverlay(tester, OrnamentConfig());
      expect(compassOpacity(tester), 1);

      // Within the 1 degree tolerance counts as north.
      camera.value = const OrnamentCamera(bearing: 359.5, zoom: 10);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(compassOpacity(tester), 1);

      await tester.pump(CompassOrnament.hideDelay);
      await tester.pumpAndSettle();
      expect(compassOpacity(tester), 0);
      expect(compassIgnoresTaps(tester), isTrue);
    });

    test('north tolerance matches the Android SDK', () {
      expect(CompassOrnament.isFacingNorth(0), isTrue);
      expect(CompassOrnament.isFacingNorth(1), isTrue);
      expect(CompassOrnament.isFacingNorth(359), isTrue);
      expect(CompassOrnament.isFacingNorth(-0.5), isTrue);
      expect(CompassOrnament.isFacingNorth(1.5), isFalse);
      expect(CompassOrnament.isFacingNorth(180), isFalse);
    });
  });
}
