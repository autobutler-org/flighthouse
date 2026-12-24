import '../result/failure.dart';
import '../result/result.dart';
import 'enums.dart';
import 'json_decode.dart';
import 'model_decoders.dart';
import 'observations.dart';
import 'report.dart';

Decoded<int> _decodeSchemaVersion(Object? json, String path) => switch (json) {
  final int version when readableSchemaVersions.contains(version) => Ok(
    version,
  ),
  _ => mismatch(
    path,
    'schema version ${readableSchemaVersions.join(' or ')}',
    json,
  ),
};

bool _hasHelpFields(int version) => version >= 2;

/// Encodes [metric] as JSON.
Map<String, Object?> metricToJson(Metric metric) => {
  'name': metric.name,
  'value': metric.value,
  'unit': metric.unit.id,
  'title': metric.title,
};

/// Decodes a [Metric], naming the JSON path of the first problem.
Result<Metric, SchemaFailure> metricFromJson(
  Object? json, [
  String path = rootPath,
]) => _metricDecoder(currentSchemaVersion)(json, path);

Decoder<Metric> _metricDecoder(int version) =>
    (json, path) =>
        readObject(json, path, [
          'name',
          'value',
          'unit',
          if (_hasHelpFields(version)) 'title',
        ]).flatMap(
          (object) => switch ((
            readField(object, 'name', path, decodeNonEmptyString),
            readField(object, 'value', path, decodeNumber),
            readField(object, 'unit', path, decodeUnit),
            _hasHelpFields(version)
                ? readField(object, 'title', path, nullable(decodeString))
                : const Ok<String?, SchemaFailure>(null),
          )) {
            (
              Ok(value: final name),
              Ok(value: final value),
              Ok(value: final unit),
              Ok(value: final title),
            ) =>
              Ok((name: name, value: value, unit: unit, title: title)),
            (final name, final value, final unit, final title) => Err(
              firstError([name, value, unit, title]),
            ),
          },
        );

/// Encodes [finding] as JSON.
Map<String, Object?> findingToJson(Finding finding) => {
  'fingerprint': finding.fingerprint,
  'source': finding.source.id,
  'category': finding.category.id,
  'severity': finding.severity.id,
  'rule': finding.rule,
  'route': finding.route,
  'target': finding.target,
  'message': finding.message,
  'kind': finding.kind.id,
  'helpUrl': finding.helpUrl,
  'metric': switch (finding.metric) {
    final metric? => metricToJson(metric),
    null => null,
  },
};

/// Decodes a [Finding], naming the JSON path of the first problem.
Result<Finding, SchemaFailure> findingFromJson(
  Object? json, [
  String path = rootPath,
]) => _findingDecoder(currentSchemaVersion)(json, path);

Decoder<Finding> _findingDecoder(int version) =>
    (json, path) =>
        readObject(json, path, [
          'fingerprint',
          'source',
          'category',
          'severity',
          'rule',
          'route',
          'target',
          'message',
          if (_hasHelpFields(version)) ...['kind', 'helpUrl'],
          'metric',
        ]).flatMap(
          (object) => switch ((
            readField(object, 'fingerprint', path, decodeFingerprint),
            readField(object, 'source', path, decodeSource),
            readField(object, 'category', path, decodeCategory),
            readField(object, 'severity', path, decodeSeverity),
            readField(object, 'rule', path, decodeNonEmptyString),
            readField(object, 'route', path, decodeString),
            readField(object, 'target', path, nullable(decodeString)),
            readField(object, 'message', path, decodeString),
            _hasHelpFields(version)
                ? readField(object, 'kind', path, decodeKind)
                : const Ok<FindingKind, SchemaFailure>(FindingKind.violation),
            _hasHelpFields(version)
                ? readField(object, 'helpUrl', path, nullable(decodeWebUrl))
                : const Ok<String?, SchemaFailure>(null),
            readField(
              object,
              'metric',
              path,
              nullable(_metricDecoder(version)),
            ),
          )) {
            (
              Ok(value: final fingerprint),
              Ok(value: final source),
              Ok(value: final category),
              Ok(value: final severity),
              Ok(value: final rule),
              Ok(value: final route),
              Ok(value: final target),
              Ok(value: final message),
              Ok(value: final kind),
              Ok(value: final helpUrl),
              Ok(value: final metric),
            ) =>
              Ok((
                fingerprint: fingerprint,
                source: source,
                category: category,
                severity: severity,
                rule: rule,
                route: route,
                target: target,
                message: message,
                kind: kind,
                helpUrl: helpUrl,
                metric: metric,
              )),
            (
              final fingerprint,
              final source,
              final category,
              final severity,
              final rule,
              final route,
              final target,
              final message,
              final kind,
              final helpUrl,
              final metric,
            ) =>
              Err(
                firstError([
                  fingerprint,
                  source,
                  category,
                  severity,
                  rule,
                  route,
                  target,
                  message,
                  kind,
                  helpUrl,
                  metric,
                ]),
              ),
          },
        );

