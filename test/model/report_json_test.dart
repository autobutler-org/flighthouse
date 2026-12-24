import 'dart:convert';
import 'dart:io';

import 'package:flighthouse/flighthouse.dart';
import 'package:test/test.dart';

import 'json_checks.dart';
import 'samples.dart';

void main() {
  expectEveryFieldIsChecked('metric', metricToJson(frameBuild), metricFromJson);
  expectEveryFieldIsChecked(
    'finding',
    findingToJson(slowFrameFinding),
    findingFromJson,
  );
  expectEveryFieldIsChecked(
    'rule outcome',
    ruleOutcomeToJson(contrastOutcome),
    ruleOutcomeFromJson,
  );
  expectEveryFieldIsChecked(
    'measurement',
    measurementToJson(lcpMeasurement),
    measurementFromJson,
  );
  expectEveryFieldIsChecked(
    'metadata',
    reportMetadataToJson(sampleMetadata()),
    reportMetadataFromJson,
  );
  expectEveryFieldIsChecked(
    'scores',
    scoresToJson(sampleScores()),
    scoresFromJson,
  );
  expectEveryFieldIsChecked(
    'report',
    reportToJson(sampleReport()),
    reportFromJson,
  );

  group('round trip', () {
    test('records decode to equal values', () {
      expect(
        findingFromJson(viaJsonText(findingToJson(contrastFinding))),
        Ok<Finding, SchemaFailure>(contrastFinding),
      );
      expect(
        findingFromJson(viaJsonText(findingToJson(slowFrameFinding))),
        Ok<Finding, SchemaFailure>(slowFrameFinding),
      );
      expect(
        ruleOutcomeFromJson(viaJsonText(ruleOutcomeToJson(labelOutcome))),
        const Ok<RuleOutcome, SchemaFailure>(labelOutcome),
      );
      expect(
        measurementFromJson(viaJsonText(measurementToJson(frameMeasurement))),
        const Ok<Measurement, SchemaFailure>(frameMeasurement),
      );
    });

    test('a report survives encode, JSON text, and decode', () {
      final json = reportToJson(sampleReport());
      final decoded = reportFromJson(viaJsonText(json))
          .fold((report) => report, (failure) => fail('$failure'));
      expect(reportToJson(decoded), json);
    });
  });

  group('schema version 1', () {
    Object? versionOne() => jsonDecode(
      File('test/fixtures/model/report-v1.json').readAsStringSync(),
    );

    test('loads with violations and no links or titles', () {
      final report = reportFromJson(versionOne())
          .fold((report) => report, (failure) => fail('$failure'));
      expect(report.findings, isNotEmpty);
      expect(
        report.findings.map((finding) => (finding.kind, finding.helpUrl)),
        everyElement((FindingKind.violation, null)),
      );
      expect(report.measurements, isNotEmpty);
      expect(
        report.measurements.map((measurement) => measurement.metric.title),
        everyElement(isNull),
      );
      expect(reportToJson(report)['schemaVersion'], 2);
    });

    test('refuses the fields version 2 added', () {
      final json = versionOne()! as Map<String, Object?>;
      final findings = [...json['findings']! as List<Object?>];
      findings[0] = {...findings[0]! as Map<String, Object?>, 'helpUrl': null};
      expect(
        pathOf(reportFromJson({...json, 'findings': findings})),
        r'$.findings[0]',
      );
    });
  });

  group('canonical encoding', () {
    test('list order does not change the output', () {
      final forward = jsonEncode(reportToJson(sampleReport()));
      final reversed = jsonEncode(
        reportToJson(
          sampleReport(
            findings: [slowFrameFinding, contrastFinding],
            ruleOutcomes: const [labelOutcome, contrastOutcome],
            measurements: const [frameMeasurement, lcpMeasurement],
          ),
        ),
      );
      expect(reversed, forward);
    });

    test('findings are sorted by fingerprint', () {
      final fingerprints = [
        for (final finding
            in reportToJson(sampleReport())['findings']! as List<Object?>)
          (finding! as Map<String, Object?>)['fingerprint'],
      ];
      expect(fingerprints, [...fingerprints]..sort());
    });

    test('every category is present, unmeasured ones as null', () {
      expect(scoresToJson(sampleScores())['categories'], {
        'a11y': 0.82,
        'perf': 0.9,
        'responsiveness': 0.61,
        'memory': null,
        'best-practices': null,
      });
    });

    test('tool versions are written in source order', () {
      final versions =
          reportMetadataToJson(sampleMetadata())['toolVersions']!
              as Map<String, Object?>;
      expect(versions.keys, ['lighthouse', 'axe']);
    });

    test('the timestamp is UTC ISO-8601', () {
      expect(
        reportMetadataToJson(sampleMetadata())['timestamp'],
        '2026-10-06T19:30:00.000Z',
      );
    });
  });

  group('validation', () {
    test('a different schema version is refused', () {
      final json = {...reportToJson(sampleReport()), 'schemaVersion': 3};
      expect(pathOf(reportFromJson(json)), r'$.schemaVersion');
    });

    test('a nested failure names its full path', () {
      final json = reportToJson(sampleReport());
      final findings = [...json['findings']! as List<Object?>];
      findings[1] = {
        ...findings[1]! as Map<String, Object?>,
        'severity': 'high',
      };
      expect(
        pathOf(reportFromJson({...json, 'findings': findings})),
        r'$.findings[1].severity',
      );
    });

    test('a help link that is not an absolute web URL is refused', () {
      for (final url in [
        'javascript:alert(1)',
        '/rules/label',
        'ftp://example.com/label',
        'https://',
        '',
      ]) {
        final json = {...findingToJson(contrastFinding), 'helpUrl': url};
        expect(pathOf(findingFromJson(json)), r'$.helpUrl', reason: url);
      }
    });

    test('an unknown finding kind is refused', () {
      final json = {...findingToJson(contrastFinding), 'kind': 'manual'};
      expect(pathOf(findingFromJson(json)), r'$.kind');
    });

    test('a malformed fingerprint is refused', () {
      final json = {...findingToJson(contrastFinding), 'fingerprint': 'ABC'};
      expect(pathOf(findingFromJson(json)), r'$.fingerprint');
    });

    test('a score outside 0 to 1 is refused', () {
      final json = {...scoresToJson(sampleScores()), 'overall': 1.5};
      expect(pathOf(scoresFromJson(json)), r'$.overall');
    });

    test('a missing category score is refused', () {
      final json = scoresToJson(sampleScores());
      final categories = {...json['categories']! as Map<String, Object?>}
        ..remove('memory');
      expect(
        pathOf(scoresFromJson({...json, 'categories': categories})),
        r'$.categories.memory',
      );
    });

    test('a non-UTC timestamp is refused', () {
      final json = {
        ...reportMetadataToJson(sampleMetadata()),
        'timestamp': '2026-10-06T19:30:00+02:00',
      };
      expect(pathOf(reportMetadataFromJson(json)), r'$.timestamp');
    });

    test('a negative measurement weight is refused', () {
      final json = {...measurementToJson(lcpMeasurement), 'weight': -0.5};
      expect(pathOf(measurementFromJson(json)), r'$.weight');
    });

    test('a negative rule weight is refused', () {
      final json = {...ruleOutcomeToJson(labelOutcome), 'weight': -1};
      expect(pathOf(ruleOutcomeFromJson(json)), r'$.weight');
    });
  });

  group('immutability', () {
    test('report lists and maps cannot be changed', () {
      final report = sampleReport();
      expect(
        () => report.findings.add(contrastFinding),
        throwsUnsupportedError,
      );
      expect(report.ruleOutcomes.clear, throwsUnsupportedError);
      expect(report.measurements.clear, throwsUnsupportedError);
      expect(
        () => report.scores.categories[Category.memory] = 1,
        throwsUnsupportedError,
      );
      expect(report.metadata.toolVersions.clear, throwsUnsupportedError);
    });

    test('scores fill in every category', () {
      expect(
        Scores(categories: const {}, overall: null).categories.keys,
        Category.values,
      );
    });
  });
}
