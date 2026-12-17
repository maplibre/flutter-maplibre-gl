import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'vector_icon.dart';

/// One run of an attribution string: plain text, or a link when [href] is set.
@immutable
class AttributionRun {
  const AttributionRun(this.text, {this.href});

  final String text;
  final String? href;

  bool get isLink => href != null;
}

final _anchorPattern = RegExp(
  '<a[^>]*href="([^"]*)"[^>]*>(.*?)</a>',
  caseSensitive: false,
  dotAll: true,
);
final _tagPattern = RegExp('<[^>]*>');
final _numericEntityPattern = RegExp('&#(x?)([0-9a-fA-F]+);');
final _namedEntityPattern = RegExp('&([a-zA-Z]+);');

/// The named entities that occur in attribution strings.
const _namedEntities = {
  'copy': '©',
  'nbsp': ' ',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'amp': '&',
};

/// Decodes the HTML entities of attribution strings.
///
/// Each pass runs once and never rescans its own output, so "&amp;copy;"
/// decodes to the literal "&copy;" and not to "©", as in HTML. Unknown or
/// invalid entities stay as written, so a new one shows up literal instead of
/// disappearing.
String decodeHtmlEntities(String text) {
  return text
      .replaceAllMapped(_numericEntityPattern, (match) {
        final code = int.tryParse(
          match.group(2)!,
          radix: match.group(1)!.isEmpty ? 10 : 16,
        );
        final valid = code != null && code > 0 && code <= 0x10FFFF;
        return valid ? String.fromCharCode(code) : match.group(0)!;
      })
      .replaceAllMapped(_namedEntityPattern, (match) {
        return _namedEntities[match.group(1)!.toLowerCase()] ?? match.group(0)!;
      });
}

/// The MapLibre credit, added when no source already mentions MapLibre.
const _maplibreCredit = '<a href="https://maplibre.org/">MapLibre</a>';

/// The attribution fragments to show for [sourceAttributions]: the MapLibre
/// credit first when no source claims it, then the sources, without
/// duplicates or blanks.
List<String> attributionFragments(List<String> sourceAttributions) {
  final distinct = <String>{
    for (final attribution in sourceAttributions)
      if (attribution.trim().isNotEmpty) attribution,
  };
  final hasMapLibre = distinct.any(
    (attribution) => attribution.toLowerCase().contains('maplibre'),
  );
  return [if (!hasMapLibre) _maplibreCredit, ...distinct];
}

/// Flattens one attribution HTML fragment into text and link runs.
///
/// Attribution strings come from the style sources and use a tiny subset of
/// HTML: anchors, the odd `<span>`, and entities like `&copy;`. Anything that
/// is not an anchor is reduced to its decoded text.
List<AttributionRun> parseAttributionHtml(String html) {
  final runs = <AttributionRun>[];
  var cursor = 0;

  void addText(String raw) {
    final text = decodeHtmlEntities(raw.replaceAll(_tagPattern, ''));
    if (text.trim().isNotEmpty) runs.add(AttributionRun(text));
  }

  for (final match in _anchorPattern.allMatches(html)) {
    if (match.start > cursor) addText(html.substring(cursor, match.start));
    final label = decodeHtmlEntities(
      match.group(2)!.replaceAll(_tagPattern, ''),
    ).trim();
    if (label.isNotEmpty) {
      runs.add(
        AttributionRun(label, href: decodeHtmlEntities(match.group(1)!)),
      );
    }
    cursor = match.end;
  }
  if (cursor < html.length) addText(html.substring(cursor));
  return runs;
}

/// Attribution ornament: an info button that expands into the attributions
/// of the map sources, with tappable links.
///
/// Starts expanded and collapses on the first [collapse] notification (for
/// example the first camera move); the button toggles it.
class AttributionOrnament extends StatefulWidget {
  const AttributionOrnament({
    super.key,
    required this.attributions,
    this.onLinkTap,
    this.collapse,
    this.iconAtStart = false,
    this.buttonColor,
    this.maxTextWidth = 240,
  });

  /// Attribution HTML strings of the map sources.
  final List<String> attributions;

  /// Called with the URL of a tapped link. Links are not tappable when null.
  final ValueChanged<String>? onLinkTap;

  /// Collapses the expanded attributions when it notifies.
  final Listenable? collapse;

  /// Whether the button sits at the start (left corners) or at the end (right
  /// corners) of the expanded text.
  final bool iconAtStart;

