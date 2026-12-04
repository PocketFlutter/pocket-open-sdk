import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'pocket_guest_manifest.dart';
import 'pocket_host.dart';
import 'pocket_plugin.dart';

part 'pocket_open_platform_plugin/validation_and_http.dart';

typedef PocketOpenPlatformRequestValidator =
    void Function({
      required String appId,
      required String method,
      required Uri uri,
      required String auth,
      required Map<String, String> headers,
      required Object? rawBody,
    });

/// Host-side native capability plugin implementing `platform.open.request` for
/// `@pocket/open-sdk`'s `createBridgeOpenPlatformTransport`.
///
/// Defaults [maxResponseBodyBytes] to `224 KiB` so responses plus bounded
/// headers fit within the default `256 KiB` [PocketPluginBudget.maxResponseBytes].
/// Configuring [maxResponseBodyBytes] above `224 KiB` requires a matching
/// [PocketPluginBudget.maxResponseBytes] on [PocketPluginManager].
///
/// When [allowMcpAuth] is `true`, a guest-supplied `x-mcp-audience` header
/// overrides the [getMcpAudience] fallback default; [allowMcpAuth] is intended
/// for trusted host/Studio runtimes.
final class PocketOpenPlatformTransportPlugin extends PocketPlugin {
  PocketOpenPlatformTransportPlugin({
    required this.baseUrl,
    this.allowInsecureLoopbackHttp = false,
    this.capability = 'platform.open.request',
    this.getAppSessionToken,
    this.getUserToken,
    this.allowUserAuth = false,
    this.getDeveloperToken,
    this.allowDeveloperAuth = false,
    this.getMcpToken,
    this.getMcpAudience,
    this.allowMcpAuth = false,
    HttpClient? httpClient,
    this.validateRequest,
    this.timeout = const Duration(seconds: 15),
    this.maxRequestBodyBytes = 256 * 1024,
    this.maxResponseBodyBytes = 224 * 1024,
  }) : _injectedClient = httpClient {
    _validateBaseUrl(
      baseUrl,
      allowInsecureLoopbackHttp: allowInsecureLoopbackHttp,
    );
    if (capability.isEmpty || !PocketCapabilityName.isValid(capability)) {
      throw ArgumentError.value(
        capability,
        'capability',
        'must be a valid capability name',
      );
    }
    if (maxRequestBodyBytes <= 0) {
      throw ArgumentError.value(
        maxRequestBodyBytes,
        'maxRequestBodyBytes',
        'must be positive',
      );
    }
    if (maxResponseBodyBytes <= 0) {
      throw ArgumentError.value(
        maxResponseBodyBytes,
        'maxResponseBodyBytes',
        'must be positive',
      );
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
    final normalizedPath = baseUrl.path.replaceFirst(RegExp(r'/+$'), '');
    _normalizedBase = baseUrl.replace(path: normalizedPath);
    _normalizedBaseString = _normalizedBase.toString();
  }

  final Uri baseUrl;
  final bool allowInsecureLoopbackHttp;
  final String capability;
  final FutureOr<String?> Function(String appId)? getAppSessionToken;
  final FutureOr<String?> Function()? getUserToken;
  final bool allowUserAuth;
  final FutureOr<String?> Function()? getDeveloperToken;
  final bool allowDeveloperAuth;
  final FutureOr<String?> Function()? getMcpToken;

  /// Optional fallback default for `x-mcp-audience` when [allowMcpAuth] is
  /// `true` and the guest does not supply `x-mcp-audience`.
  final FutureOr<String?> Function()? getMcpAudience;

  /// Enables `auth: 'mcp'` requests. Intended for trusted host/Studio runtimes;
  /// when enabled, a guest-provided `x-mcp-audience` overrides [getMcpAudience].
  final bool allowMcpAuth;
  final PocketOpenPlatformRequestValidator? validateRequest;
  final Duration timeout;
  final int maxRequestBodyBytes;

  /// Maximum upstream response body size in bytes (default `224 KiB`).
  /// Values above `224 KiB` require a matching [PocketPluginBudget.maxResponseBytes].
  final int maxResponseBodyBytes;

  final HttpClient? _injectedClient;
  final Set<void Function()> _activeAborts = <void Function()>{};
  HttpClient? _ownedClient;
  late final Uri _normalizedBase;
  late final String _normalizedBaseString;
  bool _disposed = false;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: 'pocket.open_platform.transport',
    version: '1.0.0',
    limits: PocketPluginLimits(
      maxResponseBytes: maxResponseBodyBytes + _maxResponseHeaderBytes + 4096,
    ),
    capabilities: <String, PocketPluginCapability>{
      capability: PocketPluginCapability(
        name: capability,
        kind: PocketCapabilityKind.request,
      ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest(
      capability,
      (params) => _handleRequest(context, params),
    );
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    final aborts = _activeAborts.toList(growable: false);
    _activeAborts.clear();
    for (final abort in aborts) {
      abort();
    }
    final owned = _ownedClient;
    _ownedClient = null;
    owned?.close(force: true);
  }

  HttpClient _client() {
    if (_disposed) {
      throw const PocketCapabilityException(
        'plugin_disposed',
        'Open Platform transport is disposed',
      );
    }
    final injected = _injectedClient;
    if (injected != null) return injected;
    return _ownedClient ??= HttpClient()..connectionTimeout = timeout;
  }

  Future<Map<String, dynamic>> _handleRequest(
    PocketPluginContext context,
    Map<String, dynamic> params,
  ) => dispatchRequest(appId: context.appId, params: params);

  /// Validates and executes a host-side Open Platform HTTP request on behalf
  /// of [appId] without leaking host secrets to the caller.
  Future<Map<String, dynamic>> dispatchRequest({
    required String appId,
    required Map<String, dynamic> params,
  }) async {
    if (_disposed) {
      throw const PocketCapabilityException(
        'plugin_disposed',
        'Open Platform transport is disposed',
      );
    }
    final method = _validateMethod(params['method']);
    final resolvedUri = _resolveValidatedUri(
      params['path'],
      _normalizedBase,
      _normalizedBaseString,
    );
    final auth = _validateAuthKind(params['auth']);
    if (method == 'GET' && params['body'] != null) {
      throw _invalid('GET requests must not include a body');
    }
    final rawBody = params['body'];
    final bodyBytes = _encodeRequestBody(rawBody, maxRequestBodyBytes);
    final headers = _sanitizeGuestHeaders(params['headers'], auth);
    validateRequest?.call(
      appId: appId,
      method: method,
      uri: resolvedUri,
      auth: auth,
      headers: headers,
      rawBody: rawBody,
    );

    final completer = Completer<Map<String, dynamic>>();
    late final Timer timer;
    final inFlight = _InFlightRequest((reason) {
      timer.cancel();
      if (!completer.isCompleted) {
        completer.completeError(reason);
      }
    });

    void abortOnDispose() {
      inFlight.abort(
        const PocketCapabilityException(
          'plugin_disposed',
          'Open Platform transport is disposed',
        ),
      );
    }

    _activeAborts.add(abortOnDispose);
    timer = Timer(timeout, () {
      inFlight.abort(
        PocketCapabilityException(
          'timeout',
          'Open Platform request timed out after ${timeout.inMilliseconds}ms',
        ),
      );
    });

    unawaited(
      _runRequestPipeline(
        appId: appId,
        method: method,
        uri: resolvedUri,
        auth: auth,
        headers: headers,
        bodyBytes: bodyBytes,
        inFlight: inFlight,
      ).then(
        (result) {
          if (!completer.isCompleted) {
            completer.complete(result);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ).whenComplete(() {
        timer.cancel();
        _activeAborts.remove(abortOnDispose);
      }),
    );

    return completer.future;
  }

  Future<Map<String, dynamic>> _runRequestPipeline({
    required String appId,
    required String method,
    required Uri uri,
    required String auth,
    required Map<String, String> headers,
    required Uint8List? bodyBytes,
    required _InFlightRequest inFlight,
  }) async {
    try {
      final bearerToken = await _resolveBearerToken(auth, appId);
      inFlight.throwIfAborted();
      if (auth == 'mcp' && !headers.containsKey('x-mcp-audience')) {
        final audience = await _resolveFallbackMcpAudience(auth);
        inFlight.throwIfAborted();
        if (audience != null) {
          headers['x-mcp-audience'] = audience;
        }
      }
      return await _executeHttp(
        method,
        uri,
        headers,
        bearerToken,
        bodyBytes,
        inFlight,
      );
    } on PocketCapabilityException {
      rethrow;
    } on TimeoutException {
      throw PocketCapabilityException(
        'timeout',
        'Open Platform request timed out after ${timeout.inMilliseconds}ms',
      );
    } on SocketException catch (e) {
      throw PocketCapabilityException(
        'offline',
        'Open Platform network error: ${e.message}',
      );
    } on TlsException catch (e) {
      throw PocketCapabilityException(
        'offline',
        'Open Platform TLS error: ${e.message}',
      );
    } on HttpException catch (e) {
      throw PocketCapabilityException(
        'offline',
        'Open Platform HTTP error: ${e.message}',
      );
    }
  }

  Future<String?> _resolveBearerToken(String auth, String appId) async {
    if (auth == 'none') return null;
    if ((auth == 'user' && !allowUserAuth) ||
        (auth == 'developer' && !allowDeveloperAuth) ||
        (auth == 'mcp' && !allowMcpAuth)) {
      throw PocketCapabilityException(
        'open_platform_auth_denied',
        '$auth auth is not permitted by this transport',
      );
    }
    final String? rawToken;
    try {
      rawToken = switch (auth) {
        'session' => await getAppSessionToken?.call(appId),
        'user' => await getUserToken?.call(),
        'developer' => await getDeveloperToken?.call(),
        'mcp' => await getMcpToken?.call(),
        _ => null,
      };
    } on PocketCapabilityException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } on SocketException {
      rethrow;
    } on TlsException {
      rethrow;
    } on HttpException {
      rethrow;
    } on Object {
      throw PocketCapabilityException(
        'open_platform_unauthorized',
        'failed to resolve $auth credentials',
      );
    }
    final token = rawToken?.trim();
    if (token == null || token.isEmpty || !_bearerTokenRe.hasMatch(token)) {
      throw PocketCapabilityException(
        'open_platform_unauthorized',
        'missing $auth bearer token',
      );
    }
    return token;
  }

  Future<String?> _resolveFallbackMcpAudience(String auth) async {
    final String? provided;
    try {
      provided = await getMcpAudience?.call();
    } on PocketCapabilityException {
      rethrow;
    } on TimeoutException {
      rethrow;
    } on SocketException {
      rethrow;
    } on TlsException {
      rethrow;
    } on HttpException {
      rethrow;
    } on Object {
      throw PocketCapabilityException(
        'open_platform_unauthorized',
        'failed to resolve $auth credentials',
      );
    }
    if (provided == null) return null;
    final trimmed = provided.trim();
    if (trimmed.isEmpty) return null;
    return _validateMcpAudience(trimmed);
  }

  Future<Map<String, dynamic>> _executeHttp(
    String method,
    Uri uri,
    Map<String, String> headers,
    String? bearerToken,
    Uint8List? bodyBytes,
    _InFlightRequest inFlight,
  ) async {
    inFlight.throwIfAborted();
    final request = await _client().openUrl(method, uri);
    inFlight.attachRequest(request);
    inFlight.throwIfAborted();

    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    if (bearerToken != null) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $bearerToken',
      );
    }
    if (bodyBytes != null) {
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/json; charset=utf-8',
      );
      request.contentLength = bodyBytes.length;
      request.add(bodyBytes);
    }

    final response = await request.close();
    inFlight.throwIfAborted();
    final responseBytes = await _readBoundedResponse(response, inFlight);
    inFlight.throwIfAborted();
    final responseHeaders = _extractSanitizedResponseHeaders(response.headers);
    return <String, dynamic>{
      'status': response.statusCode,
      'headers': responseHeaders,
      'body': _decodeResponseBody(responseBytes),
    };
  }

