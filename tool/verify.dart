/// 本地与 CI 共用的统一验证入口。
///
/// 用法（在 `qustschedule/` 目录下执行）：
///   dart run tool/verify.dart --quick       # 格式 + 静态分析 + 架构守卫（含 Windows 编码检查）
///   dart run tool/verify.dart --lint-only   # 仅格式与静态分析（CI Lint 阶段复用）
///   dart run tool/verify.dart --tests-only  # 仅协议包与主工程全量测试（CI Test 阶段复用）
///   dart run tool/verify.dart --full        # 默认：静态门禁 + 全量测试
///   dart run tool/verify.dart --android     # 额外执行 Android Manifest、Kotlin 编译与 JVM 单测
///   dart run tool/verify.dart --probe       # 额外分析外层 ../tools/probe（目录存在时）
///   dart run tool/verify.dart -j 4          # 可选：手动指定测试并发度（默认按 CPU 核数自动调度）
library;

import 'dart:io';

Future<void> main(List<String> args) async {
  final options = _VerifyOptions.parse(args);
  if (options.showHelp) {
    _printUsage();
    return;
  }

  final root = _findProjectRoot();
  final totalWatch = Stopwatch()..start();

  if (options.runLint) {
    await _runCommand(
      label: 'Format check (main & tool)',
      executable: 'dart',
      arguments: <String>[
        'format',
        '--output=none',
        '--set-exit-if-changed',
        'lib',
        'test',
        'tool',
      ],
      workingDirectory: root,
    );
    await _runCommand(
      label: 'Format check (packages/zf_academic)',
      executable: 'dart',
      arguments: <String>[
        'format',
        '--output=none',
        '--set-exit-if-changed',
        'lib',
        'test',
        'example',
      ],
      workingDirectory:
          '$root${Platform.pathSeparator}packages'
          '${Platform.pathSeparator}zf_academic',
    );
    await _runCommand(
      label: 'Static analysis (main, tool & zf_academic example)',
      executable: 'flutter',
      arguments: <String>[
        'analyze',
        'lib',
        'test',
        'tool',
        'packages/zf_academic/example',
      ],
      workingDirectory: root,
    );
    await _runCommand(
      label: 'Static analysis (packages/zf_academic)',
      executable: 'dart',
      arguments: <String>['analyze', '--fatal-infos', 'lib', 'test'],
      workingDirectory:
          '$root${Platform.pathSeparator}packages'
          '${Platform.pathSeparator}zf_academic',
    );
  }

  if (options.runGuardOnly) {
    await _runCommand(
      label: 'Architecture & encoding guard test',
      executable: 'flutter',
      arguments: <String>[
        'test',
        '--timeout',
        '30s',
        'test/architecture_guard_test.dart',
      ],
      workingDirectory: root,
    );
  }

  if (options.runTests) {
    final concurrencyArgs = options.concurrency == null
        ? const <String>[]
        : <String>['-j', '${options.concurrency}'];

    await _runCommand(
      label: 'Protocol tests (packages/zf_academic)',
      executable: 'dart',
      arguments: <String>['test', ...concurrencyArgs, '--timeout', '30s'],
      workingDirectory:
          '$root${Platform.pathSeparator}packages'
          '${Platform.pathSeparator}zf_academic',
    );

    await _runCommand(
      label: 'Main tests (unit, state machine, widget & architecture guard)',
      executable: 'flutter',
      arguments: <String>['test', ...concurrencyArgs, '--timeout', '30s'],
      workingDirectory: root,
    );
  }

  if (options.runAndroid) {
    final gradleWrapper = Platform.isWindows
        ? '$root${Platform.pathSeparator}android'
              '${Platform.pathSeparator}gradlew.bat'
        : '$root${Platform.pathSeparator}android'
              '${Platform.pathSeparator}gradlew';
    if (!File(gradleWrapper).existsSync()) {
      stderr.writeln(
        'ERROR: 未找到 $gradleWrapper，请先执行 flutter build apk --debug --config-only',
      );
      exit(1);
    }
    await _runCommand(
      label: 'Android Manifest, Kotlin compile & JVM unit tests',
      executable: gradleWrapper,
      arguments: <String>[
        '-p',
        'android',
        ':app:processDebugManifest',
        ':app:compileDebugKotlin',
        ':app:testDebugUnitTest',
      ],
      workingDirectory: root,
    );
  }

  if (options.runProbe) {
    final probeDir = Directory(
      '$root${Platform.pathSeparator}..${Platform.pathSeparator}tools'
      '${Platform.pathSeparator}probe',
    );
    if (probeDir.existsSync()) {
      await _runCommand(
        label: 'External probe analyze (../tools/probe)',
        executable: 'dart',
        arguments: <String>['analyze'],
        workingDirectory: probeDir.absolute.path,
      );
    } else {
      stdout.writeln('==> External probe: ../tools/probe 不存在，跳过');
    }
  }

  totalWatch.stop();
  final elapsedSeconds = (totalWatch.elapsedMilliseconds / 1000)
      .toStringAsFixed(1);
  stdout.writeln('\nAll requested checks passed in ${elapsedSeconds}s.');
}

