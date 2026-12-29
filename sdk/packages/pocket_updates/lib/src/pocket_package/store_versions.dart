part of '../pocket_package.dart';

// Keep the same path checks on the calling isolate and on read-only workers.
// A missing optional asset is not a corrupt file.
Future<bool?> _checkStoredFile(File file, String root, int size) async {
  final type = await FileSystemEntity.type(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file) return false;
  final resolved = path.canonicalize(await file.resolveSymbolicLinks());
  return path.isWithin(root, resolved) && await file.length() == size;
}

typedef _AssetChecks = ({
  Map<String, bool?> results,
  int filesRead,
  int bytesRead,
});

// Do not capture the session, its verifier or any ports from the calling zone.
Future<_AssetChecks> _checkAssetLane(
  String root,
  String assetsPath,
  List<MapEntry<String, PocketManifestAsset>> items,
) => Isolate.run(() async {
  final results = <String, bool?>{};
  var filesRead = 0;
  var bytesRead = 0;
  for (final item in items) {
    final file = File(path.join(assetsPath, item.key));
    final valid = await _checkStoredFile(file, root, item.value.size);
    if (valid != true) {
      results[item.key] = valid;
      continue;
    }
    var bytes = 0;
    final digest = await _fileHash(file, null, (n) => bytes = n);
    filesRead++;
    bytesRead += bytes;
    results[item.key] = bytes == item.value.size && digest == item.value.sha256;
  }
  return (results: results, filesRead: filesRead, bytesRead: bytesRead);
}, debugName: 'pocket.assetVerification');

Future<Map<String, bool?>?> _checkLargeAssetSet(
  String root,
  String assetsPath,
  Map<String, PocketManifestAsset> assets,
  PackageVerificationRound? trace,
) async {
  // Overrides belong to the current zone. Never bypass a host filesystem.
  if (IOOverrides.current != null || assets.length < 8) return null;
  const threshold = 2 * 1024 * 1024;
  if (assets.values.fold<int>(0, (n, asset) => n + asset.size) < threshold) {
    return null;
  }
  final left = <MapEntry<String, PocketManifestAsset>>[];
  final right = <MapEntry<String, PocketManifestAsset>>[];
  var balance = 0;
  for (final item in assets.entries) {
    final weight = item.value.size + 1;
    if (balance <= 0) {
      left.add(item);
      balance += weight;
    } else {
      right.add(item);
      balance -= weight;
    }
  }
  final clock = trace == null ? null : (Stopwatch()..start());
  try {
    final lanes = await Future.wait([
      _checkAssetLane(root, assetsPath, left),
      _checkAssetLane(root, assetsPath, right),
    ]);
    final results = <String, bool?>{};
    for (final lane in lanes) {
      results.addAll(lane.results);
      if (trace != null) {
        trace.filesRead += lane.filesRead;
        trace.bytesRead += lane.bytesRead;
      }
    }
    if (results.length != assets.length) {
      throw const PocketPackageException('incomplete asset verification');
    }
    if (trace != null) trace.assetWorkerUs = clock!.elapsedMicroseconds;
    return results;
  } on IsolateSpawnException {
    return null;
  } on UnsupportedError {
    return null;
  }
}

/// Internal entry point for the default coordinator's startup selector.
extension PocketPackageStoreStagedSelection on PocketPackageStore {
  Future<List<PocketVersionInfo>> listStagedVersionCandidates({
    required PocketManifestVerifier verifier,
  }) => _listVersionsImpl(verifier: verifier, includeMaterializedAssets: false);
}

