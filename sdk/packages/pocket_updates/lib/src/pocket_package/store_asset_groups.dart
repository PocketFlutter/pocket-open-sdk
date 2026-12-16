part of '../pocket_package.dart';

extension _PocketPackageStoreAssetGroups on PocketPackageStore {
  static final Map<String, Future<void>> _blobLocks = <String, Future<void>>{};
  static final Map<String, Map<String, int>> _protectedVersionsByRoot =
      <String, Map<String, int>>{};

  String get _canonicalStateKey => path.canonicalize(_stateRoot.path);

  Future<T> _withBlobWriteLock<T>(
    String sha256,
    Future<T> Function() action,
  ) {
    final key = '${path.canonicalize(_blobs.path)}/$sha256';
    final previous = _blobLocks[key] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = previous.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    _blobLocks[key] = next;
    next.whenComplete(() {
      if (identical(_blobLocks[key], next)) {
        _blobLocks.remove(key);
      }
    });
    return completer.future;
  }

  void _protectVersionImpl(String versionId) {
    final safeId = _requireSafeToken(versionId, 'versionId');
    final counts = _protectedVersionsByRoot.putIfAbsent(
      _canonicalStateKey,
      () => <String, int>{},
    );
    counts[safeId] = (counts[safeId] ?? 0) + 1;
  }

  void _unprotectVersionImpl(String versionId) {
    final safeId = _requireSafeToken(versionId, 'versionId');
    final key = _canonicalStateKey;
    final counts = _protectedVersionsByRoot[key];
    if (counts == null) return;
    final next = (counts[safeId] ?? 0) - 1;
    if (next <= 0) {
      counts.remove(safeId);
      if (counts.isEmpty) {
        _protectedVersionsByRoot.remove(key);
      }
    } else {
      counts[safeId] = next;
    }
  }

  Set<String> get _protectedVersionIds {
    final counts = _protectedVersionsByRoot[_canonicalStateKey];
    if (counts == null || counts.isEmpty) return const <String>{};
    return counts.keys.toSet();
  }

