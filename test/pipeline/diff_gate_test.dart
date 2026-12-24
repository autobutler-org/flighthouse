import 'package:flighthouse/flighthouse.dart';
import 'package:test/test.dart';

import '../model/samples.dart';

Finding findingWith(String seed, Severity severity) => (
  fingerprint: fingerprintOf(seed),
  source: Source.axe,
  category: Category.a11y,
  severity: severity,
  rule: 'rule-$seed',
  route: '/login',
  target: null,
  message: 'message $seed',
  kind: FindingKind.violation,
  helpUrl: null,
  metric: null,
);

Finding metricFindingWith(String seed, Severity severity) => (
  fingerprint: fingerprintOf(seed),
  source: Source.lighthouse,
  category: Category.perf,
  severity: severity,
  rule: 'rule-$seed',
  route: '/login',
  target: null,
  message: 'message $seed',
  kind: FindingKind.violation,
  helpUrl: null,
  metric: (name: 'rule-$seed', value: 1400, unit: MetricUnit.ms, title: null),
);

Finding findingFrom(Source source) => (
  fingerprint: fingerprintOf(source.id),
  source: source,
  category: Category.a11y,
  severity: Severity.moderate,
  rule: 'rule-${source.id}',
  route: '/login',
  target: null,
  message: 'message ${source.id}',
  kind: FindingKind.violation,
  helpUrl: null,
  metric: null,
);

Report reportWith({
  List<Finding> findings = const [],
  Map<Category, double?> categories = const {},
  double? overall,
}) => Report(
  metadata: sampleMetadata(),
  scores: Scores(categories: categories, overall: overall),
  findings: findings,
  ruleOutcomes: const [],
  measurements: const [],
);

BaselineDiff diffOf(Report report, Baseline baseline) => diffAgainstBaseline(
  report,
  baseline,
  baselinePath: 'flighthouse-baseline.json',
).fold((diff) => diff, (failure) => fail('$failure'));

GateConfig gateWith({
  Severity minSeverity = Severity.minor,
  double overallMaxDrop = 2,
  Map<Category, double> categoryMaxDrop = defaultCategoryMaxDrop,
  MetricFindingsGate metricFindings = MetricFindingsGate.score,
}) => GateConfig(
  minSeverity: minSeverity,
  overallMaxDrop: overallMaxDrop,
  categoryMaxDrop: categoryMaxDrop,
  metricFindings: metricFindings,
);

List<GateViolation> gateOf(
  Report baselineReport,
  Report report, {
  GateConfig? gate,
}) => evaluateGate(
  diffOf(report, baselineOf(baselineReport)),
  gate ?? gateWith(),
);