class _VerifyOptions {
  const _VerifyOptions({
    required this.showHelp,
    required this.runLint,
    required this.runGuardOnly,
    required this.runTests,
    required this.runAndroid,
    required this.runProbe,
    required this.concurrency,
  });

  final bool showHelp;
  final bool runLint;
  final bool runGuardOnly;
  final bool runTests;
  final bool runAndroid;
  final bool runProbe;
  final int? concurrency;

  static _VerifyOptions parse(List<String> args) {
    var showHelp = false;
    var quick = false;
    var lintOnly = false;
    var testsOnly = false;
    var full = false;
    var android = false;
    var probe = false;
    int? concurrency;

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '-j' || arg == '--concurrency') {
        if (i + 1 >= args.length) {
          stderr.writeln('ERROR: $arg 需要指定正整数并发数。');
          exit(2);
        }
        concurrency = _parseConcurrency(args[++i], flag: arg);
        continue;
      }
      if (arg.startsWith('--concurrency=')) {
        concurrency = _parseConcurrency(
          arg.substring('--concurrency='.length),
          flag: '--concurrency',
        );
        continue;
      }
      switch (arg) {
        case '--help':
        case '-h':
          showHelp = true;
        case '--quick':
          quick = true;
        case '--lint-only':
          lintOnly = true;
        case '--tests-only':
          testsOnly = true;
        case '--full':
          full = true;
        case '--android':
          android = true;
        case '--probe':
          probe = true;
        default:
          stderr.writeln('Unknown option: $arg');
          _printUsage();
          exit(2);
      }
    }

    final modeCount =
        (quick ? 1 : 0) +
        (lintOnly ? 1 : 0) +
        (testsOnly ? 1 : 0) +
        (full ? 1 : 0);
    if (modeCount > 1) {
      stderr.writeln(
        'ERROR: --quick / --lint-only / --tests-only / --full 互斥，请仅指定一个。',
      );
      exit(2);
    }

    final hasExplicitMode = modeCount == 1;
    final defaultFull = !hasExplicitMode && !android && !probe;

    return _VerifyOptions(
      showHelp: showHelp,
      runLint: defaultFull || full || quick || lintOnly,
      runGuardOnly: quick,
      runTests: defaultFull || full || testsOnly,
      runAndroid: android,
      runProbe: probe,
      concurrency: concurrency,
    );
  }

  static int _parseConcurrency(String raw, {required String flag}) {
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed <= 0) {
      stderr.writeln('ERROR: $flag 参数无效（期望正整数，收到 "$raw"）。');
      exit(2);
    }
    return parsed;
  }
}

void _printUsage() {
  stdout.writeln('''
青科课表通统一验证脚本 (tool/verify.dart)

用法:
  dart run tool/verify.dart [模式] [附加项]

模式（互斥，默认 --full）:
  --quick       L0 静态门禁 + test/architecture_guard_test.dart（含 Windows 编码检查）
  --lint-only   仅 L0 格式与静态分析（CI Lint 阶段复用）
  --tests-only  仅协议包与主工程全量测试（CI Test 阶段复用）
  --full        L0 静态门禁 + 全量测试

附加项（可与任意模式组合，也可单独使用）:
  --android             运行 Android Manifest、Kotlin 编译与 JVM 单元测试
  --probe               若 ../tools/probe 存在则运行 dart analyze
  -j, --concurrency N   手动指定测试并发数（默认按 CPU 核数自动调度）
  -h, --help            显示本帮助
''');
}

String _findProjectRoot() {
  var dir = Directory.current.absolute;
  for (var i = 0; i < 6; i++) {
    final pubspec = File('${dir.path}${Platform.pathSeparator}pubspec.yaml');
    final guard = File(
      '${dir.path}${Platform.pathSeparator}test'
      '${Platform.pathSeparator}architecture_guard_test.dart',
    );
    if (pubspec.existsSync() && guard.existsSync()) {
      return dir.path;
    }
    final nested = Directory(
      '${dir.path}${Platform.pathSeparator}qustschedule',
    );
    if (File('${nested.path}${Platform.pathSeparator}pubspec.yaml')
            .existsSync() &&
        File(
          '${nested.path}${Platform.pathSeparator}test'
          '${Platform.pathSeparator}architecture_guard_test.dart',
        ).existsSync()) {
      return nested.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  stderr.writeln('ERROR: 未能定位 qustschedule 项目根目录。');
  exit(1);
}

Future<void> _runCommand({
  required String label,
  required String executable,
  required List<String> arguments,
  required String workingDirectory,
}) async {
  stdout.writeln('\n==> $label');
  stdout.writeln('    \$ $executable ${arguments.join(' ')}');
  final watch = Stopwatch()..start();
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    mode: ProcessStartMode.inheritStdio,
    runInShell: Platform.isWindows,
  );
  final code = await process.exitCode;
  watch.stop();
  if (code != 0) {
    stderr.writeln(
      '\nFAILED: $label (exit code $code after '
      '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s)',
    );
    exit(code);
  }
}
