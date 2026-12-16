part of '../pocket_update.dart';

final class PocketDownloadResponse {
  const PocketDownloadResponse({required this.bytes, this.contentLength});

  final Stream<List<int>> bytes;
  final int? contentLength;
}

final class PocketRangeDownloadResponse {
  const PocketRangeDownloadResponse({
    required this.bytes,
    required this.isPartialContent,
    this.contentLength,
  });

  final Stream<List<int>> bytes;
  final bool isPartialContent;
  final int? contentLength;
}

abstract interface class PocketUpdateTransport {
  Future<PocketDownloadResponse> open(
    Uri uri, {
    required PocketCancellationToken cancellation,
  });
  void close() {}
}

/// Optional HTTP `Range` extension implemented by [DioPocketUpdateTransport]
/// for resuming interrupted blob transfers without re-downloading prefixes.
abstract interface class ResumablePocketUpdateTransport
    implements PocketUpdateTransport {
  Future<PocketRangeDownloadResponse> openRange(
    Uri uri, {
    required int startOffset,
    required PocketCancellationToken cancellation,
  });
}

/// Loads raw bytes for a bundled Flutter asset key, returning `null` if absent.
typedef PocketEmbeddedAssetLoader =
    Future<Uint8List?> Function(String assetKey);

/// Describes the immutable bundled package shipped inside the native host app
/// so the very first OTA check can seed unchanged PAK/code blobs locally and
/// perform a granular diff instead of downloading a full archive.
final class PocketEmbeddedBaseline {
  const PocketEmbeddedBaseline({
    required this.metadata,
    required this.guestManifest,
    required this.loadAsset,
    this.bytecodeAsset = 'assets/app.qjbc',
    this.pakAsset = 'assets/app.pak',
    this.metadataAsset = 'assets/app.bytecode.json',
  });

  final Map<String, dynamic> metadata;
  final Object? guestManifest;
  final PocketEmbeddedAssetLoader loadAsset;
  final String bytecodeAsset;
  final String pakAsset;
  final String metadataAsset;

  String resolveSiblingAsset(String relativePath) {
    final separator = metadataAsset.lastIndexOf('/');
    final base = separator < 0 ? '' : metadataAsset.substring(0, separator + 1);
    return '$base$relativePath';
  }
}

/// Dio-backed HTTP(S) transport for signed package updates across all Flutter
/// platforms, eliminating the redundant `package:http` dependency.
final class DioPocketUpdateTransport implements ResumablePocketUpdateTransport {
  DioPocketUpdateTransport({
    Dio? dio,
    this.requestTimeout = const Duration(seconds: 20),
    this.bodyTimeout = const Duration(seconds: 20),
  }) : _dio = dio ?? _createDefaultDio(),
       _ownsDio = dio == null;

  Dio _dio;
  final bool _ownsDio;
  final Duration requestTimeout;
  final Duration bodyTimeout;
  bool _closed = false;

  static bool _isLoopbackHost(String host) {
    final normalized = host.trim().toLowerCase();
    return normalized == '127.0.0.1' ||
        normalized == 'localhost' ||
        normalized == '::1' ||
        normalized == '[::1]' ||
        normalized.startsWith('127.');
  }

  static String resolveProxyForUri(Uri uri, {bool forceDirect = false}) {
    if (forceDirect || _isLoopbackHost(uri.host)) {
      return 'DIRECT';
    }
    return HttpClient.findProxyFromEnvironment(uri);
  }

