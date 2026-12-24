import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;

import '../adapters/adapter.dart';
import '../config/config.dart';
import '../config/hosts.dart';
import '../config/parse_config.dart';
import '../model/baseline.dart';
import '../model/baseline_json.dart';
import '../model/enums.dart';
import '../model/report.dart';
import '../io/axe_runner.dart';
import '../io/axe_script.dart';
import '../io/browser.dart';
import '../io/files.dart';
import '../io/git.dart';
import '../io/lighthouse_runner.dart';
import '../io/puppeteer_browser.dart';
import '../io/required_tools.dart';
import '../io/web_build.dart';
import '../io/web_collection.dart';
import '../pipeline/assemble.dart';
import '../pipeline/baseline_update.dart';
import '../pipeline/diff.dart';
import '../pipeline/gate.dart';
import '../pipeline/scoring.dart';
import '../render/html_renderer.dart';
import '../render/json_renderer.dart';
import '../result/docs_url.dart';
import '../result/failure.dart';
import '../result/result.dart';

/// The process exit code when every check passed.
const int exitPassed = 0;

/// The process exit code when the CI gate failed.
const int exitGateFailed = 1;

/// The process exit code for a usage or configuration error.
const int exitUsageError = 2;

/// The process exit code for an unusable input or a missing tool.
const int exitInputError = 3;

const _browserCloseTimeout = Duration(seconds: 30);
const _browserAcquireTimeout = Duration(minutes: 5);
const _browserLaunchTimeout = Duration(seconds: 60);

/// The effects the CLI needs beyond the filesystem, injectable for tests.
typedef CliEnvironment = ({
  DateTime Function() now,
  Future<String?> Function(String directory) commitOf,
  StringSink out,
  StringSink err,
});

/// The real clock, git, and standard streams.
CliEnvironment defaultEnvironment() =>
    (now: DateTime.now, commitOf: currentCommit, out: stdout, err: stderr);

int exitCodeFor(Failure failure) => switch (failure) {
  ConfigFailure() => exitUsageError,
  SchemaFailure() ||
  AdapterFailure() ||
  MissingToolFailure() ||
  IoFailure() ||
  ProcessFailure() ||
  BaselineFailure() => exitInputError,
};

typedef _Context = ({
  Config config,
  String baseDir,
  String reportDir,
  String version,
  CliEnvironment environment,
});

String _resolve(_Context context, String path) =>
    p.isAbsolute(path) ? path : p.normalize(p.join(context.baseDir, path));

String _rawDir(_Context context, Source source) =>
    p.join(context.reportDir, 'raw', source.id);

String summaryLine(Report report) => [
  '${report.metadata.app}: overall ${formatScore(report.scores.overall)}',
  for (final MapEntry(:key, :value) in report.scores.categories.entries)
    '${key.id} ${formatScore(value)}',
].join(' | ');

int _reportFailures(List<Failure> failures, CliEnvironment environment) {
  for (final failure in failures) {
    environment.err.writeln(describe(failure));
  }
  return failures.map(exitCodeFor).fold(exitPassed, (worst, code) {
    return code > worst ? code : worst;
  });
}

Future<Result<_Context, Failure>> _load(
  ArgResults global,
  CliEnvironment environment,
  String version,
) async {
  final configPath = global.option('config')!;
  final absoluteConfigPath = p.normalize(p.absolute(configPath));
  if (!await fileExists(configPath)) {
    return Err(
      ConfigFailure(
        keyPath: absoluteConfigPath,
        problem:
            'not found; create ${p.basename(absoluteConfigPath)} in '
            '${p.dirname(absoluteConfigPath)} '
            '(see ${webQuickstartUrl('configure', version: version)})',
      ),
    );
  }
  final text = await readText(configPath);
  return switch (text) {
    Err(:final error) => Err(
      ConfigFailure(keyPath: absoluteConfigPath, problem: error.reason),
    ),
    Ok(value: final contents) => parseConfig(contents, version: version).map((
      config,
    ) {
      final baseDir = p.dirname(configPath);
      return (
        config: config,
        baseDir: baseDir,
        reportDir:
            global.option('report-dir') ??
            p.normalize(p.join(baseDir, config.reportDir)),
        version: version,
        environment: environment,
      );
    }),
  };
}

