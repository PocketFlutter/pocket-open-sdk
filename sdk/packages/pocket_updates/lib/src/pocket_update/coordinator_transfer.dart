part of '../pocket_update.dart';

extension _PocketUpdateCoordinatorTransfer on PocketUpdateCoordinator {
  Duration _retryBackoff(int attempt) {
    if (retryDelay <= Duration.zero) return Duration.zero;
    final shift = attempt < 0 ? 0 : (attempt > 4 ? 4 : attempt);
    final scaledMs = retryDelay.inMilliseconds * (1 << shift);
    return Duration(milliseconds: math.min(scaledMs, 4000));
  }

  List<Uri> get _candidateManifestUris => <Uri>[
    manifestUri,
    for (final fallback in fallbackManifestUris)
      if (fallback != manifestUri) fallback,
  ];

  // Resolve the fixed catalog on every check, failing over across configured
  // fallback mirrors on transient network/HTTP failures while failing closed on
  // deterministic signature or manifest-integrity errors.
  Future<({PocketSignedManifest signed, Uri uri, Uri originUri})> _fetchManifest(
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
  ) async {
    Object? lastTransientError;
    for (final candidateOrigin in _candidateManifestUris) {
      try {
        return await _fetchManifestFromOrigin(candidateOrigin, token, callback);
      } on PocketUpdateCancellation {
        rethrow;
      } on PocketPackageException catch (error) {
        if (error.code != 'manifest-download' &&
            error.code != 'http' &&
            error.code != 'http-timeout') {
          rethrow;
        }
        lastTransientError = error;
      } catch (error) {
        lastTransientError = error;
      }
    }
    if (lastTransientError is PocketPackageException) {
      throw lastTransientError;
    }
    throw PocketPackageException(
      'failed to fetch manifest: $lastTransientError',
      code: 'manifest-download',
    );
  }

  Future<({PocketSignedManifest signed, Uri uri, Uri originUri})>
  _fetchManifestFromOrigin(
    Uri originUri,
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
  ) async {
    final redactedOrigin = _redactUpdateUri(originUri);
    final Uint8List first;
    try {
      first = await _fetchManifestBytes(originUri, token, callback);
    } on PocketUpdateCancellation {
      rethrow;
    } on PocketPackageException catch (error) {
      throw error.withContext(
        stage: PocketPackageErrorStage.manifest,
        httpStatus: _extractHttpStatus(error),
        failedUrl: redactedOrigin,
      );
    }
    final Object? value;
    try {
      value = jsonDecode(utf8.decode(first));
    } on FormatException catch (error) {
      throw PocketPackageException(
        'invalid manifest JSON: $error',
        code: 'manifest-encoding',
        stage: PocketPackageErrorStage.manifest,
        failedUrl: redactedOrigin,
      );
    }
    if (value is! Map || value['kind'] != 'pocket-editor-package-index') {
      try {
        return (
          signed: PocketSignedManifest.fromBytes(first),
          uri: originUri,
          originUri: originUri,
        );
      } on PocketPackageException catch (error) {
        throw error.withContext(
          stage: PocketPackageErrorStage.manifest,
          failedUrl: redactedOrigin,
        );
      }
    }
    final latest = value['latest'];
    if (value['schemaVersion'] != 1 ||
        value['packageId'] != appId ||
        latest is! Map ||
        latest['id'] != appId ||
        latest['manifestUrl'] is! String) {
      throw PocketPackageException(
        'package index does not describe the requested app',
        code: 'manifest-index',
        stage: PocketPackageErrorStage.index,
        failedUrl: redactedOrigin,
      );
    }
    final uri = originUri.resolve(latest['manifestUrl'] as String);
    if (uri.scheme != originUri.scheme ||
        uri.host != originUri.host ||
        uri.port != originUri.port ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri == originUri) {
      throw PocketPackageException(
        'package index manifest escaped its origin or references itself',
        code: 'manifest-url',
        stage: PocketPackageErrorStage.index,
        failedUrl: redactedOrigin,
      );
    }
    final redactedManifest = _redactUpdateUri(uri);
    final Uint8List manifestBytes;
    try {
      manifestBytes = await _fetchManifestBytes(uri, token, callback);
    } on PocketUpdateCancellation {
      rethrow;
    } on PocketPackageException catch (error) {
      throw error.withContext(
        stage: PocketPackageErrorStage.manifest,
        httpStatus: _extractHttpStatus(error),
        failedUrl: redactedManifest,
      );
    }
    final PocketSignedManifest signed;
    try {
      signed = PocketSignedManifest.fromBytes(manifestBytes);
    } on PocketPackageException catch (error) {
      throw error.withContext(
        stage: PocketPackageErrorStage.manifest,
        failedUrl: redactedManifest,
      );
    }
    if (latest['version'] != signed.payload.version ||
        latest['build'] != signed.payload.build ||
        (latest['payloadSha256'] != null &&
            latest['payloadSha256'] !=
                crypto.sha256.convert(signed.payloadBytes).toString())) {
      throw PocketPackageException(
        'package index and signed manifest describe different releases',
        code: 'manifest-index',
        stage: PocketPackageErrorStage.index,
        failedUrl: redactedManifest,
      );
    }
    return (signed: signed, uri: uri, originUri: originUri);
  }