  /// Tint of the info button; null keeps the Android SDK color.
  final Color? buttonColor;

  /// Widest the expanded text may grow before wrapping, in logical pixels.
  final double maxTextWidth;

  /// Default info button color, from the Android SDK icon.
  static const defaultButtonColor = Color(0xFF1E8CAB);

  /// Info button icon size, as in the Android SDK.
  static const iconSize = 21.0;

  @override
  State<AttributionOrnament> createState() => _AttributionOrnamentState();
}

class _AttributionOrnamentState extends State<AttributionOrnament> {
  static const _textStyle = TextStyle(
    color: Color(0xDD37474F),
    fontSize: 11,
    height: 1.3,
  );
  static const _linkStyle = TextStyle(
    color: Color(0xFF1E6BB0),
    decoration: TextDecoration.underline,
    decorationColor: Color(0x661E6BB0),
  );

  bool _expanded = true;
  List<InlineSpan> _spans = const [];
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    widget.collapse?.addListener(_collapse);
    _buildSpans();
  }

  @override
  void didUpdateWidget(AttributionOrnament oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collapse != widget.collapse) {
      oldWidget.collapse?.removeListener(_collapse);
      widget.collapse?.addListener(_collapse);
    }
    if (!listEquals(oldWidget.attributions, widget.attributions) ||
        (oldWidget.onLinkTap == null) != (widget.onLinkTap == null)) {
      _buildSpans();
    }
  }

  @override
  void dispose() {
    widget.collapse?.removeListener(_collapse);
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  void _collapse() {
    if (_expanded && mounted) setState(() => _expanded = false);
  }

  /// Builds the text spans once per attribution list, with one tap
  /// recognizer per link; the previous recognizers are disposed first.
  void _buildSpans() {
    _disposeRecognizers();
    final spans = <InlineSpan>[];
    final fragments = attributionFragments(widget.attributions);
    for (var i = 0; i < fragments.length; i++) {
      if (i > 0) spans.add(const TextSpan(text: '  '));
      for (final run in parseAttributionHtml(fragments[i])) {
        final href = run.href;
        if (href == null) {
          spans.add(TextSpan(text: run.text));
          continue;
        }
        TapGestureRecognizer? recognizer;
        if (widget.onLinkTap != null) {
          // Reads the callback at tap time, so a new callback needs no
          // rebuild of the spans.
          recognizer = TapGestureRecognizer()
            ..onTap = () => widget.onLinkTap?.call(href);
          _recognizers.add(recognizer);
        }
        spans.add(
          TextSpan(text: run.text, style: _linkStyle, recognizer: recognizer),
        );
      }
    }
    _spans = spans;
  }

  @override
  Widget build(BuildContext context) {
    final button = Semantics(
      button: true,
      label: 'Attribution',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _expanded = !_expanded),
        child: Padding(
          padding: const EdgeInsets.all(3.5),
          child: CustomPaint(
            size: const Size.square(AttributionOrnament.iconSize),
            painter: VectorIconPainter(
              _infoIcon,
              tint:
                  widget.buttonColor ?? AttributionOrnament.defaultButtonColor,
            ),
          ),
        ),
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: const Color(0xE6FFFFFF),
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        // Corner driven, not reading order driven.
        textDirection: TextDirection.ltr,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.iconAtStart) button,
          if (_expanded)
            Padding(
              padding: EdgeInsets.only(
                left: widget.iconAtStart ? 2 : 10,
                right: widget.iconAtStart ? 10 : 2,
                top: 5,
                bottom: 5,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxTextWidth),
                child: Text.rich(
                  TextSpan(style: _textStyle, children: _spans),
                ),
              ),
            ),
          if (!widget.iconAtStart) button,
        ],
      ),
    );
  }
}

/// The Android SDK attribution icon `maplibre_info_icon_default`.
const _infoIcon = VectorIcon(
  viewport: Size(24, 24),
  paths: [
    VectorIconPath(
      'M11,17h2v-6h-2v6zm1,-15C6.48,2 2,6.48 2,12s4.48,10 10,10 10,-4.48 '
      '10,-10S17.52,2 12,2zm0,18c-4.41,0 -8,-3.59 -8,-8s3.59,-8 8,-8 8,3.59 '
      '8,8 -3.59,8 -8,8zM11,9h2V7h-2v2z',
      AttributionOrnament.defaultButtonColor,
    ),
  ],
);