Future<Result<List<RawArtifact>, Failure>> _readSource(
  _Context context,
  Source source,
) async {
  final directory = _rawDir(context, source);
  if (!await Directory(directory).exists()) {
    return Err(
      IoFailure(
        operation: 'read',
        path: directory,
        reason: 'not found; run flighthouse collect first',
      ),
    );
  }
  final listed = await listJsonFiles(directory);
  switch (listed) {
    case Err(:final error):
      return Err(error);
    case Ok(value: final paths) when paths.isEmpty:
      return Err(
        AdapterFailure(
          tool: source.id,
          artifactPath: directory,
          problem: 'no .json outputs found',
        ),
      );
    case Ok(value: final paths):
      final artifacts = <RawArtifact>[];
      for (final path in paths) {
        switch (await readText(path)) {
          case Ok(value: final contents):
            artifacts.add((source: source, path: path, contents: contents));
          case Err(:final error):
            return Err(error);
        }
      }
      return Ok(List.unmodifiable(artifacts));
  }
}

Future<Assembled> _assemble(_Context context) async {
  final read = <Result<List<RawArtifact>, Failure>>[
    for (final source in context.config.auditSources)
      await _readSource(context, source),
  ];
  final (artifacts, readFailures) = partition(read);
  final assembled = assembleReport(
    config: context.config,
    artifacts: [for (final batch in artifacts) ...batch],
    timestamp: context.environment.now(),
    commit: await context.environment.commitOf(context.baseDir),
    flighthouseVersion: context.version,
  );
  return (
    report: assembled.report,
    failures: List<Failure>.unmodifiable([
      ...readFailures,
      ...assembled.failures,
    ]),
  );
}

Future<Result<List<String>, Failure>> _writeReport(
  _Context context,
  Report report,
  BaselineDiff? diff,
) async {
  final written = [
    await writeText(
      p.join(context.reportDir, 'report.json'),
      renderJson(report),
    ),
    await writeText(
      p.join(context.reportDir, 'report.html'),
      renderHtml(
        report,
        diff: diff,
        measurementScoreOf: (measurement) =>
            measurementScore(measurement, context.config.scoring.metrics),
      ),
    ),
  ];
  return traverse(written, (result) => result);
}

Future<Result<Baseline?, Failure>> _readBaseline(_Context context) async {
  final path = _resolve(context, context.config.baselinePath);
  if (!await fileExists(path)) {
    return const Ok(null);
  }
  return switch (await readText(path)) {
    Err(:final error) => Err(error),
    Ok(value: final text) => _decodeBaseline(path, text),
  };
}

Result<Baseline?, Failure> _decodeBaseline(String path, String text) {
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException catch (error) {
    return Err(
      BaselineFailure(path: path, problem: 'not valid JSON: ${error.message}'),
    );
  }
  return baselineFromJson(json).mapErr<Failure>(
    (failure) => BaselineFailure(path: path, problem: describe(failure)),
  );
}

abstract base class _FlighthouseCommand extends Command<int> {
  _FlighthouseCommand(this.environment, this.version);

  final CliEnvironment environment;

  final String version;

  Future<int> runWith(_Context context);

  @override
  Future<int> run() async {
    final arguments = argResults!.rest;
    if (arguments.isNotEmpty) {
      usageException('Unexpected positional arguments: ${arguments.join(' ')}');
    }
    return switch (await _load(globalResults!, environment, version)) {
      Err(:final error) => _reportFailures([error], environment),
      Ok(value: final context) when context.config.auditSources.isEmpty =>
        _reportFailures([
          const ConfigFailure(
            keyPath: 'sources',
            problem: 'no sources are configured; configure at least one input',
          ),
        ], environment),
      Ok(value: final context) => await runWith(context),
    };
  }
}

const _noHostNeeded = (host: null, unselectedReason: '');

Future<Result<HostSelection, Failure>> _selectHost({
  required Config config,
  required String? requested,
  required String hostsPath,
  required HostsFileRead readHostsFile,
}) async {
  if (requested == null && !needsHosts(config)) return const Ok(_noHostNeeded);
  return switch (await readHostsFile(hostsPath)) {
    Err(:final error) => Err(error),
    Ok(value: null) => selectHost(
      hosts: null,
      requested: requested,
      hostsPath: hostsPath,
    ),
    Ok(value: final text?) =>
      parseHosts(text)
          .mapErr<Failure>(
            (failure) => ConfigFailure(
              keyPath: '$hostsPath: ${failure.keyPath}',
              problem: failure.problem,
              location: failure.location,
            ),
          )
          .flatMap(
            (hosts) => selectHost(
              hosts: hosts,
              requested: requested,
              hostsPath: hostsPath,
            ),
          ),
  };
}

