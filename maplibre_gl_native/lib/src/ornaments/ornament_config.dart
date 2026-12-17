import 'package:flutter/widgets.dart';

/// Map corner an ornament is pinned to.
///
/// The order matches the maplibre_gl position enums
/// (`CompassViewPosition`, `LogoViewPosition`, `AttributionButtonPosition`,
/// `ScaleControlPosition`), whose index is the option value.
enum OrnamentPosition {
  topLeft,
  topRight,
  bottomLeft,
  bottomRight;

  /// Reads a maplibre_gl position option value. Returns null when [value] is
  /// not a valid index.
  static OrnamentPosition? fromOption(Object? value) =>
      value is int && value >= 0 && value < values.length
      ? values[value]
      : null;

  bool get isLeft => this == topLeft || this == bottomLeft;
  bool get isTop => this == topLeft || this == topRight;
}

/// Unit of the scale bar, in the order of maplibre_gl `ScaleControlUnit`.
enum ScaleBarUnit {
  metric,
  imperial,
  nautical;

  /// Reads a maplibre_gl `scaleControlUnit` option value. Returns null when
  /// [value] is not a valid index.
  static ScaleBarUnit? fromOption(Object? value) =>
      value is int && value >= 0 && value < values.length
      ? values[value]
      : null;
}

/// Where one ornament sits: its corner, and its margins from the map edges.
///
/// Margins are kept for all four sides, like the Android SDK does: only the
/// two sides facing [position] are used, and moving the ornament to another
/// corner keeps all four. That is why the attribution, whose default left
/// margin clears the logo, lands next to the logo when moved to a left
/// corner.
@immutable
class OrnamentPlacement {
  const OrnamentPlacement(this.position, this.margins);

  final OrnamentPosition position;

  /// Distances from the map edges, in logical pixels.
  final EdgeInsets margins;

  /// Distance from the vertical map edge [position] faces.
  double get horizontalMargin => position.isLeft ? margins.left : margins.right;

  /// Distance from the horizontal map edge [position] faces.
  double get verticalMargin => position.isTop ? margins.top : margins.bottom;

  OrnamentPlacement withPosition(OrnamentPosition position) =>
      OrnamentPlacement(position, margins);

  /// Applies a maplibre_gl `*Margins` option ([x], [y]) the way the Android
  /// SDK does: x goes to the side of the corner, y to its top or bottom, and
  /// the other two sides become zero.
  OrnamentPlacement withCornerMargins(double x, double y) => OrnamentPlacement(
    position,
    EdgeInsets.fromLTRB(
      position.isLeft ? x : 0,
      position.isTop ? y : 0,
      position.isLeft ? 0 : x,
      position.isTop ? 0 : y,
    ),
  );

  @override
  bool operator ==(Object other) =>
      other is OrnamentPlacement &&
      other.position == position &&
      other.margins == margins;

  @override
  int get hashCode => Object.hash(position, margins);

  @override
  String toString() => 'OrnamentPlacement($position, $margins)';
}

/// Ornament (compass, logo, attribution, scale bar) configuration, read from
/// the maplibre_gl map options.
///
/// Defaults are the Android SDK ones, used for any option the map has not
/// set. A [ChangeNotifier] so the overlay rebuilds when an option changes;
/// [applyOptions] notifies only when something actually changed.
class OrnamentConfig extends ChangeNotifier {
  /// Creates a config with the Android SDK defaults, then applies [options]
  /// (a maplibre_gl `MapLibreMapOptions.toMap()` map) when given.
  OrnamentConfig([Map<String, dynamic>? options]) {
    if (options != null) _apply(options);
  }

  /// Size of the Android SDK margin unit, in logical pixels.
  static const _fourDp = 4.0;

  bool get compassEnabled => _compassEnabled;
  bool _compassEnabled = true;

  OrnamentPlacement get compass => _compass;
  OrnamentPlacement _compass = const OrnamentPlacement(
    OrnamentPosition.topRight,
    EdgeInsets.all(_fourDp),
  );

