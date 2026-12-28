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
  // A standard file url: forward slashes, and a Windows drive letter after
  // `file:///`, which MapLibre Native opens on Windows too.
  final path = file.path.replaceAll(r'\', '/');
  return path.startsWith('/') ? 'file://$path' : 'file:///$path';
}
