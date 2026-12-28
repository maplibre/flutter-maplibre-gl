# SDK vs FFI benchmark results

Comparison of the two Android backends of `maplibre_gl`: the default one
(MapLibre Android SDK through Pigeon, shown as a platform view) and the
experimental FFI engine (`maplibre_gl_native`, MapLibre Native through
`maplibre_native_ffi` 0.202612.0, shown as a Flutter texture).

**These are emulator numbers.** The emulator renders with the host GPU through
a translation layer and its CPU timing is not a phone's. Read the tables as a
relative comparison between the two backends on the same setup, not as
absolute performance.

## Setup

| | |
| --- | --- |
| Date | 2026-12-03 |
| Revision | `b7d6d692` (branch `feat/ffi-backend`) |
| Host | Apple M3 Pro, 18 GB, macOS 26.6.2 |
| Emulator | 35.4.9, AVD `Pixel_8_4GB_API_34` (Android 14, arm64, 4 cores, 1080x2400), `-gpu host -no-snapshot` |
| Flutter | 3.47.5 stable, Impeller on OpenGL ES |
| Build | `flutter build apk --profile -t lib/main_bench.dart --target-platform android-arm64 --dart-define=FFI=false` (SDK) or `=true` (FFI) |
| SDK backend | default `AndroidView`, MapLibre Android with a GLSurfaceView |
| FFI backend | default `FramePacing.dartDemand`, OpenGL ES |
| Style | OpenFreeMap Liberty, served from the tile cache (network off) |
| Runs | 5 measured runs per scenario and backend, after one discarded online warm-up run each (60 measured runs, all valid) |

Order: within each iteration the backends alternate per scenario (SDK then
FFI, then FFI then SDK, and so on), every run is a cold start of the app, with
5 s between runs. Both backends use the same cache database file, so the
warm-up pass fills one cache for both.

## How to read the tables

Each cell is the median of the 5 runs, with the range (min to max) in
brackets. FFI/SDK is the ratio of the medians: below 1 means FFI has the
smaller value, which is better for times, CPU and memory, and worse for rates.
"Better" marks a difference of 5% or more.

"Frames shown" are Flutter raster frames. Both backends reach the screen
through Flutter (the SDK as a platform view texture, FFI as a `Texture`), so a
new map image on screen is one Flutter frame on both. A "gap over 25 ms" is an
interval between two shown frames longer than one and a half refreshes at
60 Hz, that is a visible stutter. Process CPU counts every thread of the app
(Dart, Flutter, map renderer, workers), as % of one core.

## Time to style loaded

Cold start, offline. Times from the start of `main()`.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Map created, ms | 499 (460 to 559) | 482 (388 to 781) | 0.97 | tie |
| Style loaded (`onStyleLoadedCallback`), ms | 522 (497 to 603) | 483 (398 to 786) | 0.93 | FFI |
| First idle (all tiles drawn), ms | 1095 (976 to 1409) | 1382 (1069 to 1998) | 1.26 | SDK |

## setGeoJsonSource with 20 000 points

Five calls per run, alternating two data sets, 1 s apart. Per run, the p50 of
the five calls.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Call returns, p50 ms | 48.9 (41.6 to 64.8) | 76.3 (68.0 to 96.3) | 1.56 | SDK |
| Call to map idle with the new data, p50 ms | 122 (104 to 146) | 84.3 (80.4 to 107) | 0.69 | FFI |
| Peak RSS, MB | 581 (573 to 589) | 453 (445 to 456) | 0.78 | FFI |

## Live updates of 2000 points

`setGeoJsonSource` in a loop for 10 s, each call awaited, with the
FeatureCollection rebuilt in Dart before every call.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Updates per second | 103 (96.0 to 107) | 84.7 (72.0 to 90.3) | 0.82 | SDK |
| Update call, p50 ms | 7.45 (7.20 to 7.92) | 9.89 (9.25 to 11.4) | 1.33 | SDK |
| Update call, p95 ms | 17.0 (16.0 to 19.4) | 18.1 (16.7 to 22.9) | 1.06 | SDK |
| Frames shown per second | 33.8 (30.6 to 34.6) | 55.2 (51.5 to 56.1) | 1.63 | FFI |
| Slow frames (vsync to raster end over 16.7 ms), % | 22.8 (21.0 to 36.3) | 5.04 (2.50 to 45.0) | 0.22 | FFI |
| Process CPU, % of one core | 260 (248 to 263) | 177 (174 to 178) | 0.68 | FFI |
| Peak RSS, MB | 346 (336 to 361) | 312 (305 to 314) | 0.90 | FFI |

## queryRenderedFeatures