  Future<Uint8List> _fetchManifestBytes(
    Uri uri,
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
  ) async {
    final response = await _openWithRetry(uri, token, callback);
    if (response.contentLength != null &&
        response.contentLength! > maxManifestBytes) {
      throw const PocketPackageException(
        'manifest exceeds size limit',
        code: 'manifest-size',
      );
    }
    final builder = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response.bytes) {
      token.throwIfCancelled();
      length += chunk.length;
      if (length > maxManifestBytes) {
        throw const PocketPackageException(
          'manifest exceeds size limit',
          code: 'manifest-size',
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<void> _refreshTrustPolicy(
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
  ) async {
    final store = trustStore;
    if (store == null) return;
    final uri = trustPolicyUri;
    if (uri == null) {
      // This is the restart/offline path: a configured trust store is still
      // fail-closed when no signed policy has been persisted.
      try {
        await store.current();
      } on PocketTrustException catch (error) {
        throw PocketPackageException(error.message, code: error.code);
      }
      return;
    }
    final response = await _openWithRetry(
      uri,
      token,
      callback,
      resource: 'trust policy',
    );
    if (response.contentLength != null &&
        response.contentLength! > maxManifestBytes) {
      throw const PocketPackageException(
        'trust policy exceeds size limit',
        code: 'trust-policy-size',
      );
    }
    final builder = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in response.bytes) {
      token.throwIfCancelled();
      length += chunk.length;
      if (length > maxManifestBytes) {
        throw const PocketPackageException(
          'trust policy exceeds size limit',
          code: 'trust-policy-size',
        );
      }
      builder.add(chunk);
    }
    try {
      await store.installBytes(builder.takeBytes());
    } on PocketTrustException catch (error) {
      throw PocketPackageException(error.message, code: error.code);
    }
  }

  Future<File> _download(
    Uri originManifestUri,
    Uri artifactManifestUri,
    PocketManifestFile file,
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
    int completed,
    int totalToDownload,
  ) async {
    final declared = Uri.tryParse(file.url);
    if (declared == null ||
        declared.hasScheme ||
        declared.host.isNotEmpty ||
        declared.path.startsWith('/')) {
      throw const PocketPackageException(
        'manifest file URL must be relative',
        code: 'manifest-url',
        stage: PocketPackageErrorStage.blob,
      );
    }
    final uri = artifactManifestUri.resolve(file.url);
    final redacted = _redactUpdateUri(uri);
    if (uri.scheme != originManifestUri.scheme ||
        uri.host != originManifestUri.host ||
        uri.port != originManifestUri.port) {
      throw PocketPackageException(
        'manifest file escaped manifest origin',
        code: 'manifest-url',
        stage: PocketPackageErrorStage.blob,
        failedUrl: redacted,
      );
    }
    Object? lastError;
    final activeTransport = transport;
    final resumableTransport =
        activeTransport is ResumablePocketUpdateTransport
        ? activeTransport
        : null;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        if (resumableTransport != null) {
          final partialLen = await _store.partialBlobLength(file);
          final response = await resumableTransport.openRange(
            uri,
            startOffset: partialLen,
            cancellation: token,
          );
          final effectiveResume = response.isPartialContent ? partialLen : 0;
          final expectedRemaining = file.size - effectiveResume;
          if (response.contentLength != null &&
              response.contentLength != expectedRemaining) {
            throw PocketPackageException(
              'download size differs from manifest',
              code: 'download-size',
              stage: PocketPackageErrorStage.blob,
              failedUrl: redacted,
            );
          }
          return await _store.writeResumableBlob(
            file: file,
            bytes: response.bytes,
            resumeOffset: effectiveResume,
            cancellation: token,
            maxBytes: maxFileBytes,
            onBytes: (received) => _report(
              callback,
              PocketUpdateProgress(
                stage: attempt == 0
                    ? PocketUpdateStage.downloading
                    : PocketUpdateStage.retry,
                downloadedBytes: completed + received,
                totalBytes: totalToDownload,
                fileSha256: file.sha256,
                attempt: attempt,
              ),
            ),
          );
        }
        final response = await transport.open(uri, cancellation: token);
        if (response.contentLength != null &&
            response.contentLength != file.size) {
          throw PocketPackageException(
            'download size differs from manifest',
            code: 'download-size',
            stage: PocketPackageErrorStage.blob,
            failedUrl: redacted,
          );
        }
        return await _store.writeBlob(
          file: file,
          bytes: response.bytes,
          cancellation: token,
          maxBytes: maxFileBytes,
          onBytes: (received) => _report(
            callback,
            PocketUpdateProgress(
              stage: attempt == 0
                  ? PocketUpdateStage.downloading
                  : PocketUpdateStage.retry,
              downloadedBytes: completed + received,
              totalBytes: totalToDownload,
              fileSha256: file.sha256,
              attempt: attempt,
            ),
          ),
        );
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        if (_isDeterministicValidationError(error)) {
          throw _enrichBlobError(error, redacted);
        }
        lastError = error;
        if (_isDeterministicHttpMiss(error) || attempt >= maxRetries) break;
        final resumedSoFar = resumableTransport != null
            ? await _store.partialBlobLength(file)
            : 0;
        _report(
          callback,
          PocketUpdateProgress(
            stage: PocketUpdateStage.retry,
            downloadedBytes: completed + resumedSoFar,
            totalBytes: totalToDownload,
            attempt: attempt + 1,
            fileSha256: file.sha256,
          ),
        );
        await Future.any(<Future<void>>[
          Future<void>.delayed(_retryBackoff(attempt)),
          token.whenCancelled.then<void>(
            (_) => throw const PocketUpdateCancellation(),
          ),
        ]);
      }
    }
    if (lastError is PocketPackageException) {
      throw _enrichBlobError(lastError, redacted);
    }
    throw PocketPackageException(
      'failed to download ${file.sha256}: ${_sanitizeUpdateText(lastError.toString())}',
      code: 'download',
      stage: PocketPackageErrorStage.blob,
      httpStatus: _extractHttpStatus(lastError!),
      failedUrl: redacted,
    );
  }