  Future<Uint8List> _readBoundedResponse(
    HttpClientResponse response,
    _InFlightRequest inFlight,
  ) {
    if (response.contentLength > maxResponseBodyBytes) {
      final sub = response.listen((_) {}, onError: (Object _) {});
      unawaited(sub.cancel().catchError((Object _) {}));
      return Future<Uint8List>.error(
        PocketCapabilityException(
          'open_platform_response_too_large',
          'Open Platform response exceeded $maxResponseBodyBytes bytes',
        ),
      );
    }
    final builder = BytesBuilder(copy: false);
    final completer = Completer<Uint8List>();
    var totalBytes = 0;
    late final StreamSubscription<List<int>> sub;
    sub = response.listen(
      (chunk) {
        if (inFlight.isAborted) {
          unawaited(sub.cancel().catchError((Object _) {}));
          if (!completer.isCompleted) {
            completer.completeError(inFlight.abortReason!);
          }
          return;
        }
        totalBytes += chunk.length;
        if (totalBytes > maxResponseBodyBytes) {
          unawaited(sub.cancel().catchError((Object _) {}));
          if (!completer.isCompleted) {
            completer.completeError(
              PocketCapabilityException(
                'open_platform_response_too_large',
                'Open Platform response exceeded $maxResponseBodyBytes bytes',
              ),
            );
          }
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(builder.takeBytes());
      },
      cancelOnError: true,
    );
    inFlight.attachSubscription(sub, (reason) {
      if (!completer.isCompleted) {
        completer.completeError(reason);
      }
    });
    return completer.future;
  }
}

final class _InFlightRequest {
  _InFlightRequest(this._onAbort);