extension _PocketPackageStoreVersions on PocketPackageStore {
  Future<List<PocketVersionInfo>> _listVersionsImpl({
    required PocketManifestVerifier verifier,
    bool includeMaterializedAssets = true,
  }) async {
    await initialize();
    final active = await _readPointerId('active');
    final previous = await _readPointerId('previous');
    final lastGood = await _readPointerId('lastGood');
    final result = <PocketVersionInfo>[];
    await for (final entity in _versions.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final id = path.basename(entity.path);
      final manifestFile = File(path.join(entity.path, 'manifest.json'));
      if (!await manifestFile.exists()) continue;
      try {
        final signed = PocketSignedManifest.fromBytes(
          await manifestFile.readAsBytes(),
        );
        await verifier.verify(signed);
        final materialized = <String>{};
        if (includeMaterializedAssets) {
          for (final assetName in signed.payload.assets.keys) {
            final loose = File(path.join(entity.path, 'loose-assets', assetName));
            if (await PocketPackageStore._isRegularFile(loose)) {
              materialized.add(assetName);
            }
          }
        }
        final package = PocketPackage(
          manifest: signed,
          versionId: id,
          directory: entity,
          materializedAssets: materialized,
        );
        result.add(
          PocketVersionInfo(
            package: package,
            isActive: id == active,
            isPrevious: id == previous,
            isLastGood: id == lastGood,
          ),
        );
      } on Object {
        // Corrupt/incomplete versions are not exposed as selectable versions.
      }
    }
    result.sort(
      (a, b) => b.build != a.build
          ? b.build.compareTo(a.build)
          : b.versionId.compareTo(a.versionId),
    );
    return List<PocketVersionInfo>.unmodifiable(result);
  }

  /// Keeps activation-pointer targets and, when [verifier] is supplied, up to
  /// [keep] newest complete signed versions that are not pointed to. Without
  /// a verifier, unpointed directories are removed as in the legacy API.
  Future<void> _pruneInactiveVersionsImpl([
    String? applicationId,
    int keep = 2,
    PocketManifestVerifier? verifier,
  ]) => _synchronized(() {
    final target = applicationId != null ? scoped(applicationId) : this;
    return target._pruneInactiveVersionsUnlocked(
      keep: keep,
      verifier: verifier,
    );
  });

  Future<void> _pruneInactiveVersionsUnlocked({
    int keep = 2,
    PocketManifestVerifier? verifier,
  }) async {
    if (!await _versions.exists()) return;
    final keepSet = <String>{..._protectedVersionIds};
    for (final name in ['active', 'previous', 'lastGood']) {
      final id = await _readPointerId(name);
      if (id != null) keepSet.add(id);
    }
    final candidates = <PocketPackage>[];
    final directories = await _versions.list(followLinks: false).toList();
    for (final entity in directories) {
      if (entity is! Directory) continue;
      final id = path.basename(entity.path);
      if (keepSet.contains(id)) continue;
      if (verifier == null) {
        await _deleteVersionDirectory(entity);
        continue;
      }
      try {
        final package = await _loadVersion(
          id,
          verifier: verifier,
          source: 'eviction',
        );
        if (_versionId(package.manifest.payload) != id) {
          throw const PocketPackageException(
            'staged package version ID does not match its signed manifest',
            code: 'cache-package',
          );
        }
        candidates.add(package);
      } on Object {
        // Incomplete, corrupt, or no-longer-trusted stages are not reusable.
        await _deleteVersionDirectory(entity);
      }
    }
    candidates.sort((a, b) {
      final buildOrder = b.manifest.payload.build.compareTo(
        a.manifest.payload.build,
      );
      return buildOrder != 0 ? buildOrder : b.versionId.compareTo(a.versionId);
    });
    final retained = math.max(0, keep);
    for (final package in candidates.skip(retained)) {
      await _deleteVersionDirectory(package.directory);
    }
  }

  static bool _isCrossDeviceError(FileSystemException error) {
    final code = error.osError?.errorCode;
    if (code == 18) return true;
    if (Platform.operatingSystem == 'windows' && code == 17) return true;
    final msg = (error.osError?.message ?? error.message).toLowerCase();
    return msg.contains('cross-device') || msg.contains('exdev');
  }

  Future<void> _deleteVersionDirectory(Directory directory) async {
    try {
      await PocketPackageStore._deleteUnlinkedIfPresent(directory);
    } catch (_) {}
  }

  Future<PocketPackage?> _readPointer(
    String name,
    PocketManifestVerifier verifier,
  ) async {
    final id = await _readPointerId(name);
    if (id == null) return null;
    try {
      return await _loadVersion(
        id,
        verifier: verifier,
        source: 'pointer:$name',
      );
    } on Object {
      return null;
    }
  }

