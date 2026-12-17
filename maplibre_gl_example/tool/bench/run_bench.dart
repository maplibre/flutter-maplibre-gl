// A command-line tool: its output is the terminal.
// ignore_for_file: avoid_print

// Benchmark orchestrator: builds one profile APK per backend (SDK and FFI,
// same Dart code, `--dart-define=FFI=false|true`), then drives the
// (scenario x backend x iteration) matrix on an Android device or emulator,
// collecting each run's results from logcat into JSON files.
//
//   dart run tool/bench/run_bench.dart --serial emulator-5554
//   dart run tool/bench/run_bench.dart --help
//
// Protocol: one discarded warm-up pass per (scenario, backend), online, which
// also fills the tile cache; then N measured iterations, offline, served from
// that cache. Within an iteration the backends alternate per scenario
// (SDK/FFI, then FFI/SDK, ...), and every run is a cold start of the app.
// tool/bench/aggregate.dart turns the results into report.md.

import 'dart:convert';
import 'dart:io';

const String appId = 'org.maplibre.example';
const String activity = 'io.flutter.embedding.android.FlutterActivity';

const List<String> allBackends = ['sdk', 'ffi'];
const List<String> allScenarios = [
  'style_load',
  'geojson_20k',
  'live_2000',
  'query',
  'camera',
  'camera_ui_load',
];

String get usage =>
    '''
Runs the SDK vs FFI benchmark matrix on an Android device or emulator.

  dart run tool/bench/run_bench.dart --serial <adb serial> [options]

  --serial S           adb serial, required (for example emulator-5554)
  --backends a,b       backends to compare (default: ${allBackends.join(',')})
  --scenarios a,b      scenario subset (default: all)
  --iterations N       measured runs per (scenario, backend) (default: 3)
  --no-warmup          skip the discarded warm-up pass
  --online             keep the network on in measured runs (default: off)
  --cooldown S         seconds between runs (default: 5)
  --step-s S           length of the live-update and orbit steps (default: 10)
  --style URL          style to load (default: OpenFreeMap Liberty)
  --pacing P           FFI frame pacing: dartDemand (default) or library
  --out DIR            results dir (default: build/bench_results/<timestamp>)
  --skip-build         reuse the APKs in build/bench_apks
  --dry-run            print the run list and exit
  -h, --help           this message

Scenarios: ${allScenarios.join(', ')}''';

late String serial;
late Directory exampleDir;
String? installedBackend;

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    print(usage);
    return;
  }
  final Options opts;
  try {
    opts = Options.parse(args);
  } on FormatException catch (error) {
    stderr
      ..writeln('${error.message}\n')
      ..writeln(usage);
    exit(2);
  }
  exampleDir = File.fromUri(Platform.script).absolute.parent.parent.parent;
  serial = opts.serial;

  final plan = <RunSpec>[
    if (opts.warmup)
      for (final scenario in opts.scenarios)
        for (final backend in opts.backends)
          RunSpec(backend, scenario, 0, warmup: true),
    for (var i = 1; i <= opts.iterations; i++)
      for (var s = 0; s < opts.scenarios.length; s++)
        for (final backend
            in (i + s).isEven ? opts.backends : opts.backends.reversed)
          RunSpec(backend, opts.scenarios[s], i, warmup: false),
  ];
  print('== maplibre_gl SDK vs FFI benchmark ==');
  print('runs: ${plan.length} (${plan.where((r) => r.warmup).length} warm-up)');
  for (final run in plan) {
    print('  ${run.id}');
  }
  if (opts.dryRun) return;

  final outDir = Directory(opts.outPath ?? _defaultOutPath())
    ..createSync(recursive: true);
  if (!opts.skipBuild) {
    for (final backend in opts.backends) {
      await _build(backend);
    }
  }
  final host = await _hostMetadata();
  File('${outDir.path}/host.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(host),
  );
  print('device: ${host['model']} API ${host['sdk']}, results: ${outDir.path}');
  await _adb(['logcat', '-G', '16M']);
  await _shell('svc power stayon true');

  final index = <Map<String, dynamic>>[];
  final clock = Stopwatch()..start();
  for (var n = 0; n < plan.length; n++) {
    final run = plan[n];
    if (n > 0 && opts.cooldown > 0) {
      await Future<void>.delayed(Duration(seconds: opts.cooldown));
    }
    print(
      '[${n + 1}/${plan.length}] ${run.id} '
      '(${clock.elapsed.inMinutes} min elapsed)',
    );
    var record = await _execute(run, opts, outDir);
    if (record['outcome'] != 'ok' && !run.warmup) {
      print('  retrying once');
      record = await _execute(run, opts, outDir);
    }
    index.add(record);
  }
  File('${outDir.path}/index.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(index),
  );
  await _shell('svc power stayon false');
  await _shell('am force-stop $appId');

  final aggregate = await Process.run(Platform.resolvedExecutable, [
    'run',
    'tool/bench/aggregate.dart',
    outDir.path,
  ], workingDirectory: exampleDir.path);
  stdout.write(aggregate.stdout);
  stderr.write(aggregate.stderr);
  print('Report: ${outDir.path}/report.md');
}

