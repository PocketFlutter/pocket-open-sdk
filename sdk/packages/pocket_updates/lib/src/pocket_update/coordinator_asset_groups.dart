part of '../pocket_update.dart';

extension _PocketUpdateCoordinatorAssetGroups on PocketUpdateCoordinator {
  List<String> _normalizeRequestedGroups(List<String> rawGroupIds) {
    final seen = <String>{};
    final result = <String>[];
    for (final raw in rawGroupIds) {
      final trimmed = raw.trim();
      if (seen.add(trimmed)) {
        result.add(trimmed);
      }
    }
    return List<String>.unmodifiable(result);
  }

  Future<({Uri originUri, Uri artifactUri})> _resolveOriginForPackage(
    PocketPackage package,
  ) async {
    _validateManifestUri();
    final persisted = await _store.readArtifactOrigin(package);
    if (persisted != null) {
      final matchesConfigured = _candidateManifestUris.any(
        (candidate) =>
            candidate.scheme == persisted.originManifestUri.scheme &&
            candidate.host.toLowerCase() ==
                persisted.originManifestUri.host.toLowerCase() &&
            candidate.port == persisted.originManifestUri.port,
      );
      if (matchesConfigured) {
        _validateSingleManifestUri(persisted.originManifestUri);
        return (
          originUri: persisted.originManifestUri,
          artifactUri: persisted.artifactManifestUri,
        );
      }
      // If the configured host/port changed across restarts (e.g. a re-bound
      // local mirror or loopback test server) while keeping the same index path,
      // rebase the immutable release path onto the configured manifest origin.
      for (final candidate in _candidateManifestUris) {
        if (candidate.path == persisted.originManifestUri.path &&
            persisted.artifactManifestUri.path !=
                persisted.originManifestUri.path) {
          final rebasedArtifact = Uri(
            scheme: candidate.scheme,
            host: candidate.host,
            port: candidate.hasPort ? candidate.port : null,
            path: persisted.artifactManifestUri.path,
          );
          return (originUri: candidate, artifactUri: rebasedArtifact);
        }
      }
    }
    return (originUri: manifestUri, artifactUri: manifestUri);
  }

