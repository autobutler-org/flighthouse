const _repository = 'https://github.com/autobutler-org/flighthouse';

String webQuickstartUrl(String section, {String? version}) =>
    '$_repository/blob/${version == null ? 'main' : 'v$version'}'
    '/docs/quickstart-web.md#$section';
