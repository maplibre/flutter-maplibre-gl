import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'attribution_ornament.dart';
import 'compass_ornament.dart';
import 'logo_ornament.dart';
import 'ornament_camera.dart';
import 'ornament_config.dart';
import 'scale_bar_ornament.dart';

/// Every enabled ornament of [config], pinned to its corner.
///
/// Fills the map: put it above the map texture in a `StackFit.expand` stack.
/// It rebuilds when [config] changes; camera updates only rebuild the compass
/// and the scale bar, and only when what they show changes.
class OrnamentsOverlay extends StatelessWidget {
  const OrnamentsOverlay({
    super.key,
    required this.config,
    required this.camera,
    this.attributions = const [],
    this.onCompassTap,
    this.onAttributionLinkTap,
    this.attributionCollapse,
  });

  /// Share of the map width the expanded attribution text may take.
  static const attributionWidthFraction = 0.6;

  /// Gap between the logo and a scale bar stacked above it.
  static const _stackGap = 4.0;

  final OrnamentConfig config;

  /// The camera the map currently shows.
  final ValueListenable<OrnamentCamera> camera;

  /// Attribution HTML strings of the map sources.
  final List<String> attributions;

  /// Called when the compass is tapped, to reset the bearing.
  final VoidCallback? onCompassTap;

  /// Called with the URL of a tapped attribution link.
  final ValueChanged<String>? onAttributionLinkTap;

  /// Collapses the expanded attributions when it notifies. Defaults to
  /// [camera], so the attributions collapse on the first camera change.
  final Listenable? attributionCollapse;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => ListenableBuilder(
        listenable: config,
        builder: (context, _) => _build(constraints),
      ),
    );
  }

  Widget _build(BoxConstraints constraints) {
    var scaleBar = config.scaleBar;
    // GL JS stacks controls that share a corner; lift the scale bar over the
    // logo rather than drawing them on top of each other.
    if (config.logoEnabled && scaleBar.position == config.logo.position) {
      final lift =
          config.logo.verticalMargin + LogoOrnament.size.height + _stackGap;
      scaleBar = OrnamentPlacement(
        scaleBar.position,
        scaleBar.margins + EdgeInsets.only(top: lift, bottom: lift),
      );
    }
    final mapWidth = constraints.hasBoundedWidth ? constraints.maxWidth : 400.0;

    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        if (config.logoEnabled)
          _Pinned(placement: config.logo, child: const LogoOrnament()),
        if (config.scaleBarEnabled)
          _Pinned(
            placement: scaleBar,
            child: ScaleBarOrnament(camera: camera, unit: config.scaleBarUnit),
          ),
        if (config.attributionEnabled)
          _Pinned(
            placement: config.attribution,
            child: AttributionOrnament(
              attributions: attributions,
              onLinkTap: onAttributionLinkTap,
              collapse: attributionCollapse ?? camera,
              iconAtStart: config.attribution.position.isLeft,
              buttonColor: config.attributionButtonColor,
              maxTextWidth: mapWidth * attributionWidthFraction,
            ),
          ),
        if (config.compassEnabled)
          _Pinned(
            placement: config.compass,
            child: CompassOrnament(camera: camera, onTap: onCompassTap),
          ),
      ],
    );
  }
}

/// Positions [child] in the corner of [placement], at its margins.
class _Pinned extends StatelessWidget {
  const _Pinned({required this.placement, required this.child});

  final OrnamentPlacement placement;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final position = placement.position;
    final x = placement.horizontalMargin;
    final y = placement.verticalMargin;
    return Positioned(
      left: position.isLeft ? x : null,
      right: position.isLeft ? null : x,
      top: position.isTop ? y : null,
      bottom: position.isTop ? null : y,
      child: child,
    );
  }
}
