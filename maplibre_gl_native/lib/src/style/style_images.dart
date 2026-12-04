import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:maplibre_native_ffi/maplibre_native_ffi.dart' as mln;

/// The first frame of the encoded image [bytes] as the premultiplied pixels
/// the C API takes, or null when [bytes] are not an image.
Future<mln.PremultipliedRgba8Image?> decodeImage(Uint8List bytes) async {
  final ui.Codec codec;
  try {
    codec = await ui.instantiateImageCodec(bytes);
  } on Exception {
    return null;
  }
  try {
    final ui.Image image;
    try {
      image = (await codec.getNextFrame()).image;
    } on Exception {
      return null;
    }
    try {
      // rawRgba is premultiplied RGBA8.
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
  } finally {
    codec.dispose();
  }
}