  Future<File> _downloadSingleAssetGroupBlob({
    required Uri originManifestUri,
    required Uri artifactManifestUri,
    required PocketManifestFile file,
    required PocketCancellationToken token,
    required void Function(int receivedBytes) onFileBytesReceived,
  }) async {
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
            onBytes: onFileBytesReceived,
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
          onBytes: onFileBytesReceived,
        );
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        if (_isDeterministicValidationError(error) ||
            _isInsufficientStorageError(error)) {
          rethrow;
        }
        lastError = error;
        if (_isDeterministicHttpMiss(error) || attempt >= maxRetries) break;
        await Future.any(<Future<void>>[
          Future<void>.delayed(_retryBackoff(attempt)),
          token.whenCancelled.then<void>(
            (_) => throw const PocketUpdateCancellation(),
          ),
        ]);
      }
    }
    if (lastError != null) {
      throw lastError;
    }
    throw PocketPackageException(
      'failed to download ${file.sha256}',
      code: 'download',
      stage: PocketPackageErrorStage.blob,
      failedUrl: redacted,
    );
  }

  Future<
    ({
      PocketAssetGroupStatus status,
      Map<String, PocketManifestFile> missingFilesBySha,
      Map<String, List<String>> missingAssetNamesBySha,
      Map<String, PocketManifestFile> allFilesBySha,
      Set<String> invalidatedAssets,
    })
  >
  _evaluateAssetGroupsState(
    PocketPackage package,
    List<String> rawGroupIds, {
    PocketCancellationToken? cancellation,
  }) async {
    final requested = _normalizeRequestedGroups(rawGroupIds);
    final payload = package.manifest.payload;
    final assetGroups = payload.assetGroups;
    if (assetGroups == null) {
      return (
        status: PocketAssetGroupStatus(
          configured: false,
          groupIds: requested,
          resolvedGroupIds: const <String>[],
          state: PocketAssetGroupAvailability.ready,
          readyBytes: 0,
          totalBytes: 0,
          remainingBytes: 0,
          readyFiles: 0,
          totalFiles: 0,
        ),
        missingFilesBySha: const <String, PocketManifestFile>{},
        missingAssetNamesBySha: const <String, List<String>>{},
        allFilesBySha: const <String, PocketManifestFile>{},
        invalidatedAssets: const <String>{},
      );
    }

    final unknownGroups = <String>[];
    for (final groupId in requested) {
      if (!isValidPocketAssetGroupId(groupId) ||
          !assetGroups.groups.containsKey(groupId)) {
        unknownGroups.add(groupId);
      }
    }
    if (unknownGroups.isNotEmpty || requested.isEmpty) {
      return (
        status: PocketAssetGroupStatus(
          configured: true,
          groupIds: requested,
          resolvedGroupIds: const <String>[],
          unknownGroups: List<String>.unmodifiable(unknownGroups),
          state: unknownGroups.isNotEmpty
              ? PocketAssetGroupAvailability.missing
              : PocketAssetGroupAvailability.ready,
          readyBytes: 0,
          totalBytes: 0,
          remainingBytes: 0,
          readyFiles: 0,
          totalFiles: 0,
        ),
        missingFilesBySha: const <String, PocketManifestFile>{},
        missingAssetNamesBySha: const <String, List<String>>{},
        allFilesBySha: const <String, PocketManifestFile>{},
        invalidatedAssets: const <String>{},
      );
    }

    final resolvedGroupIds = assetGroups.resolveGroupClosure(requested);
    final filesByHash = payload.filesByHash;

    // Verify each referenced asset once across the DAG closure.
    final verifiedAssetReady = <String, bool>{};
    final invalidatedAssets = <String>{};
    for (final groupId in resolvedGroupIds) {
      final spec = assetGroups.groups[groupId]!;
      for (final assetName in spec.assets) {
        if (verifiedAssetReady.containsKey(assetName)) continue;
        final expected = payload.assets[assetName];
        if (expected == null) {
          verifiedAssetReady[assetName] = false;
          continue;
        }
        final wasMarkedMaterialized = package.isAssetMaterialized(assetName);
        final ok = await _store.verifyMaterializedLooseAsset(
          package,
          assetName: assetName,
          expected: expected,
          verifyHash: true,
          cancellation: cancellation,
        );
        if (wasMarkedMaterialized && !ok) {
          invalidatedAssets.add(assetName);
        }
        verifiedAssetReady[assetName] = ok;
      }
    }

    final groupDetails = <String, PocketAssetGroupDetail>{};
    final closureFilesBySha = <String, PocketManifestFile>{};
    final closureAssetsBySha = <String, Set<String>>{};

    for (final groupId in resolvedGroupIds) {
      final spec = assetGroups.groups[groupId]!;
      final groupFilesBySha = <String, PocketManifestFile>{};
      final groupAssetsBySha = <String, Set<String>>{};
      for (final assetName in spec.assets) {
        final asset = payload.assets[assetName];
        if (asset == null) continue;
        final file = filesByHash[asset.sha256];
        if (file == null) continue;
        groupFilesBySha[asset.sha256] = file;
        groupAssetsBySha.putIfAbsent(asset.sha256, () => <String>{}).add(
          assetName,
        );
        closureFilesBySha[asset.sha256] = file;
        closureAssetsBySha.putIfAbsent(asset.sha256, () => <String>{}).add(
          assetName,
        );
      }

      var gReadyFiles = 0;
      var gReadyBytes = 0;
      var gTotalBytes = 0;
      var gAnyDownloading = false;
      for (final entry in groupFilesBySha.entries) {
        final sha = entry.key;
        final file = entry.value;
        gTotalBytes += file.size;
        final allAssetsReady = groupAssetsBySha[sha]!.every(
          (name) => verifiedAssetReady[name] == true,
        );
        if (allAssetsReady) {
          gReadyFiles++;
          gReadyBytes += file.size;
        } else if (_assetGroupScheduler.isDownloading(sha)) {
          gAnyDownloading = true;
        }
      }
      final gTotalFiles = groupFilesBySha.length;
      final gState = gReadyFiles == gTotalFiles
          ? PocketAssetGroupAvailability.ready
          : gAnyDownloading
          ? PocketAssetGroupAvailability.downloading
          : gReadyFiles > 0
          ? PocketAssetGroupAvailability.partial
          : PocketAssetGroupAvailability.missing;
      groupDetails[groupId] = PocketAssetGroupDetail(
        groupId: groupId,
        state: gState,
        readyBytes: gReadyBytes,
        totalBytes: gTotalBytes,
        remainingBytes: gTotalBytes - gReadyBytes,
        readyFiles: gReadyFiles,
        totalFiles: gTotalFiles,
        deps: spec.deps,
      );
    }

    var totalBytes = 0;
    var readyBytes = 0;
    var readyFiles = 0;
    var anyDownloading = false;
    final missingFilesBySha = <String, PocketManifestFile>{};
    final missingAssetNamesBySha = <String, List<String>>{};

    for (final entry in closureFilesBySha.entries) {
      final sha = entry.key;
      final file = entry.value;
      totalBytes += file.size;
      final assetNames = closureAssetsBySha[sha]!;
      final unmaterialized = assetNames
          .where((name) => verifiedAssetReady[name] != true)
          .toList(growable: false);
      if (unmaterialized.isEmpty) {
        readyFiles++;
        readyBytes += file.size;
      } else {
        missingFilesBySha[sha] = file;
        missingAssetNamesBySha[sha] = unmaterialized;
        if (_assetGroupScheduler.isDownloading(sha)) {
          anyDownloading = true;
        }
      }
    }

    final totalFiles = closureFilesBySha.length;
    final overallState = readyFiles == totalFiles
        ? PocketAssetGroupAvailability.ready
        : anyDownloading
        ? PocketAssetGroupAvailability.downloading
        : readyFiles > 0
        ? PocketAssetGroupAvailability.partial
        : PocketAssetGroupAvailability.missing;

    return (
      status: PocketAssetGroupStatus(
        configured: true,
        groupIds: requested,
        resolvedGroupIds: resolvedGroupIds,
        state: overallState,
        readyBytes: readyBytes,
        totalBytes: totalBytes,
        remainingBytes: totalBytes - readyBytes,
        readyFiles: readyFiles,
        totalFiles: totalFiles,
        groups: Map<String, PocketAssetGroupDetail>.unmodifiable(groupDetails),
      ),
      missingFilesBySha: missingFilesBySha,
      missingAssetNamesBySha: missingAssetNamesBySha,
      allFilesBySha: closureFilesBySha,
      invalidatedAssets: invalidatedAssets,
    );
  }

  Future<PocketAssetGroupStatus> _inspectAssetGroupsImpl({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
  }) async {
    final package = _extractPackage(mountedPackage);
    final evaluated = await _evaluateAssetGroupsState(package, groupIds);
    return evaluated.status;
  }

  Future<PocketAssetGroupsFetchResult> _ensureAssetGroupsImpl({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
    PocketAssetGroupPriority priority = PocketAssetGroupPriority.high,
    PocketCancellationToken? cancellation,
    PocketAssetGroupsProgressCallback? onProgress,
    PocketAssetMaterializedCallback? onAssetsMaterialized,
  }) async {
    final token = cancellation ?? PocketCancellationToken();
    final package = _extractPackage(mountedPackage);
    _store.protectVersion(package.versionId);
    try {
      if (token.isCancelled) {
        final snapshot = await _evaluateAssetGroupsState(package, groupIds);
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.cancelled,
          status: snapshot.status,
          message: 'Asset group download was cancelled',
        );
      }

      var evaluated = await _evaluateAssetGroupsState(
        package,
        groupIds,
        cancellation: token,
      );
      if (evaluated.invalidatedAssets.isNotEmpty) {
        onAssetsMaterialized?.call(const <String>{});
      }
      final initialStatus = evaluated.status;
      if (!initialStatus.ok) {
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.unknownGroup,
          status: initialStatus,
          message:
              'Unknown asset group(s): ${initialStatus.unknownGroups.join(', ')}',
        );
      }
      if (!initialStatus.configured ||
          initialStatus.state == PocketAssetGroupAvailability.ready) {
        onProgress?.call(
          PocketAssetGroupsProgress(
            groupIds: initialStatus.groupIds,
            stage: 'ready',
            downloadedBytes: initialStatus.totalBytes,
            totalBytes: initialStatus.totalBytes,
            readyFiles: initialStatus.totalFiles,
            totalFiles: initialStatus.totalFiles,
          ),
        );
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.ready,
          status: initialStatus,
          reusedFiles: initialStatus.totalFiles,
        );
      }

      onProgress?.call(
        PocketAssetGroupsProgress(
          groupIds: initialStatus.groupIds,
          stage: 'checking',
          downloadedBytes: initialStatus.readyBytes,
          totalBytes: initialStatus.totalBytes,
          readyFiles: initialStatus.readyFiles,
          totalFiles: initialStatus.totalFiles,
        ),
      );

      final payload = package.manifest.payload;
      var reusedFromBlobStore = 0;
      var verifiedReadyBytes = initialStatus.readyBytes;
      var verifiedReadyFiles = initialStatus.readyFiles;
      final remainingFilesBySha = Map<String, PocketManifestFile>.of(
        evaluated.missingFilesBySha,
      );
      final remainingAssetsBySha = Map<String, List<String>>.of(
        evaluated.missingAssetNamesBySha,
      );

      // Materialize any blobs already present in _blobs/<sha256> without network IO.
      final reusedMaterialized = <String>{};
      for (final entry in evaluated.missingFilesBySha.entries.toList()) {
        token.throwIfCancelled();
        final sha = entry.key;
        final file = entry.value;
        final cachedBlob = await _store.validBlob(file, cancellation: token);
        if (cachedBlob == null) continue;
        final targetNames = remainingAssetsBySha[sha]!;
        for (final assetName in targetNames) {
          final assetSpec = payload.assets[assetName]!;
          await _store.materializeLooseAssetFromBlob(
            package: package,
            assetName: assetName,
            expected: assetSpec,
            verifiedBlobFile: cachedBlob,
            cancellation: token,
          );
          reusedMaterialized.add(assetName);
        }
        remainingFilesBySha.remove(sha);
        remainingAssetsBySha.remove(sha);
        reusedFromBlobStore++;
        verifiedReadyFiles++;
        verifiedReadyBytes += file.size;
      }
      if (reusedMaterialized.isNotEmpty) {
        onAssetsMaterialized?.call(Set<String>.unmodifiable(reusedMaterialized));
      }

      if (remainingFilesBySha.isEmpty) {
        final readyEval = await _evaluateAssetGroupsState(
          package,
          groupIds,
          cancellation: token,
        );
        onProgress?.call(
          PocketAssetGroupsProgress(
            groupIds: readyEval.status.groupIds,
            stage: 'ready',
            downloadedBytes: readyEval.status.totalBytes,
            totalBytes: readyEval.status.totalBytes,
            readyFiles: readyEval.status.totalFiles,
            totalFiles: readyEval.status.totalFiles,
          ),
        );
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.ready,
          status: readyEval.status,
          reusedFiles: initialStatus.readyFiles + reusedFromBlobStore,
        );
      }

      final origin = await _resolveOriginForPackage(package);
      final liveBytesBySha = <String, int>{
        for (final sha in remainingFilesBySha.keys)
          sha: _assetGroupScheduler.currentReceivedBytes(sha),
      };

      void reportLiveProgress(String stage) {
        if (onProgress == null) return;
        var inFlightSum = 0;
        for (final value in liveBytesBySha.values) {
          inFlightSum += value;
        }
        onProgress(
          PocketAssetGroupsProgress(
            groupIds: initialStatus.groupIds,
            stage: stage,
            downloadedBytes: math.min(
              initialStatus.totalBytes,
              verifiedReadyBytes + inFlightSum,
            ),
            totalBytes: initialStatus.totalBytes,
            readyFiles: verifiedReadyFiles,
            totalFiles: initialStatus.totalFiles,
          ),
        );
      }

      reportLiveProgress('downloading');

      var downloadedFiles = 0;
      var downloadedBytes = 0;
      Object? firstFailure;

      final tasks = remainingFilesBySha.entries.map((entry) async {
        final sha = entry.key;
        final file = entry.value;
        try {
          final verifiedBlob = await _assetGroupScheduler.acquireBlob(
            file: file,
            originManifestUri: origin.originUri,
            artifactManifestUri: origin.artifactUri,
            priority: priority,
            token: token,
            onProgress: (blobSha, received) {
              if (!liveBytesBySha.containsKey(blobSha)) return;
              liveBytesBySha[blobSha] = math.min(received, file.size);
              reportLiveProgress('downloading');
            },
          );
          token.throwIfCancelled();
          final newlyReadyNames = <String>{};
          for (final assetName in remainingAssetsBySha[sha]!) {
            final assetSpec = payload.assets[assetName]!;
            await _store.materializeLooseAssetFromBlob(
              package: package,
              assetName: assetName,
              expected: assetSpec,
              verifiedBlobFile: verifiedBlob,
              cancellation: token,
            );
            newlyReadyNames.add(assetName);
          }
          liveBytesBySha.remove(sha);
          verifiedReadyBytes += file.size;
          verifiedReadyFiles++;
          downloadedFiles++;
          downloadedBytes += file.size;
          if (newlyReadyNames.isNotEmpty) {
            onAssetsMaterialized?.call(
              Set<String>.unmodifiable(newlyReadyNames),
            );
          }
          reportLiveProgress(
            liveBytesBySha.isEmpty ? 'verifying' : 'downloading',
          );
        } catch (error) {
          firstFailure ??= error;
        }
      }).toList(growable: false);

      await Future.wait<void>(tasks);

      if (token.isCancelled || firstFailure is PocketUpdateCancellation) {
        final cancelledEval = await _evaluateAssetGroupsState(package, groupIds);
        onProgress?.call(
          PocketAssetGroupsProgress(
            groupIds: cancelledEval.status.groupIds,
            stage: 'cancelled',
            downloadedBytes: cancelledEval.status.readyBytes,
            totalBytes: cancelledEval.status.totalBytes,
            readyFiles: cancelledEval.status.readyFiles,
            totalFiles: cancelledEval.status.totalFiles,
          ),
        );
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.cancelled,
          status: cancelledEval.status,
          downloadedBytes: downloadedBytes,
          downloadedFiles: downloadedFiles,
          reusedFiles: initialStatus.readyFiles + reusedFromBlobStore,
          message: 'Asset group download was cancelled',
        );
      }

      if (firstFailure != null) {
        final code = _classifyAssetGroupError(firstFailure!);
        final failedEval = await _evaluateAssetGroupsState(package, groupIds);
        onProgress?.call(
          PocketAssetGroupsProgress(
            groupIds: failedEval.status.groupIds,
            stage: 'error',
            downloadedBytes: failedEval.status.readyBytes,
            totalBytes: failedEval.status.totalBytes,
            readyFiles: failedEval.status.readyFiles,
            totalFiles: failedEval.status.totalFiles,
          ),
        );
        return PocketAssetGroupsFetchResult(
          code: code,
          status: failedEval.status,
          downloadedBytes: downloadedBytes,
          downloadedFiles: downloadedFiles,
          reusedFiles: initialStatus.readyFiles + reusedFromBlobStore,
          message: _sanitizeUpdateText(firstFailure.toString()),
        );
      }

      evaluated = await _evaluateAssetGroupsState(
        package,
        groupIds,
        cancellation: token,
      );
      if (evaluated.status.state != PocketAssetGroupAvailability.ready) {
        return PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.verificationFailed,
          status: evaluated.status,
          downloadedBytes: downloadedBytes,
          downloadedFiles: downloadedFiles,
          reusedFiles: initialStatus.readyFiles + reusedFromBlobStore,
          message: 'Materialized asset group files failed post-write verification',
        );
      }
      onProgress?.call(
        PocketAssetGroupsProgress(
          groupIds: evaluated.status.groupIds,
          stage: 'ready',
          downloadedBytes: evaluated.status.totalBytes,
          totalBytes: evaluated.status.totalBytes,
          readyFiles: evaluated.status.totalFiles,
          totalFiles: evaluated.status.totalFiles,
        ),
      );
      return PocketAssetGroupsFetchResult(
        code: PocketAssetGroupFetchCode.ready,
        status: evaluated.status,
        downloadedBytes: downloadedBytes,
        downloadedFiles: downloadedFiles,
        reusedFiles: initialStatus.readyFiles + reusedFromBlobStore,
      );
    } on PocketUpdateCancellation {
      final cancelledEval = await _evaluateAssetGroupsState(package, groupIds);
      onProgress?.call(
        PocketAssetGroupsProgress(
          groupIds: cancelledEval.status.groupIds,
          stage: 'cancelled',
          downloadedBytes: cancelledEval.status.readyBytes,
          totalBytes: cancelledEval.status.totalBytes,
          readyFiles: cancelledEval.status.readyFiles,
          totalFiles: cancelledEval.status.totalFiles,
        ),
      );
      return PocketAssetGroupsFetchResult(
        code: PocketAssetGroupFetchCode.cancelled,
        status: cancelledEval.status,
        message: 'Asset group download was cancelled',
      );
    } catch (error) {
      final code = token.isCancelled
          ? PocketAssetGroupFetchCode.cancelled
          : _classifyAssetGroupError(error);
      final failedEval = await _evaluateAssetGroupsState(package, groupIds);
      onProgress?.call(
        PocketAssetGroupsProgress(
          groupIds: failedEval.status.groupIds,
          stage: code == PocketAssetGroupFetchCode.cancelled
              ? 'cancelled'
              : 'error',
          downloadedBytes: failedEval.status.readyBytes,
          totalBytes: failedEval.status.totalBytes,
          readyFiles: failedEval.status.readyFiles,
          totalFiles: failedEval.status.totalFiles,
        ),
      );
      return PocketAssetGroupsFetchResult(
        code: code,
        status: failedEval.status,
        message: _sanitizeUpdateText(error.toString()),
      );
    } finally {
      _store.unprotectVersion(package.versionId);
    }
  }
}