void main() {
  final kept = findingWith('kept', Severity.serious);
  final fixed = findingWith('fixed', Severity.critical);
  final added = findingWith('added', Severity.moderate);

  group('diffAgainstBaseline', () {
    final diff = diffOf(
      reportWith(findings: [kept, added]),
      baselineOf(reportWith(findings: [kept, fixed])),
    );

    test('splits new, persisting, and fixed findings by fingerprint', () {
      expect(diff.newFindings, [added]);
      expect(diff.persistingFindings, [kept]);
      expect(diff.fixedFindings, [baselineFindingOf(fixed)]);
    });

    test('a reworded message is not a new finding', () {
      final reworded = (
        fingerprint: kept.fingerprint,
        source: kept.source,
        category: kept.category,
        severity: kept.severity,
        rule: kept.rule,
        route: kept.route,
        target: kept.target,
        message: 'a new wording',
        kind: FindingKind.violation,
        helpUrl: null,
        metric: kept.metric,
      );
      final rewordedDiff = diffOf(
        reportWith(findings: [reworded]),
        baselineOf(reportWith(findings: [kept])),
      );
      expect(rewordedDiff.newFindings, isEmpty);
    });

    test('a new finding that carries a metric is still listed as new', () {
      final slow = metricFindingWith('slow', Severity.serious);
      final metricDiff = diffOf(
        reportWith(findings: [kept, slow]),
        baselineOf(reportWith(findings: [kept])),
      );
      expect(metricDiff.newFindings, [slow]);
      expect(metricDiff.persistingFindings, [kept]);
    });

    test('pairs every category score with its baseline', () {
      final scored = diffOf(
        reportWith(categories: {Category.a11y: 0.8}, overall: 0.8),
        baselineOf(
          reportWith(
            categories: {Category.a11y: 0.9, Category.perf: 0.7},
            overall: 0.85,
          ),
        ),
      );
      expect(scored.categoryScores[Category.a11y], (
        baseline: 0.9,
        current: 0.8,
      ));
      expect(scored.categoryScores[Category.perf], (
        baseline: 0.7,
        current: null,
      ));
      expect(scored.categoryScores.keys, Category.values);
      expect(scored.overallScore, (baseline: 0.85, current: 0.8));
    });

    test('refuses a baseline with another fingerprint scheme', () {
      final stale = Baseline(
        fingerprintVersion: 'v1',
        scores: Scores(categories: const {}, overall: null),
        findings: const [],
      );
      final failure = diffAgainstBaseline(
        reportWith(),
        stale,
        baselinePath: 'ci/baseline.json',
      ).fold((_) => fail('expected a failure'), (failure) => failure);
      expect(
        describe(failure),
        'baseline ci/baseline.json: it uses fingerprint scheme v1, this run '
        'uses v2. Run: flighthouse baseline --update',
      );
    });
  });

  group('evaluateGate on findings', () {
    test('passes when nothing is new', () {
      expect(
        gateOf(reportWith(findings: [kept]), reportWith(findings: [kept])),
        isEmpty,
      );
    });

    test('fixed findings never fail', () {
      expect(gateOf(reportWith(findings: [fixed]), reportWith()), isEmpty);
    });

    test('a new finding fails', () {
      final violations = gateOf(reportWith(), reportWith(findings: [added]));
      expect(violations, hasLength(1));
      expect(
        violations.single,
        isA<NewFindingViolation>().having(
          (violation) => violation.finding,
          'finding',
          added,
        ),
      );
    });

    test('a new finding that carries a metric never fails by itself', () {
      for (final severity in Severity.values) {
        expect(
          gateOf(
            reportWith(),
            reportWith(findings: [metricFindingWith('slow', severity)]),
            gate: gateWith(minSeverity: Severity.info),
          ),
          isEmpty,
          reason: severity.id,
        );
      }
    });

    test('a gate without metricFindings gates metric findings by score', () {
      expect(
        GateConfig(
          minSeverity: Severity.minor,
          overallMaxDrop: 2,
          categoryMaxDrop: defaultCategoryMaxDrop,
        ).metricFindings,
        MetricFindingsGate.score,
      );
    });

    test('metricFindings new fails a new metric finding by severity', () {
      final slow = metricFindingWith('slow', Severity.moderate);
      final gate = gateWith(metricFindings: MetricFindingsGate.newFinding);
      expect(
        gateOf(reportWith(), reportWith(findings: [slow]), gate: gate).single,
        isA<NewFindingViolation>().having(
          (violation) => violation.finding,
          'finding',
          slow,
        ),
      );
      expect(
        gateOf(
          reportWith(),
          reportWith(findings: [slow]),
          gate: gateWith(
            minSeverity: Severity.serious,
            metricFindings: MetricFindingsGate.newFinding,
          ),
        ),
        isEmpty,
      );
    });

    test('a new metric finding fails through its category score drop', () {
      final violations = gateOf(
        reportWith(categories: {Category.perf: 0.90}),
        reportWith(
          findings: [metricFindingWith('slow', Severity.serious)],
          categories: {Category.perf: 0.84},
        ),
      );
      expect(violations.single, isA<CategoryScoreDrop>());
    });

    test('a new finding without a metric fails from every source', () {
      for (final source in Source.values) {
        final finding = findingFrom(source);
        expect(
          gateOf(reportWith(), reportWith(findings: [finding])).single,
          isA<NewFindingViolation>().having(
            (violation) => violation.finding,
            'finding',
            finding,
          ),
          reason: source.id,
        );
      }
    });

    for (final (minimum, failing) in [
      (Severity.critical, [Severity.critical]),
      (Severity.serious, [Severity.critical, Severity.serious]),
      (
        Severity.minor,
        [
          Severity.critical,
          Severity.serious,
          Severity.moderate,
          Severity.minor,
        ],
      ),
      (Severity.info, Severity.values),
    ]) {
      test('minSeverity ${minimum.id} fails exactly $failing', () {
        final findings = [
          for (final severity in Severity.values)
            findingWith(severity.id, severity),
        ];
        final violations = gateOf(
          reportWith(),
          reportWith(findings: findings),
          gate: gateWith(minSeverity: minimum),
        );
        expect(
          violations.whereType<NewFindingViolation>().map(
            (violation) => violation.finding.severity,
          ),
          failing,
        );
      });
    }
  });

  group('evaluateGate on scores', () {
    test('a drop of exactly the allowed points passes', () {
      expect(
        gateOf(
          reportWith(categories: {Category.a11y: 0.90}, overall: 0.90),
          reportWith(categories: {Category.a11y: 0.88}, overall: 0.88),
        ),
        isEmpty,
      );
    });

    test('a drop past the allowed points fails', () {
      final violations = gateOf(
        reportWith(categories: {Category.a11y: 0.90}, overall: 0.90),
        reportWith(categories: {Category.a11y: 0.879}, overall: 0.90),
      );
      expect(violations, hasLength(1));
      final drop = violations.single as CategoryScoreDrop;
      expect(drop.category, Category.a11y);
      expect(drop.maxDrop, 2);
    });

    test('perf allows its own larger drop', () {
      expect(
        gateOf(
          reportWith(categories: {Category.perf: 0.90}),
          reportWith(categories: {Category.perf: 0.86}),
        ),
        isEmpty,
      );
      expect(
        gateOf(
          reportWith(categories: {Category.perf: 0.90}),
          reportWith(categories: {Category.perf: 0.84}),
        ).single,
        isA<CategoryScoreDrop>(),
      );
    });

    test('an overall drop fails on its own threshold', () {
      final violations = gateOf(
        reportWith(overall: 0.9),
        reportWith(overall: 0.85),
      );
      expect(violations.single, isA<OverallScoreDrop>());
    });

    test('an improvement passes', () {
      expect(
        gateOf(
          reportWith(categories: {Category.a11y: 0.5}, overall: 0.5),
          reportWith(categories: {Category.a11y: 0.9}, overall: 0.9),
        ),
        isEmpty,
      );
    });

    test('a category that stopped being measured fails', () {
      final violations = gateOf(
        reportWith(categories: {Category.a11y: 0.9, Category.perf: 0.9}),
        reportWith(categories: {Category.perf: 0.9}),
      );
      expect(
        violations.single,
        isA<CategoryNoLongerMeasured>().having(
          (violation) => violation.category,
          'category',
          Category.a11y,
        ),
      );
    });

    test('an overall score that disappeared fails', () {
      expect(
        gateOf(reportWith(overall: 0.9), reportWith()).single,
        isA<OverallNoLongerMeasured>(),
      );
    });

    test('a newly measured category passes', () {
      expect(
        gateOf(reportWith(), reportWith(categories: {Category.memory: 0.1})),
        isEmpty,
      );
    });
  });

  test('violations come in a stable order', () {
    final violations = gateOf(
      reportWith(
        categories: {Category.a11y: 0.9, Category.perf: 0.9},
        overall: 0.9,
      ),
      reportWith(
        findings: [added],
        categories: {Category.perf: 0.5},
        overall: 0.5,
      ),
    );
    expect(violations.map((violation) => violation.runtimeType), [
      NewFindingViolation,
      CategoryNoLongerMeasured,
      CategoryScoreDrop,
      OverallScoreDrop,
    ]);
    expect(violations.clear, throwsUnsupportedError);
  });

  group('describeViolation', () {
    test('a new finding is one line with its selector and short reason', () {
      final finding = (
        fingerprint: fingerprintOf('contrast'),
        source: Source.axe,
        category: Category.a11y,
        severity: Severity.serious,
        rule: 'color-contrast',
        route: '/terms',
        target: '.quark-wordmark',
        message:
            'Elements must meet minimum color contrast ratio '
            'thresholds\nFix any of the following:\n  Element background '
            'could not be determined\n[".quark-wordmark"]\n'
            '<div class="quark-wordmark" style="color: red">Quark</div>',
        kind: FindingKind.needsReview,
        helpUrl: null,
        metric: null,
      );
      expect(
        describeViolation(NewFindingViolation(finding)),
        'new serious a11y finding on /terms: color-contrast at '
        '.quark-wordmark: Needs review: Elements must meet minimum color '
        'contrast ratio thresholds',
      );
    });

    test('a new finding prints an axe target as a plain selector', () {
      final finding = (
        fingerprint: fingerprintOf('label'),
        source: Source.axe,
        category: Category.a11y,
        severity: Severity.critical,
        rule: 'label',
        route: '/photos',
        target: '["flutter-view > input[aria-label=\\"photo\\"]"]',
        message: 'Form elements must have labels',
        kind: FindingKind.violation,
        helpUrl: null,
        metric: null,
      );
      expect(
        describeViolation(NewFindingViolation(finding)),
        'new critical a11y finding on /photos: label at '
        'flutter-view > input[aria-label="photo"]: Form elements must have '
        'labels',
      );
    });

    test('a score drop prints points the way the score line does', () {
      expect(
        describeViolation(
          const CategoryScoreDrop(
            category: Category.perf,
            baseline: 0.9,
            current: 0.745,
            maxDrop: 5,
          ),
        ),
        'perf score dropped from 90 to 74.5, more than the allowed 5 points',
      );
      expect(formatPoints(74.5), '74.5');
      expect(formatPoints(100), '100');
      expect(formatPoints(83.44), '83.4');
    });

    test('describes each case in one line', () {
      expect(
        describeViolation(NewFindingViolation(added)),
        'new moderate a11y finding on /login: rule-added: message added',
      );
      expect(
        describeViolation(
          const CategoryScoreDrop(
            category: Category.perf,
            baseline: 0.9,
            current: 0.8,
            maxDrop: 5,
          ),
        ),
        'perf score dropped from 90 to 80, more than the allowed 5 points',
      );
      expect(
        describeViolation(
          const OverallScoreDrop(baseline: 0.9, current: 0.8, maxDrop: 2),
        ),
        'overall score dropped from 90 to 80, more than the allowed 2 points',
      );
      expect(
        describeViolation(const CategoryNoLongerMeasured(Category.memory)),
        'memory was measured in the baseline but not in this run',
      );
      expect(
        describeViolation(const OverallNoLongerMeasured()),
        'the baseline had an overall score but nothing was scored in this run',
      );
    });
  });
}
