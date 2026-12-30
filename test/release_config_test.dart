import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

RegExp githubTagFilterToRegExp(String pattern) {
  final buffer = StringBuffer('^');
  for (var i = 0; i < pattern.length; i += 1) {
    final char = pattern[i];
    if (char == '.') {
      buffer.write(r'\.');
    } else if (char == '*') {
      buffer.write('.*');
    } else if (char == '?') {
      buffer.write('.');
    } else {
      buffer.write(char);
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString());
}

String readPubspecVersion(String yamlSource) {
  final doc = loadYaml(yamlSource) as YamlMap;
  final version = doc['version'];
  expect(version, isA<String>());
  return version as String;
}

String readMakefileReleaseTag(String makefileSource, String version) {
  final match = RegExp(
    r'^RELEASE_TAG\s*:=\s*(.+)$',
    multiLine: true,
  ).firstMatch(makefileSource);
  expect(match, isNotNull, reason: 'Makefile must define RELEASE_TAG');
  return match!.group(1)!.trim().replaceAll(r'$(VERSION)', version);
}

List<String> readPublishTagFilters(String workflowSource) {
  final doc = loadYaml(workflowSource) as YamlMap;
  final onBlock = doc['on'] as YamlMap;
  final pushBlock = onBlock['push'] as YamlMap;
  final tags = pushBlock['tags'] as YamlList;
  return tags.map((item) => item as String).toList();
}

void main() {
  test(
    'publish.yml tag filter, Makefile RELEASE_TAG, and pubspec version agree',
    () {
      final version = readPubspecVersion(
        File('pubspec.yaml').readAsStringSync(),
      );
      expect(version, matches(RegExp(r'^\d+\.\d+\.\d+$')));

      final releaseTag = readMakefileReleaseTag(
        File('Makefile').readAsStringSync(),
        version,
      );
      expect(releaseTag, 'v$version');

      final filters = readPublishTagFilters(
        File('.github/workflows/publish.yml').readAsStringSync(),
      );
      expect(filters, isNotEmpty);
      expect(
        filters.any(
          (filter) => githubTagFilterToRegExp(filter).hasMatch(releaseTag),
        ),
        isTrue,
        reason: 'publish.yml tags $filters must match $releaseTag',
      );
      expect(
        filters.any(
          (filter) => githubTagFilterToRegExp(filter).hasMatch('v-$version'),
        ),
        isFalse,
        reason: 'publish.yml tags $filters must not match legacy v-$version',
      );

      final changelog = File('CHANGELOG.md').readAsStringSync();
      expect(
        changelog,
        contains('## $version'),
        reason: 'CHANGELOG.md must have a section for $version',
      );
    },
  );
}
