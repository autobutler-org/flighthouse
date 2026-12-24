import 'dart:convert';
import 'dart:io';

import 'package:flighthouse/flighthouse.dart';
import 'package:flighthouse/src/render/html_renderer.dart'
    show
        escapeHtml,
        formatNumber,
        formatValue,
        metricTitle,
        readableTimestamp,
        scoreBand;
import 'package:test/test.dart';

import '../model/samples.dart';

const goldenDir = 'test/fixtures/render';
final updateGoldens = Platform.environment['FLIGHTHOUSE_UPDATE_GOLDENS'] == '1';

double? scoreWithoutConfig(Measurement measurement) =>
    measurementScore(measurement, const {});

void expectGolden(String name, String actual) {
  final file = File('$goldenDir/$name');
  if (updateGoldens) {
    file.writeAsStringSync(actual);
  }
  expect(actual, file.readAsStringSync(), reason: 'golden $name is stale');
}

Finding withMessage(Finding finding, String message) => (
  fingerprint: finding.fingerprint,
  source: finding.source,
  category: finding.category,
  severity: finding.severity,
  rule: finding.rule,
  route: finding.route,
  target: finding.target,
  message: message,
  kind: FindingKind.violation,
  helpUrl: null,
  metric: finding.metric,
);

Finding withFingerprint(Finding finding, String seed) => (
  fingerprint: fingerprintOf(seed),
  source: finding.source,
  category: finding.category,
  severity: finding.severity,
  rule: finding.rule,
  route: finding.route,
  target: finding.target,
  message: finding.message,
  kind: FindingKind.violation,
  helpUrl: null,
  metric: finding.metric,
);

BaselineDiff diffOf(Report current, Report accepted) => diffAgainstBaseline(
  current,
  baselineOf(accepted),
  baselinePath: 'flighthouse-baseline.json',
).fold((diff) => diff, (failure) => fail('$failure'));

BaselineDiff sampleDiff(Report report) =>
    diffOf(report, sampleReport(findings: [slowFrameFinding, fixedFinding]));

Report reportScoring(double perf) => Report(
  metadata: sampleMetadata(),
  scores: Scores(categories: {Category.perf: perf}, overall: perf),
  findings: const [],
  ruleOutcomes: const [],
  measurements: const [],
);

String comparisonSection(String document) => document
    .split('<section aria-labelledby="baseline-heading">')[1]
    .split('</section>')
    .first;

final Finding fixedFinding = (
  fingerprint: fingerprintOf('fixed-label'),
  source: Source.axe,
  category: Category.a11y,
  severity: Severity.critical,
  rule: 'button-name',
  route: '/settings',
  target: null,
  message: 'Buttons must have discernible text',
  kind: FindingKind.violation,
  helpUrl: null,
  metric: null,
);

const Measurement insightMeasurement = (
  source: Source.lighthouse,
  category: Category.perf,
  route: '/login',
  metric: (
    name: 'cache-insight',
    value: 0,
    unit: MetricUnit.score,
    title: null,
  ),
  weight: 0,
  toolScore: 0,
);

const Measurement byteMeasurement = (
  source: Source.lighthouse,
  category: Category.perf,
  route: '/login',
  metric: (
    name: 'total-byte-weight',
    value: 1572864,
    unit: MetricUnit.bytes,
    title: null,
  ),
  weight: 0,
  toolScore: 0.95,
);

