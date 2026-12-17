import 'package:flutter/widgets.dart';

/// One filled path of a [VectorIcon].
@immutable
class VectorIconPath {
  const VectorIconPath(this.data, this.color, {this.evenOdd = false});

  /// SVG path data, as in an Android vector drawable `pathData`.
  final String data;
  final Color color;
  final bool evenOdd;
}

/// A small vector drawable: filled SVG paths in a fixed viewport, painted
/// scaled to the widget size. Used to draw the native SDK icons without
/// bundling image assets.
@immutable
class VectorIcon {
  const VectorIcon({
    required this.viewport,
    required this.paths,
  });

  /// Coordinate space of the path data.
  final Size viewport;
  final List<VectorIconPath> paths;
}

/// Paints a [VectorIcon], optionally replacing every path color with [tint].
class VectorIconPainter extends CustomPainter {
  VectorIconPainter(this.icon, {this.tint});

  final VectorIcon icon;
  final Color? tint;

  static final Expando<List<Path>> _parsed = Expando();

  List<Path> get _paths => _parsed[icon] ??= [
    for (final path in icon.paths)
      parseSvgPathData(path.data)
        ..fillType = path.evenOdd ? PathFillType.evenOdd : PathFillType.nonZero,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paths = _paths;
    canvas
      ..save()
      ..scale(
        size.width / icon.viewport.width,
        size.height / icon.viewport.height,
      );
    for (var i = 0; i < paths.length; i++) {
      final color = tint ?? icon.paths[i].color;
      canvas.drawPath(
        paths[i],
        Paint()
          ..color = color
          ..isAntiAlias = true,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant VectorIconPainter oldDelegate) =>
      icon != oldDelegate.icon || tint != oldDelegate.tint;
}

/// Parses SVG path data (the `d` attribute, or an Android `pathData`) into a
/// [Path]. Supports every SVG command, absolute and relative.
///
/// Throws a [FormatException] on malformed data.
Path parseSvgPathData(String data) => _SvgPathParser(data).parse();

class _SvgPathParser {
  _SvgPathParser(this._data);

  final String _data;
  int _index = 0;

  final Path _path = Path();
  double _x = 0;
  double _y = 0;
  double _startX = 0;
  double _startY = 0;

  /// Last control point of a cubic (for S) or quadratic (for T) segment.
  double? _cubicX;
  double? _cubicY;
  double? _quadX;
  double? _quadY;

  Path parse() {
    String? command;
    while (true) {
      _skipSeparators();
      if (_index >= _data.length) break;
      final char = _data[_index];
      if (_isCommand(char)) {
        command = char;
        _index++;
      } else if (command == null) {
        throw FormatException('Path data must start with a command', _data);
      } else if (command == 'M') {
        // Coordinates after a moveto are implicit linetos.
        command = 'L';
      } else if (command == 'm') {
        command = 'l';
      } else if (command == 'Z' || command == 'z') {
        throw FormatException('Unexpected number after closepath', _data);
      }
      _segment(command);
    }
    return _path;
  }

  static bool _isCommand(String char) => 'MmLlHhVvCcSsQqTtAaZz'.contains(char);

  void _segment(String command) {
    final relative = command == command.toLowerCase();
    final dx = relative ? _x : 0.0;
    final dy = relative ? _y : 0.0;
    double? cubicX;
    double? cubicY;
    double? quadX;
    double? quadY;
    switch (command.toUpperCase()) {
      case 'M':
        _x = _number() + dx;
        _y = _number() + dy;
        _startX = _x;
        _startY = _y;
        _path.moveTo(_x, _y);
      case 'L':
        _x = _number() + dx;
        _y = _number() + dy;
        _path.lineTo(_x, _y);
      case 'H':
        _x = _number() + dx;
        _path.lineTo(_x, _y);
      case 'V':
        _y = _number() + dy;
        _path.lineTo(_x, _y);
      case 'C':
        final x1 = _number() + dx;
        final y1 = _number() + dy;
        cubicX = _number() + dx;
        cubicY = _number() + dy;
        _x = _number() + dx;
        _y = _number() + dy;
        _path.cubicTo(x1, y1, cubicX, cubicY, _x, _y);
      case 'S':
        final x1 = _cubicX == null ? _x : 2 * _x - _cubicX!;
        final y1 = _cubicY == null ? _y : 2 * _y - _cubicY!;
        cubicX = _number() + dx;
        cubicY = _number() + dy;
        _x = _number() + dx;
        _y = _number() + dy;
        _path.cubicTo(x1, y1, cubicX, cubicY, _x, _y);
      case 'Q':
        quadX = _number() + dx;
        quadY = _number() + dy;
        _x = _number() + dx;
        _y = _number() + dy;
        _path.quadraticBezierTo(quadX, quadY, _x, _y);
      case 'T':
        quadX = _quadX == null ? _x : 2 * _x - _quadX!;
        quadY = _quadY == null ? _y : 2 * _y - _quadY!;
        _x = _number() + dx;
        _y = _number() + dy;
        _path.quadraticBezierTo(quadX, quadY, _x, _y);
      case 'A':
        final rx = _number().abs();
        final ry = _number().abs();
        final rotation = _number();
        final largeArc = _flag();
        final sweep = _flag();
        _x = _number() + dx;
        _y = _number() + dy;
        _path.arcToPoint(
          Offset(_x, _y),
          radius: Radius.elliptical(rx, ry),
          rotation: rotation,
          largeArc: largeArc,
          // SVG sweep 1 is the positive-angle direction, which is clockwise
          // on a y-down canvas.
          clockwise: sweep,
        );
      case 'Z':
        _path.close();
        _x = _startX;
        _y = _startY;
    }
    _cubicX = cubicX;
    _cubicY = cubicY;
    _quadX = quadX;
    _quadY = quadY;
  }

  void _skipSeparators() {
    while (_index < _data.length) {
      final unit = _data.codeUnitAt(_index);
      // Space, tab, line feed, carriage return, comma.
      if (unit == 0x20 ||
          unit == 0x09 ||
          unit == 0x0A ||
          unit == 0x0D ||
          unit == 0x2C) {
        _index++;
      } else {
        break;
      }
    }
  }

  bool _flag() {
    _skipSeparators();
    if (_index < _data.length) {
      final char = _data[_index];
      if (char == '0' || char == '1') {
        _index++;
        return char == '1';
      }
    }
    throw FormatException('Expected an arc flag', _data, _index);
  }

  static bool _isDigit(int unit) => unit >= 0x30 && unit <= 0x39;

  double _number() {
    _skipSeparators();
    final start = _index;
    var i = _index;
    final length = _data.length;
    if (i < length && (_data[i] == '-' || _data[i] == '+')) i++;
    var digits = false;
    while (i < length && _isDigit(_data.codeUnitAt(i))) {
      i++;
      digits = true;
    }
    // A second dot starts the next number: "0.5.5" is 0.5 then .5.
    if (i < length && _data[i] == '.') {
      i++;
      while (i < length && _isDigit(_data.codeUnitAt(i))) {
        i++;
        digits = true;
      }
    }
    if (!digits) {
      throw FormatException('Expected a number', _data, start);
    }
    if (i < length && (_data[i] == 'e' || _data[i] == 'E')) {
      var j = i + 1;
      if (j < length && (_data[j] == '-' || _data[j] == '+')) j++;
      if (j < length && _isDigit(_data.codeUnitAt(j))) {
        while (j < length && _isDigit(_data.codeUnitAt(j))) {
          j++;
        }
        i = j;
      }
    }
    _index = i;
    return double.parse(_data.substring(start, i));
  }
}
