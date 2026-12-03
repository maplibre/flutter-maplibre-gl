// Spike entrypoint for the FFI engine (maplibre_gl_native), Android only.
//
//   flutter run -t lib/main_ffi.dart -d <emulator> --profile \
//     --dart-define=PACING=dartDemand   # or library
//
// "Run" rotates the camera for a few seconds and prints the frame stats.
// "UI load" busies the UI isolate for 12 ms of every 16, to see whether the
// map keeps its frame rate when Dart is slow.
import 'dart:async';

import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:maplibre_gl_native/maplibre_gl_native.dart';
import 'package:material_ui/material_ui.dart';

const _pacing = String.fromEnvironment('PACING', defaultValue: 'dartDemand');

void main() {
  MapLibreGlNative.use(
    pacing: FramePacing.values.byName(_pacing),
  );
  runApp(const MaterialApp(home: FfiSpikePage()));
}

class FfiSpikePage extends StatefulWidget {
  const FfiSpikePage({super.key});

  @override
  State<FfiSpikePage> createState() => _FfiSpikePageState();
}

class _FfiSpikePageState extends State<FfiSpikePage> {
  MapLibreMapController? _controller;
  Timer? _load;
  var _styleLoaded = false;
  var _status = 'loading';

  @override
  void dispose() {
    _load?.cancel();
    super.dispose();
  }

  void _toggleLoad() {
    setState(() {
      if (_load != null) {
        _load!.cancel();
        _load = null;
      } else {
        _load = Timer.periodic(const Duration(milliseconds: 16), (_) {
          final watch = Stopwatch()..start();
          while (watch.elapsedMilliseconds < 12) {}
        });
      }
    });
  }

  Future<void> _run() async {
    final controller = _controller;
    final platform = FfiMapPlatform.live.lastOrNull;
    final renderer = platform?.renderer;
    if (controller == null || renderer == null) return;
    setState(() => _status = 'running');
    await controller.moveCamera(CameraUpdate.bearingTo(0));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    renderer.stats.reset();
    const duration = Duration(seconds: 6);
    await controller.animateCamera(
      CameraUpdate.bearingTo(359),
      duration: duration,
    );
    await Future<void>.delayed(duration);
    final line = 'pacing=$_pacing load=${_load != null} ${renderer.stats}';
    debugPrint('FFI_SPIKE $line');
    if (mounted) setState(() => _status = line);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('FFI spike ($_pacing)')),
    body: Stack(
      children: [
        MapLibreMap(
          styleString: MapLibreStyles.demo,
          // The spike has no sources or layers yet, which the annotation
          // managers need.
          annotationOrder: const [],
          initialCameraPosition: const CameraPosition(
            target: LatLng(45.07, 7.68),
            zoom: 3,
          ),
          onMapCreated: (controller) => _controller = controller,
          onStyleLoadedCallback: () => setState(() {
            _styleLoaded = true;
            _status = 'style loaded';
          }),
        ),
        Positioned(
          left: 8,
          right: 8,
          bottom: 8,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_status, key: const Key('status')),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      FilledButton(
                        key: const Key('run'),
                        onPressed: _styleLoaded ? _run : null,
                        child: const Text('Run'),
                      ),
                      OutlinedButton(
                        key: const Key('load'),
                        onPressed: _toggleLoad,
                        child: Text(
                          _load == null ? 'UI load: off' : 'UI load: on',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
