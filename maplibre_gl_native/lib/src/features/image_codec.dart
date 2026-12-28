import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// Encodes premultiplied RGBA [pixels], rows [stride] bytes apart from the
/// top, as PNG.
Future<Uint8List> encodePng(
  Uint8List pixels, {
  required int width,
  required int height,
  required int stride,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: width,
    height: height,
    rowBytes: stride,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  final frame = await codec.getNextFrame();
  try {
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw Exception('PNG encoding failed.');
    return Uint8List.sublistView(data);
  } finally {
    frame.image.dispose();
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

/// Decodes the image file [bytes] (PNG, JPEG, WebP and the other formats
/// Flutter reads) to premultiplied RGBA, or null when they are no image.
Future<mln.PremultipliedRgba8Image?> decodeImage(Uint8List bytes) async {
  final ui.Codec codec;
  try {
    codec = await ui.instantiateImageCodec(bytes);
  } on Exception {
    return null;
  }
  try {
    final frame = await codec.getNextFrame();
    final image = frame.image;
    try {
      final data = await image.toByteData();
      if (data == null) return null;
      return mln.PremultipliedRgba8Image(
        width: image.width,
        height: image.height,
        stride: image.width * 4,
        pixels: Uint8List.sublistView(data),
      );
    } finally {
      image.dispose();
    }
  } on Exception {
    return null;
  } finally {
    codec.dispose();
  }
}