  Uri _resolveBundleUri(
    Uri originManifestUri,
    Uri artifactManifestUri,
    PocketManifestBundle bundle,
  ) {
    final declared = Uri.tryParse(bundle.url);
    if (declared == null ||
        declared.hasScheme ||
        declared.host.isNotEmpty ||
        declared.path.startsWith('/')) {
      throw const PocketPackageException(
        'manifest bundle URL must be relative',
        code: 'manifest-url',
        stage: PocketPackageErrorStage.bundle,
      );
    }
    final uri = artifactManifestUri.resolve(bundle.url);
    if (uri.scheme != originManifestUri.scheme ||
        uri.host != originManifestUri.host ||
        uri.port != originManifestUri.port) {
      throw PocketPackageException(
        'manifest bundle escaped manifest origin',
        code: 'manifest-url',
        stage: PocketPackageErrorStage.bundle,
        failedUrl: _redactUpdateUri(uri),
      );
    }
    return uri;
  }

  Future<Map<String, File>> _downloadBundleZip({
    required Uri originManifestUri,
    required Uri artifactManifestUri,
    required PocketManifestBundle bundle,
    required List<PocketManifestFile> expectedFiles,
    required PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
    void Function()? onArchiveVerified,
    void Function(PocketPackagePreparationProgress)? onPreparationProgress,
  }) async {
    final uri = _resolveBundleUri(
      originManifestUri,
      artifactManifestUri,
      bundle,
    );
    final redacted = _redactUpdateUri(uri);
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final response = await transport.open(uri, cancellation: token);
        if (response.contentLength != null &&
            response.contentLength != bundle.size) {
          throw PocketPackageException(
            'bundle download size differs from manifest',
            code: 'download-size',
            stage: PocketPackageErrorStage.bundle,
            failedUrl: redacted,
          );
        }
        return await _store.writeBundleZip(
          bundle: bundle,
          expectedFiles: expectedFiles,
          bytes: response.bytes,
          cancellation: token,
          maxArchiveBytes: maxTotalBytes,
          maxTotalBytes: maxTotalBytes,
          onArchiveVerified: onArchiveVerified,
          onPreparationProgress: onPreparationProgress,
          onBytes: (received) => _report(
            callback,
            PocketUpdateProgress(
              stage: attempt == 0
                  ? PocketUpdateStage.downloading
                  : PocketUpdateStage.retry,
              downloadedBytes: received,
              totalBytes: bundle.size,
              fileSha256: bundle.sha256,
              attempt: attempt,
            ),
          ),
        );
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        if (_isDeterministicValidationError(error)) {
          throw _enrichBundleError(error, redacted);
        }
        lastError = error;
        if (_isDeterministicHttpMiss(error) || attempt >= maxRetries) break;
        _report(
          callback,
          PocketUpdateProgress(
            stage: PocketUpdateStage.retry,
            attempt: attempt + 1,
            fileSha256: bundle.sha256,
          ),
        );
        await Future.any(<Future<void>>[
          Future<void>.delayed(_retryBackoff(attempt)),
          token.whenCancelled.then<void>(
            (_) => throw const PocketUpdateCancellation(),
          ),
        ]);
      }
    }
    if (lastError is PocketPackageException) {
      throw _enrichBundleError(lastError, redacted);
    }
    throw PocketPackageException(
      'failed to download bundle ${bundle.sha256}: ${_sanitizeUpdateText(lastError.toString())}',
      code: 'download',
      stage: PocketPackageErrorStage.bundle,
      httpStatus: _extractHttpStatus(lastError!),
      failedUrl: redacted,
    );
  }

  Future<PocketDownloadResponse> _openWithRetry(
    Uri uri,
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback, {
    String resource = 'manifest',
  }) async {
    final redacted = _redactUpdateUri(uri);
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        return await transport.open(uri, cancellation: token);
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        lastError = error;
        if (_isDeterministicHttpMiss(error) || attempt >= maxRetries) break;
        _report(
          callback,
          PocketUpdateProgress(
            stage: PocketUpdateStage.retry,
            attempt: attempt + 1,
          ),
        );
        await Future.any(<Future<void>>[
          Future<void>.delayed(_retryBackoff(attempt)),
          token.whenCancelled.then<void>(
            (_) => throw const PocketUpdateCancellation(),
          ),
        ]);
      }
    }
    final status = _extractHttpStatus(lastError!);
    final code = lastError is PocketPackageException && lastError.code == 'http'
        ? 'http'
        : 'manifest-download';
    throw PocketPackageException(
      'failed to fetch $resource: ${_sanitizeUpdateText(lastError.toString())}',
      code: code,
      stage: PocketPackageErrorStage.manifest,
      httpStatus: status,
      failedUrl: redacted,
    );
  }

  void _validateSingleManifestUri(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final loopback =
        uri.host == '127.0.0.1' ||
        uri.host == 'localhost' ||
        uri.host == '::1';
    final debug =
        scheme == 'http' &&
        (loopback || debugHttpHosts.contains(uri.host.toLowerCase()));
    if (scheme != 'https' && !debug) {
      throw const PocketPackageException(
        'manifest URL must use HTTPS or an allowed debug host',
        code: 'manifest-url',
      );
    }
  }

  void _validateManifestUri() {
    for (final candidate in _candidateManifestUris) {
      _validateSingleManifestUri(candidate);
    }
  }

  void _validateTrustPolicyUri() {
    final uri = trustPolicyUri;
    if (uri == null) return;
    final scheme = uri.scheme.toLowerCase();
    final loopback =
        uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1';
    final debug =
        scheme == 'http' &&
        (loopback || debugHttpHosts.contains(uri.host.toLowerCase()));
    if (scheme != 'https' && !debug) {
      throw const PocketPackageException(
        'trust policy URL must use HTTPS or an allowed debug host',
        code: 'trust-policy-url',
      );
    }
  }
}

