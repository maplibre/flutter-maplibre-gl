// Files for the tests that load data from the device. Android, iOS and
// desktop only: import it through temp_file.dart so the web build still
// compiles.
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Writes [contents] to a new file in a new temporary directory whose name
/// holds a space, and returns the `file://` url of the file with the space
/// as it is.
Future<String> writeFileUrlWithSpace(String contents) async {
  // The temporary directory of a sandboxed macOS app does not exist until
  // something creates it.
  final temporary = await (await getTemporaryDirectory()).create(
    recursive: true,
  );
  final directory = await temporary.createTemp('maplibre gl ');
  final file = File('${directory.path}${Platform.pathSeparator}data.geojson');
  await file.writeAsString(contents);
  // MapLibre Native reads the path after `file://` as it is, so a Windows
  // path keeps its drive letter there, with forward slashes: a backslash
  // cannot be in a url.
  return 'file://${file.path.replaceAll(r'\', '/')}';
}
