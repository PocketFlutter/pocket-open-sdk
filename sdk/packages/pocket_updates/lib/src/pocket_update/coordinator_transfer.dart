part of '../pocket_update.dart';

extension _PocketUpdateCoordinatorTransfer on PocketUpdateCoordinator {
  // Resolve the fixed catalog on every check. Keep the resolved manifest URI
  // local to this preparation so another check cannot change its blob base.
  Future<({PocketSignedManifest signed, Uri uri})> _fetchManifest(
    PocketCancellationToken token,
    PocketUpdateProgressCallback? callback,
  ) async {
    final first = await _fetchManifestBytes(manifestUri, token, callback);
    final value = jsonDecode(utf8.decode(first));
    if (value is! Map || value['kind'] != 'pocket-editor-package-index') {
      return (signed: PocketSignedManifest.fromBytes(first), uri: manifestUri);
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
    final uri = manifestUri.resolve(latest['manifestUrl'] as String);
    if (uri.scheme != manifestUri.scheme ||
        uri.host != manifestUri.host ||
        uri.port != manifestUri.port ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri == manifestUri) {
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
    return (signed: signed, uri: uri);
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
    if (uri.scheme != manifestUri.scheme ||
        uri.host != manifestUri.host ||
        uri.port != manifestUri.port) {
      throw const PocketPackageException(
        'manifest file escaped manifest origin',
        code: 'manifest-url',
      );
    }
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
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
        _report(
          callback,
          PocketUpdateProgress(
            stage: PocketUpdateStage.retry,
            downloadedBytes: completed,
            totalBytes: totalToDownload,
            attempt: attempt + 1,
            fileSha256: file.sha256,
          ),
        );
        await Future.any(<Future<void>>[
          Future<void>.delayed(retryDelay),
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
    if (uri.scheme != manifestUri.scheme ||
        uri.host != manifestUri.host ||
        uri.port != manifestUri.port) {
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
          Future<void>.delayed(retryDelay),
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
        if (attempt >= maxRetries) break;
        _report(
          callback,
          PocketUpdateProgress(
            stage: PocketUpdateStage.retry,
            attempt: attempt + 1,
          ),
        );
        await Future.any(<Future<void>>[
          Future<void>.delayed(retryDelay),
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

  void _validateManifestUri() {
    final scheme = manifestUri.scheme.toLowerCase();
    final loopback =
        manifestUri.host == '127.0.0.1' ||
        manifestUri.host == 'localhost' ||
        manifestUri.host == '::1';
    final debug =
        scheme == 'http' &&
        (loopback || debugHttpHosts.contains(manifestUri.host.toLowerCase()));
    if (scheme != 'https' && !debug) {
      throw const PocketPackageException(
        'manifest URL must use HTTPS or an allowed debug host',
        code: 'manifest-url',
      );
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