String _collected(String source, int count) =>
    'collected $count $source ${count == 1 ? 'file' : 'files'}';

final class _CollectCommand extends _FlighthouseCommand {
  _CollectCommand(
    super.environment,
    super.version, {
    required this.runProcess,
    required this.launchBrowser,
    required this.platformEnvironment,
    required this.browserCloseTimeout,
    required this.downloadAxe,
    required this.axeCacheDir,
    required this.readHostsFile,
  }) {
    argParser.addOption(
      'host',
      valueHelp: 'url',
      help:
          'The entry of .flighthouse/hosts.yaml, beside the configuration '
          'file, whose url, username, and password fill sign-in steps that '
          'set valueFromHost. Optional when the file has exactly one entry.',
    );
  }

  final ProcessRun runProcess;
  final WebBrowserLauncher launchBrowser;
  final Map<String, String> platformEnvironment;
  final Duration browserCloseTimeout;
  final AxeScriptDownload downloadAxe;
  final String axeCacheDir;
  final HostsFileRead readHostsFile;

  @override
  String get name => 'collect';

  @override
  String get description =>
      'Copy imported raw outputs into <reportDir>/raw and run Lighthouse '
      'and axe when web is configured.';

  @override
  Future<int> runWith(_Context context) async {
    final failures = <Failure>[];
    final selected = await _selectHost(
      config: context.config,
      requested: argResults!.option('host'),
      hostsPath: _resolve(context, p.join('.flighthouse', 'hosts.yaml')),
      readHostsFile: readHostsFile,
    );
    if (selected case Err(:final error)) {
      return _reportFailures([error], environment);
    }
    final hosts = (selected as Ok<HostSelection, Failure>).value;
    for (final MapEntry(key: source, value: sourceConfig)
        in context.config.sources.entries) {
      final copied = await replaceJsonFiles(
        from: _resolve(context, sourceConfig.dir),
        to: _rawDir(context, source),
      );
      switch (copied) {
        case Ok(value: final paths):
          environment.out.writeln(_collected(source.id, paths.length));
        case Err(:final error):
          failures.add(error);
      }
    }
    if (context.config.web case final web?) {
      final probed = await checkLighthouse(
        command: web.lighthouse.command,
        run: runProcess,
      );
      if (probed case Err(:final error)) {
        failures.add(error);
        return _reportFailures(failures, environment);
      }
      final collected = await runWebCollection<_WebAudits>(
        configBaseDir: context.baseDir,
        config: web,
        environment: platformEnvironment,
        hosts: hosts,
        runProcess: runProcess,
        launch: launchBrowser,
        closeTimeout: browserCloseTimeout,
        progress: environment.out.writeln,
        collect: (browser, origin, routes) async {
          environment.out.writeln('browser ${browser.info.browserVersion}');
          final lighthouse = await timeRouteAudits(
            tool: Source.lighthouse.id,
            now: environment.now,
            progress: environment.out.writeln,
            audit: (onRoute) => runLighthouseRoutes(
              lighthouse: web.lighthouse,
              viewport: web.viewport,
              browser: browser,
              origin: origin,
              routes: routes,
              outputDir: _rawDir(context, Source.lighthouse),
              onRoute: onRoute,
              run: runProcess,
            ),
          );
          switch (lighthouse) {
            case Err(:final error):
              return Err(error);
            case Ok(value: final lighthousePaths):
              final axe = await timeRouteAudits(
                tool: Source.axe.id,
                now: environment.now,
                progress: environment.out.writeln,
                audit: (onRoute) => runAxeRoutes(
                  axe: web.axe,
                  configBaseDir: context.baseDir,
                  readiness: web.readiness,
                  browser: browser,
                  origin: origin,
                  routes: routes,
                  outputDir: _rawDir(context, Source.axe),
                  onRoute: onRoute,
                  cacheDir: axeCacheDir,
                  download: downloadAxe,
                ),
              );
              return switch (axe) {
                Err(:final error) => Err(error),
                Ok(value: final axePaths) => Ok((
                  lighthouse: lighthousePaths,
                  axe: axePaths,
                )),
              };
          }
        },
      );
      switch (collected) {
        case Ok(value: final audits):
          environment.out.writeln(
            _collected(Source.lighthouse.id, audits.lighthouse.length),
          );
          environment.out.writeln(_collected(Source.axe.id, audits.axe.length));
        case Err(:final error):
          failures.add(error);
      }
    }
    return _reportFailures(failures, environment);
  }
}