void main() {
  final report = sampleReport();

  group('renderJson', () {
    test('is the canonical JSON, indented, with a trailing newline', () {
      final rendered = renderJson(report);
      expect(rendered, endsWith('}\n'));
      expect(rendered, contains('\n  "schemaVersion": 2,'));
      expect(jsonDecode(rendered), reportToJson(report));
    });

    test('matches its golden', () {
      expectGolden('report.json', renderJson(report));
    });
  });

  group('renderHtml', () {
    final html = renderHtml(report, measurementScoreOf: scoreWithoutConfig);
    final withDiff = renderHtml(
      report,
      diff: sampleDiff(report),
      measurementScoreOf: scoreWithoutConfig,
    );

    test('is a complete document with a language', () {
      expect(html, startsWith('<!doctype html>\n<html lang="en">'));
      expect(html, contains('<title>quark flighthouse report</title>'));
      expect(html, endsWith('</html>\n'));
    });

    test('loads nothing external and runs no script', () {
      for (final document in [html, withDiff]) {
        expect(document, isNot(contains('<script')));
        expect(document, isNot(contains('<link')));
        expect(document, isNot(contains('src=')));
        expect(document, isNot(matches(RegExp('(?<!<a )href="(?!#)'))));
        expect(
          document,
          isNot(
            matches(
              RegExp('<a href="(?!#)[^"]*"(?! rel="noopener noreferrer")'),
            ),
          ),
        );
        expect(document, isNot(contains('@import')));
        expect(document, isNot(contains('url(')));
      }
    });

    test('labels every gauge with text, not color alone', () {
      expect(
        html,
        contains(
          '<span class="visually-hidden">Overall score: </span>80</span>',
        ),
      );
      expect(
        html,
        contains(
          '<span class="visually-hidden">Accessibility score: </span>82</span>',
        ),
      );
      expect(
        html,
        contains('<span class="visually-hidden">Memory score: </span>n/a'),
      );
      expect(RegExp('<svg[^>]*aria-hidden="true"').allMatches(html).length, 6);
    });

    test('says which categories were not measured', () {
      expect(
        html,
        contains(
          'Not measured, so left out of the overall score: '
          'Memory, Best practices.',
        ),
      );
    });

    test('escapes everything that came from tools or config', () {
      final hostile = renderHtml(
        sampleReport(
          findings: [
            withMessage(contrastFinding, '<img src=x onerror=alert(1)>&"'),
          ],
        ),
        measurementScoreOf: scoreWithoutConfig,
      );
      expect(hostile, isNot(contains('<img')));
      expect(
        hostile,
        contains('&lt;img src=x onerror=alert(1)&gt;&amp;&quot;'),
      );
      expect(hostile, contains('flt-semantics[role=&quot;button&quot;]'));
    });

    test('groups findings by category and severity', () {
      expect(html, contains('<h3>Accessibility (1)</h3>'));
      expect(html, contains('<summary>Serious (1, 1 to review)</summary>'));
      expect(html, contains('<h3>Responsiveness (1)</h3>'));
      expect(html, contains('<summary>Moderate (1)</summary>'));
      expect(
        html,
        contains('<p class="detail">frame_build_time_p90: 12.5 ms</p>'),
      );
    });

    test('links each finding that has a help URL once', () {
      expect(RegExp('Learn more').allMatches(html), hasLength(1));
      expect(
        html,
        contains('<a href="${escapeHtml(contrastFinding.helpUrl!)}" '),
      );
    });

    test('marks only needs-review findings', () {
      const badge = '<span class="badge needs-review">Needs review</span>';
      expect(
        html,
        contains('<span class="badge severity-serious">Serious</span> $badge'),
      );
      expect(
        html,
        isNot(
          contains(
            '<span class="badge severity-moderate">Moderate</span> $badge',
          ),
        ),
      );
    });

    test('marks unscored measurements', () {
      expect(html, contains('<td>12.5 ms</td><td>not scored</td>'));
      expect(html, contains('<td>1,800 ms</td><td>92</td>'));
    });

    test('without a diff there is no baseline section or new badge', () {
      expect(html, isNot(contains('Compared with the baseline')));
      expect(html, isNot(contains('class="badge new"')));
    });

    test('with a diff it flags new findings and lists fixed ones', () {
      expect(withDiff, contains('Compared with the baseline'));
      expect(withDiff, contains('<li><strong>1</strong> new</li>'));
      expect(withDiff, contains('<li><strong>1</strong> fixed</li>'));
      expect(withDiff, contains('<li><strong>1</strong> unchanged</li>'));
      expect('class="badge new"'.allMatches(withDiff).length, 1);
      expect(withDiff, contains('Fixed since the baseline (1)'));
      expect(withDiff, contains('flighthouse baseline --update'));
      expect(
        withDiff,
        contains(
          '<tr><th scope="row">Overall</th><td>80 to 80 (no change)</td></tr>',
        ),
      );
    });

    test('links every new and fixed finding to its full entry', () {
      final newFindings = [
        contrastFinding,
        withFingerprint(contrastFinding, 'second-contrast'),
        withFingerprint(
          withMessage(slowFrameFinding, 'Slow <b>frames</b>\nand details'),
          'slow-scroll',
        ),
      ];
      final fixed = [
        fixedFinding,
        withFingerprint(fixedFinding, 'second-fixed-label'),
      ];
      final current = sampleReport(
        findings: [slowFrameFinding, ...newFindings],
      );
      final document = renderHtml(
        current,
        diff: diffOf(
          current,
          sampleReport(findings: [slowFrameFinding, ...fixed]),
        ),
        measurementScoreOf: scoreWithoutConfig,
      );
      final targets = [
        for (final match in RegExp(
          'href="#([^"]*)"',
        ).allMatches(comparisonSection(document)))
          match.group(1)!,
      ];
      final ids = [
        for (final match in RegExp(' id="([^"]*)"').allMatches(document))
          match.group(1)!,
      ];
      expect(
        targets,
        unorderedEquals([
          for (final finding in newFindings) 'finding-${finding.fingerprint}',
          for (final finding in fixed) 'fixed-${finding.fingerprint}',
        ]),
      );
      expect(ids.toSet(), hasLength(ids.length));
      expect(ids, containsAll(targets));
      expect(
        comparisonSection(document),
        contains(
          '<li><span class="badge severity-moderate">Moderate</span> '
          '<a href="#finding-${fingerprintOf('slow-scroll')}">'
          '<code>frame-budget</code> on '
          '<code>${escapeHtml('/photos')}</code></a>: '
          '${escapeHtml('Slow <b>frames</b>')}</li>',
        ),
      );
    });

    test('lists the most severe new findings first', () {
      final critical = withFingerprint(fixedFinding, 'new-critical');
      final current = sampleReport(
        findings: [slowFrameFinding, contrastFinding, critical],
      );
      final section = comparisonSection(
        renderHtml(
          current,
          diff: diffOf(current, sampleReport(findings: const [])),
          measurementScoreOf: scoreWithoutConfig,
        ),
      );
      expect(
        [
          for (final match in RegExp(
            'href="#finding-([^"]*)"',
          ).allMatches(section))
            match.group(1),
        ],
        [
          critical.fingerprint,
          contrastFinding.fingerprint,
          slowFrameFinding.fingerprint,
        ],
      );
    });

    test('lists nothing when no finding is new or fixed', () {
      final section = comparisonSection(
        renderHtml(
          report,
          diff: diffOf(report, report),
          measurementScoreOf: scoreWithoutConfig,
        ),
      );
      expect(section, isNot(contains('href=')));
      expect(section, isNot(contains('<details')));
    });

    test('shows the scores that the gate prints', () {
      final current = reportScoring(0.67689);
      final diff = diffOf(current, reportScoring(0.9));
      final document = renderHtml(
        current,
        diff: diff,
        measurementScoreOf: scoreWithoutConfig,
      );
      expect(
        evaluateGate(
          diff,
          GateConfig(
            minSeverity: Severity.minor,
            overallMaxDrop: 2,
            categoryMaxDrop: const {},
          ),
        ).map(describeViolation),
        contains(startsWith('perf score dropped from 90 to 67.7,')),
      );
      expect(
        document,
        contains(
          '<tr><th scope="row">Performance</th><td>90 to 67.7 (-22.3)</td></tr>',
        ),
      );
      expect(
        document,
        contains(
          '<span class="visually-hidden">Performance score: </span>67.7</span>',
        ),
      );
    });

    test('has the sections the quickstart lists', () {
      final quickstart = File('docs/quickstart-web.md').readAsStringSync();
      final listed = quickstart
          .split('has these sections:\n\n')[1]
          .split('\n\n')
          .first;
      expect(
        [
          for (final match in RegExp(
            r'^- \*\*(.+?)\*\*',
            multiLine: true,
          ).allMatches(listed))
            match.group(1),
        ],
        [
          for (final match in RegExp(
            '<h2[^>]*>([^<]*)</h2>',
          ).allMatches(withDiff))
            match.group(1)!.replaceFirst(RegExp(r' \(\d+\)$'), ''),
        ],
      );
    });

    test('does not depend on finding order', () {
      expect(
        renderHtml(
          sampleReport(findings: [slowFrameFinding, contrastFinding]),
          measurementScoreOf: scoreWithoutConfig,
        ),
        html,
      );
    });

    test('says so when there are no findings', () {
      expect(
        renderHtml(
          sampleReport(findings: const []),
          measurementScoreOf: scoreWithoutConfig,
        ),
        contains('<p>No findings.</p>'),
      );
    });

    test('keeps a multi-line message as a headline and its details', () {
      final multiLine = renderHtml(
        sampleReport(
          findings: [
            withMessage(contrastFinding, 'Fix this\nFirst reason\n<b>el'),
          ],
        ),
        measurementScoreOf: scoreWithoutConfig,
      );
      expect(
        multiLine,
        contains(
          '<p class="message">Fix this</p>'
          '<pre class="message-detail">First reason\n&lt;b&gt;el</pre>',
        ),
      );
      expect(
        html,
        contains('<p class="message">${contrastFinding.message}</p>'),
      );
      expect(html, isNot(contains('<pre class="message-detail">')));
    });

    test('explains the score scale, the bands, and each category', () {
      expect(html, contains('Scores run from 0 to 100'));
      expect(html, contains('<span class="badge band-pass">90 to 100</span>'));
      expect(
        html,
        contains('<span class="badge band-average">50 to under 90</span>'),
      );
      expect(
        html,
        contains('<span class="badge band-fail">0 to under 50</span>'),
      );
      expect(
        html,
        contains(
          '<dt>Accessibility</dt><dd>Whether people who use a screen reader',
        ),
      );
      expect(html, contains('Measured by axe in this run.</dd>'));
      expect(html, contains('<dt>Memory</dt><dd>'));
      expect(html, contains('Not measured in this run.</dd>'));
    });

    test('says what each tool that fed the report measures', () {
      expect(
        html,
        contains('<li><strong>axe</strong> 4.10.3: accessibility rules'),
      );
      expect(html, contains('<li><strong>Lighthouse</strong> 12.8.0: '));
      expect(html, contains('Feeds Performance.</li>'));
    });

    test('explains needs-review results and the baseline terms', () {
      expect(html, contains('Needs review'));
      expect(html, contains('do not lower the score'));
      expect(withDiff, contains('The baseline is'));
      expect(withDiff, contains('<dt>Unchanged</dt>'));
    });

    test('shows the timestamp as a readable date', () {
      expect(
        html,
        contains(
          '<time datetime="2026-10-06T19:30:00.000Z">'
          '6 October 2026, 19:30 UTC</time>',
        ),
      );
    });

    test('titles measurements and lists the worst score first', () {
      final measured = renderHtml(
        sampleReport(
          measurements: [
            lcpMeasurement,
            frameMeasurement,
            insightMeasurement,
            byteMeasurement,
          ],
        ),
        measurementScoreOf: scoreWithoutConfig,
      );
      final rows = RegExp('<tr><td>([^<]*)<br><code>')
          .allMatches(measured)
          .map((match) => match.group(1))
          .toList();
      expect(rows, [
        'Cache insight',
        'Largest Contentful Paint',
        'Total byte weight',
        'Frame build time p90',
      ]);
      expect(measured, contains('<td>0 of 100</td><td>0</td>'));
      expect(measured, contains('<td>1,800 ms</td><td>92</td>'));
      expect(measured, contains('<td>1.5 MiB</td>'));
    });

    test('wraps every table so it scrolls on its own', () {
      for (final document in [html, withDiff]) {
        expect(
          '<table'.allMatches(document).length,
          '<div class="table-wrap" role="region" tabindex="0"'
              .allMatches(document)
              .length,
        );
      }
    });

    test('prints every section, including closed groups', () {
      expect(html, contains('@media print'));
      expect(html, contains('::details-content'));
    });

    test('matches its goldens', () {
      expectGolden('report.html', html);
      expectGolden('report-with-baseline.html', withDiff);
    });
  });

  group('helpers', () {
    test('score bands follow Lighthouse', () {
      expect(scoreBand(1), 'pass');
      expect(scoreBand(0.9), 'pass');
      expect(scoreBand(0.89), 'average');
      expect(scoreBand(0.5), 'average');
      expect(scoreBand(0.49), 'fail');
      expect(scoreBand(null), 'none');
    });

    test('numbers group thousands and drop trailing zeros', () {
      expect(formatNumber(1234567), '1,234,567');
      expect(formatNumber(12.5), '12.5');
      expect(formatNumber(0.125), '0.13');
      expect(formatNumber(2.004), '2');
      expect(formatNumber(999), '999');
    });

    test('values read in their unit', () {
      expect(
        formatValue((
          name: 'x',
          value: 512,
          unit: MetricUnit.bytes,
          title: null,
        )),
        '512 bytes',
      );
      expect(
        formatValue((
          name: 'x',
          value: 2048,
          unit: MetricUnit.bytes,
          title: null,
        )),
        '2 KiB',
      );
      expect(
        formatValue((name: 'x', value: 1, unit: MetricUnit.score, title: null)),
        '100 of 100',
      );
      expect(
        formatValue((
          name: 'x',
          value: 100,
          unit: MetricUnit.count,
          title: null,
        )),
        '100',
      );
      expect(
        formatValue((
          name: 'x',
          value: 0.25,
          unit: MetricUnit.ratio,
          title: null,
        )),
        '0.25',
      );
    });

    test('metric ids become sentence-case titles', () {
      expect(
        metricTitle('largest-contentful-paint'),
        'Largest contentful paint',
      );
      expect(metricTitle('frame_build_time_p90'), 'Frame build time p90');
      expect(metricTitle('--'), '--');
    });

    test('timestamps read as a UTC date and time', () {
      expect(
        readableTimestamp(DateTime.utc(2026, 1, 2, 3, 4)),
        '2 January 2026, 03:04 UTC',
      );
    });

    test('escapeHtml escapes markup and quotes', () {
      expect(escapeHtml('<a href="x">\'&</a>'), isNot(contains('<')));
      expect(escapeHtml('a & b'), 'a &amp; b');
    });
  });
}