  bool get logoEnabled => _logoEnabled;
  bool _logoEnabled = true;

  OrnamentPlacement get logo => _logo;
  OrnamentPlacement _logo = const OrnamentPlacement(
    OrnamentPosition.bottomLeft,
    EdgeInsets.all(_fourDp),
  );

  bool get attributionEnabled => _attributionEnabled;
  bool _attributionEnabled = true;

  /// The 92 logical pixel left margin clears the 88 pixel wide logo.
  OrnamentPlacement get attribution => _attribution;
  OrnamentPlacement _attribution = const OrnamentPlacement(
    OrnamentPosition.bottomLeft,
    EdgeInsets.fromLTRB(92, _fourDp, _fourDp, _fourDp),
  );

  /// Tint of the attribution info button; null keeps the default color.
  Color? get attributionButtonColor => _attributionButtonColor;
  Color? _attributionButtonColor;

  /// The Android SDK has no scale bar: these follow the maplibre_gl option
  /// defaults (off, bottom left, metric).
  bool get scaleBarEnabled => _scaleBarEnabled;
  bool _scaleBarEnabled = false;

  OrnamentPlacement get scaleBar => _scaleBar;
  OrnamentPlacement _scaleBar = const OrnamentPlacement(
    OrnamentPosition.bottomLeft,
    EdgeInsets.all(_fourDp),
  );

  ScaleBarUnit get scaleBarUnit => _scaleBarUnit;
  ScaleBarUnit _scaleBarUnit = ScaleBarUnit.metric;

  /// Applies the ornament keys of a maplibre_gl options map, full or partial
  /// (an `updateMapOptions` diff). Unknown keys and invalid values are
  /// ignored.
  void applyOptions(Map<String, dynamic> options) {
    if (_apply(options)) notifyListeners();
  }

  /// Returns whether anything changed.
  bool _apply(Map<String, dynamic> options) {
    var changed = false;

    bool flag(String key, bool current) {
      final value = options[key];
      if (value is! bool || value == current) return current;
      changed = true;
      return value;
    }

    // Position first, then margins: the margins are laid out for the corner,
    // as in the maplibre_gl Android options converter.
    OrnamentPlacement placement(
      String positionKey,
      String marginsKey,
      OrnamentPlacement current,
    ) {
      var next = current;
      final position = OrnamentPosition.fromOption(options[positionKey]);
      if (position != null) next = next.withPosition(position);
      final margins = options[marginsKey];
      if (margins is List &&
          margins.length >= 2 &&
          margins[0] is num &&
          margins[1] is num) {
        next = next.withCornerMargins(
          (margins[0] as num).toDouble(),
          (margins[1] as num).toDouble(),
        );
      }
      if (next == current) return current;
      changed = true;
      return next;
    }

    _compassEnabled = flag('compassEnabled', _compassEnabled);
    _compass = placement('compassViewPosition', 'compassViewMargins', _compass);

    _logoEnabled = flag('logoEnabled', _logoEnabled);
    _logo = placement('logoViewPosition', 'logoViewMargins', _logo);

    _attributionEnabled = flag('attributionEnabled', _attributionEnabled);
    _attribution = placement(
      'attributionButtonPosition',
      'attributionButtonMargins',
      _attribution,
    );
    final color = options['attributionButtonColor'];
    if (color is int && color != _attributionButtonColor?.toARGB32()) {
      _attributionButtonColor = Color(color);
      changed = true;
    }

    _scaleBarEnabled = flag('scaleControlEnabled', _scaleBarEnabled);
    final scalePosition = OrnamentPosition.fromOption(
      options['scaleControlPosition'],
    );
    if (scalePosition != null && scalePosition != _scaleBar.position) {
      _scaleBar = _scaleBar.withPosition(scalePosition);
      changed = true;
    }
    final unit = ScaleBarUnit.fromOption(options['scaleControlUnit']);
    if (unit != null && unit != _scaleBarUnit) {
      _scaleBarUnit = unit;
      changed = true;
    }

    return changed;
  }
}