1000 circles on screen. 300 point queries on a fixed grid, then 100 queries
over the whole viewport (212 features each). Both backends return the same
features.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Point query, p50 ms | 0.28 (0.28 to 0.39) | 0.16 (0.16 to 0.24) | 0.58 | FFI |
| Point query, p95 ms | 0.74 (0.66 to 0.97) | 0.28 (0.25 to 0.45) | 0.38 | FFI |
| Viewport query, p50 ms | 39.1 (37.2 to 40.6) | 0.66 (0.64 to 1.06) | 0.02 | FFI |
| Viewport query, p95 ms | 68.1 (66.0 to 87.5) | 1.30 (0.97 to 2.25) | 0.02 | FFI |

## Camera animation

"Fly": four `animateCamera` flights of 4 s between Milan, Turin, Genoa and
Bologna at zoom 12, with tiles loading from the cache. "Orbit": a full turn of
the bearing in 10 s over Milan, tiles already loaded.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Fly: frames shown per second | 45.8 (44.8 to 46.2) | 54.6 (53.9 to 55.3) | 1.19 | FFI |
| Fly: gaps over 25 ms, % | 22.7 (21.8 to 24.6) | 6.21 (5.43 to 6.53) | 0.27 | FFI |
| Fly: frame interval p95, ms | 45.8 (38.3 to 49.4) | 28.3 (27.1 to 30.2) | 0.62 | FFI |
| Fly: process CPU, % of one core | 116 (115 to 117) | 69.6 (68.8 to 71.0) | 0.60 | FFI |
| Orbit: frames shown per second | 55.4 (53.9 to 55.8) | 58.1 (49.9 to 59.4) | 1.05 | tie |
| Orbit: gaps over 25 ms, % | 6.33 (4.86 to 7.42) | 1.90 (1.18 to 11.6) | 0.30 | FFI |
| Orbit: frame interval p95, ms | 30.1 (24.3 to 32.0) | 19.0 (18.6 to 37.6) | 0.63 | FFI |
| Orbit: process CPU, % of one core | 100 (99.2 to 101) | 61.0 (57.0 to 75.7) | 0.61 | FFI |

## Camera animation with a busy UI isolate

The orbit above while a timer keeps the UI isolate busy for 12 ms of every
16, as an app doing heavy Dart work would.

| Metric | SDK | FFI | FFI/SDK | Better |
| --- | --- | --- | --- | --- |
| Frames shown per second | 36.9 (35.3 to 38.4) | 53.1 (49.9 to 55.5) | 1.44 | FFI |
| Gaps over 25 ms, % | 54.5 (50.9 to 59.0) | 11.7 (8.83 to 17.0) | 0.21 | FFI |
| Frame interval p95, ms | 43.3 (42.5 to 49.1) | 31.2 (28.0 to 33.5) | 0.72 | FFI |

## Caveats

- **FFI draws no text on this setup.** With OpenGL ES on `-gpu host`, mln-rs
  loads the glyphs but the labels do not appear (a known emulator issue, see
  the plan). The SDK draws every label, so in the camera scenarios FFI does
  less GPU work. Measure on a real device, or with `-gpu swiftshader_indirect`
  for both, before quoting the camera numbers.
- **The two backends return from `setGeoJsonSource` at different points**
  of their pipelines, so "call returns" is not the same work on both. "Call
  to map idle" is the comparable end-to-end number. The same holds for live
  updates: the SDK accepts more calls per second, but shows fewer of them on
  screen.
- **The FFI backend sometimes drops `onStyleLoadedCallback`.** In 9 of the
  30 measured FFI runs (none of them in `style_load`) the callback never
  fired; the harness then starts the scenario from a probe that polls
  `getLayerIds()`. The style-loaded times above come from the `style_load`
  runs, where the callback fired every time.
- **The emulator has no thermal model** and shares the host with other work;
  ranges are wide in places (for example FFI time to first idle).
- **Flutter frames, not map frames.** The FFI renderer also reports its own
  frame count, which matches the frames shown within about 5% (for
  example 56.9 rendered against 54.6 shown per second in the fly phase). The
  SDK has no such counter here.

## Reproducing

With one emulator or device connected:

```sh
cd maplibre_gl_example
dart run tool/bench/run_bench.dart --serial emulator-5554 --iterations 5
```

It builds both APKs, runs the warm-up pass and the matrix, and writes one JSON
per run plus `report.md` and `summary.json` under `build/bench_results/`.
`dart run tool/bench/aggregate.dart <dir>` rebuilds the report from the JSON
files. `--help` lists the options (scenario subset, FFI pacing, online runs).
