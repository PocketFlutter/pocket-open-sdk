part of '../pocket_open_platform_plugin.dart';

const Set<String> _loopbackHosts = <String>{
  '127.0.0.1',
  'localhost',
  '::1',
  '[::1]',
};
const Set<String> _allowedMethods = <String>{
  'GET',
  'POST',
  'PUT',
  'DELETE',
  'PATCH',
};
const Set<String> _allowedAuthKinds = <String>{
  'none',
  'session',
  'user',
  'developer',
  'mcp',
};
const Set<String> _forbiddenHeaders = <String>{
  'authorization',
  'host',
  'cookie',
  'content-length',
  'transfer-encoding',
  'connection',
  'forwarded',
  'x-real-ip',
  'x-original-url',
  'x-rewrite-url',
  'keep-alive',
  'te',
  'trailer',
  'upgrade',
  'content-encoding',
  'accept',
  'content-type',
  'origin',
  'referer',
};
const Set<String> _strippedResponseHeaders = <String>{
  'set-cookie',
  'set-cookie2',
};

const int _maxPathLength = 4096;
const int _maxHeaderCount = 64;
const int _maxTotalHeaderBytes = 16384;
const int _maxResponseHeaderCount = 64;
const int _maxResponseHeaderBytes = 16 * 1024;
const int _maxMcpAudienceLength = 128;

final RegExp _whitespaceOrControlRe = RegExp(r'[\s\x00-\x1f\x7f]');
final RegExp _controlCharRe = RegExp(r'[\x00-\x1f\x7f]');
final RegExp _headerNameRe = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
final RegExp _headerValueRe = RegExp(r'^[\x20-\x7e]*$');
final RegExp _bearerTokenRe = RegExp(r'^[\x21-\x7e]+$');

PocketCapabilityException _invalid(String message) =>
    PocketCapabilityException('open_platform_invalid_request', message);

