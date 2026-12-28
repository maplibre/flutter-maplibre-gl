import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl_native/src/native_runtimes.dart';
import 'package:maplibre_native_ffi/maplibre_native_ffi.dart';

const _tile = 'https://tiles.example.com/1/2/3.pbf';
const _style = 'https://styles.example.com/style.json';

Map<String, String> _headersFor(String url) => {
  for (final HttpHeader(:name, :value) in NativeRuntimes.headersFor(url))
    name: value,
};

void main() {
  tearDown(NativeRuntimes.resetHeaders);

  group('headersFor', () {
    test('sends the global headers with every request', () async {
      await NativeRuntimes.setHttpHeaders({'X-App': 'a'});

      expect(_headersFor(_tile), {'X-App': 'a'});
      expect(_headersFor(_style), {'X-App': 'a'});
    });

    test('sends the custom headers only where the filter matches', () async {
      await NativeRuntimes.setCustomHeaders(
        {'X-Key': 'k'},
        [
          r'tiles\.example\.com',
        ],
      );

      expect(_headersFor(_tile), {'X-Key': 'k'});
      expect(_headersFor(_style), isEmpty);
    });

    test('matches a pattern anywhere in the url', () async {
      await NativeRuntimes.setCustomHeaders({'X-Key': 'k'}, [r'\.pbf']);

      expect(_headersFor(_tile), {'X-Key': 'k'});
    });

    test('sends the custom headers everywhere with an empty filter', () async {
      await NativeRuntimes.setCustomHeaders({'X-Key': 'k'}, []);

      expect(_headersFor(_tile), {'X-Key': 'k'});
      expect(_headersFor(_style), {'X-Key': 'k'});
    });

    test('lets a custom header replace a global one of any case', () async {
      await NativeRuntimes.setHttpHeaders({'X-Shared': 'global', 'X-A': 'a'});
      await NativeRuntimes.setCustomHeaders({'x-shared': 'custom'}, []);

      expect(_headersFor(_tile), {'X-A': 'a', 'x-shared': 'custom'});
    });

    test('lets a blank custom value remove a global header', () async {
      await NativeRuntimes.setHttpHeaders({'X-Drop': 'global', 'X-A': 'a'});
      await NativeRuntimes.setCustomHeaders(
        {'X-Drop': ' '},
        [
          r'tiles\.example\.com',
        ],
      );

      expect(_headersFor(_tile), {'X-A': 'a'});
      expect(_headersFor(_style), {'X-Drop': 'global', 'X-A': 'a'});
    });

    test('lets an invalid pattern match nothing', () async {
      await NativeRuntimes.setCustomHeaders({'X-Key': 'k'}, ['(']);

      expect(_headersFor(_tile), isEmpty);
    });

    test('leaves out blank names and managed headers', () async {
      await NativeRuntimes.setCustomHeaders({
        ' ': 'blank',
        'Host': 'example.com',
        'User-Agent': 'app',
      }, []);

      expect(_headersFor(_tile), {'User-Agent': 'app'});
    });
  });

  test('customHeaders keeps the headers as they were given', () async {
    await NativeRuntimes.setHttpHeaders({'X-App': 'a'});
    await NativeRuntimes.setCustomHeaders({'X-Key': 'k', 'Host': 'h'}, []);

    expect(NativeRuntimes.customHeaders, {'X-Key': 'k', 'Host': 'h'});
  });
}
