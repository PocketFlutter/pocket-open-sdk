part of '../pocket_host_config.dart';

Map<String, dynamic>? _packageMap(dynamic value, {String? fallbackAppId}) {
  if (value is! Map) return null;
  final result = Map<String, dynamic>.from(value);
  if (!result.containsKey('appId') && fallbackAppId != null) {
    result['appId'] = fallbackAppId;
  }
  return result;
}

Map<String, dynamic> _object(dynamic value, String field) {
  if (value is! Map) {
    throw FormatException('Pocket host config field $field must be an object');
  }
  return Map<String, dynamic>.from(value);
}

Set<String> _normalizeHosts(Iterable<String> hosts) => <String>{
  for (final host in hosts)
    if (host.isNotEmpty) host.toLowerCase(),
};

Set<String> _approvedDebugHosts(Set<String> declared, Set<String> allowed) =>
    _normalizeHosts(declared).intersection(allowed);

Future<void> _hydrateBootstrapAssets(
  Map<String, dynamic> document, {
  required HttpClient client,
  required Uri source,
  required Uri baseUri,
  required Set<String> allowedHttpHosts,
  PocketHostLoadProgressCallback? onProgress,
  PocketCancellationToken? cancellation,
}) => _processBootstrapAssets(
  document,
  source: source,
  baseUri: baseUri,
  allowedHttpHosts: allowedHttpHosts,
  cancellation: cancellation,
  loadAsset: (spec, {inlineMetadata, inlineManifest}) async {
    final bytes = await _fetchBytes(
      client,
      spec.uri,
      maxBytes: spec.expectedSize,
      progressStage: 'bootstrapAsset',
      progressTotalBytes: spec.expectedSize,
      onProgress: onProgress,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    final actualHash = await _awaitCancellable(
      _bootstrapBytesSha256InWorker(bytes),
      cancellation,
    );
    cancellation?.throwIfCancelled();
    if (bytes.length != spec.expectedSize ||
        actualHash.toLowerCase() != spec.expectedHash.toLowerCase()) {
      throw FormatException(
        'Bootstrap asset verification failed: ${spec.name}',
      );
    }
    return (utf8.decode(bytes), bytes.length);
  },
);

final class _BootstrapAssetSpec {
  const _BootstrapAssetSpec({
    required this.name,
    required this.uri,
    required this.expectedHash,
    required this.expectedSize,
  });

  final String name;
  final Uri uri;
  final String expectedHash;
  final int expectedSize;
}

Future<void> _processBootstrapAssets(
  Map<String, dynamic> document, {
  required Uri source,
  required Uri baseUri,
  required Set<String> allowedHttpHosts,
  required PocketCancellationToken? cancellation,
  required Future<(String, int)?> Function(
    _BootstrapAssetSpec spec, {
    required String? inlineMetadata,
    required String? inlineManifest,
  })
  loadAsset,
}) async {
  cancellation?.throwIfCancelled();
  final applications = _object(document['applications'], 'applications');
  var totalBytes = 0;
  for (final entry in applications.entries) {
    cancellation?.throwIfCancelled();
    final package = _packageMap(entry.value);
    if (package == null) {
      throw FormatException('Pocket host application ${entry.key} is invalid');
    }
    final inlineMetadata = _string(package, 'bootstrapMetadataJson');
    final inlineManifest = _string(package, 'bootstrapManifestJson');
    // Inline bootstrap values are not trusted input. They are populated only
    // below, after the declared bytes pass the host-origin/hash/size checks.
    package.remove('bootstrapMetadataJson');
    package.remove('bootstrapManifestJson');
    final rawAssets = package['bootstrapAssets'];
    if (rawAssets is! Map) {
      throw FormatException(
        'Pocket host application ${entry.key} is missing bootstrapAssets',
      );
    }
    var metadataVerified = false;
    var manifestVerified = false;
    for (final assetEntry in rawAssets.entries) {
      cancellation?.throwIfCancelled();
      final name = assetEntry.key.toString();
      final descriptor = _object(assetEntry.value, 'bootstrapAssets.$name');
      final urlValue = _string(descriptor, 'url');
      final expectedHash = _string(descriptor, 'sha256');
      final expectedSize = _integer(descriptor, 'size', required: true);
      if (urlValue == null || expectedHash == null || expectedSize == null) {
        throw FormatException('Invalid bootstrap asset $name');
      }
      if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expectedHash)) {
        throw FormatException('Invalid bootstrap asset hash $name');
      }
      if (expectedSize <= 0 || expectedSize > _bootstrapAssetMaxBytes) {
        throw FormatException(
          'Invalid bootstrap asset size $name: $expectedSize',
        );
      }
      if (totalBytes > _bootstrapTotalMaxBytes - expectedSize) {
        throw const FormatException(
          'Pocket host bootstrap assets exceed the total size limit',
        );
      }
      final uri = _resolveSameOriginUri(
        baseUri,
        urlValue,
        source: source,
        allowedHttpHosts: allowedHttpHosts,
        label: 'Bootstrap asset',
      );
      final verified = await loadAsset(
        _BootstrapAssetSpec(
          name: name,
          uri: uri,
          expectedHash: expectedHash,
          expectedSize: expectedSize,
        ),
        inlineMetadata: inlineMetadata,
        inlineManifest: inlineManifest,
      );
      cancellation?.throwIfCancelled();
      if (verified == null) continue;
      totalBytes += verified.$2;
      if (name.endsWith('app.bytecode.json')) {
        package['bootstrapMetadataJson'] = verified.$1;
        metadataVerified = true;
      } else if (name.endsWith('guest-manifest.json')) {
        package['bootstrapManifestJson'] = verified.$1;
        manifestVerified = true;
      }
    }
    if (!metadataVerified || !manifestVerified) {
      throw FormatException(
        'Pocket host application ${entry.key} is missing verified bootstrap metadata or manifest',
      );
    }
    applications[entry.key] = package;
  }
  cancellation?.throwIfCancelled();
  document['applications'] = applications;
}