void _validateBaseUrl(Uri uri, {required bool allowInsecureLoopbackHttp}) {
  if (!uri.hasScheme ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw ArgumentError.value(
      uri,
      'baseUrl',
      'must have scheme and host with no userInfo, query, or fragment',
    );
  }
  if (uri.path.contains('//')) {
    throw ArgumentError.value(
      uri,
      'baseUrl',
      'must not contain empty path segments',
    );
  }
  for (final segment in uri.pathSegments) {
    if (segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains(r'\') ||
        segment.contains('%') ||
        _controlCharRe.hasMatch(segment)) {
      throw ArgumentError.value(
        uri,
        'baseUrl',
        'must not contain dot, separator, percent-encoded, or control path segments',
      );
    }
  }
  final scheme = uri.scheme.toLowerCase();
  final isAllowedHttp =
      scheme == 'http' &&
      allowInsecureLoopbackHttp &&
      _loopbackHosts.contains(uri.host.toLowerCase());
  if (scheme != 'https' && !isAllowedHttp) {
    throw ArgumentError.value(
      uri,
      'baseUrl',
      'must use https (or loopback http when allowInsecureLoopbackHttp is true)',
    );
  }
}

String _validateMethod(Object? rawMethod) {
  if (rawMethod is! String || !_allowedMethods.contains(rawMethod)) {
    throw _invalid('method must be one of GET, POST, PUT, DELETE, PATCH');
  }
  return rawMethod;
}

String _validateAuthKind(Object? rawAuth) {
  if (rawAuth is! String || !_allowedAuthKinds.contains(rawAuth)) {
    throw _invalid('auth must be one of none, session, user, developer, mcp');
  }
  return rawAuth;
}

Uri _resolveValidatedUri(
  Object? rawPath,
  Uri normalizedBase,
  String normalizedBaseString,
) {
  if (rawPath is! String) throw _invalid('path must be a string');
  final trimmed = rawPath.trim();
  if (trimmed.isEmpty ||
      trimmed != rawPath ||
      rawPath.length > _maxPathLength ||
      _whitespaceOrControlRe.hasMatch(rawPath) ||
      rawPath.contains('://') ||
      rawPath.contains(r'\') ||
      rawPath.contains('#') ||
      !rawPath.startsWith('/v1/')) {
    throw _invalid('path must be a safe /v1/ relative path');
  }
  final queryIndex = rawPath.indexOf('?');
  final pathPart = queryIndex >= 0 ? rawPath.substring(0, queryIndex) : rawPath;
  if (pathPart.contains('//')) {
    throw _invalid('path must not contain empty path segments');
  }
  for (final segment in pathPart.split('/').skip(1)) {
    if (segment.isEmpty) continue;
    final String decoded;
    try {
      decoded = Uri.decodeComponent(segment);
    } on ArgumentError {
      throw _invalid('path contains malformed percent-encoding');
    }
    if (decoded == '.' ||
        decoded == '..' ||
        decoded.contains('/') ||
        decoded.contains(r'\') ||
        decoded.contains('%') ||
        _controlCharRe.hasMatch(decoded)) {
      throw _invalid(
        'path contains forbidden traversal or encoded control characters',
      );
    }
  }
  final expectedPrefix =
      normalizedBase.path.isEmpty || normalizedBase.path == '/'
          ? '/v1/'
          : '${normalizedBase.path.replaceAll(RegExp(r'/+$'), '')}/v1/';
  final resolved = Uri.tryParse('$normalizedBaseString$rawPath');
  if (resolved == null ||
      resolved.scheme != normalizedBase.scheme ||
      resolved.host != normalizedBase.host ||
      resolved.port != normalizedBase.port ||
      resolved.hasFragment ||
      resolved.userInfo.isNotEmpty ||
      !resolved.path.startsWith(expectedPrefix) ||
      !resolved.normalizePath().path.startsWith(expectedPrefix)) {
    throw _invalid(
      'resolved request URI does not match pinned Open Platform origin',
    );
  }
  return resolved;
}

bool _isForbiddenRequestHeader(String lowerKey, String auth) {
  if (_forbiddenHeaders.contains(lowerKey)) return true;
  if (lowerKey.startsWith('x-forwarded-') ||
      lowerKey.startsWith('proxy-') ||
      lowerKey.startsWith('sec-')) {
    return true;
  }
  if (lowerKey == 'x-mcp-audience' && auth != 'mcp') return true;
  return false;
}

Map<String, String> _sanitizeGuestHeaders(Object? rawHeaders, String auth) {
  final sanitized = <String, String>{};
  if (rawHeaders != null) {
    if (rawHeaders is! Map) throw _invalid('headers must be an object');
    if (rawHeaders.length > _maxHeaderCount) {
      throw _invalid('too many request headers');
    }
    var totalBytes = 0;
    for (final entry in rawHeaders.entries) {
      final key = entry.key;
      final value = entry.value;
      if (key is! String || value is! String) {
        throw _invalid('header names and values must be strings');
      }
      if (!_headerNameRe.hasMatch(key) || !_headerValueRe.hasMatch(value)) {
        throw _invalid('header contains invalid characters');
      }
      totalBytes += utf8.encode(key).length + utf8.encode(value).length;
      if (totalBytes > _maxTotalHeaderBytes) {
        throw _invalid('request headers exceed maximum byte limit');
      }
      final lowerKey = key.toLowerCase();
      if (_isForbiddenRequestHeader(lowerKey, auth)) continue;
      sanitized[lowerKey] = value;
    }
  }
  if (auth == 'mcp' && sanitized.containsKey('x-mcp-audience')) {
    sanitized['x-mcp-audience'] = _validateMcpAudience(
      sanitized['x-mcp-audience']!,
    );
  }
  return sanitized;
}

String _validateMcpAudience(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty ||
      trimmed.length > _maxMcpAudienceLength ||
      !_headerValueRe.hasMatch(trimmed)) {
    throw _invalid('x-mcp-audience must be 1..128 printable US-ASCII characters');
  }
  return trimmed;
}

Uint8List? _encodeRequestBody(Object? body, int maxRequestBodyBytes) {
  if (body == null) return null;
  final String encoded;
  try {
    encoded = jsonEncode(body);
  } on Object {
    throw _invalid('request body is not JSON-serializable');
  }
  final bytes = Uint8List.fromList(utf8.encode(encoded));
  if (bytes.length > maxRequestBodyBytes) {
    throw PocketCapabilityException(
      'open_platform_request_too_large',
      'Open Platform request body exceeded $maxRequestBodyBytes bytes',
    );
  }
  return bytes;
}

Map<String, String> _extractSanitizedResponseHeaders(HttpHeaders headers) {
  final result = <String, String>{};
  var count = 0;
  var totalBytes = 0;
  headers.forEach((name, values) {
    final lower = name.toLowerCase();
    if (_strippedResponseHeaders.contains(lower)) return;
    final joined = values.join(', ');
    final entryBytes = utf8.encode(lower).length + utf8.encode(joined).length;
    if (count >= _maxResponseHeaderCount ||
        totalBytes + entryBytes > _maxResponseHeaderBytes) {
      return;
    }
    result[lower] = joined;
    count += 1;
    totalBytes += entryBytes;
  });
  return result;
}

Object? _decodeResponseBody(Uint8List bytes) {
  if (bytes.isEmpty) return null;
  final text = utf8.decode(bytes, allowMalformed: true);
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  try {
    return jsonDecode(trimmed);
  } on FormatException {
    return text;
  }
}