  static Dio _createDefaultDio({bool forceDirect = false}) {
    final client = Dio();
    client.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()
        ..autoUncompress = false
        ..findProxy = (uri) => resolveProxyForUri(uri, forceDirect: forceDirect),
    );
    return client;
  }

  static bool _isDeadLocalProxyError(Object error, Uri targetUri) {
    if (_isLoopbackHost(targetUri.host)) return false;
    if (error is! DioException || error.type != DioExceptionType.connectionError) {
      return false;
    }
    final inner = error.error;
    if (inner is SocketException) {
      final addr = inner.address?.address ?? '';
      if (_isLoopbackHost(addr)) return true;
    }
    final msg = error.message ?? error.toString();
    return msg.contains('Connection refused') &&
        (msg.contains('127.0.0.1') || msg.contains('localhost') || msg.contains('::1'));
  }

  @override
  Future<PocketDownloadResponse> open(
    Uri uri, {
    required PocketCancellationToken cancellation,
  }) async {
    final res = await openRange(uri, startOffset: 0, cancellation: cancellation);
    return PocketDownloadResponse(
      bytes: res.bytes,
      contentLength: res.contentLength,
    );
  }

  @override
  Future<PocketRangeDownloadResponse> openRange(
    Uri uri, {
    required int startOffset,
    required PocketCancellationToken cancellation,
  }) async {
    if (_closed) throw StateError('update transport is closed');
    cancellation.throwIfCancelled();
    final cancelToken = CancelToken();
    var activeCancelToken = cancelToken;
    var settled = false;
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!settled && !cancelToken.isCancelled) {
          Zone.root.run(() => cancelToken.cancel('Pocket update cancelled'));
        }
      }),
    );
    final headers = startOffset > 0
        ? <String, dynamic>{'Range': 'bytes=$startOffset-'}
        : null;
    final redacted = _redactUpdateUri(uri);
    late Response<ResponseBody> response;
    try {
      response = await _guard(
        _dio.getUri<ResponseBody>(
          uri,
          options: Options(
            headers: headers,
            responseType: ResponseType.stream,
            validateStatus: (_) => true,
          ),
          cancelToken: cancelToken,
        ),
        cancellation,
        requestTimeout,
        'HTTP request timeout',
        failedUrl: redacted,
      );
    } catch (firstError) {
      if (_ownsDio && !_closed && _isDeadLocalProxyError(firstError, uri)) {
        _dio.close(force: true);
        _dio = _createDefaultDio(forceDirect: true);
        final retryCancel = CancelToken();
        activeCancelToken = retryCancel;
        unawaited(
          cancellation.whenCancelled.then((_) {
            if (!settled && !retryCancel.isCancelled) {
              Zone.root.run(() => retryCancel.cancel('Pocket update cancelled'));
            }
          }),
        );
        try {
          response = await _guard(
            _dio.getUri<ResponseBody>(
              uri,
              options: Options(
                headers: headers,
                responseType: ResponseType.stream,
                validateStatus: (_) => true,
              ),
              cancelToken: retryCancel,
            ),
            cancellation,
            requestTimeout,
            'HTTP request timeout',
            failedUrl: redacted,
          );
        } catch (_) {
          settled = true;
          if (!retryCancel.isCancelled) {
            Zone.root.run(() => retryCancel.cancel('HTTP request aborted'));
          }
          _resetDio();
          rethrow;
        }
      } else {
        settled = true;
        if (!cancelToken.isCancelled) {
          Zone.root.run(() => cancelToken.cancel('HTTP request aborted'));
        }
        _resetDio();
        rethrow;
      }
    }
    final statusCode = response.statusCode ?? 0;
    final body = response.data;
    if (statusCode < 200 || statusCode >= 300 || body == null) {
      settled = true;
      // ignore: invalid_use_of_internal_member
      body?.close();
      _resetDio();
      throw PocketPackageException(
        'HTTP $statusCode for $redacted',
        code: 'http',
        httpStatus: statusCode,
        failedUrl: redacted,
      );
    }
    final declaredLength = body.contentLength;
    return PocketRangeDownloadResponse(
      bytes: _body(
        body,
        activeCancelToken,
        () => settled = true,
        uri,
        cancellation,
      ),
      isPartialContent: startOffset > 0 && statusCode == 206,
      contentLength: declaredLength >= 0 ? declaredLength : null,
    );
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsDio) {
      _dio.close(force: true);
    }
  }

  void _resetDio() {
    if (!_ownsDio) return;
    _dio.close(force: true);
    if (!_closed) _dio = _createDefaultDio();
  }

  Stream<List<int>> _body(
    ResponseBody responseBody,
    CancelToken cancelToken,
    void Function() onSettled,
    Uri uri,
    PocketCancellationToken cancellation,
  ) async* {
    final redacted = _redactUpdateUri(uri);
    final iterator = StreamIterator<List<int>>(responseBody.stream);
    try {
      while (await _guard(
        iterator.moveNext(),
        cancellation,
        bodyTimeout,
        'HTTP body timeout for $redacted',
        failedUrl: redacted,
      )) {
        yield iterator.current;
      }
    } finally {
      onSettled();
      if (!cancelToken.isCancelled) {
        Zone.root.run(() => cancelToken.cancel('HTTP stream closed'));
      }
      await iterator.cancel();
      // ignore: invalid_use_of_internal_member
      responseBody.close();
    }
  }

  Future<T> _guard<T>(
    Future<T> operation,
    PocketCancellationToken cancellation,
    Duration timeout,
    String message, {
    String? failedUrl,
  }) {
    final result = Completer<T>();
    late final Timer timer;
    void finishValue(T value) {
      if (result.isCompleted) return;
      timer.cancel();
      result.complete(value);
    }

    void finishError(Object error, StackTrace stackTrace) {
      if (result.isCompleted) return;
      timer.cancel();
      result.completeError(error, stackTrace);
    }

    timer = Timer(timeout, () {
      finishError(
        PocketPackageException(
          message,
          code: 'http-timeout',
          failedUrl: failedUrl,
        ),
        StackTrace.current,
      );
    });
    operation.then(finishValue, onError: finishError);
    cancellation.whenCancelled.then((_) {
      finishError(const PocketUpdateCancellation(), StackTrace.current);
    });
    return result.future;
  }
}

