part of '../pocket_package.dart';

extension _PocketPackageStoreLifecycle on PocketPackageStore {
  Future<PocketPackage> _stageImpl({
    required PocketSignedManifest signed,
    required PocketManifestVerifier verifier,
    required File entryBlob,
    required Map<String, File> blobs,
    required PocketCancellationToken cancellation,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) => _synchronized(
    () => _stageUnlocked(
      signed: signed,
      verifier: verifier,
      entryBlob: entryBlob,
      blobs: blobs,
      cancellation: cancellation,
      onPreparationProgress: onPreparationProgress,
    ),
  );

  Future<PocketPackage> _prepareImpl(
    dynamic packageOrSigned, {
    PocketManifestVerifier? verifier,
    File? entryBlob,
    Map<String, File>? blobs,
    PocketCancellationToken? cancellation,
  }) => _synchronized(() async {
    await initialize();
    if (packageOrSigned is PocketPackage) {
      final id = _versionId(packageOrSigned.manifest.payload);
      final directory = Directory(path.join(_versions.path, id));
      if (await directory.exists()) {
        return packageOrSigned;
      }
      if (verifier == null) {
        return packageOrSigned;
      }
      return _stageUnlocked(
        signed: packageOrSigned.manifest,
        verifier: verifier,
        entryBlob: entryBlob ?? packageOrSigned.entryFile,
        blobs: blobs ?? <String, File>{},
        cancellation: cancellation ?? PocketCancellationToken(),
      );
    } else if (packageOrSigned is PocketSignedManifest) {
      if (verifier == null ||
          entryBlob == null ||
          blobs == null ||
          cancellation == null) {
        throw ArgumentError(
          'verifier, entryBlob, blobs, and cancellation are required for PocketSignedManifest',
        );
      }
      return _stageUnlocked(
        signed: packageOrSigned,
        verifier: verifier,
        entryBlob: entryBlob,
        blobs: blobs,
        cancellation: cancellation,
      );
    }
    throw ArgumentError.value(packageOrSigned, 'packageOrSigned');
  });

  Future<PocketPackage> _stageUnlocked({
    required PocketSignedManifest signed,
    required PocketManifestVerifier verifier,
    required File entryBlob,
    required Map<String, File> blobs,
    required PocketCancellationToken cancellation,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) async {
    await initialize();
    final id = _versionId(signed.payload);
    final directory = Directory(path.join(_versions.path, id));
    final existingDirType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (existingDirType != FileSystemEntityType.notFound) {
      try {
        final loaded = await _loadVersion(
          id,
          verifier: verifier,
          source: 'stage',
          onPreparationProgress: onPreparationProgress,
        );
        if (loaded.manifest.payload.contentHash == signed.payload.contentHash) {
          return loaded;
        }
      } on Object {
        try {
          await PocketPackageStore._deleteUnlinkedIfPresent(directory);
        } catch (_) {}
      }
    }
    await PocketPackageStore._ensureRealDirectory(directory);
    try {
      final bootAssets = requiredBootAssetNames(signed.payload);
      final stageableAssets = <MapEntry<String, (PocketManifestAsset, File)>>[];
      for (final item in signed.payload.assets.entries) {
        _validateAssetName(item.key);
        File? blob = blobs[item.value.sha256];
        if (blob == null && !bootAssets.contains(item.key)) {
          blob = await validBlob(
            PocketManifestFile(
              sha256: item.value.sha256,
              size: item.value.size,
              url: 'blobs/${item.value.sha256}',
            ),
            cancellation: cancellation,
          );
        }
        if (blob == null) {
          if (bootAssets.contains(item.key)) {
            throw PocketPackageException(
              'missing asset ${item.key}',
              code: 'asset-file',
            );
          }
          continue;
        }
        stageableAssets.add(MapEntry(item.key, (item.value, blob)));
      }
      final packageBytes =
          signed.payload.entry.size +
          signed.payload.pak.size +
          stageableAssets.fold<int>(
            0,
            (sum, entry) => sum + entry.value.$1.size,
          );
      final packageFiles = 2 + stageableAssets.length;
      var assembledBytes = 0;
      var assembledFiles = 0;
      var nextProgressBytes = 256 * 1024;

      void reportAssemblyProgress({bool force = false}) {
        final report = onPreparationProgress;
        if (report == null || (!force && assembledBytes < nextProgressBytes)) {
          return;
        }
        report(
          PocketPackagePreparationProgress(
            stage: PocketPackagePreparationStage.assemblingPackage,
            processedBytes: assembledBytes,
            totalBytes: packageBytes,
            processedFiles: assembledFiles,
            totalFiles: packageFiles,
          ),
        );
        nextProgressBytes = assembledBytes + 256 * 1024;
      }

      reportAssemblyProgress(force: true);
      await _writeAtomic(
        File(path.join(directory.path, 'manifest.json')),
        signed.envelopeBytes,
      );
      Future<void> copyPackageFile(File source, File destination) async {
        var fileBytes = 0;
        await _copyAtomic(
          source,
          destination,
          onBytes: (copiedBytes) {
            assembledBytes += copiedBytes - fileBytes;
            fileBytes = copiedBytes;
            reportAssemblyProgress();
          },
        );
        assembledFiles++;
        reportAssemblyProgress(force: true);
      }

      await copyPackageFile(
        entryBlob,
        File(path.join(directory.path, 'entry.js')),
      );
      var pakBytes = 0;
      await _assemblePak(
        signed.payload,
        blobs,
        File(path.join(directory.path, 'package.pak')),
        cancellation,
        onBytes: (copiedBytes) {
          assembledBytes += copiedBytes - pakBytes;
          pakBytes = copiedBytes;
          reportAssemblyProgress();
        },
      );
      assembledFiles++;
      reportAssemblyProgress(force: true);
      final materialized = <String>{};
      for (final item in stageableAssets) {
        final target = File(
          path.join(directory.path, 'loose-assets', item.key),
        );
        await target.parent.create(recursive: true);
        await copyPackageFile(item.value.$2, target);
        materialized.add(item.key);
      }
      return PocketPackage(
        manifest: signed,
        versionId: id,
        directory: directory,
        materializedAssets: materialized,
      );
    } on Object {
      try {
        await PocketPackageStore._deleteUnlinkedIfPresent(directory);
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _activateImpl(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    bool recordPrevious = true,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) => _synchronized(() async {
    final verified = await _revalidatePackage(
      package,
      verifier,
      source: 'activate',
    );
    await verifier.withVerified(
      verified.manifest,
      () => _activateUnlocked(
        verified,
        recordPrevious: recordPrevious,
        minimumBuild: minimumBuild,
        allowDowngrade: allowDowngrade,
      ),
    );
  });

  /// Rechecks cached bytes, then serializes their final trust admission and
  /// publication with policy installation. [use] must not acquire a package
  /// lock or install a policy. It does not mark a package healthy on disk.
  Future<T> _withVerifiedPackageImpl<T>(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    required FutureOr<T> Function() use,
  }) => _synchronized(() async {
    final verified = await _revalidatePackage(
      package,
      verifier,
      source: 'admission',
    );
    return verifier.withVerified(verified.manifest, use);
  });

  Future<PocketPackage> _revalidatePackage(
    PocketPackage package,
    PocketManifestVerifier verifier, {
    required String source,
  }) async {
    final verified = await _loadVersion(
      package.versionId,
      verifier: verifier,
      source: source,
    );
    if (verified.manifest.payload.contentHash !=
            package.manifest.payload.contentHash ||
        path.canonicalize(verified.directory.path) !=
            path.canonicalize(package.directory.path)) {
      throw const PocketPackageException(
        'candidate package changed before admission',
        code: 'cache-package',
      );
    }
    package._syncMaterializedAssets(verified.materializedAssets);
    return verified;
  }

  Future<void> _activateUnlocked(
    PocketPackage package, {
    bool recordPrevious = true,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) async {
    _requireSafeToken(package.versionId, 'versionId');
    await initialize();
    await _checkAntiDowngradeUnlocked(
      package: package,
      minimumBuild: minimumBuild,
      allowDowngrade: allowDowngrade,
    );
    final active = _pointer('active');
    if (recordPrevious && await active.exists()) {
      final old = (await active.readAsString()).trim();
      if (old.isNotEmpty && old != package.versionId) {
        await _writeAtomic(_pointer('previous'), utf8.encode(old));
      }
    }
    await _writeAtomic(active, utf8.encode(package.versionId));
  }

  /// Commits active and lastGood only after a host reports a healthy first
  /// frame. This keeps a candidate from becoming the boot fallback early.
  Future<void> _commitHealthyImpl(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) => _synchronized(
    () => _commitHealthyUnlocked(
      package,
      verifier: verifier,
      minimumBuild: minimumBuild,
      allowDowngrade: allowDowngrade,
    ),
  );

  Future<void> _commitHealthyUnlocked(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) async {
    _requireSafeToken(package.versionId, 'versionId');
    await _checkAntiDowngradeUnlocked(
      package: package,
      minimumBuild: minimumBuild,
      allowDowngrade: allowDowngrade,
    );
    final verified = await _revalidatePackage(
      package,
      verifier,
      source: 'healthy',
    );
    await verifier.withVerified(verified.manifest, () async {
      await _activateUnlocked(
        verified,
        minimumBuild: minimumBuild,
        allowDowngrade: allowDowngrade,
      );
      await _writeAtomic(_pointer('lastGood'), utf8.encode(verified.versionId));
    });
    await _pruneInactiveVersionsUnlocked(keep: 2, verifier: verifier);
  }

  Future<int?> _readBuildForVersionId(String id) async {
    try {
      final safeId = _requireSafeToken(id, 'versionId');
      final manifestFile = File(
        path.join(_versions.path, safeId, 'manifest.json'),
      );
      if (!await manifestFile.exists()) return null;
      final bytes = await manifestFile.readAsBytes();
      final signed = PocketSignedManifest.fromBytes(bytes);
      return signed.payload.build;
    } catch (_) {
      return null;
    }
  }

  Future<void> _checkAntiDowngradeUnlocked({
    required PocketPackage package,
    required int minimumBuild,
    required bool allowDowngrade,
  }) async {
    if (allowDowngrade) return;

    final activeId = await _readPointerId('active');
    final goodId = await _readPointerId('lastGood');

    int? activeBuild;
    if (activeId != null) {
      activeBuild = await _readBuildForVersionId(activeId);
    }

    int? goodBuild;
    if (goodId != null) {
      goodBuild = await _readBuildForVersionId(goodId);
    }

    final hasBaseline =
        minimumBuild > 0 || goodBuild != null || activeBuild != null;
    if (!hasBaseline) return;

    final floorBuild = math.max(
      minimumBuild,
      math.max(goodBuild ?? 0, activeBuild ?? 0),
    );

    final establishedIdsAtFloor = <String>{
      if (goodId != null && goodBuild != null && goodBuild == floorBuild)
        goodId,
      if (activeId != null && activeBuild != null && activeBuild == floorBuild)
        activeId,
    };

    final candidateBuild = package.manifest.payload.build;
    final candidateId = package.versionId;

    if (candidateBuild < floorBuild ||
        (candidateBuild == floorBuild &&
            (establishedIdsAtFloor.isEmpty ||
                !establishedIdsAtFloor.every((id) => id == candidateId)))) {
      throw PocketPackageFormatException(
        'Refusing downgrade or replay: package build $candidateBuild is not newer than current build $floorBuild',
      );
    }
  }

  Future<PocketPackage?> _fallbackForImpl(
    String failedVersionId, {
    required PocketManifestVerifier verifier,
  }) async {
    final safeFailedId = _requireSafeToken(failedVersionId, 'failedVersionId');
    return _synchronized(
      () => _fallbackForUnlocked(safeFailedId, verifier: verifier),
    );
  }

  Future<PocketPackage?> _fallbackForUnlocked(
    String failedVersionId, {
    required PocketManifestVerifier verifier,
  }) async {
    final safeFailedId = _requireSafeToken(failedVersionId, 'failedVersionId');
    await initialize();
    final lastGoodId = await _readPointerId('lastGood');
    final previousId = await _readPointerId('previous');

    String? fallbackId;
    if (lastGoodId != null && lastGoodId != safeFailedId) {
      fallbackId = lastGoodId;
    } else if (previousId != null && previousId != safeFailedId) {
      fallbackId = previousId;
    }

    if (previousId == safeFailedId) {
      await PocketPackageStore._deleteUnlinkedIfPresent(_pointer('previous'));
    }
    PocketPackage? fallbackPackage;
    if (fallbackId != null) {
      var admitted = false;
      try {
        final candidate = await _loadVersion(
          fallbackId,
          verifier: verifier,
          source: 'fallback',
        );
        await verifier.withVerified(candidate.manifest, () async {
          admitted = true;
          if (lastGoodId == safeFailedId) {
            await _writeAtomic(
              _pointer('lastGood'),
              utf8.encode(candidate.versionId),
            );
          }
          await _writeAtomic(
            _pointer('active'),
            utf8.encode(candidate.versionId),
          );
        });
        fallbackPackage = candidate;
      } catch (_) {
        // An invalid candidate has no usable fallback. A publication failure
        // is an IO error, however: preserve the healthy pointers and surface
        // it rather than treating a verified package as invalid.
        if (admitted) rethrow;
        fallbackPackage = null;
        fallbackId = null;
      }
    }

    final activeFile = _pointer('active');
    if (fallbackPackage == null) {
      await PocketPackageStore._deleteUnlinkedIfPresent(activeFile);
      await PocketPackageStore._deleteUnlinkedIfPresent(_pointer('lastGood'));
    }

    final failedDir = Directory(path.join(_versions.path, safeFailedId));
    try {
      await PocketPackageStore._deleteUnlinkedIfPresent(failedDir);
    } catch (_) {}

    return fallbackPackage;
  }

  Future<void> _clearActivationUnlocked() async {
    await initialize();
    for (final name in <String>['active', 'previous', 'lastGood']) {
      await PocketPackageStore._deleteUnlinkedIfPresent(_pointer(name));
    }
  }

  Future<void> _rollbackImpl({
    String? versionId,
    required PocketManifestVerifier verifier,
  }) async {
    if (versionId != null) {
      _requireSafeToken(versionId, 'versionId');
    }
    return _synchronized(
      () => _rollbackUnlocked(versionId: versionId, verifier: verifier),
    );
  }

  Future<void> _rollbackUnlocked({
    String? versionId,
    required PocketManifestVerifier verifier,
  }) async {
    if (versionId != null) {
      _requireSafeToken(versionId, 'versionId');
    }
    final previousId = await _readPointerId('previous');
    final lastGoodId = await _readPointerId('lastGood');
    if (versionId != null) {
      if (versionId != previousId && versionId != lastGoodId) {
        throw PocketPackageFormatException(
          'Rollback target $versionId is not a recorded previous or lastGood version',
        );
      }
    }
    final targetId = versionId ?? (previousId ?? lastGoodId);
    if (targetId == null) {
      throw const PocketPackageException(
        'no verified rollback target',
        code: 'rollback-missing',
      );
    }
    final target = await _loadVersion(
      targetId,
      verifier: verifier,
      source: 'rollback',
    );
    await verifier.withVerified(target.manifest, () async {
      final active = await _readPointerId('active');
      if (active != null && active != target.versionId) {
        await _writeAtomic(_pointer('previous'), utf8.encode(active));
      }
      await _writeAtomic(_pointer('active'), utf8.encode(target.versionId));
      await _writeAtomic(_pointer('lastGood'), utf8.encode(target.versionId));
    });
  }

}