final class _ReportCommand extends _FlighthouseCommand {
  _ReportCommand(super.environment, super.version);

  @override
  String get name => 'report';

  @override
  String get description =>
      'Build report.json and report.html from the collected raw outputs.';

  @override
  Future<int> runWith(_Context context) async {
    final assembled = await _assemble(context);
    final written = await _writeReport(context, assembled.report, null);
    environment.out.writeln(summaryLine(assembled.report));
    switch (written) {
      case Err(:final error):
        return _reportFailures([...assembled.failures, error], environment);
      case Ok(value: final paths):
        environment.out.writeln('wrote ${paths.join(', ')}');
        return _reportFailures(assembled.failures, environment);
    }
  }
}

final class _CiCommand extends _FlighthouseCommand {
  _CiCommand(super.environment, super.version);

  @override
  String get name => 'ci';

  @override
  String get description =>
      'Build the report and fail on new findings or score drops against '
      'the baseline.';

  @override
  Future<int> runWith(_Context context) async {
    final assembled = await _assemble(context);
    environment.out.writeln(summaryLine(assembled.report));
    if (assembled.failures.isNotEmpty) {
      await _writeReport(context, assembled.report, null);
      environment.err.writeln(
        'the gate was not evaluated because some inputs were unusable:',
      );
      return _reportFailures(assembled.failures, environment);
    }
    final baselinePath = _resolve(context, context.config.baselinePath);
    final diff = switch (await _readBaseline(context)) {
      Err(:final error) => Err<BaselineDiff, Failure>(error),
      Ok(value: null) => Err<BaselineDiff, Failure>(
        BaselineFailure(path: baselinePath, problem: 'not found'),
      ),
      Ok(value: final baseline?) => diffAgainstBaseline(
        assembled.report,
        baseline,
        baselinePath: baselinePath,
      ).mapErr<Failure>((failure) => failure),
    };
    switch (diff) {
      case Err(:final error):
        await _writeReport(context, assembled.report, null);
        return _reportFailures([error], environment);
      case Ok(value: final diff):
        final written = await _writeReport(context, assembled.report, diff);
        if (written case Err(:final error)) {
          return _reportFailures([error], environment);
        }
        final violations = evaluateGate(diff, context.config.gate);
        environment.out.writeln(
          '${diff.newFindings.length} new, ${diff.fixedFindings.length} '
          'fixed, ${diff.persistingFindings.length} unchanged',
        );
        for (final violation in violations) {
          environment.err.writeln('FAIL ${describeViolation(violation)}');
        }
        if (diff.fixedFindings.isNotEmpty) {
          environment.out.writeln(
            '${diff.fixedFindings.length} fixed; run flighthouse baseline '
            '--update to accept them',
          );
        }
        if (violations.isEmpty) {
          environment.out.writeln('gate passed');
          return exitPassed;
        }
        environment.out
          ..writeln('gate failed')
          ..writeln(
            'details in ${p.join(context.reportDir, 'report.html')}; fix the '
            'failures above, or accept them as the new baseline with '
            'flighthouse baseline --update',
          );
        return exitGateFailed;
    }
  }
}

final class _BaselineCommand extends _FlighthouseCommand {
  _BaselineCommand(super.environment, super.version) {
    argParser.addFlag(
      'update',
      negatable: false,
      help: 'Write the current findings and scores as the new baseline.',
    );
  }

  @override
  String get name => 'baseline';

  @override
  String get description =>
      'Show how this run differs from the baseline, or replace it with '
      '--update.';