/// Source-compatible alias for existing callers and tests.
typedef HttpPocketUpdateTransport = DioPocketUpdateTransport;

enum PocketUpdateMode { auto, zip, granular }

enum PocketUpdateScope { all, code, resource }

final class PocketUpdateTarget {
  const PocketUpdateTarget._({required this.scope, this.resource});

  const PocketUpdateTarget.all() : this._(scope: PocketUpdateScope.all);
  const PocketUpdateTarget.codeOnly() : this._(scope: PocketUpdateScope.code);

  factory PocketUpdateTarget.singleResource(String resource) {
    if (resource.trim().isEmpty) {
      throw const PocketPackageException(
        'resource target name must not be empty',
        code: 'update-resource-missing',
      );
    }
    return PocketUpdateTarget._(
      scope: PocketUpdateScope.resource,
      resource: resource,
    );
  }

  final PocketUpdateScope scope;
  final String? resource;
}

final class PocketPreparedPackage implements PocketPackageBackedAdmitted {
  const PocketPreparedPackage({
    required this.package,
    required this.needsActivation,
    this.isRollback = false,
    this.deliveryMode = PocketUpdateMode.granular,
    this.target = const PocketUpdateTarget.all(),
    this.downloadedFiles = 0,
    this.reusedFiles = 0,
    this.downloadedBytes = 0,
    this.reusedBytes = 0,
    this.updatedComponents = const <String>[],
  });

  @override
  final PocketPackage package;
  final bool needsActivation;
  final bool isRollback;
  final PocketUpdateMode deliveryMode;
  final PocketUpdateTarget target;
  final int downloadedFiles;
  final int reusedFiles;
  final int downloadedBytes;
  final int reusedBytes;
  final List<String> updatedComponents;

  /// Cached data descriptor, not an ongoing trust grant. Custom hosts must
  /// publish/run it inside [PocketUpdateCoordinator.withVerifiedPrepared]
  /// after asynchronous setup, as PocketSession does.
  PocketPackageSource get source => package.source;
  @override
  String get version => package.manifest.payload.version;
  @override
  int get build => package.manifest.payload.build;
  @override
  String get versionId => package.versionId;
  @override
  Uint8List get manifestPayloadBytes => package.manifest.payloadBytes;
  @override
  String get entrySha256 => package.manifest.payload.entry.sha256;
  @override
  int get entrySize => package.manifest.payload.entry.size;
  @override
  Map<String, dynamic>? get worker => package.manifest.payload.worker;
  @override
  PocketGuestManifest get guestManifest =>
      package.manifest.payload.guestManifest;
  @override
  bool get hasAssetGroups => package.manifest.payload.assetGroups != null;