bool _isInsufficientStorageError(Object error) {
  if (error is PocketPackageException &&
      (error.code == 'insufficient-storage' || error.code == 'enospc')) {
    return true;
  }
  if (error is FileSystemException) {
    final errno = error.osError?.errorCode;
    if (errno == 28 || errno == 69 || errno == 122 || errno == 112 || errno == 39) {
      return true;
    }
    final combined = '${error.message} ${error.osError?.message ?? ''}'
        .toLowerCase();
    if (combined.contains('no space left') ||
        combined.contains('enospc') ||
        combined.contains('disk full') ||
        combined.contains('edquot') ||
        combined.contains('quota exceeded') ||
        combined.contains('insufficient storage')) {
      return true;
    }
  }
  if (error is DioException && error.error != null) {
    return _isInsufficientStorageError(error.error!);
  }
  final text = error.toString().toLowerCase();
  return text.contains('no space left on device') ||
      text.contains('enospc') ||
      text.contains('insufficient_storage');
}

PocketAssetGroupFetchCode _classifyAssetGroupError(Object error) {
  if (error is PocketUpdateCancellation) {
    return PocketAssetGroupFetchCode.cancelled;
  }
  if (_isInsufficientStorageError(error)) {
    return PocketAssetGroupFetchCode.insufficientStorage;
  }
  if (error is PocketPackageException) {
    if (error.code == 'offline') {
      return PocketAssetGroupFetchCode.offline;
    }
    if (error.stage == PocketPackageErrorStage.verify ||
        const <String>{
          'download-hash',
          'download-size',
          'manifest-url',
          'manifest-signature',
          'manifest-assets',
          'manifest-asset-groups',
          'unsafe-path',
          'unsafe-token',
          'cache-hash',
          'cache-assets',
        }.contains(error.code)) {
      return PocketAssetGroupFetchCode.verificationFailed;
    }
    return PocketAssetGroupFetchCode.networkError;
  }
  if (error is SocketException) {
    return PocketAssetGroupFetchCode.offline;
  }
  if (error is DioException) {
    if (error.type == DioExceptionType.connectionError ||
        error.error is SocketException) {
      return PocketAssetGroupFetchCode.offline;
    }
    if (error.error != null && _isInsufficientStorageError(error.error!)) {
      return PocketAssetGroupFetchCode.insufficientStorage;
    }
    return PocketAssetGroupFetchCode.networkError;
  }
  return PocketAssetGroupFetchCode.networkError;
}