/// Encodes [outcome] as JSON.
Map<String, Object?> ruleOutcomeToJson(RuleOutcome outcome) => {
  'source': outcome.source.id,
  'category': outcome.category.id,
  'rule': outcome.rule,
  'route': outcome.route,
  'weight': outcome.weight,
  'passed': outcome.passed,
};

/// Decodes a [RuleOutcome], naming the JSON path of the first problem.
Result<RuleOutcome, SchemaFailure> ruleOutcomeFromJson(
  Object? json, [
  String path = rootPath,
]) =>
    readObject(json, path, const [
      'source',
      'category',
      'rule',
      'route',
      'weight',
      'passed',
    ]).flatMap(
      (object) => switch ((
        readField(object, 'source', path, decodeSource),
        readField(object, 'category', path, decodeCategory),
        readField(object, 'rule', path, decodeNonEmptyString),
        readField(object, 'route', path, decodeString),
        readField(object, 'weight', path, decodeNonNegative),
        readField(object, 'passed', path, decodeBool),
      )) {
        (
          Ok(value: final source),
          Ok(value: final category),
          Ok(value: final rule),
          Ok(value: final route),
          Ok(value: final weight),
          Ok(value: final passed),
        ) =>
          Ok((
            source: source,
            category: category,
            rule: rule,
            route: route,
            weight: weight,
            passed: passed,
          )),
        (
          final source,
          final category,
          final rule,
          final route,
          final weight,
          final passed,
        ) =>
          Err(firstError([source, category, rule, route, weight, passed])),
      },
    );

/// Encodes [measurement] as JSON.
Map<String, Object?> measurementToJson(Measurement measurement) => {
  'source': measurement.source.id,
  'category': measurement.category.id,
  'route': measurement.route,
  'metric': metricToJson(measurement.metric),
  'weight': measurement.weight,
  'toolScore': measurement.toolScore,
};

/// Decodes a [Measurement], naming the JSON path of the first problem.
Result<Measurement, SchemaFailure> measurementFromJson(
  Object? json, [
  String path = rootPath,
]) => _measurementDecoder(currentSchemaVersion)(json, path);

Decoder<Measurement> _measurementDecoder(int version) =>
    (json, path) =>
        readObject(json, path, const [
          'source',
          'category',
          'route',
          'metric',
          'weight',
          'toolScore',
        ]).flatMap(
          (object) => switch ((
            readField(object, 'source', path, decodeSource),
            readField(object, 'category', path, decodeCategory),
            readField(object, 'route', path, decodeString),
            readField(object, 'metric', path, _metricDecoder(version)),
            readField(object, 'weight', path, decodeNonNegative),
            readField(object, 'toolScore', path, nullable(decodeUnitInterval)),
          )) {
            (
              Ok(value: final source),
              Ok(value: final category),
              Ok(value: final route),
              Ok(value: final metric),
              Ok(value: final weight),
              Ok(value: final toolScore),
            ) =>
              Ok((
                source: source,
                category: category,
                route: route,
                metric: metric,
                weight: weight,
                toolScore: toolScore,
              )),
            (
              final source,
              final category,
              final route,
              final metric,
              final weight,
              final toolScore,
            ) =>
              Err(
                firstError([
                  source,
                  category,
                  route,
                  metric,
                  weight,
                  toolScore,
                ]),
              ),
          },
        );

/// Encodes [metadata] as JSON, with tool versions in [Source] order.
Map<String, Object?> reportMetadataToJson(ReportMetadata metadata) => {
  'app': metadata.app,
  'commit': metadata.commit,
  'timestamp': metadata.timestamp.toIso8601String(),
  'flighthouseVersion': metadata.flighthouseVersion,
  'toolVersions': {
    for (final MapEntry(:key, :value) in metadata.toolVersions.entries)
      key.id: value,
  },
};

/// Decodes [ReportMetadata], naming the JSON path of the first problem.
Result<ReportMetadata, SchemaFailure> reportMetadataFromJson(
  Object? json, [
  String path = rootPath,
]) =>
    readObject(json, path, const [
      'app',
      'commit',
      'timestamp',
      'flighthouseVersion',
      'toolVersions',
    ]).flatMap(
      (object) => switch ((
        readField(object, 'app', path, decodeNonEmptyString),
        readField(object, 'commit', path, nullable(decodeNonEmptyString)),
        readField(object, 'timestamp', path, decodeUtcTimestamp),
        readField(object, 'flighthouseVersion', path, decodeNonEmptyString),
        readField(
          object,
          'toolVersions',
          path,
          keyedDecoder(
            Source.values,
            sourceId,
            decodeNonEmptyString,
            requireAll: false,
          ),
        ),
      )) {
        (
          Ok(value: final app),
          Ok(value: final commit),
          Ok(value: final timestamp),
          Ok(value: final flighthouseVersion),
          Ok(value: final toolVersions),
        ) =>
          Ok(
            ReportMetadata(
              app: app,
              commit: commit,
              timestamp: timestamp,
              flighthouseVersion: flighthouseVersion,
              toolVersions: toolVersions,
            ),
          ),
        (
          final app,
          final commit,
          final timestamp,
          final flighthouseVersion,
          final toolVersions,
        ) =>
          Err(
            firstError([
              app,
              commit,
              timestamp,
              flighthouseVersion,
              toolVersions,
            ]),
          ),
      },
    );