  Future<String?> _readPointerId(String name) async {
    PocketPackageStore._requirePointerName(name);
    final file = _pointer(name);
    if (!await PocketPackageStore._isRegularFile(file)) return null;
    try {
      final id = (await file.readAsString()).trim();
      if (id.isEmpty) return null;
      return _requireSafeToken(id, 'versionPointer');
    } catch (_) {
      return null;
    }
  }

  Future<PocketPackage> _loadVersion(
    String id, {
    required PocketManifestVerifier verifier,
    required String source,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) async {
    final trace = PackageVerificationRound.begin(source);
    try {
      final package = await _loadVersionFiles(
        id,
        verifier: verifier,
        onPreparationProgress: onPreparationProgress,
        trace: trace,
      );
      if (trace != null) trace.success = true;
      return package;
    } finally {
      trace?.finish();
    }
  }

  Future<PocketPackage> _loadVersionFiles(
    String id, {
    required PocketManifestVerifier verifier,
    required void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
    required PackageVerificationRound? trace,
  }) async {
    final safeId = _requireSafeToken(id, 'versionId');
    if (trace != null) {
      trace.versionKey = crypto.sha256.convert(utf8.encode(safeId)).toString();
    }
    final versionsType = await FileSystemEntity.type(
      _versions.path,
      followLinks: false,
    );
    if (versionsType != FileSystemEntityType.directory) {
      throw const PocketPackageException(
        'staged package is incomplete',
        code: 'cache-incomplete',
      );
    }
    final directory = Directory(path.join(_versions.path, safeId));
    final dirType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (dirType != FileSystemEntityType.directory) {
      throw const PocketPackageException(
        'staged package is incomplete',
        code: 'cache-incomplete',
      );
    }
    final canonicalVersions = path.canonicalize(
      await _versions.resolveSymbolicLinks(),
    );
    final canonicalDir = path.canonicalize(
      await directory.resolveSymbolicLinks(),
    );
    if (!path.isWithin(canonicalVersions, canonicalDir)) {
      throw const PocketPackageException(
        'staged package directory escaped versions root',
        code: 'unsafe-path',
      );
    }
    final manifestFile = File(path.join(directory.path, 'manifest.json'));
    final entry = File(path.join(directory.path, 'entry.js'));
    final pak = File(path.join(directory.path, 'package.pak'));
    if (!await PocketPackageStore._isRegularFile(manifestFile) ||
        !await PocketPackageStore._isRegularFile(entry) ||
        !await PocketPackageStore._isRegularFile(pak)) {
      throw const PocketPackageException(
        'staged package is incomplete',
        code: 'cache-incomplete',
      );
    }
    trace?.paths.stop();
    trace?.content.start();
    final manifestBytes = await manifestFile.readAsBytes();
    if (trace != null) {
      trace.filesRead++;
      trace.bytesRead += manifestBytes.length;
    }
    final signed = PocketSignedManifest.fromBytes(manifestBytes);
    trace?.content.stop();
    trace?.signature.start();
    await verifier.verify(signed);
    if (trace != null) {
      trace.signature.stop();
      trace.versionId = _versionId(signed.payload);
      trace.paths.start();
    }

    final bootAssets = requiredBootAssetNames(signed.payload);
    final allAssets = signed.payload.assets.entries;
    for (final item in allAssets) {
      _validateAssetName(item.key);
    }
    final looseAssetsPath = path.join(directory.path, 'loose-assets');
    Iterable<MapEntry<String, PocketManifestAsset>> assetsToVerify = allAssets;
    var totalBytes = signed.payload.entry.size + signed.payload.pak.size;
    var totalFiles = 2;
    if (onPreparationProgress != null) {
      // Only the exact progress totals need to know which optional assets
      // exist before verification. Their paths are checked again before use.
      final existingAssets = <MapEntry<String, PocketManifestAsset>>[];
      for (final item in allAssets) {
        final entityType = await FileSystemEntity.type(
          path.join(looseAssetsPath, item.key),
          followLinks: false,
        );
        if (entityType == FileSystemEntityType.notFound) {
          if (bootAssets.contains(item.key)) {
            throw PocketPackageException(
              'staged asset ${item.key} failed integrity validation',
              code: 'cache-assets',
            );
          }
          continue;
        }
        existingAssets.add(item);
        totalBytes += item.value.size;
        totalFiles++;
      }
      assetsToVerify = existingAssets;
    }
    trace?.paths.stop();
    var processedBytes = 0;
    var processedFiles = 0;
    void reportVerificationProgress() {
      final report = onPreparationProgress;
      if (report == null) return;
      report(
        PocketPackagePreparationProgress(
          stage: PocketPackagePreparationStage.verifyingFiles,
          processedBytes: processedBytes,
          totalBytes: totalBytes,
          processedFiles: processedFiles,
          totalFiles: totalFiles,
        ),
      );
    }

    // A missing file is distinct from a present file that failed validation.
    Future<bool?> matchesFile(
      File file,
      int expectedSize,
      String expectedSha256,
    ) async {
      trace?.paths.start();
      try {
        final valid = await _checkStoredFile(file, canonicalDir, expectedSize);
        if (valid != true) return valid;
      } finally {
        trace?.paths.stop();
      }
      var lastFileBytes = 0;
      trace?.content.start();
      final String actualSha256;
      try {
        actualSha256 = await _fileHash(
          file,
          null,
          onPreparationProgress == null && trace == null
              ? null
              : (readBytes) {
                  final delta = readBytes - lastFileBytes;
                  processedBytes += delta;
                  if (trace != null) trace.bytesRead += delta;
                  lastFileBytes = readBytes;
                  reportVerificationProgress();
                },
        );
        if (trace != null) trace.filesRead++;
      } finally {
        trace?.content.stop();
      }
      final matches = actualSha256 == expectedSha256;
      if (matches) processedFiles++;
      reportVerificationProgress();
      return matches;
    }

    reportVerificationProgress();
    if (await matchesFile(
          entry,
          signed.payload.entry.size,
          signed.payload.entry.sha256,
        ) != true ||
        await matchesFile(
          pak,
          signed.payload.pak.size,
          signed.payload.pak.sha256,
        ) != true) {
      throw const PocketPackageException(
        'staged package failed integrity validation',
        code: 'cache-hash',
      );
    }
    final checked = onPreparationProgress == null
        ? await _checkLargeAssetSet(
            canonicalDir, looseAssetsPath, signed.payload.assets, trace,
          )
        : null;
    final materialized = <String>{};
    for (final item in assetsToVerify) {
      final file = File(path.join(looseAssetsPath, item.key));
      // A bad optional file may have been repaired while another lane ran.
      // Recheck it before applying the existing cleanup policy on the caller.
      final ok = checked == null ||
              (checked[item.key] == false && !bootAssets.contains(item.key))
          ? await matchesFile(file, item.value.size, item.value.sha256)
          : checked[item.key];
      if (ok == true) {
        materialized.add(item.key);
      } else if (bootAssets.contains(item.key)) {
        throw PocketPackageException(
          'staged asset ${item.key} failed integrity validation',
          code: 'cache-assets',
        );
      } else if (ok != null || onPreparationProgress != null) {
        if (trace != null) trace.invalidOptionalFiles++;
        try {
          await PocketPackageStore._deleteUnlinkedIfPresent(file);
        } on Object {}
      }
    }
    return PocketPackage(
      manifest: signed,
      versionId: safeId,
      directory: directory,
      materializedAssets: materialized,
    );
  }

  Future<void> _assemblePak(
    PocketPackageManifest manifest,
    Map<String, File> blobs,
    File destination,
    PocketCancellationToken cancellation, {
    void Function(int copiedBytes)? onBytes,
  }) async {
    final temporary = File(
      '${destination.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${PocketPackageStore._tempCounter++}',
    );
    final sink = temporary.openWrite();
    final digest = <crypto.Digest>[];
    final converter = crypto.sha256.startChunkedConversion(
      ChunkedConversionSink<crypto.Digest>.withCallback(digest.addAll),
    );
    var copiedBytes = 0;
    var lastReportedBytes = 0;
    try {
      for (final part in [
        ...manifest.pak.parts,
      ]..sort((a, b) => a.offset.compareTo(b.offset))) {
        cancellation.throwIfCancelled();
        final blob = blobs[part.sha256];
        if (blob == null || await blob.length() != part.size) {
          throw PocketPackageException(
            'missing PAK part ${part.sha256}',
            code: 'pak-part',
          );
        }
        await for (final chunk in blob.openRead()) {
          cancellation.throwIfCancelled();
          sink.add(chunk);
          converter.add(chunk);
          copiedBytes += chunk.length;
          if (onBytes != null &&
              copiedBytes - lastReportedBytes >= 256 * 1024) {
            onBytes(copiedBytes);
            lastReportedBytes = copiedBytes;
          }
        }
      }
      if (onBytes != null && lastReportedBytes < copiedBytes) {
        onBytes(copiedBytes);
      }
      converter.close();
      await sink.flush();
      await sink.close();
      if (await temporary.length() != manifest.pak.size ||
          digest.single.toString() != manifest.pak.sha256) {
        throw const PocketPackageException(
          'assembled PAK hash mismatch',
          code: 'pak-hash',
        );
      }
      await _verifyPakAnnotations(manifest, temporary);
      await PocketPackageStore._replaceSameDirBlobAtomic(
        temporary,
        destination,
      );
    } catch (_) {
      await sink.close();
      await PocketPackageStore._deleteUnlinkedIfPresent(temporary);
      rethrow;
    }
  }

  Future<void> _copyAtomic(
    File source,
    File destination, {
    void Function(int copiedBytes)? onBytes,
  }) async {
    final temporary = File(
      '${destination.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${PocketPackageStore._tempCounter++}',
    );
    final sink = temporary.openWrite();
    var copiedBytes = 0;
    var lastReportedBytes = 0;
    try {
      await for (final chunk in source.openRead()) {
        sink.add(chunk);
        copiedBytes += chunk.length;
        if (onBytes != null && copiedBytes - lastReportedBytes >= 256 * 1024) {
          onBytes(copiedBytes);
          lastReportedBytes = copiedBytes;
        }
      }
      await sink.flush();
      await sink.close();
      if (onBytes != null && lastReportedBytes < copiedBytes) {
        onBytes(copiedBytes);
      }
    } catch (_) {
      await sink.close();
      await PocketPackageStore._deleteUnlinkedIfPresent(temporary);
      rethrow;
    }
    await PocketPackageStore._replaceSameDirBlobAtomic(temporary, destination);
  }

  Future<File> _promoteNativeExtractedFile(
    File extracted,
    PocketManifestFile expected,
    PocketCancellationToken cancellation,
  ) async {
    final target = File(path.join(_blobs.path, expected.sha256));
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        // The native output was streamed through its signed size and hash
        // checks above. Prefer same-filesystem rename first; if OHOS/POSIX
        // sandbox partitions report EXDEV (e.g. cacheDir -> filesDir), fall
        // back to atomic copy + unlink.
        return await extracted.rename(target.path);
      } on FileSystemException catch (error) {
        final concurrentWinner = await validBlob(
          expected,
          cancellation: cancellation,
        );
        if (concurrentWinner != null) {
          await PocketPackageStore._deleteUnlinkedIfPresent(extracted);
          return concurrentWinner;
        }
        if (_isCrossDeviceError(error)) {
          await _copyAtomic(extracted, target);
          await PocketPackageStore._deleteUnlinkedIfPresent(extracted);
          return target;
        }
        if (attempt == 0) {
          await PocketPackageStore._deleteUnlinkedIfPresent(target);
          continue;
        }
        rethrow;
      }
    }
    throw StateError('unreachable native blob promotion state');
  }

  Future<void> _writeAtomic(File destination, List<int> bytes) async {
    await PocketPackageStore._ensureRealDirectory(destination.parent);
    final temporary = File(
      '${destination.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${PocketPackageStore._tempCounter++}',
    );
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await PocketPackageStore._replaceSameDirBlobAtomic(
        temporary,
        destination,
      );
    } catch (_) {
      await PocketPackageStore._deleteUnlinkedIfPresent(temporary);
      rethrow;
    }
  }
}