  @override
  Future<int> runWith(_Context context) async {
    final assembled = await _assemble(context);
    if (assembled.failures.isNotEmpty) {
      environment.err.writeln(
        'the baseline was not touched because some inputs were unusable:',
      );
      return _reportFailures(assembled.failures, environment);
    }
    final baselinePath = _resolve(context, context.config.baselinePath);
    if (argResults!.flag('update')) {
      final baseline = baselineOf(assembled.report);
      final written = await writeText(
        baselinePath,
        '${const JsonEncoder.withIndent('  ').convert(baselineToJson(baseline))}\n',
      );
      switch (written) {
        case Err(:final error):
          return _reportFailures([error], environment);
        case Ok():
          environment.out.writeln(
            'wrote $baselinePath with ${baseline.findings.length} findings',
          );
          return exitPassed;
      }
    }
    switch (await _readBaseline(context)) {
      case Err(:final error):
        return _reportFailures([error], environment);
      case Ok(value: null):
        environment.out.writeln(
          'no baseline at $baselinePath yet; run flighthouse baseline --update',
        );
        return exitPassed;
      case Ok(value: final baseline?):
        switch (diffAgainstBaseline(
          assembled.report,
          baseline,
          baselinePath: baselinePath,
        )) {
          case Err(:final error):
            return _reportFailures([error], environment);
          case Ok(value: final diff):
            environment.out.writeln(
              '${diff.newFindings.length} new, ${diff.fixedFindings.length} '
              'fixed, ${diff.persistingFindings.length} unchanged',
            );
            return exitPassed;
        }
    }
  }
}

/// Runs the `flighthouse` command line and returns the process exit code.
///
/// Exit codes: 0 passed, 1 the CI gate failed, 2 a usage or configuration
/// error, 3 an unusable input or missing tool.
Future<ProcessResult> _runExternalProcess(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) => Process.run(executable, arguments, workingDirectory: workingDirectory);

String _chromeCachePath() => chromeCacheDirectory(
  home: Platform.environment['HOME'],
  userProfile: Platform.environment['USERPROFILE'],
  fallback: Directory.systemTemp.path,
);

typedef HostsFileRead = Future<Result<String?, IoFailure>> Function(
  String path,
);

typedef _WebAudits = ({List<String> lighthouse, List<String> axe});

Future<Result<BrowserSession, IoFailure>> _launchCollectedBrowser(
  BrowserViewport viewport,
) => launchPuppeteerBrowser(
  cachePath: _chromeCachePath(),
  viewport: viewport,
  acquireTimeout: _browserAcquireTimeout,
  launchTimeout: _browserLaunchTimeout,
);

Future<int> runCli(
  List<String> arguments, {
  CliEnvironment? environment,
  required String version,
  ProcessRun? runProcess,
  WebBrowserLauncher? launchBrowser,
  Map<String, String>? platformEnvironment,
  AxeScriptDownload? downloadAxe,
  String? axeCacheDir,
  HostsFileRead? readHostsFile,
}) async {
  final effects = environment ?? defaultEnvironment();
  final process = runProcess ?? _runExternalProcess;
  final launch = launchBrowser ?? _launchCollectedBrowser;
  final variables = platformEnvironment ?? Platform.environment;
  final download = downloadAxe ?? downloadAxeScript;
  final axeCache = axeCacheDir ?? defaultAxeCacheDir();
  if (arguments.length == 1 && arguments.single == '--version') {
    effects.out.writeln('flighthouse $version (web runner)');
    return exitPassed;
  }
  final runner =
      CommandRunner<int>(
          'flighthouse',
          'One Lighthouse-style scored report for Flutter apps, and a CI gate.',
        )
        ..argParser.addOption(
          'config',
          defaultsTo: 'flighthouse.yaml',
          help:
              'The configuration file. Relative paths in it resolve '
              'against its directory.',
        )
        ..argParser.addOption(
          'report-dir',
          help:
              'Overrides reportDir from the configuration. A relative path '
              'resolves against the current directory.',
        )
        ..argParser.addFlag(
          'version',
          negatable: false,
          help: 'Print the flighthouse version.',
        )
        ..addCommand(
          _CollectCommand(
            effects,
            version,
            runProcess: process,
            launchBrowser: launch,
            platformEnvironment: variables,
            browserCloseTimeout: _browserCloseTimeout,
            downloadAxe: download,
            axeCacheDir: axeCache,
            readHostsFile: readHostsFile ?? readTextIfExists,
          ),
        )
        ..addCommand(_ReportCommand(effects, version))
        ..addCommand(_CiCommand(effects, version))
        ..addCommand(_BaselineCommand(effects, version));
  try {
    return await runner.run(arguments) ?? exitPassed;
  } on UsageException catch (error) {
    effects.err.writeln(error);
    return exitUsageError;
  }
}