  /// Reads cached bytes without performing runtime admission. Use the
  /// coordinator's final admission boundary before executing those bytes.
  Future<PocketPackageArtifact> readArtifact() => package.readArtifact();

  Map<String, dynamic> toSummaryJson() => <String, dynamic>{
    'version': version,
    'build': build,
    'needsActivation': needsActivation,
    'deliveryMode': deliveryMode.name,
    'scope': target.scope.name,
    if (target.resource != null) 'targetResource': target.resource,
    'downloadedFiles': downloadedFiles,
    'reusedFiles': reusedFiles,
    'downloadedBytes': downloadedBytes,
    'reusedBytes': reusedBytes,
    'updatedComponents': updatedComponents,
    if (package.manifest.payload.releaseNotes != null)
      'releaseNotes': package.manifest.payload.releaseNotes,
  };
}

/// Signed latest-package and local pointer facts for a single package.
/// `staged` is deliberately separate from `lastGood`: downloading and
/// verifying an update does not claim it is active or healthy.
final class PocketUpdateInspection implements PocketUpdateInspectionView {
  const PocketUpdateInspection({
    required this.active,
    required this.lastGood,
    required this.previous,
    required this.staged,
    required this.latestVersion,
    required this.latestBuild,
    required this.latestVersionId,
    required this.baselineVersionId,
  });

  final PocketVersionInfo? active;
  final PocketVersionInfo? lastGood;
  final PocketVersionInfo? previous;
  final PocketVersionInfo? staged;
  final String? latestVersion;
  final int? latestBuild;
  final String? latestVersionId;
  final String? baselineVersionId;

  bool get updateAvailable {
    final latest = latestVersionId;
    if (latest == null) return false;
    return latest != (baselineVersionId ?? (lastGood ?? active)?.versionId);
  }
}

/// Pure Dart update coordinator. Flutter host wiring decides when a prepared
/// renderer is healthy and calls [commitHealthy]; this package has no widget
/// or business UI dependency.

final class _ManifestComponentDiff {
  const _ManifestComponentDiff({
    required this.entryChanged,
    required this.workerChanged,
    required this.codeChanged,
    required this.policyChanged,
    required this.pakChanged,
    required this.changedPakEntries,
    required this.changedAssets,
    required this.updatedComponents,
  });

  final bool entryChanged;
  final bool workerChanged;
  final bool codeChanged;
  final bool policyChanged;
  final bool pakChanged;
  final List<String> changedPakEntries;
  final List<String> changedAssets;
  final List<String> updatedComponents;
}

final class _ResolvedResourceTarget {
  const _ResolvedResourceTarget({required this.isPak, required this.id});

  final bool isPak;
  final String id;
}

/// Telemetry emitted when `PocketUpdateMode.auto` falls back from a missing or
/// transport-failed bundle archive download to verified granular blob downloads.
final class PocketBundleFallbackEvent {
  const PocketBundleFallbackEvent({
    required this.bundleUrl,
    required this.errorCode,
    required this.reason,
    required this.appId,
    required this.version,
    required this.build,
    this.httpStatus,
  });

  final String bundleUrl;
  final int? httpStatus;
  final String errorCode;
  final String reason;
  final String appId;
  final String version;
  final int build;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'bundleUrl': bundleUrl,
    if (httpStatus != null) 'httpStatus': httpStatus,
    'errorCode': errorCode,
    'reason': reason,
    'appId': appId,
    'version': version,
    'build': build,
  };
}

typedef PocketBundleFallbackCallback =
    void Function(PocketBundleFallbackEvent event);

String _redactUpdateUri(Uri uri) {
  if (uri.hasAuthority) {
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }
  return Uri(path: uri.path).toString();
}

String _sanitizeUpdateText(String input) => input.replaceAllMapped(
  RegExp(r'https?://[^\s\)\],;]+'),
  (match) {
    final raw = match.group(0)!;
    final parsed = Uri.tryParse(raw);
    return parsed == null ? raw : _redactUpdateUri(parsed);
  },
);