class RunSpec {
  RunSpec(this.backend, this.scenario, this.iteration, {required this.warmup});

  final String backend;
  final String scenario;
  final int iteration;
  final bool warmup;

  String get id => '$backend-$scenario-${warmup ? 'warmup' : 'i$iteration'}';
}

Future<Map<String, dynamic>> _execute(
  RunSpec run,
  Options opts,
  Directory outDir,
) async {
  if (installedBackend != run.backend) {
    await _adb(['install', '-r', '-d', _apkPath(run.backend)], check: true);
    installedBackend = run.backend;
  }
  final offline = !run.warmup && !opts.online;
  final route =
      '/bench?scenario=${run.scenario}&run=${run.id}'
      '&offline=${offline ? 1 : 0}&warmup=${run.warmup ? 1 : 0}'
      '&iteration=${run.iteration}&step_s=${opts.stepSeconds}'
      '${opts.pacing == null ? '' : '&pacing=${opts.pacing}'}'
      '${opts.styleUrl == null ? '' : '&style=${Uri.encodeQueryComponent(opts.styleUrl!)}'}';

  await _shell('input keyevent KEYCODE_WAKEUP');
  await _adb(['logcat', '-c']);
  // -S stops any previous instance first, so every run is a cold start.
  await _shell("am start -S -W -n $appId/$activity --es route '$route'");

  final timeout = _timeout(run.scenario, opts.stepSeconds);
  final deadline = DateTime.now().add(timeout);
  String? outcome;
  final done = RegExp('^BENCH_DONE:${run.id}:(.*)\$', multiLine: true);
  while (outcome == null && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(seconds: 2));
    outcome = done.firstMatch(await _logcat())?.group(1)?.trim();
  }
  outcome ??= 'timeout after ${timeout.inSeconds} s';
  final dump = await _logcat();
  await _shell('am force-stop $appId');

  final record = <String, dynamic>{
    'runId': run.id,
    'backend': run.backend,
    'scenario': run.scenario,
    'iteration': run.iteration,
    'warmup': run.warmup,
    'offline': offline,
    'outcome': outcome,
  };
  if (outcome != 'ok') {
    print('  FAILED: $outcome');
    File('${outDir.path}/${run.id}.log').writeAsStringSync(dump);
    return record;
  }
  try {
    final result = _decodeExport(dump, run.id);
    final ran = (result['metadata'] as Map)['backend'];
    if (ran != run.backend) {
      record['outcome'] = 'backend mismatch: ran $ran';
    }
    result['host'] = record;
    File('${outDir.path}/${run.id}.json').writeAsStringSync(jsonEncode(result));
    print('  ${record['outcome']}');
  } on Exception catch (error) {
    record['outcome'] = 'export decode failed: $error';
    File('${outDir.path}/${run.id}.log').writeAsStringSync(dump);
    print('  ${record['outcome']}');
  }
  return record;
}