  static Uri _stripOriginSecrets(Uri uri) => Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  );

  Future<void> _writeArtifactOriginImpl(
    PocketPackage package, {
    required Uri originManifestUri,
    required Uri artifactManifestUri,
  }) async {
    final cleanOrigin = _stripOriginSecrets(originManifestUri);
    final cleanArtifact = _stripOriginSecrets(artifactManifestUri);
    if (cleanOrigin.scheme != cleanArtifact.scheme ||
        cleanOrigin.host != cleanArtifact.host ||
        cleanOrigin.port != cleanArtifact.port) {
      throw const PocketPackageException(
        'artifact manifest escaped origin manifest',
        code: 'manifest-url',
      );
    }
    final dirType = await FileSystemEntity.type(
      package.directory.path,
      followLinks: false,
    );
    if (dirType != FileSystemEntityType.directory) return;
    final origin = PocketArtifactOrigin(
      originManifestUri: cleanOrigin,
      artifactManifestUri: cleanArtifact,
    );
    final file = File(path.join(package.directory.path, 'artifact-origin.json'));
    await _writeAtomic(file, utf8.encode(jsonEncode(origin.toJson())));
  }

  Future<PocketArtifactOrigin?> _readArtifactOriginImpl(
    PocketPackage package,
  ) async {
    final file = File(path.join(package.directory.path, 'artifact-origin.json'));
    if (!await PocketPackageStore._isRegularFile(file)) return null;
    try {
      final raw = jsonDecode(await file.readAsString());
      return PocketArtifactOrigin.fromJson(raw);
    } on Object {
      return null;
    }
  }

  /// Verifies whether [assetName] is currently materialized as a valid regular
  /// file inside [package.directory]/loose-assets/[assetName]. If the path is
  /// a symlink, escapes the version directory, or fails size/SHA-256 checks,
  /// the bad file is immediately deleted and `false` is returned.
  Future<bool> _verifyMaterializedLooseAssetImpl(
    PocketPackage package, {
    required String assetName,
    required PocketManifestAsset expected,
    bool verifyHash = true,
    PocketCancellationToken? cancellation,
  }) async {
    _validateAssetName(assetName);
    final dirType = await FileSystemEntity.type(
      package.directory.path,
      followLinks: false,
    );
    if (dirType != FileSystemEntityType.directory) {
      package.unmarkMaterializedAsset(assetName);
      return false;
    }
    final target = File(
      path.join(package.directory.path, 'loose-assets', assetName),
    );
    final entityType = await FileSystemEntity.type(
      target.path,
      followLinks: false,
    );
    if (entityType == FileSystemEntityType.notFound) {
      package.unmarkMaterializedAsset(assetName);
      return false;
    }
    if (entityType != FileSystemEntityType.file) {
      try {
        await PocketPackageStore._deleteUnlinkedIfPresent(target);
      } on FileSystemException {}
      package.unmarkMaterializedAsset(assetName);
      return false;
    }
    try {
      final canonicalDir = path.canonicalize(
        await package.directory.resolveSymbolicLinks(),
      );
      final canonicalFile = path.canonicalize(
        await target.resolveSymbolicLinks(),
      );
      if (!path.isWithin(canonicalDir, canonicalFile) ||
          await target.length() != expected.size) {
        await PocketPackageStore._deleteUnlinkedIfPresent(target);
        package.unmarkMaterializedAsset(assetName);
        return false;
      }
      if (verifyHash) {
        final actualHash = await _fileHash(target, cancellation);
        if (actualHash != expected.sha256) {
          await PocketPackageStore._deleteUnlinkedIfPresent(target);
          package.unmarkMaterializedAsset(assetName);
          return false;
        }
      }
      package.recordMaterializedAsset(assetName);
      return true;
    } on PocketUpdateCancellation {
      rethrow;
    } on Object {
      try {
        await PocketPackageStore._deleteUnlinkedIfPresent(target);
      } on Object {}
      package.unmarkMaterializedAsset(assetName);
      return false;
    }
  }

  /// Atomically copies an already-verified `_blobs/<sha256>` file into
  /// `versions/<id>/loose-assets/<assetName>` and records it on [package].
  Future<File> _materializeLooseAssetFromBlobImpl({
    required PocketPackage package,
    required String assetName,
    required PocketManifestAsset expected,
    required File verifiedBlobFile,
    PocketCancellationToken? cancellation,
  }) async {
    _validateAssetName(assetName);
    cancellation?.throwIfCancelled();
    final dirType = await FileSystemEntity.type(
      package.directory.path,
      followLinks: false,
    );
    if (dirType != FileSystemEntityType.directory) {
      throw const PocketPackageException(
        'target package version directory is missing',
        code: 'cache-incomplete',
      );
    }
    final canonicalVersions = path.canonicalize(
      await _versions.resolveSymbolicLinks(),
    );
    final canonicalDir = path.canonicalize(
      await package.directory.resolveSymbolicLinks(),
    );
    if (!path.isWithin(canonicalVersions, canonicalDir)) {
      throw const PocketPackageException(
        'package directory escaped versions root',
        code: 'unsafe-path',
      );
    }
    final target = File(
      path.join(package.directory.path, 'loose-assets', assetName),
    );
    await PocketPackageStore._ensureRealDirectory(target.parent);
    final canonicalParent = path.canonicalize(
      await target.parent.resolveSymbolicLinks(),
    );
    if (canonicalParent != canonicalDir &&
        !path.isWithin(canonicalDir, canonicalParent)) {
      throw const PocketPackageException(
        'loose asset parent directory escaped package root',
        code: 'unsafe-path',
      );
    }
    await _copyAtomic(verifiedBlobFile, target);
    if (await target.length() != expected.size) {
      await PocketPackageStore._deleteUnlinkedIfPresent(target);
      throw const PocketPackageException(
        'materialized loose asset size mismatch',
        code: 'download-hash',
        stage: PocketPackageErrorStage.verify,
      );
    }
    package.recordMaterializedAsset(assetName);
    return target;
  }

  Future<({Map<String, File> files, int totalBytes})>
  _indexNativeBundleFilesImpl({
    required Directory extractionDirectory,
    required List<PocketManifestFile> expectedFiles,
    required int maxTotalBytes,
  }) async {
    final rootType = await FileSystemEntity.type(
      extractionDirectory.path,
      followLinks: false,
    );
    if (rootType != FileSystemEntityType.directory) {
      throw const PocketPackageException(
        'native bundle extractor replaced its destination directory',
        code: 'bundle-content',
      );
    }
    final canonicalDest = path.canonicalize(
      await extractionDirectory.resolveSymbolicLinks(),
    );

    final aliases = <String, String>{};
    void addAlias(String name, String sha256) {
      final normalized = name.replaceAll('\\', '/');
      _validateAssetName(normalized);
      final previous = aliases[normalized];
      if (previous != null && previous != sha256) {
        throw const PocketPackageException(
          'native bundle entries have ambiguous signed paths',
          code: 'bundle-content',
        );
      }
      aliases[normalized] = sha256;
    }

    for (final file in expectedFiles) {
      addAlias(file.url, file.sha256);
      addAlias('blobs/${file.sha256}', file.sha256);
      addAlias(file.sha256, file.sha256);
    }

    final files = <String, File>{};
    var totalBytes = 0;
    await for (final entity in extractionDirectory.list(
      recursive: true,
      followLinks: false,
    )) {
      final relative = path.relative(
        entity.path,
        from: extractionDirectory.path,
      );
      if (path.isAbsolute(relative) ||
          relative == '..' ||
          relative.startsWith('..${path.separator}')) {
        throw const PocketPackageException(
          'native bundle extractor returned a path outside its destination',
          code: 'bundle-content',
        );
      }
      final normalized = relative.replaceAll(path.separator, '/');
      _validateAssetName(normalized);
      final type = await FileSystemEntity.type(entity.path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        final resolvedDir = path.canonicalize(
          await Directory(entity.path).resolveSymbolicLinks(),
        );
        if (!path.isWithin(canonicalDest, resolvedDir)) {
          throw const PocketPackageException(
            'native bundle extractor returned a directory outside destination',
            code: 'bundle-content',
          );
        }
        continue;
      }
      if (type != FileSystemEntityType.file) {
        throw PocketPackageException(
          'native bundle extractor returned an unsupported entry $normalized',
          code: 'bundle-content',
        );
      }
      final file = File(entity.path);
      final resolvedFile = path.canonicalize(
        await file.resolveSymbolicLinks(),
      );
      if (!path.isWithin(canonicalDest, resolvedFile)) {
        throw const PocketPackageException(
          'native bundle extractor returned a file outside destination',
          code: 'bundle-content',
        );
      }
      final sha256 = aliases[normalized];
      if (sha256 == null || files.containsKey(sha256)) {
        throw PocketPackageException(
          'native bundle entries differ from the signed file set at $normalized',
          code: 'bundle-content',
        );
      }
      final size = await file.length();
      totalBytes += size;
      if (totalBytes > maxTotalBytes) {
        throw const PocketPackageException(
          'native bundle output exceeds the configured size limit',
          code: 'bundle-content',
        );
      }
      files[sha256] = file;
    }
    if (files.length != expectedFiles.length) {
      throw const PocketPackageException(
        'native bundle is missing signed files',
        code: 'bundle-content',
      );
    }
    return (files: files, totalBytes: totalBytes);
  }
}