/// The fixed App URL is a journal-derived package index. It is deliberately
/// not an update envelope: the index chooses one immutable host descriptor,
/// and that descriptor owns the complete root/mini-app bootstrap catalog.
/// Keeping the caller URL separate from [baseUri] also keeps trust pinning
/// scoped to the URL the user entered rather than a body-controlled URL.
Future<_ResolvedHostDocument> _resolveHostDocument(
  Map<String, dynamic> index, {
  required HttpClient client,
  required Uri source,
  required Set<String> allowedHttpHosts,
  String? requiredRootPayloadSha256,
  PocketHostLoadProgressCallback? onProgress,
  PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  if (index['kind'] != 'pocket-editor-package-index') {
    return _ResolvedHostDocument(
      document: index,
      baseUri: source,
      catalog: const <PocketHostCatalogEntry>[],
      selectedCatalogEntry: null,
      isIndex: false,
    );
  }
  final schema = _integer(index, 'schemaVersion', required: false) ?? 1;
  if (schema != 1) {
    throw const FormatException('Unsupported Pocket package index schema');
  }
  final latest = _object(index['latest'], 'latest');
  final latestEntry = _catalogEntry(index, latest, source, allowedHttpHosts);
  final rawVersions = index['versions'];
  final entries = <PocketHostCatalogEntry>[latestEntry];
  if (rawVersions != null) {
    if (rawVersions is! List) {
      throw const FormatException(
        'Pocket package index versions must be an array',
      );
    }
    for (final raw in rawVersions) {
      if (raw is! Map) {
        throw const FormatException('Pocket package index version is invalid');
      }
      final entry = _catalogEntry(
        index,
        Map<String, dynamic>.from(raw),
        source,
        allowedHttpHosts,
      );
      if (!entries.any(
        (candidate) =>
            candidate.hostConfigUrl == entry.hostConfigUrl &&
            candidate.rootPayloadSha256 == entry.rootPayloadSha256,
      )) {
        entries.add(entry);
      }
    }
  }
  final expectedHash = requiredRootPayloadSha256?.toLowerCase();
  PocketHostCatalogEntry? selected;
  if (expectedHash == null) {
    selected = latestEntry;
  } else {
    for (final entry in entries) {
      if (entry.rootPayloadSha256?.toLowerCase() == expectedHash) {
        selected = entry;
        break;
      }
    }
  }
  if (selected == null) {
    throw const FormatException(
      'Pocket package index has no descriptor for the mounted root payload',
    );
  }
  cancellation?.throwIfCancelled();
  final descriptorUri = selected.hostConfigUrl;
  final descriptor = await _fetchJsonObject(
    client,
    descriptorUri,
    errorLabel: 'Pocket host descriptor',
    progressStage: 'descriptor',
    onProgress: onProgress,
    cancellation: cancellation,
  );
  cancellation?.throwIfCancelled();
  _verifyHostDescriptorDocument(
    descriptor,
    expectedRoot: _string(index, 'systemUI') ?? _string(index, 'rootAppId'),
    expectedPayloadSha256: selected.rootPayloadSha256,
  );
  return _ResolvedHostDocument(
    document: descriptor,
    baseUri: descriptorUri,
    catalog: entries,
    selectedCatalogEntry: selected,
    isIndex: true,
  );
}

void _verifyHostDescriptorDocument(
  Map<String, dynamic> descriptor, {
  String? expectedRoot,
  String? expectedPayloadSha256,
}) {
  if (descriptor['kind'] != 'pocket-editor-app-host') {
    throw const FormatException(
      'Pocket package index descriptor is not a host config',
    );
  }
  if (expectedRoot != null && descriptor['systemUI'] != expectedRoot) {
    throw const FormatException(
      'Pocket package index and host descriptor select different SystemUI apps',
    );
  }
  if (expectedPayloadSha256 != null) {
    final applications = _object(descriptor['applications'], 'applications');
    final rootId = _string(descriptor, 'systemUI');
    final root = rootId == null ? null : _packageMap(applications[rootId]);
    final actualPayload =
        (root == null ? null : _string(root, 'payloadSha256')) ??
        _string(descriptor, 'rootPayloadSha256');
    if (actualPayload == null ||
        actualPayload.toLowerCase() != expectedPayloadSha256.toLowerCase()) {
      throw const FormatException(
        'Pocket package index does not match the immutable root descriptor',
      );
    }
  }
}

PocketHostCatalogEntry _catalogEntry(
  Map<String, dynamic> index,
  Map<String, dynamic> value,
  Uri source,
  Set<String> allowedHttpHosts,
) {
  final descriptorValue =
      _string(value, 'hostConfigUrl') ?? _string(value, 'descriptorUrl');
  if (descriptorValue == null) {
    throw const FormatException(
      'Pocket package index is missing its immutable host descriptor',
    );
  }
  final hostConfigUrl = _resolveSameOriginUri(
    source,
    descriptorValue,
    source: source,
    allowedHttpHosts: allowedHttpHosts,
    label: 'Pocket host descriptor',
  );
  final rootHash =
      _string(value, 'rootPayloadSha256') ?? _string(value, 'payloadSha256');
  if (rootHash != null && !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(rootHash)) {
    throw const FormatException(
      'Pocket package index root payload hash is invalid',
    );
  }
  return PocketHostCatalogEntry(
    releaseId: _string(value, 'releaseId'),
    packageId:
        _string(value, 'packageId') ??
        _string(value, 'id') ??
        _string(index, 'packageId'),
    version: _string(value, 'version'),
    build: _integer(value, 'build', required: false),
    hostConfigUrl: hostConfigUrl,
    rootPayloadSha256: rootHash,
  );
}

Future<Map<String, dynamic>> _fetchJsonObject(
  HttpClient client,
  Uri uri, {
  required String errorLabel,
  required String progressStage,
  PocketHostLoadProgressCallback? onProgress,
  PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final opened = await _openHttpResponse(
    client,
    uri,
    cancellation: cancellation,
  );
  final response = opened.response;
  _checkCancellation(cancellation, abortRequest: opened.abort);
  if (response.statusCode != HttpStatus.ok) {
    throw HttpException(
      '$errorLabel request failed: ${response.statusCode}',
      uri: uri,
    );
  }
  final body = utf8.decode(
    await _readHttpBytes(
      response,
      uri: uri,
      maxBytes: _hostConfigMaxBytes,
      progressStage: progressStage,
      onProgress: onProgress,
      cancellation: cancellation,
      abortRequest: opened.abort,
    ),
  );
  cancellation?.throwIfCancelled();
  final value = jsonDecode(body);
  if (value is! Map) {
    throw FormatException('$errorLabel must be a JSON object');
  }
  return Map<String, dynamic>.from(value);
}

Uri _resolveSameOriginUri(
  Uri baseUri,
  String value, {
  required Uri source,
  required Set<String> allowedHttpHosts,
  required String label,
}) {
  final parsed = Uri.tryParse(value);
  if (parsed == null) {
    throw FormatException('$label URL is invalid: $value');
  }
  final resolved = parsed.hasScheme ? parsed : baseUri.resolve(value);
  if (resolved.userInfo.isNotEmpty ||
      resolved.host != source.host ||
      resolved.port != source.port ||
      resolved.scheme != source.scheme ||
      (resolved.scheme != 'https' && !_allowHttp(resolved, allowedHttpHosts))) {
    throw FormatException('$label URL is outside the host config: $value');
  }
  return resolved;
}

final class _ResolvedHostDocument {
  const _ResolvedHostDocument({
    required this.document,
    required this.baseUri,
    required this.catalog,
    required this.selectedCatalogEntry,
    required this.isIndex,
  });

  final Map<String, dynamic> document;
  final Uri baseUri;
  final List<PocketHostCatalogEntry> catalog;
  final PocketHostCatalogEntry? selectedCatalogEntry;
  final bool isIndex;
}

Future<List<int>> _fetchBytes(
  HttpClient client,
  Uri uri, {
  required int maxBytes,
  required String progressStage,
  int? progressTotalBytes,
  PocketHostLoadProgressCallback? onProgress,
  PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final opened = await _openHttpResponse(
    client,
    uri,
    cancellation: cancellation,
  );
  final response = opened.response;
  _checkCancellation(cancellation, abortRequest: opened.abort);
  if (response.statusCode != HttpStatus.ok) {
    throw HttpException(
      'Bootstrap asset request failed: ${response.statusCode}',
      uri: uri,
    );
  }
  return _readHttpBytes(
    response,
    uri: uri,
    maxBytes: maxBytes,
    progressStage: progressStage,
    progressTotalBytes: progressTotalBytes,
    onProgress: onProgress,
    cancellation: cancellation,
    abortRequest: opened.abort,
  );
}

final class _OpenedHttpResponse {
  const _OpenedHttpResponse(this.response, this.request);

  final HttpClientResponse response;
  final HttpClientRequest request;

  void abort() => request.abort();
}

Future<_OpenedHttpResponse> _openHttpResponse(
  HttpClient client,
  Uri uri, {
  PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final requestFuture = client.getUrl(uri);
  HttpClientRequest? request;
  try {
    final openedRequest = await _awaitCancellable(
      requestFuture.timeout(_httpRequestTimeout),
      cancellation,
    );
    request = openedRequest;
    cancellation?.throwIfCancelled();
    openedRequest.followRedirects = false;
    final response = await _awaitCancellable(
      openedRequest.close().timeout(_httpRequestTimeout),
      cancellation,
    );
    cancellation?.throwIfCancelled();
    return _OpenedHttpResponse(response, openedRequest);
  } on PocketUpdateCancellation {
    request?.abort();
    if (request == null && cancellation?.isCancelled == true) {
      // `getUrl` may still be connecting when cancellation wins. Abort the
      // request as soon as HttpClient hands it back, without closing the
      // caller-owned client.
      requestFuture.then<void>(
        (lateRequest) => lateRequest.abort(),
        onError: (Object _, StackTrace __) {},
      );
    }
    rethrow;
  } on TimeoutException {
    request?.abort();
    if (cancellation?.isCancelled == true) {
      throw const PocketUpdateCancellation();
    }
    throw HttpException('HTTP request timed out', uri: uri);
  }
}

Future<List<int>> _readHttpBytes(
  HttpClientResponse response, {
  required Uri uri,
  required int maxBytes,
  required String progressStage,
  int? progressTotalBytes,
  PocketHostLoadProgressCallback? onProgress,
  PocketCancellationToken? cancellation,
  void Function()? abortRequest,
}) async {
  cancellation?.throwIfCancelled();
  if (maxBytes < 0) {
    throw const FormatException('HTTP body size limit must not be negative');
  }
  final contentLength = response.contentLength;
  final knownTotalBytes =
      progressTotalBytes ?? (contentLength >= 0 ? contentLength : null);
  if (contentLength > maxBytes) {
    throw FormatException(
      'HTTP body exceeds the size limit for $uri: $contentLength > $maxBytes',
    );
  }
  final iterator = StreamIterator<List<int>>(response);
  final bytes = BytesBuilder(copy: false);
  var length = 0;
  var cancellationWon = false;
  void reportProgress() {
    cancellation?.throwIfCancelled();
    onProgress?.call(
      PocketHostLoadProgress(
        stage: progressStage,
        downloadedBytes: length,
        totalBytes: knownTotalBytes,
      ),
    );
  }

  Future<List<int>> readBody() async {
    reportProgress();
    while (await iterator.moveNext().timeout(_httpBodyTimeout)) {
      cancellation?.throwIfCancelled();
      final chunk = iterator.current;
      if (chunk.length > maxBytes - length) {
        throw FormatException('HTTP body exceeds the size limit for $uri');
      }
      bytes.add(chunk);
      length += chunk.length;
      reportProgress();
    }
    cancellation?.throwIfCancelled();
    return bytes.takeBytes();
  }

  try {
    return await _awaitCancellable(readBody(), cancellation);
  } on PocketUpdateCancellation {
    cancellationWon = true;
    abortRequest?.call();
    rethrow;
  } on TimeoutException {
    if (cancellation?.isCancelled == true) {
      cancellationWon = true;
      abortRequest?.call();
      throw const PocketUpdateCancellation();
    }
    throw HttpException('HTTP body timed out', uri: uri);
  } finally {
    final cleanup = iterator.cancel();
    if (cancellationWon) {
      // A response stream's cancellation may wait for its source to finish.
      // The request has already been aborted, so let that cleanup settle
      // without delaying cancellation of the host load itself.
      unawaited(cleanup.catchError((Object _, StackTrace __) {}));
    } else {
      await cleanup.timeout(_httpRequestTimeout, onTimeout: () {});
    }
  }
}
