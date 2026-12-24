import 'dart:io';

import '../result/failure.dart';
import '../result/result.dart';
import 'web_build.dart';

const _installLighthouse = 'npm install -g lighthouse';

const missingLighthouse = MissingToolFailure(
  tool: 'Lighthouse',
  installHint: 'Install it with: $_installLighthouse',
);

const missingNode = MissingToolFailure(
  tool: 'Node.js',
  installHint:
      'Node.js 22 is required to run Lighthouse; install it from '
      'https://nodejs.org and put node on PATH',
);

const _commandNotFound = 127;

final _envMissingNode = RegExp(r'\benv: \W?node\W?: No such file');

const _flutterInstallHint =
    'Follow https://docs.flutter.dev/get-started/install and put flutter on '
    'PATH';

final _versionPattern = RegExp(r'^v?\d+\.\d+\.\d+');

MissingToolFailure missingBuildTool(String executable) => _isFlutter(executable)
    ? const MissingToolFailure(
        tool: 'Flutter',
        installHint: _flutterInstallHint,
      )
    : MissingToolFailure(
        tool: executable,
        installHint:
            'Install it and put it on PATH, or change web.build.command to a '
            'command that is installed',
      );

bool _isFlutter(String executable) {
  final name = executable.split(RegExp(r'[\\/]')).last.toLowerCase();
  return name == 'flutter' || name == 'flutter.bat';
}

Future<Result<String, Failure>> checkLighthouse({
  required List<String> command,
  required ProcessRun run,
}) async {
  final arguments = [...command.skip(1), '--version'];
  final commandText = [command.first, ...arguments].join(' ');
  final ProcessResult result;
  try {
    result = await run(command.first, arguments);
  } on ProcessException {
    return const Err(missingLighthouse);
  }
  if (result.exitCode == _commandNotFound &&
      _envMissingNode.hasMatch('${result.stderr}')) {
    return const Err(missingNode);
  }
  if (result.exitCode != 0) {
    return Err(
      ProcessFailure(
        command: commandText,
        exitCode: result.exitCode,
        stderr: '${result.stderr}',
      ),
    );
  }
  final version = firstLine('${result.stdout}');
  if (!_versionPattern.hasMatch(version)) {
    return Err(
      IoFailure(
        operation: 'read the Lighthouse version from',
        path: commandText,
        reason:
            'printed ${version.isEmpty ? 'no version' : 'an unusable version'}'
            '; reinstall it with: $_installLighthouse',
      ),
    );
  }
  return Ok(version);
}

String chromeAcquireHint(String detail) {
  final lower = detail.toLowerCase();
  if (lower.contains('unzip')) {
    return 'unzip is required to unpack Chrome; install it, for example: '
        'apt install unzip';
  }
  if (lower.contains('error while loading shared libraries')) {
    return 'Chrome is missing system libraries; install them, for example: '
        'apt install libnss3 libatk-bridge2.0-0 libgbm1 libasound2';
  }
  return detail;
}
