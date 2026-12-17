// Stub of temp_file_io.dart for platforms without dart:io (web), so test files
// that import it still compile there. Nothing here is meant to run: the tests
// that use it skip it on web.

/// Writes [contents] to a new file in a new temporary directory whose name
/// holds a space, and returns the `file://` url of the file with the space
/// as it is.
Future<String> writeFileUrlWithSpace(String contents) =>
    throw UnsupportedError('writeFileUrlWithSpace needs dart:io.');
