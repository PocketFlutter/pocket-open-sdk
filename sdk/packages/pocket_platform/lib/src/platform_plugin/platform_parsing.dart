part of '../platform_plugin.dart';

SystemUiOverlayStyle _styleFromParams(
  Map<String, dynamic> params, {
  required SystemUiOverlayStyle base,
}) {
  return base.copyWith(
    statusBarColor: _parseOverlayColor(params, 'statusBarColor'),
    systemNavigationBarColor: _parseOverlayColor(
      params,
      'systemNavigationBarColor',
      alternate: 'navigationBarColor',
    ),
    systemNavigationBarDividerColor: _parseOverlayColor(
      params,
      'systemNavigationBarDividerColor',
      alternate: 'navigationBarDividerColor',
    ),
    statusBarBrightness: _parseOverlayBrightness(params, 'statusBarBrightness'),
    statusBarIconBrightness: _parseOverlayBrightness(
      params,
      'statusBarIconBrightness',
    ),
    systemNavigationBarIconBrightness: _parseOverlayBrightness(
      params,
      'systemNavigationBarIconBrightness',
      alternate: 'navigationBarIconBrightness',
    ),
    systemStatusBarContrastEnforced: _parseOverlayBool(
      params,
      'systemStatusBarContrastEnforced',
      alternate: 'statusBarContrastEnforced',
    ),
    systemNavigationBarContrastEnforced: _parseOverlayBool(
      params,
      'systemNavigationBarContrastEnforced',
      alternate: 'navigationBarContrastEnforced',
    ),
  );
}

ui.Color? _parseOverlayColor(
  Map<String, dynamic> params,
  String key, {
  String? alternate,
}) {
  final value = params.containsKey(key)
      ? params[key]
      : (alternate == null ? null : params[alternate]);
  if (value == null) return null;
  if (value is! num || !value.isFinite || value != value.round()) {
    throw PocketCapabilityException(
      'invalid_argument',
      '$key must be an integer ARGB color',
    );
  }
  final intValue = value.toInt();
  if (intValue < 0 || intValue > 0xffffffff) {
    throw PocketCapabilityException(
      'invalid_argument',
      '$key must be between 0 and 0xffffffff',
    );
  }
  return ui.Color(intValue);
}

ui.Brightness? _parseOverlayBrightness(
  Map<String, dynamic> params,
  String key, {
  String? alternate,
}) {
  final value = params.containsKey(key)
      ? params[key]
      : (alternate == null ? null : params[alternate]);
  if (value == null) return null;
  if (value is! String) {
    throw PocketCapabilityException(
      'invalid_argument',
      '$key must be "light" or "dark"',
    );
  }
  switch (value.toLowerCase()) {
    case 'light':
      return ui.Brightness.light;
    case 'dark':
      return ui.Brightness.dark;
    default:
      throw PocketCapabilityException(
        'invalid_argument',
        '$key must be "light" or "dark"',
      );
  }
}

bool? _parseOverlayBool(
  Map<String, dynamic> params,
  String key, {
  String? alternate,
}) {
  final value = params.containsKey(key)
      ? params[key]
      : (alternate == null ? null : params[alternate]);
  if (value == null) return null;
  if (value is! bool) {
    throw PocketCapabilityException(
      'invalid_argument',
      '$key must be a boolean',
    );
  }
  return value;
}

String? _extractDeepLinkUri(Object? value) {
  if (value is String && value.trim().isNotEmpty) return value.trim();
  if (value is Map) {
    final uri = value['uri'] ?? value['url'];
    if (uri is String && uri.trim().isNotEmpty) return uri.trim();
  }
  return null;
}

String _validateDeepLinkScheme(String? value) {
  final scheme = value ?? '';
  const forbidden = <String>{
    'http',
    'https',
    'file',
    'data',
    'javascript',
    'content',
    'intent',
  };
  if (scheme.isEmpty ||
      scheme.length > 32 ||
      scheme != scheme.toLowerCase() ||
      forbidden.contains(scheme) ||
      !RegExp(r'^[a-z][a-z0-9+.-]*$').hasMatch(scheme)) {
    throw ArgumentError.value(
      value,
      'deepLinkScheme',
      'must be 1-32 lowercase characters in a custom URL scheme such as pocketapp',
    );
  }
  return scheme;
}

Set<String> _resolveDeepLinkSchemes(
  bool enabled,
  String? singular,
  Iterable<String>? plural,
) {
  if (!enabled) return const <String>{};
  if (singular != null && plural != null) {
    throw ArgumentError(
      'provide either deepLinkScheme or deepLinkSchemes, not both',
    );
  }
  final values =
      plural?.toList(growable: false) ??
      (singular == null ? const <String>[] : <String>[singular]);
  if (values.length != 1) {
    throw ArgumentError(
      'exactly one deep link scheme is required when links are enabled',
    );
  }
  return Set<String>.unmodifiable(<String>{
    _validateDeepLinkScheme(values.single),
  });
}