bool _isDeterministicHttpMiss(Object error) {
  if (error is! PocketPackageException || error.code != 'http') return false;
  final status = _extractHttpStatus(error);
  return status == 404 || status == 401 || status == 403;
}

int? _extractHttpStatus(Object error) {
  if (error is PocketPackageException && error.httpStatus != null) {
    return error.httpStatus;
  }
  if (error is DioException) {
    return error.response?.statusCode;
  }
  if (error is PocketPackageException && error.code == 'http') {
    final match = RegExp(r'\bHTTP\s+(\d{3})\b').firstMatch(error.message);
    if (match != null) return int.tryParse(match.group(1)!);
  }
  return null;
}

PocketPackageException _enrichBundleError(Object error, String redactedUrl) {
  if (error is PocketPackageException) {
    final stage = switch (error.code) {
      'download-hash' => PocketPackageErrorStage.verify,
      'bundle-format' ||
      'bundle-content' ||
      'native-archive-unavailable' => PocketPackageErrorStage.extract,
      _ => PocketPackageErrorStage.bundle,
    };
    return error.withContext(
      stage: stage,
      httpStatus: _extractHttpStatus(error),
      failedUrl: redactedUrl,
    );
  }
  return PocketPackageException(
    _sanitizeUpdateText(error.toString()),
    code: 'download',
    stage: PocketPackageErrorStage.bundle,
    httpStatus: _extractHttpStatus(error),
    failedUrl: redactedUrl,
  );
}

PocketPackageException _enrichBlobError(Object error, String redactedUrl) {
  if (error is PocketPackageException) {
    final stage = error.code == 'download-hash'
        ? PocketPackageErrorStage.verify
        : PocketPackageErrorStage.blob;
    return error.withContext(
      stage: stage,
      httpStatus: _extractHttpStatus(error),
      failedUrl: redactedUrl,
    );
  }
  return PocketPackageException(
    _sanitizeUpdateText(error.toString()),
    code: 'download',
    stage: PocketPackageErrorStage.blob,
    httpStatus: _extractHttpStatus(error),
    failedUrl: redactedUrl,
  );
}

bool _isBundleFallbackEligibleError(Object error) {
  if (error is PocketUpdateCancellation) return false;
  if (error is PocketPackageException) {
    return error.code == 'http' ||
        error.code == 'http-timeout' ||
        error.code == 'download';
  }
  return error is SocketException ||
      error is HttpException ||
      error is DioException ||
      error is TimeoutException;
}
