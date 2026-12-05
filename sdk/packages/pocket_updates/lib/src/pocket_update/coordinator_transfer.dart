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
    final first = await _fetchManifestBytes(originUri, token, callback);
    final value = jsonDecode(utf8.decode(first));
    if (value is! Map || value['kind'] != 'pocket-editor-package-index') {
      return (
        signed: PocketSignedManifest.fromBytes(first),
        uri: originUri,
        originUri: originUri,
      );
    }
    final latest = value['latest'];
    if (value['schemaVersion'] != 1 ||
        value['packageId'] != appId ||
        latest is! Map ||
        latest['id'] != appId ||
        latest['manifestUrl'] is! String) {
      throw const PocketPackageException(
        'package index does not describe the requested app',
        code: 'manifest-index',
      );
    }
    final uri = originUri.resolve(latest['manifestUrl'] as String);
    if (uri.scheme != originUri.scheme ||
        uri.host != originUri.host ||
        uri.port != originUri.port ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri == originUri) {
      throw const PocketPackageException(
        'package index manifest escaped its origin or references itself',
        code: 'manifest-url',
      );
    }
    final signed = PocketSignedManifest.fromBytes(
      await _fetchManifestBytes(uri, token, callback),
    );
    if (latest['version'] != signed.payload.version ||
        latest['build'] != signed.payload.build ||
        (latest['payloadSha256'] != null &&
            latest['payloadSha256'] !=
                crypto.sha256.convert(signed.payloadBytes).toString())) {
      throw const PocketPackageException(
        'package index and signed manifest describe different releases',
        code: 'manifest-index',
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
      );
    }
    final uri = artifactManifestUri.resolve(file.url);
    if (uri.scheme != originManifestUri.scheme ||
        uri.host != originManifestUri.host ||
        uri.port != originManifestUri.port) {
      throw const PocketPackageException(
        'manifest file escaped manifest origin',
        code: 'manifest-url',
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
            throw const PocketPackageException(
              'download size differs from manifest',
              code: 'download-size',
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
          throw const PocketPackageException(
            'download size differs from manifest',
            code: 'download-size',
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
          rethrow;
        }
        lastError = error;
        if (attempt >= maxRetries) break;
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
    if (lastError is PocketPackageException &&
        lastError.code != 'http' &&
        lastError.code != 'http-timeout') {
      throw lastError;
    }
    throw PocketPackageException(
      'failed to download ${file.sha256}: $lastError',
      code: 'download',
    );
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
    final declared = Uri.tryParse(bundle.url);
    if (declared == null ||
        declared.hasScheme ||
        declared.host.isNotEmpty ||
        declared.path.startsWith('/')) {
      throw const PocketPackageException(
        'manifest bundle URL must be relative',
        code: 'manifest-url',
      );
    }
    final uri = artifactManifestUri.resolve(bundle.url);
    if (uri.scheme != originManifestUri.scheme ||
        uri.host != originManifestUri.host ||
        uri.port != originManifestUri.port) {
      throw const PocketPackageException(
        'manifest bundle escaped manifest origin',
        code: 'manifest-url',
      );
    }
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final response = await transport.open(uri, cancellation: token);
        if (response.contentLength != null &&
            response.contentLength != bundle.size) {
          throw const PocketPackageException(
            'bundle download size differs from manifest',
            code: 'download-size',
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
          rethrow;
        }
        lastError = error;
        if (attempt >= maxRetries) break;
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
    if (lastError is PocketPackageException &&
        lastError.code != 'http' &&
        lastError.code != 'http-timeout') {
      throw lastError;
    }
    throw PocketPackageException(
      'failed to download bundle ${bundle.sha256}: $lastError',
      code: 'download',
    );
  }

  Future<PocketDownloadResponse> _openWithRetry(
    Uri uri,
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback, {
    String resource = 'manifest',
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        return await transport.open(uri, cancellation: token);
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        lastError = error;
        final isDeterministicHttpMiss =
            error is PocketPackageException &&
            error.code == 'http' &&
            (error.message.contains('HTTP 404 ') ||
                error.message.contains('HTTP 401 ') ||
                error.message.contains('HTTP 403 '));
        if (isDeterministicHttpMiss || attempt >= maxRetries) break;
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
    throw PocketPackageException(
      'failed to fetch $resource: $lastError',
      code: 'manifest-download',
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
