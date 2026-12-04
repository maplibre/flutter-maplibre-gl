import 'package:flutter/services.dart';

/// The errors of the style calls, with the codes, messages and details the
/// Android backend answers (see `StyleChecks.java` and
/// `MapLibreMapController.java` in maplibre_gl).
abstract final class StyleErrors {
  static const styleNotReadyCode = 'STYLE_NOT_READY';
  static const layerNotFoundCode = 'LAYER_NOT_FOUND_ERROR';
  static const sourceNotFoundCode = 'SOURCE_NOT_FOUND';
  static const layerExistsCode = 'LAYER_ALREADY_EXISTS';
  static const sourceExistsCode = 'SOURCE_ALREADY_EXISTS';
  static const invalidArgumentCode = 'INVALID_ARGUMENT';
  static const invalidExpressionCode = 'INVALID_EXPRESSION';
  static const invalidLayerTypeCode = 'INVALID_LAYER_TYPE';
  static const unsupportedLayerTypeCode = 'UNSUPPORTED_LAYER_TYPE';
  static const unsupportedSourceTypeCode = 'UNSUPPORTED_SOURCE_TYPE';
  static const sourceLayerRequiredCode = 'SOURCE_LAYER_REQUIRED';
  static const invalidImageCode = 'INVALID_IMAGE';
  static const mapDisposedCode = 'MAP_DISPOSED';

  /// The message of a coordinate that is NaN or infinite.
  static const nonFiniteCoordinates =
      'Latitude and longitude must be finite numbers.';

  static PlatformException styleNotReady() => PlatformException(
    code: styleNotReadyCode,
    message:
        'Style is null or not fully loaded. Has onStyleLoaded() already been '
        'invoked?',
  );

  static PlatformException mapDisposed() => PlatformException(
    code: mapDisposedCode,
    message: 'The map was disposed before the call reached it.',
  );

  static PlatformException layerNotFound(String layerId) => PlatformException(
    code: layerNotFoundCode,
    message: 'Layer not found',
    details: 'Layer with id $layerId not found.',
  );

  static PlatformException sourceNotFound(String sourceId) => PlatformException(
    code: sourceNotFoundCode,
    message: "Source '$sourceId' does not exist in the current style.",
  );

  static PlatformException imageSourceNotFound(String sourceId) =>
      PlatformException(
        code: sourceNotFoundCode,
        message: 'Image source $sourceId not found.',
      );

  static PlatformException layerExists(String layerId) => PlatformException(
    code: layerExistsCode,
    message: 'Layer already exists',
    details: 'Layer with id $layerId already exists.',
  );

  static PlatformException sourceExists(String sourceId) => PlatformException(
    code: sourceExistsCode,
    message: 'Source already exists',
    details: 'Source with id $sourceId already exists.',
  );

  static PlatformException invalidArgument(String message) =>
      PlatformException(code: invalidArgumentCode, message: message);

  static PlatformException invalidFilter(String reason) => PlatformException(
    code: invalidExpressionCode,
    message: 'Invalid filter: $reason',
    details: reason,
  );

  static PlatformException notFilterable(String layerId) => PlatformException(
    code: invalidLayerTypeCode,
    message: 'Invalid layer type',
    details: "Layer '$layerId' does not support filtering.",
  );

  static PlatformException unsupportedLayerType() => PlatformException(
    code: unsupportedLayerTypeCode,
    message: 'Layer type not supported',
  );

  static PlatformException unsupportedSourceType(String message) =>
      PlatformException(code: unsupportedSourceTypeCode, message: message);

  /// A call that only applies to GeoJSON sources, named [methodName] as the
  /// Android backend names it.
  static PlatformException notGeoJsonSource(
    String sourceId,
    String methodName,
  ) => unsupportedSourceType(
    "Source '$sourceId' is not a GeoJSON source. $methodName only applies to "
    'GeoJSON sources.',
  );

  /// A layer of [layerType] that cannot draw the source [sourceId].
  static PlatformException incompatibleSource(
    String layerId,
    String layerType,
    String sourceId,
    String sourceType,
  ) => unsupportedSourceType(
    "Layer '$layerId' of type '$layerType' cannot use source '$sourceId' of "
    "type '$sourceType'.",
  );

  static PlatformException sourceLayerRequired(
    String layerId,
    String sourceId,
  ) => PlatformException(
    code: sourceLayerRequiredCode,
    message:
        "Source '$sourceId' is a vector source, so layer '$layerId' requires "
        "a 'sourceLayer'.",
  );

  /// Source properties no source of [type] can be built from.
  static PlatformException unbuildableSource(String sourceId, String type) =>
      invalidArgument(
        "Source '$sourceId' cannot be built from its properties as a '$type' "
        'source.',
      );

  static PlatformException invalidImage() => PlatformException(
    code: invalidImageCode,
    message: 'Failed to decode image bytes.',
  );

  /// A layer property value MapLibre rejects, for [reason]. An expression
  /// value is INVALID_EXPRESSION, any other INVALID_ARGUMENT.
  static PlatformException invalidProperty(
    String layerId,
    String property,
    Object? value,
    String reason,
  ) {
    final expression = isExpression(value);
    return PlatformException(
      code: expression ? invalidExpressionCode : invalidArgumentCode,
      message:
          '${expression ? 'Invalid expression' : 'Invalid value'} for '
          "property '$property' of layer '$layerId': $reason",
      details: reason,
    );
  }

  /// A layer the style does not take, for [reason]: the message iOS answers.
  static PlatformException unaddableLayer(String layerId, String reason) =>
      invalidArgument("Layer '$layerId' cannot be added: $reason");

  /// Whether [value], a layer property value, is an expression: an array that
  /// starts with a string.
  static bool isExpression(Object? value) =>
      value is List && value.isNotEmpty && value.first is String;
}