/// Encodes [scores] as JSON, with every category present in [Category] order.
Map<String, Object?> scoresToJson(Scores scores) => {
  'overall': scores.overall,
  'categories': {
    for (final MapEntry(:key, :value) in scores.categories.entries)
      key.id: value,
  },
};

/// Decodes [Scores], naming the JSON path of the first problem.
Result<Scores, SchemaFailure> scoresFromJson(
  Object? json, [
  String path = rootPath,
]) => readObject(json, path, const ['overall', 'categories']).flatMap(
  (object) => switch ((
    readField(object, 'overall', path, nullable(decodeUnitInterval)),
    readField(
      object,
      'categories',
      path,
      keyedDecoder(Category.values, categoryId, nullable(decodeUnitInterval)),
    ),
  )) {
    (Ok(value: final overall), Ok(value: final categories)) => Ok(
      Scores(categories: categories, overall: overall),
    ),
    (final overall, final categories) => Err(firstError([overall, categories])),
  },
);

typedef _SortKey = List<Object>;

int _compareKeyPart(Object left, Object right) => switch ((left, right)) {
  (final num left, final num right) => left.compareTo(right),
  (final String left, final String right) => left.compareTo(right),
  _ => throw ArgumentError('sort key parts differ in type: $left, $right'),
};

int _compareKeys(_SortKey left, _SortKey right) => Iterable.generate(
  left.length,
  (index) => _compareKeyPart(left[index], right[index]),
).firstWhere((comparison) => comparison != 0, orElse: () => 0);

_SortKey _ruleOutcomeKey(RuleOutcome outcome) => [
  outcome.source.index,
  outcome.rule,
  outcome.route,
  outcome.category.index,
  outcome.weight,
  outcome.passed ? 1 : 0,
];

_SortKey _measurementKey(Measurement measurement) => [
  measurement.source.index,
  measurement.route,
  measurement.metric.name,
  measurement.category.index,
  measurement.metric.unit.index,
  measurement.metric.value,
  measurement.weight,
  measurement.toolScore ?? -1,
];

_SortKey _findingKey(Finding finding) => [
  finding.fingerprint,
  finding.severity.index,
  finding.kind.index,
  finding.message,
];

List<T> _sortedBy<T>(List<T> items, _SortKey Function(T item) keyOf) =>
    [...items]..sort((left, right) => _compareKeys(keyOf(left), keyOf(right)));

/// Encodes [report] as canonical JSON.
///
/// Keys have a fixed order and every list is sorted, so the same report
/// always encodes to the same JSON.
Map<String, Object?> reportToJson(Report report) => {
  'schemaVersion': currentSchemaVersion,
  'metadata': reportMetadataToJson(report.metadata),
  'scores': scoresToJson(report.scores),
  'findings': [
    for (final finding in _sortedBy(report.findings, _findingKey))
      findingToJson(finding),
  ],
  'ruleOutcomes': [
    for (final outcome in _sortedBy(report.ruleOutcomes, _ruleOutcomeKey))
      ruleOutcomeToJson(outcome),
  ],
  'measurements': [
    for (final measurement in _sortedBy(report.measurements, _measurementKey))
      measurementToJson(measurement),
  ],
};

/// Decodes a [Report], naming the JSON path of the first problem.
///
/// Every version in [readableSchemaVersions] is read, and any other is refused.
/// A version 1 report has no help links or metric titles, and its findings are
/// all [FindingKind.violation].
Result<Report, SchemaFailure> reportFromJson(
  Object? json, [
  String path = rootPath,
]) =>
    readObject(json, path, const [
      'schemaVersion',
      'metadata',
      'scores',
      'findings',
      'ruleOutcomes',
      'measurements',
    ]).flatMap(
      (object) => readField(object, 'schemaVersion', path, _decodeSchemaVersion)
          .flatMap(
            (version) => switch ((
              readField(object, 'metadata', path, reportMetadataFromJson),
              readField(object, 'scores', path, scoresFromJson),
              readField(
                object,
                'findings',
                path,
                listDecoder(_findingDecoder(version)),
              ),
              readField(
                object,
                'ruleOutcomes',
                path,
                listDecoder(ruleOutcomeFromJson),
              ),
              readField(
                object,
                'measurements',
                path,
                listDecoder(_measurementDecoder(version)),
              ),
            )) {
              (
                Ok(value: final metadata),
                Ok(value: final scores),
                Ok(value: final findings),
                Ok(value: final ruleOutcomes),
                Ok(value: final measurements),
              ) =>
                Ok(
                  Report(
                    metadata: metadata,
                    scores: scores,
                    findings: findings,
                    ruleOutcomes: ruleOutcomes,
                    measurements: measurements,
                  ),
                ),
              (
                final metadata,
                final scores,
                final findings,
                final ruleOutcomes,
                final measurements,
              ) =>
                Err(
                  firstError([
                    metadata,
                    scores,
                    findings,
                    ruleOutcomes,
                    measurements,
                  ]),
                ),
            },
          ),
    );
