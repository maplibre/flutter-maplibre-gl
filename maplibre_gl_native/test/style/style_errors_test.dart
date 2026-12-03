import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/style/style_errors.dart';

void main() {
  test('the not-found and exists errors carry the Android details', () {
    final layer = StyleErrors.layerNotFound('l');
    expect(layer.code, 'LAYER_NOT_FOUND_ERROR');
    expect(layer.message, 'Layer not found');
    expect(layer.details, 'Layer with id l not found.');

    final source = StyleErrors.sourceNotFound('s');
    expect(source.code, 'SOURCE_NOT_FOUND');
    expect(source.message, "Source 's' does not exist in the current style.");

    final exists = StyleErrors.sourceExists('s');
    expect(exists.code, 'SOURCE_ALREADY_EXISTS');
    expect(exists.details, 'Source with id s already exists.');

    expect(StyleErrors.styleNotReady().code, 'STYLE_NOT_READY');
  });

  test('a rejected expression is INVALID_EXPRESSION, a value not', () {
    final expression = StyleErrors.invalidProperty(
      'l',
      'line-width',
      ['get', 'w'],
      'bad',
    );
    expect(expression.code, 'INVALID_EXPRESSION');
    expect(
      expression.message,
      "Invalid expression for property 'line-width' of layer 'l': bad",
    );
    expect(expression.details, 'bad');

    final value = StyleErrors.invalidProperty('l', 'line-width', 'x', 'bad');
    expect(value.code, 'INVALID_ARGUMENT');
    expect(
      value.message,
      "Invalid value for property 'line-width' of layer 'l': bad",
    );
  });

  test('the source type errors name the call and the types', () {
    expect(
      StyleErrors.notGeoJsonSource('s', 'setGeoJsonSource').message,
      "Source 's' is not a GeoJSON source. setGeoJsonSource only applies to "
      'GeoJSON sources.',
    );
    expect(
      StyleErrors.incompatibleSource('l', 'fill', 's', 'raster').message,
      "Layer 'l' of type 'fill' cannot use source 's' of type 'raster'.",
    );
    expect(
      StyleErrors.sourceLayerRequired('l', 's').code,
      'SOURCE_LAYER_REQUIRED',
    );
    final filter = StyleErrors.invalidFilter('why');
    expect(filter.code, 'INVALID_EXPRESSION');
    expect(filter.message, 'Invalid filter: why');
  });
}
