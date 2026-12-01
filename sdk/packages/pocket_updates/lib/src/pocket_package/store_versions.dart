part of '../pocket_package.dart';

extension _PocketPackageStoreVersions on PocketPackageStore {
  Future<List<PocketVersionInfo>> _listVersionsImpl({
    required PocketManifestVerifier verifier,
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
        final package = PocketPackage(
          manifest: signed,
          versionId: id,
          directory: entity,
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
    final keepSet = <String>{};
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
        final package = await _loadVersion(id, verifier: verifier);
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

  Future<void> _deleteVersionDirectory(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
  }

  Future<PocketPackage?> _readPointer(
    String name,
    PocketManifestVerifier verifier,
  ) async {
    final id = await _readPointerId(name);
    if (id == null) return null;
    try {
      return await _loadVersion(id, verifier: verifier);
    } on Object {
      return null;
    }
  }

  Future<String?> _readPointerId(String name) async {
    PocketPackageStore._requirePointerName(name);
    final file = _pointer(name);
    if (!await file.exists()) return null;
    final id = (await file.readAsString()).trim();
    if (id.isEmpty) return null;
    try {
      return _requireSafeToken(id, 'versionPointer');
    } catch (_) {
      return null;
    }
  }

  Future<PocketPackage> _loadVersion(
    String id, {
    required PocketManifestVerifier verifier,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) async {
    final safeId = _requireSafeToken(id, 'versionId');
    final directory = Directory(path.join(_versions.path, safeId));
    final manifestFile = File(path.join(directory.path, 'manifest.json'));
    final entry = File(path.join(directory.path, 'entry.js'));
    final pak = File(path.join(directory.path, 'package.pak'));
    if (!await manifestFile.exists() ||
        !await entry.exists() ||
        !await pak.exists()) {
      throw const PocketPackageException(
        'staged package is incomplete',
        code: 'cache-incomplete',
      );
    }
    final signed = PocketSignedManifest.fromBytes(
      await manifestFile.readAsBytes(),
    );
    await verifier.verify(signed);

    final totalBytes =
        signed.payload.entry.size +
        signed.payload.pak.size +
        signed.payload.assets.values.fold<int>(
          0,
          (sum, asset) => sum + asset.size,
        );
    final totalFiles = 2 + signed.payload.assets.length;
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

    Future<bool> matchesFile(
      File file,
      int expectedSize,
      String expectedSha256,
    ) async {
      if (!await file.exists() || await file.length() != expectedSize) {
        return false;
      }
      var lastFileBytes = 0;
      final actualSha256 = await _fileHash(file, null, (readBytes) {
        processedBytes += readBytes - lastFileBytes;
        lastFileBytes = readBytes;
        reportVerificationProgress();
      });
      final matches = actualSha256 == expectedSha256;
      if (matches) processedFiles++;
      reportVerificationProgress();
      return matches;
    }

    reportVerificationProgress();
    if (!await matchesFile(
          entry,
          signed.payload.entry.size,
          signed.payload.entry.sha256,
        ) ||
        !await matchesFile(
          pak,
          signed.payload.pak.size,
          signed.payload.pak.sha256,
        )) {
      throw const PocketPackageException(
        'staged package failed integrity validation',
        code: 'cache-hash',
      );
    }
    for (final item in signed.payload.assets.entries) {
      final file = File(path.join(directory.path, 'loose-assets', item.key));
      if (!await matchesFile(file, item.value.size, item.value.sha256)) {
        throw PocketPackageException(
          'staged asset ${item.key} failed integrity validation',
          code: 'cache-assets',
        );
      }
    }
    return PocketPackage(
      manifest: signed,
      versionId: safeId,
      directory: directory,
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
      try {
        await temporary.rename(destination.path);
      } catch (_) {
        if (await destination.exists()) await destination.delete();
        await temporary.rename(destination.path);
      }
    } catch (_) {
      await sink.close();
      if (await temporary.exists()) await temporary.delete();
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
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
    try {
      await temporary.rename(destination.path);
    } catch (_) {
      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
    }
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
        // checks above and lives on the same filesystem as the blob store.
        // Rename avoids writing another full copy of large package files.
        return await extracted.rename(target.path);
      } on FileSystemException {
        final concurrentWinner = await validBlob(
          expected,
          cancellation: cancellation,
        );
        if (concurrentWinner != null) return concurrentWinner;
        if (attempt == 0) {
          // validBlob removes a corrupt target. Retry once in case a writer
          // recreated it between validation and rename.
          if (await target.exists()) await target.delete();
          continue;
        }
        rethrow;
      }
    }
    throw StateError('unreachable native blob promotion state');
  }

  Future<void> _writeAtomic(File destination, List<int> bytes) async {
    await destination.parent.create(recursive: true);
    final temporary = File(
      '${destination.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${PocketPackageStore._tempCounter++}',
    );
    await temporary.writeAsBytes(bytes, flush: true);
    try {
      await temporary.rename(destination.path);
    } catch (_) {
      if (await destination.exists()) await destination.delete();
      await temporary.rename(destination.path);
    }
  }
}