/// Reassembles and unpacks the gzip+base64 chunked export of one run.
Map<String, dynamic> _decodeExport(String dump, String runId) {
  final begin = RegExp(
    '^BENCHV1:BEGIN:$runId:(\\d+):(\\d+)\\s*\$',
    multiLine: true,
  ).firstMatch(dump);
  if (begin == null) throw const FormatException('no BEGIN marker');
  final expected = int.parse(begin.group(1)!);
  final totalLength = int.parse(begin.group(2)!);
  final chunks = <int, String>{
    for (final match in RegExp(
      '^BENCHV1:CHUNK:$runId:(\\d+):([A-Za-z0-9+/=]*)',
      multiLine: true,
    ).allMatches(dump))
      int.parse(match.group(1)!): match.group(2)!,
  };
  final encoded = StringBuffer();
  for (var i = 0; i < expected; i++) {
    final chunk = chunks[i];
    if (chunk == null) throw FormatException('missing chunk $i/$expected');
    encoded.write(chunk);
  }
  if (encoded.length != totalLength) {
    throw FormatException('payload length ${encoded.length} != $totalLength');
  }
  final bytes = gzip.decode(base64Decode(encoded.toString()));
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

Duration _timeout(String scenario, int stepSeconds) => Duration(
  seconds: switch (scenario) {
    'style_load' => 120,
    'geojson_20k' => 240,
    'live_2000' => 120 + stepSeconds,
    'query' => 240,
    'camera' => 120 + stepSeconds,
    'camera_ui_load' => 90 + stepSeconds,
    _ => 300,
  },
);

String _apkPath(String backend) =>
    '${exampleDir.path}/build/bench_apks/$backend.apk';

Future<void> _build(String backend) async {
  print('Building the $backend profile APK...');
  final build = await Process.run('flutter', [
    'build',
    'apk',
    '--profile',
    '-t',
    'lib/main_bench.dart',
    '--target-platform',
    'android-arm64',
    '--dart-define=FFI=${backend == 'ffi'}',
  ], workingDirectory: exampleDir.path);
  if (build.exitCode != 0) {
    stderr
      ..write(build.stdout)
      ..write(build.stderr);
    throw Exception('flutter build failed for $backend');
  }
  Directory('${exampleDir.path}/build/bench_apks').createSync(recursive: true);
  File(
    '${exampleDir.path}/build/app/outputs/flutter-apk/app-profile.apk',
  ).copySync(_apkPath(backend));
}

Future<Map<String, dynamic>> _hostMetadata() async {
  Future<String> prop(String name) async =>
      (await _shell('getprop $name')).trim();
  final rev = await Process.run('git', [
    'rev-parse',
    '--short',
    'HEAD',
  ], workingDirectory: exampleDir.path);
  return {
    'serial': serial,
    'model': await prop('ro.product.model'),
    'sdk': await prop('ro.build.version.sdk'),
    'abi': await prop('ro.product.cpu.abi'),
    'gles': await prop('ro.opengles.version'),
    'emulatorGpu': await prop('ro.boot.qemu.gltransport'),
    'cpuCount': (await _shell('nproc')).trim(),
    'gitRevision': (rev.stdout as String).trim(),
    'timestamp': DateTime.now().toIso8601String(),
  };
}

Future<String> _logcat() async {
  final result = await Process.run('adb', [
    '-s',
    serial,
    'logcat',
    '-d',
    '-v',
    'raw',
    '-s',
    'flutter:I',
  ]);
  return result.stdout as String;
}

Future<String> _shell(String command) async {
  final result = await Process.run('adb', ['-s', serial, 'shell', command]);
  return result.stdout as String;
}

Future<void> _adb(List<String> args, {bool check = false}) async {
  final result = await Process.run('adb', ['-s', serial, ...args]);
  if (check && result.exitCode != 0) {
    throw Exception('adb ${args.join(' ')} failed: ${result.stderr}');
  }
}

String _defaultOutPath() {
  final ts = DateTime.now()
      .toIso8601String()
      .replaceAll(':', '')
      .split('.')
      .first;
  return '${exampleDir.path}/build/bench_results/$ts';
}

class Options {
  Options({
    required this.serial,
    required this.backends,
    required this.scenarios,
    required this.iterations,
    required this.warmup,
    required this.online,
    required this.cooldown,
    required this.stepSeconds,
    required this.styleUrl,
    required this.pacing,
    required this.outPath,
    required this.skipBuild,
    required this.dryRun,
  });

  factory Options.parse(List<String> args) {
    const valueOptions = {
      'serial',
      'backends',
      'scenarios',
      'iterations',
      'cooldown',
      'step-s',
      'style',
      'pacing',
      'out',
    };
    const switches = {'no-warmup', 'online', 'skip-build', 'dry-run'};
    for (var i = 0; i < args.length; i++) {
      final name = args[i].startsWith('--') ? args[i].substring(2) : null;
      if (name != null && valueOptions.contains(name)) {
        if (i + 1 >= args.length) {
          throw FormatException('--$name needs a value');
        }
        i++;
      } else if (name == null || !switches.contains(name)) {
        throw FormatException('unknown argument "${args[i]}"');
      }
    }
    String? value(String name) {
      final index = args.indexOf('--$name');
      return index >= 0 ? args[index + 1] : null;
    }

    int number(String name, int fallback) {
      final raw = value(name);
      if (raw == null) return fallback;
      return int.tryParse(raw) ??
          (throw FormatException('--$name expects a number, got "$raw"'));
    }

    List<String> subset(String name, List<String> all) {
      final picked = value(name)?.split(',') ?? all;
      for (final item in picked) {
        if (!all.contains(item)) {
          throw FormatException('unknown $name entry "$item"');
        }
      }
      return picked;
    }

    final serial = value('serial');
    final dryRun = args.contains('--dry-run');
    if (serial == null && !dryRun) {
      throw const FormatException('--serial is required');
    }
    final pacing = value('pacing');
    if (pacing != null && !const {'dartDemand', 'library'}.contains(pacing)) {
      throw FormatException('unknown pacing "$pacing"');
    }
    return Options(
      serial: serial ?? '',
      backends: subset('backends', allBackends),
      scenarios: subset('scenarios', allScenarios),
      iterations: number('iterations', 3),
      warmup: !args.contains('--no-warmup'),
      online: args.contains('--online'),
      cooldown: number('cooldown', 5),
      stepSeconds: number('step-s', 10),
      styleUrl: value('style'),
      pacing: pacing,
      outPath: value('out'),
      skipBuild: args.contains('--skip-build'),
      dryRun: dryRun,
    );
  }

  final String serial;
  final List<String> backends;
  final List<String> scenarios;
  final int iterations;
  final bool warmup;
  final bool online;
  final int cooldown;
  final int stepSeconds;
  final String? styleUrl;
  final String? pacing;
  final String? outPath;
  final bool skipBuild;
  final bool dryRun;
}