  final void Function(PocketCapabilityException reason) _onAbort;
  PocketCapabilityException? _abortReason;
  HttpClientRequest? _httpRequest;
  StreamSubscription<List<int>>? _responseSub;
  void Function(PocketCapabilityException reason)? _onResponseAbort;

  bool get isAborted => _abortReason != null;
  PocketCapabilityException? get abortReason => _abortReason;

  void throwIfAborted() {
    final reason = _abortReason;
    if (reason != null) throw reason;
  }

  void attachRequest(HttpClientRequest request) {
    _httpRequest = request;
    if (_abortReason != null) {
      _abortHttpRequest(request);
    }
  }

  void attachSubscription(
    StreamSubscription<List<int>> sub,
    void Function(PocketCapabilityException reason) onResponseAbort,
  ) {
    _responseSub = sub;
    _onResponseAbort = onResponseAbort;
    final reason = _abortReason;
    if (reason != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
      onResponseAbort(reason);
    }
  }

  void abort(PocketCapabilityException reason) {
    if (_abortReason != null) return;
    _abortReason = reason;
    final req = _httpRequest;
    if (req != null) {
      _abortHttpRequest(req);
    }
    final sub = _responseSub;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    _onResponseAbort?.call(reason);
    _onAbort(reason);
  }

  static void _abortHttpRequest(HttpClientRequest request) {
    try {
      request.abort();
    } on Object {
      // Ignore abort errors on already-closed requests.
    }
  }
}
