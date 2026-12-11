part of '../pocket_package.dart';

final class PocketPackageStore {
  const PocketPackageStore(
    this.rootDirectory, {
    this.appId,
    this.archiveExtractor,
  });

  final Directory rootDirectory;
  final String? appId;
  final PocketArchiveExtractor? archiveExtractor;

  PocketPackageStore scoped(String applicationId) {
    if (applicationId.trim().isEmpty)
      throw const PocketPackageException('app id must not be empty');
    return PocketPackageStore(
      rootDirectory,
      appId: applicationId,
      archiveExtractor: archiveExtractor,
    );
  }

  static int _tempCounter = 0;
  static final Map<String, Future<void>> _locks = <String, Future<void>>{};

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final key = path.canonicalize(_stateRoot.path);
    final previousLock = _locks[key] ?? Future<void>.value();
    final completer = Completer<T>();
    final nextLock = previousLock.whenComplete(() async {
      try {
        final result = await action();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _locks[key] = nextLock;
    nextLock.whenComplete(() {
      if (_locks[key] == nextLock) {
        _locks.remove(key);
      }
    });
    return completer.future;
  }

  static const Set<String> _allowedPointerNames = <String>{
    'active',
    'previous',
    'lastGood',
  };

  static String _requirePointerName(String name) {
    final safe = _requireSafeToken(name, 'pointerName');
    if (!_allowedPointerNames.contains(safe)) {
      throw PocketPackageException(
        'unknown pointer name: $name',
        code: 'unsafe-token',
      );
    }
    return safe;
  }

  Directory get _blobs => Directory(path.join(rootDirectory.path, 'blobs'));
  Directory get _stateRoot => appId == null
      ? rootDirectory
      : Directory(path.join(rootDirectory.path, 'apps', _safePart(appId!)));
  Directory get _versions => Directory(path.join(_stateRoot.path, 'versions'));
  File _pointer(String name) =>
      File(path.join(_stateRoot.path, _requirePointerName(name)));

  static Future<void> _ensureRealDirectory(Directory directory) async {
    final existing = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (existing == FileSystemEntityType.link ||
        existing == FileSystemEntityType.file) {
      throw PocketPackageException(
        'package store directory must be a real directory: ${directory.path}',
        code: 'unsafe-path',
      );
    }
    if (existing == FileSystemEntityType.notFound) {
      await directory.create(recursive: true);
    }
    final verified = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (verified != FileSystemEntityType.directory) {
      throw PocketPackageException(
        'package store directory must be a real directory: ${directory.path}',
        code: 'unsafe-path',
      );
    }
  }

  static Future<bool> _isRegularFile(File file) async =>
      await FileSystemEntity.type(file.path, followLinks: false) ==
      FileSystemEntityType.file;

  static Future<void> _deleteUnlinkedIfPresent(FileSystemEntity entity) async {
    final type = await FileSystemEntity.type(entity.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    if (type == FileSystemEntityType.link) {
      await Link(entity.path).delete();
      return;
    }
    if (type == FileSystemEntityType.file) {
      await File(entity.path).delete();
      return;
    }
    if (type == FileSystemEntityType.directory) {
      await Directory(entity.path).delete(recursive: true);
    }
  }

  static Future<File> _replaceSameDirBlobAtomic(File source, File target) async {
    final targetType = await FileSystemEntity.type(
      target.path,
      followLinks: false,
    );
    if (targetType == FileSystemEntityType.directory) {
      throw FileSystemException(
        'target path is unexpectedly a directory',
        target.path,
      );
    }
    if (targetType == FileSystemEntityType.link) {
      await Link(target.path).delete();
    }
    try {
      return await source.rename(target.path);
    } on FileSystemException {
      await _deleteUnlinkedIfPresent(target);
      return source.rename(target.path);
    }
  }

  Future<void> initialize() async {
    await _ensureRealDirectory(rootDirectory);
    if (appId != null) {
      await _ensureRealDirectory(Directory(path.join(rootDirectory.path, 'apps')));
      await _ensureRealDirectory(_stateRoot);
    }
    await _ensureRealDirectory(_blobs);
    await _ensureRealDirectory(_versions);
  }

  Future<File?> validBlob(
    PocketManifestFile file, {
    PocketCancellationToken? cancellation,
  }) async {
    await initialize();
    final candidate = File(path.join(_blobs.path, file.sha256));
    final candidateType = await FileSystemEntity.type(
      candidate.path,
      followLinks: false,
    );
    if (candidateType == FileSystemEntityType.notFound) return null;
    if (candidateType != FileSystemEntityType.file) {
      try {
        if (candidateType == FileSystemEntityType.link) {
          await Link(candidate.path).delete();
        }
      } on FileSystemException {}
      return null;
    }
    try {
      if (await candidate.length() != file.size ||
          await _fileHash(candidate, cancellation) != file.sha256) {
        await candidate.delete();
        return null;
      }
      return candidate;
    } on FileSystemException {
      return null;
    }
  }

  Future<File> writeBlob({
    required PocketManifestFile file,
    required Stream<List<int>> bytes,
    required PocketCancellationToken cancellation,
    int maxBytes = 256 * 1024 * 1024,
    void Function(int received)? onBytes,
  }) async {
    await initialize();
    final cached = await validBlob(file, cancellation: cancellation);
    if (cached != null) return cached;
    if (file.size > maxBytes)
      throw const PocketPackageException(
        'file exceeds size limit',
        code: 'download-size',
        stage: PocketPackageErrorStage.blob,
      );
    final temporary = File(
      path.join(
        _blobs.path,
        '.${file.sha256}.tmp-${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}',
      ),
    );
    final sink = temporary.openWrite();
    final digests = <crypto.Digest>[];
    final converter = crypto.sha256.startChunkedConversion(
      ChunkedConversionSink<crypto.Digest>.withCallback(digests.addAll),
    );
    var received = 0;
    try {
      await for (final chunk in bytes) {
        cancellation.throwIfCancelled();
        received += chunk.length;
        if (received > file.size || received > maxBytes) {
          throw const PocketPackageException(
            'download exceeded declared size',
            code: 'download-size',
            stage: PocketPackageErrorStage.blob,
          );
        }
        sink.add(chunk);
        converter.add(chunk);
        onBytes?.call(received);
      }
      converter.close();
      await sink.flush();
      await sink.close();
      if (received != file.size || digests.single.toString() != file.sha256) {
        throw const PocketPackageException(
          'download hash or size mismatch',
          code: 'download-hash',
          stage: PocketPackageErrorStage.verify,
        );
      }
      final target = File(path.join(_blobs.path, file.sha256));
      return await _replaceSameDirBlobAtomic(temporary, target);
    } catch (_) {
      await sink.close();
      await _deleteUnlinkedIfPresent(temporary);
      rethrow;
    }
  }

  File _partialBlobFile(String sha256) =>
      File(path.join(_blobs.path, '.partial-$sha256'));

  /// Returns the byte length of an existing resumable partial blob if valid.
  Future<int> partialBlobLength(PocketManifestFile file) async {
    await initialize();
    final partial = _partialBlobFile(file.sha256);
    final partialType = await FileSystemEntity.type(
      partial.path,
      followLinks: false,
    );
    if (partialType == FileSystemEntityType.notFound) return 0;
    if (partialType != FileSystemEntityType.file) {
      try {
        if (partialType == FileSystemEntityType.link) {
          await Link(partial.path).delete();
        }
      } on FileSystemException {}
      return 0;
    }
    try {
      final length = await partial.length();
      if (length <= 0 || length >= file.size) {
        await partial.delete();
        return 0;
      }
      return length;
    } on FileSystemException {
      return 0;
    }
  }

  /// Writes or resumes a content-addressed blob download, keeping interrupted
  /// network progress in `.partial-<sha256>` so HTTP 206 `Range` retries do
  /// not re-download already-received prefixes while enforcing full-file
  /// SHA-256 verification before promotion.
  Future<File> writeResumableBlob({
    required PocketManifestFile file,
    required Stream<List<int>> bytes,
    required PocketCancellationToken cancellation,
    int resumeOffset = 0,
    int maxBytes = 256 * 1024 * 1024,
    void Function(int totalReceived)? onBytes,
  }) async {
    await initialize();
    final cached = await validBlob(file, cancellation: cancellation);
    if (cached != null) return cached;
    if (file.size > maxBytes) {
      throw const PocketPackageException(
        'file exceeds size limit',
        code: 'download-size',
        stage: PocketPackageErrorStage.blob,
      );
    }
    final partial = _partialBlobFile(file.sha256);
    final partialType = await FileSystemEntity.type(
      partial.path,
      followLinks: false,
    );
    if (partialType == FileSystemEntityType.directory) {
      throw PocketPackageException(
        'partial blob path is unexpectedly a directory: ${partial.path}',
        code: 'unsafe-path',
      );
    }
    var effectiveOffset = 0;
    final digests = <crypto.Digest>[];
    final converter = crypto.sha256.startChunkedConversion(
      ChunkedConversionSink<crypto.Digest>.withCallback(digests.addAll),
    );
    if (partialType == FileSystemEntityType.link) {
      await Link(partial.path).delete();
    } else if (resumeOffset > 0 && partialType == FileSystemEntityType.file) {
      final actualPartial = await partial.length();
      if (actualPartial == resumeOffset && actualPartial < file.size) {
        effectiveOffset = actualPartial;
        await for (final existingChunk in partial.openRead()) {
          cancellation.throwIfCancelled();
          converter.add(existingChunk);
        }
      } else {
        await partial.delete();
      }
    } else if (partialType == FileSystemEntityType.file) {
      await partial.delete();
    }

    final sink = partial.openWrite(
      mode: effectiveOffset > 0 ? FileMode.append : FileMode.write,
    );
    var received = effectiveOffset;
    var sinkClosed = false;
    try {
      if (effectiveOffset > 0) {
        onBytes?.call(received);
      }
      await for (final chunk in bytes) {
        cancellation.throwIfCancelled();
        received += chunk.length;
        if (received > file.size || received > maxBytes) {
          throw const PocketPackageException(
            'download exceeded declared size',
            code: 'download-size',
            stage: PocketPackageErrorStage.blob,
          );
        }
        sink.add(chunk);
        converter.add(chunk);
        onBytes?.call(received);
      }
      converter.close();
      await sink.flush();
      await sink.close();
      sinkClosed = true;
      if (received != file.size || digests.single.toString() != file.sha256) {
        await _deleteUnlinkedIfPresent(partial);
        throw const PocketPackageException(
          'download hash or size mismatch',
          code: 'download-hash',
          stage: PocketPackageErrorStage.verify,
        );
      }
      final target = File(path.join(_blobs.path, file.sha256));
      return await _replaceSameDirBlobAtomic(partial, target);
    } on Object catch (error) {
      if (!sinkClosed) {
        await sink.flush().catchError((Object _) {});
        await sink.close();
      }
      if (error is PocketPackageException &&
          (error.code == 'download-size' || error.code == 'download-hash')) {
        await _deleteUnlinkedIfPresent(partial);
      }
      rethrow;
    }
  }

  /// Seeds a single in-memory byte slice into `_blobs/<sha256>` if not already
  /// cached, returning its content-addressed [PocketManifestFile] descriptor.
  Future<PocketManifestFile> seedMemoryBlob(
    Uint8List data, {
    PocketCancellationToken? cancellation,
  }) async {
    final token = cancellation ?? PocketCancellationToken();
    final sha256 = crypto.sha256.convert(data).toString();
    final descriptor = PocketManifestFile(
      sha256: sha256,
      size: data.length,
      url: 'blobs/$sha256',
    );
    if (await validBlob(descriptor, cancellation: token) == null) {
      await writeBlob(
        file: descriptor,
        bytes: Stream<List<int>>.value(data),
        cancellation: token,
        maxBytes: math.max(data.length, 256 * 1024 * 1024),
      );
    }
    return descriptor;
  }

  /// Downloads and verifies a signed package bundle, extracts its
  /// content-addressed blobs, and returns the verified files keyed by SHA-256.
  /// ZIP decoding runs in a Dart isolate; 7z requires [archiveExtractor].
  Future<Map<String, File>> writeBundleZip({
    required PocketManifestBundle bundle,
    required List<PocketManifestFile> expectedFiles,
    required Stream<List<int>> bytes,
    required PocketCancellationToken cancellation,
    int maxArchiveBytes = 768 * 1024 * 1024,
    int maxTotalBytes = 768 * 1024 * 1024,
    void Function(int received)? onBytes,
    void Function()? onArchiveVerified,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) async {
    if (bundle.format != 'zip' && bundle.format != '7z') {
      throw PocketPackageException(
        'unsupported bundle format ${bundle.format}',
        code: 'manifest-bundle',
        stage: PocketPackageErrorStage.bundle,
      );
    }
    if (bundle.format == '7z' && archiveExtractor == null) {
      throw const PocketPackageException(
        '7z bundles require native archive extraction',
        code: 'native-archive-unavailable',
        stage: PocketPackageErrorStage.extract,
      );
    }
    await initialize();
    if (bundle.size <= 0 || bundle.size > maxArchiveBytes) {
      throw const PocketPackageException(
        'bundle exceeds size limit',
        code: 'download-size',
        stage: PocketPackageErrorStage.bundle,
      );
    }
    final temporaryId =
        '${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}';
    final archiveFile = File(path.join(_blobs.path, '.bundle-$temporaryId'));
    final extractionDirectory = Directory(
      path.join(_blobs.path, '.bundle-extract-$temporaryId'),
    );
    final sink = archiveFile.openWrite();
    final digests = <crypto.Digest>[];
    final converter = crypto.sha256.startChunkedConversion(
      ChunkedConversionSink<crypto.Digest>.withCallback(digests.addAll),
    );
    var received = 0;
    var sinkClosed = false;
    try {
      await for (final chunk in bytes) {
        cancellation.throwIfCancelled();
        received += chunk.length;
        if (received > bundle.size || received > maxArchiveBytes) {
          throw const PocketPackageException(
            'bundle download exceeded declared size',
            code: 'download-size',
            stage: PocketPackageErrorStage.bundle,
          );
        }
        sink.add(chunk);
        converter.add(chunk);
        onBytes?.call(received);
      }
      converter.close();
      await sink.flush();
      await sink.close();
      sinkClosed = true;
      if (received != bundle.size ||
          digests.single.toString() != bundle.sha256) {
        throw const PocketPackageException(
          'bundle download hash or size mismatch',
          code: 'download-hash',
          stage: PocketPackageErrorStage.verify,
        );
      }
      cancellation.throwIfCancelled();
      // The response reached EOF and its signed byte count and digest passed.
      // Publish this boundary before ZIP extraction and per-entry validation,
      // which can take much longer than the network transfer.
      onArchiveVerified?.call();
      await extractionDirectory.create();
      final PocketArchiveExtractor? nativeExtractor = bundle.format == '7z'
          ? archiveExtractor
          : null;
      final Map<String, File> extractedFiles;
      if (nativeExtractor != null) {
        cancellation.throwIfCancelled();
        onPreparationProgress?.call(
          const PocketPackagePreparationProgress(
            stage: PocketPackagePreparationStage.decodingArchive,
          ),
        );
        // Native extraction is not cancellable through this interface. Await
        // its actual completion before honoring cancellation or deleting the
        // archive and destination directory in the finally block.
        await nativeExtractor(
          archivePath: archiveFile.path,
          destinationPath: extractionDirectory.path,
          maxOutputBytes: maxTotalBytes,
        );
        cancellation.throwIfCancelled();
        final nativeOutput = await _indexNativeBundleFiles(
          extractionDirectory: extractionDirectory,
          expectedFiles: expectedFiles,
          maxTotalBytes: maxTotalBytes,
        );
        onPreparationProgress?.call(
          PocketPackagePreparationProgress(
            stage: PocketPackagePreparationStage.decodingArchive,
            processedBytes: nativeOutput.totalBytes,
            totalBytes: expectedFiles.fold<int>(
              0,
              (sum, file) => sum + file.size,
            ),
            processedFiles: nativeOutput.files.length,
            totalFiles: expectedFiles.length,
          ),
        );
        extractedFiles = nativeOutput.files;
      } else {
        extractedFiles = await _decodeBundleInWorker(
          archivePath: archiveFile.path,
          outputDirectory: extractionDirectory.path,
          maxTotalBytes: maxTotalBytes,
          expectedFiles: expectedFiles,
          requireExactEntries: bundle.blobs != null,
          cancellation: cancellation,
          onPreparationProgress: onPreparationProgress,
        );
      }
      final blobs = <String, File>{};
      var verifiedBytes = 0;
      var verifiedFiles = 0;
      final verifyTotalBytes = expectedFiles.fold<int>(
        0,
        (sum, file) => sum + file.size,
      );
      if (nativeExtractor != null) {
        onPreparationProgress?.call(
          PocketPackagePreparationProgress(
            stage: PocketPackagePreparationStage.verifyingFiles,
            processedBytes: 0,
            totalBytes: verifyTotalBytes,
            processedFiles: 0,
            totalFiles: expectedFiles.length,
          ),
        );
      }
      for (final file in expectedFiles) {
        cancellation.throwIfCancelled();
        final extracted = extractedFiles[file.sha256];
        if (nativeExtractor != null) {
          if (extracted == null ||
              !await _isRegularFile(extracted) ||
              await extracted.length() != file.size) {
            throw PocketPackageException(
              'bundle is missing or has corrupted blob ${file.sha256}',
              code: 'bundle-content',
            );
          }
          var lastFileBytes = 0;
          final actualHash = await _fileHash(extracted, cancellation, (
            readBytes,
          ) {
            verifiedBytes += readBytes - lastFileBytes;
            lastFileBytes = readBytes;
            onPreparationProgress?.call(
              PocketPackagePreparationProgress(
                stage: PocketPackagePreparationStage.verifyingFiles,
                processedBytes: verifiedBytes,
                totalBytes: verifyTotalBytes,
                processedFiles: verifiedFiles,
                totalFiles: expectedFiles.length,
              ),
            );
          });
          if (actualHash != file.sha256) {
            throw PocketPackageException(
              'bundle is missing or has corrupted blob ${file.sha256}',
              code: 'bundle-content',
            );
          }
          verifiedFiles++;
          onPreparationProgress?.call(
            PocketPackagePreparationProgress(
              stage: PocketPackagePreparationStage.verifyingFiles,
              processedBytes: verifiedBytes,
              totalBytes: verifyTotalBytes,
              processedFiles: verifiedFiles,
              totalFiles: expectedFiles.length,
            ),
          );
        }
        final existing = await validBlob(file, cancellation: cancellation);
        if (existing != null) {
          // Partial archives promise the exact signed subset. Their extracted
          // bytes were already checked by the worker even when cache wins.
          blobs[file.sha256] = existing;
          continue;
        }
        if (extracted == null) {
          throw PocketPackageException(
            'bundle is missing blob ${file.sha256}',
            code: 'bundle-content',
          );
        }
        if (nativeExtractor != null) {
          blobs[file.sha256] = await _promoteNativeExtractedFile(
            extracted,
            file,
            cancellation,
          );
        } else {
          final target = File(path.join(_blobs.path, file.sha256));
          await _copyAtomic(extracted, target);
          blobs[file.sha256] = target;
        }
      }
      return blobs;
    } finally {
      if (!sinkClosed) await sink.close();
      try {
        await _deleteUnlinkedIfPresent(archiveFile);
      } on FileSystemException {}
      try {
        await _deleteUnlinkedIfPresent(extractionDirectory);
      } on FileSystemException {}
    }
  }

  Future<({Map<String, File> files, int totalBytes})> _indexNativeBundleFiles({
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

  /// Seeds content-addressed blobs into `_blobs/<sha256>` from an already-staged
  /// local [package] (`entry.js`, `package.pak` slices, and `loose-assets/*`).
  /// This ensures granular updates on an already-downloaded mini-app reuse all
  /// unchanged code and resource blobs locally without network downloads or
  /// redundant whole-file memory allocations.
  Future<void> seedBlobsFromPackage(
    PocketPackage package, {
    PocketCancellationToken? cancellation,
  }) async {
    await initialize();
    final token = cancellation ?? PocketCancellationToken();
    final payload = package.manifest.payload;

    Future<void> ensureStreamedBlob(
      String sha256,
      int size,
      Stream<List<int>> Function() openStream,
    ) async {
      token.throwIfCancelled();
      final descriptor = PocketManifestFile(
        sha256: sha256,
        size: size,
        url: 'blobs/$sha256',
      );
      if (await validBlob(descriptor, cancellation: token) != null) {
        return;
      }
      try {
        await writeBlob(
          file: descriptor,
          bytes: openStream(),
          cancellation: token,
          maxBytes: math.max(size, 256 * 1024 * 1024),
        );
      } on PocketUpdateCancellation {
        rethrow;
      } on Object {
        // Ignore corrupted local artifact; coordinator will download missing blobs.
      }
    }

    final entryDescriptor = PocketManifestFile(
      sha256: payload.entry.sha256,
      size: payload.entry.size,
      url: 'blobs/${payload.entry.sha256}',
    );
    if (await validBlob(entryDescriptor, cancellation: token) == null &&
        await _isRegularFile(package.entryFile)) {
      await ensureStreamedBlob(
        payload.entry.sha256,
        payload.entry.size,
        package.entryFile.openRead,
      );
    }

    final missingPakParts = <PocketPakPart>[];
    for (final part in payload.pak.parts) {
      token.throwIfCancelled();
      final descriptor = PocketManifestFile(
        sha256: part.sha256,
        size: part.size,
        url: 'blobs/${part.sha256}',
      );
      if (await validBlob(descriptor, cancellation: token) == null) {
        missingPakParts.add(part);
      }
    }
    if (missingPakParts.isNotEmpty && await _isRegularFile(package.pakFile)) {
      final pakLength = await package.pakFile.length();
      if (pakLength == payload.pak.size) {
        for (final part in missingPakParts) {
          if (part.offset >= 0 &&
              part.size > 0 &&
              part.offset + part.size <= pakLength) {
            await ensureStreamedBlob(
              part.sha256,
              part.size,
              () => package.pakFile.openRead(
                part.offset,
                part.offset + part.size,
              ),
            );
          }
        }
      }
    }

    for (final item in payload.assets.entries) {
      token.throwIfCancelled();
      final descriptor = PocketManifestFile(
        sha256: item.value.sha256,
        size: item.value.size,
        url: 'blobs/${item.value.sha256}',
      );
      if (await validBlob(descriptor, cancellation: token) != null) {
        continue;
      }
      final assetFile = File(
        path.join(package.directory.path, 'loose-assets', item.key),
      );
      if (await _isRegularFile(assetFile)) {
        await ensureStreamedBlob(
          item.value.sha256,
          item.value.size,
          assetFile.openRead,
        );
      }
    }
  }

  Future<PocketPackage?> active({required PocketManifestVerifier verifier}) =>
      _readPointer('active', verifier);

  Future<PocketPackage?> previous({required PocketManifestVerifier verifier}) =>
      _readPointer('previous', verifier);

  Future<PocketPackage?> lastGood({required PocketManifestVerifier verifier}) =>
      _readPointer('lastGood', verifier);

  Future<PocketPackage> stage({
    required PocketSignedManifest signed,
    required PocketManifestVerifier verifier,
    required File entryBlob,
    required Map<String, File> blobs,
    required PocketCancellationToken cancellation,
    void Function(PocketPackagePreparationProgress progress)?
    onPreparationProgress,
  }) => _stageImpl(
    signed: signed,
    verifier: verifier,
    entryBlob: entryBlob,
    blobs: blobs,
    cancellation: cancellation,
    onPreparationProgress: onPreparationProgress,
  );

  Future<PocketPackage> prepare(
    dynamic packageOrSigned, {
    PocketManifestVerifier? verifier,
    File? entryBlob,
    Map<String, File>? blobs,
    PocketCancellationToken? cancellation,
  }) => _prepareImpl(
    packageOrSigned,
    verifier: verifier,
    entryBlob: entryBlob,
    blobs: blobs,
    cancellation: cancellation,
  );

  Future<void> activate(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    bool recordPrevious = true,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) => _activateImpl(
    package,
    verifier: verifier,
    recordPrevious: recordPrevious,
    minimumBuild: minimumBuild,
    allowDowngrade: allowDowngrade,
  );

  Future<T> withVerifiedPackage<T>(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    required FutureOr<T> Function() use,
  }) => _withVerifiedPackageImpl<T>(
    package,
    verifier: verifier,
    use: use,
  );

  Future<void> commitHealthy(
    PocketPackage package, {
    required PocketManifestVerifier verifier,
    int minimumBuild = 0,
    bool allowDowngrade = false,
  }) => _commitHealthyImpl(
    package,
    verifier: verifier,
    minimumBuild: minimumBuild,
    allowDowngrade: allowDowngrade,
  );

  Future<PocketPackage?> fallbackFor(
    String failedVersionId, {
    required PocketManifestVerifier verifier,
  }) => _fallbackForImpl(failedVersionId, verifier: verifier);

  Future<void> clearActivation() =>
      _synchronized(() => _clearActivationUnlocked());

  Future<void> resetToEmbedded() => clearActivation();

  Future<void> rollback({
    String? versionId,
    required PocketManifestVerifier verifier,
  }) => _rollbackImpl(versionId: versionId, verifier: verifier);

  Future<List<PocketVersionInfo>> listVersions({
    required PocketManifestVerifier verifier,
  }) => _listVersionsImpl(verifier: verifier);

  Future<void> pruneInactiveVersions([
    String? applicationId,
    int keep = 2,
    PocketManifestVerifier? verifier,
  ]) => _pruneInactiveVersionsImpl(applicationId, keep, verifier);

  Future<String?> readPointerId(String name) => _readPointerId(name);
}
