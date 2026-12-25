import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _PosixChmodNative =
    ffi.Int32 Function(ffi.Pointer<Utf8> path, ffi.Uint32 mode);
typedef _PosixChmodDart = int Function(ffi.Pointer<Utf8> path, int mode);

final _PosixChmodDart? _posixChmod = _resolvePosixChmod();

_PosixChmodDart? _resolvePosixChmod() {
  if (Platform.isWindows) {
    return null;
  }
  try {
    return ffi.DynamicLibrary.process()
        .lookupFunction<_PosixChmodNative, _PosixChmodDart>('chmod');
  } catch (_) {
    return null;
  }
}

void _setPosixMode(String path, int mode) {
  final chmod = _posixChmod;
  if (chmod == null) {
    return;
  }
  final nativePath = path.toNativeUtf8();
  try {
    chmod(nativePath, mode);
  } finally {
    malloc.free(nativePath);
  }
}

/// Result of staging an immutable binary asset (such as a `.pak` or `.qjbc`)
/// to a stable local file path safe for `mmap`-backed native loading.
final class PocketStagedAsset {
  const PocketStagedAsset({
    required this.versionKey,
    required this.fileName,
    required this.path,
    required this.byteLength,
    required this.cacheHit,
  });

  /// Immutable digest or version key namespace containing the staged file.
  final String versionKey;

  /// Validated file name within the version directory.
  final String fileName;

  /// Absolute stable path on disk ready to pass to `loadBytecodeFiles`.
  final String path;

  /// Exact byte length of the staged file on disk.
  final int byteLength;

  /// `true` when the immutable file was already present on disk and reused
  /// without touching or rewriting it.
  final bool cacheHit;
}

/// Stages immutable binary assets (`.pak`, `.qjbc`, etc.) for `mmap`-backed
/// native loading without ever overwriting or truncating a mapped file in place.
///
/// Every asset is stored under `<rootDirectory>/<versionKey>/<fileName>` via:
/// 1. Same-directory temporary file write
/// 2. Explicit `flush()`
/// 3. Read-only mode (`0o444` on POSIX)
/// 4. Atomic same-directory `rename()`
///
/// Re-staging an already-present `(versionKey, fileName)` with matching size is
/// a zero-write cache hit; attempting to replace an existing immutable key with
/// a different size throws [StateError] rather than truncating a potentially
/// mapped inode (preventing `SIGBUS`).
final class PocketImmutableAssetStager {
  PocketImmutableAssetStager(this.rootDirectory);

  /// Root directory under which immutable versioned subdirectories are stored.
  final Directory rootDirectory;

  static final RegExp _safeSegmentPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
  static int _tempSequence = 0;

  final Map<String, int> _inUseCounts = <String, int>{};

  /// Unmodifiable set of version keys currently pinned as actively mapped.
  Set<String> get activeVersionKeys => Set<String>.unmodifiable(_inUseCounts.keys);

  /// Returns `true` when [versionKey] has at least one active pin.
  bool isVersionInUse(String versionKey) => (_inUseCounts[versionKey] ?? 0) > 0;

  /// Pin [versionKey] so [pruneStaleVersions] will not delete its directory
  /// while a native `mmap` mapping may still reference files inside it.
  void markVersionInUse(String versionKey) {
    validateVersionKey(versionKey);
    _inUseCounts[versionKey] = (_inUseCounts[versionKey] ?? 0) + 1;
  }

  /// Release one active pin on [versionKey].
  void releaseVersionInUse(String versionKey) {
    validateVersionKey(versionKey);
    final current = _inUseCounts[versionKey];
    if (current == null || current <= 1) {
      _inUseCounts.remove(versionKey);
    } else {
      _inUseCounts[versionKey] = current - 1;
    }
  }

  /// Validates an immutable version/digest key and rejects path traversal or
  /// illegal characters.
  static void validateVersionKey(String versionKey) {
    _validateSafeSegment(versionKey, 'versionKey');
  }

  /// Validates a staged file name and rejects path traversal, separators, or
  /// illegal characters.
  static void validateFileName(String fileName) {
    _validateSafeSegment(fileName, 'fileName');
  }

  static void _validateSafeSegment(String value, String label) {
    if (value.isEmpty) {
      throw ArgumentError.value(value, label, '$label must be non-empty');
    }
    if (value.contains('/') ||
        value.contains(r'\') ||
        value.contains('\x00') ||
        value.contains('..') ||
        value == '.' ||
        !_safeSegmentPattern.hasMatch(value)) {
      throw ArgumentError.value(
        value,
        label,
        '$label contains disallowed characters or path traversal sequence',
      );
    }
  }

  /// Resolves the canonical stable target path for `(versionKey, fileName)`
  /// without mutating the filesystem.
  String resolveStablePath({
    required String versionKey,
    required String fileName,
  }) {
    validateVersionKey(versionKey);
    validateFileName(fileName);
    final rootPath = _normalizedRootPath();
    final versionDirPath = '$rootPath${Platform.pathSeparator}$versionKey';
    final targetPath = '$versionDirPath${Platform.pathSeparator}$fileName';
    _assertContainedInRoot(rootPath, targetPath);
    return targetPath;
  }

  /// Atomically stages [bytes] under `(versionKey, fileName)` synchronously.
  PocketStagedAsset stageBytesSync({
    required String versionKey,
    required String fileName,
    required Uint8List bytes,
    bool pinInUse = false,
  }) {
    validateVersionKey(versionKey);
    validateFileName(fileName);
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes.length, 'bytes', 'staged asset must be non-empty');
    }

    rootDirectory.createSync(recursive: true);
    final targetPath = resolveStablePath(versionKey: versionKey, fileName: fileName);
    final targetFile = File(targetPath);

    final cached = _checkExistingImmutableSync(
      targetFile: targetFile,
      versionKey: versionKey,
      fileName: fileName,
      expectedLength: bytes.length,
    );
    if (cached != null) {
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return cached;
    }

    final versionDir = targetFile.parent;
    versionDir.createSync(recursive: true);
    final tempFile = File(_nextTempPath(versionDir.path, fileName));
    try {
      final raf = tempFile.openSync(mode: FileMode.writeOnly);
      try {
        raf.writeFromSync(bytes);
        raf.flushSync();
      } finally {
        raf.closeSync();
      }
      _setPosixMode(tempFile.path, 0x124); // 0o444 read-only
      final committed = _atomicCommitTempSync(
        tempFile: tempFile,
        targetFile: targetFile,
        versionKey: versionKey,
        fileName: fileName,
        writtenLength: bytes.length,
      );
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return committed;
    } catch (_) {
      _bestEffortDeleteSync(tempFile);
      rethrow;
    }
  }

  /// Atomically stages [bytes] under `(versionKey, fileName)` asynchronously.
  Future<PocketStagedAsset> stageBytes({
    required String versionKey,
    required String fileName,
    required Uint8List bytes,
    bool pinInUse = false,
  }) async {
    validateVersionKey(versionKey);
    validateFileName(fileName);
    if (bytes.isEmpty) {
      throw ArgumentError.value(bytes.length, 'bytes', 'staged asset must be non-empty');
    }

    await rootDirectory.create(recursive: true);
    final targetPath = resolveStablePath(versionKey: versionKey, fileName: fileName);
    final targetFile = File(targetPath);

    final cached = await _checkExistingImmutable(
      targetFile: targetFile,
      versionKey: versionKey,
      fileName: fileName,
      expectedLength: bytes.length,
    );
    if (cached != null) {
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return cached;
    }

    final versionDir = targetFile.parent;
    await versionDir.create(recursive: true);
    final tempFile = File(_nextTempPath(versionDir.path, fileName));
    try {
      final raf = await tempFile.open(mode: FileMode.writeOnly);
      try {
        await raf.writeFrom(bytes);
        await raf.flush();
      } finally {
        await raf.close();
      }
      _setPosixMode(tempFile.path, 0x124); // 0o444 read-only
      final committed = await _atomicCommitTemp(
        tempFile: tempFile,
        targetFile: targetFile,
        versionKey: versionKey,
        fileName: fileName,
        writtenLength: bytes.length,
      );
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return committed;
    } catch (_) {
      await _bestEffortDelete(tempFile);
      rethrow;
    }
  }

  /// Atomically stages a streamed binary asset without buffering the entire
  /// payload in Dart heap.
  Future<PocketStagedAsset> stageFromStream({
    required String versionKey,
    required String fileName,
    required Stream<List<int>> byteStream,
    int? expectedLength,
    bool pinInUse = false,
  }) async {
    validateVersionKey(versionKey);
    validateFileName(fileName);
    if (expectedLength != null && expectedLength <= 0) {
      throw ArgumentError.value(
        expectedLength,
        'expectedLength',
        'expectedLength must be positive when provided',
      );
    }

    await rootDirectory.create(recursive: true);
    final targetPath = resolveStablePath(versionKey: versionKey, fileName: fileName);
    final targetFile = File(targetPath);

    final cached = await _checkExistingImmutable(
      targetFile: targetFile,
      versionKey: versionKey,
      fileName: fileName,
      expectedLength: expectedLength,
    );
    if (cached != null) {
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return cached;
    }

    final versionDir = targetFile.parent;
    await versionDir.create(recursive: true);
    final tempFile = File(_nextTempPath(versionDir.path, fileName));
    var totalWritten = 0;
    try {
      final raf = await tempFile.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in byteStream) {
          if (chunk.isEmpty) {
            continue;
          }
          await raf.writeFrom(chunk);
          totalWritten += chunk.length;
        }
        await raf.flush();
      } finally {
        await raf.close();
      }
      if (totalWritten == 0) {
        throw StateError('cannot stage empty asset stream for $versionKey/$fileName');
      }
      if (expectedLength != null && totalWritten != expectedLength) {
        throw StateError(
          'staged stream length $totalWritten does not match expectedLength $expectedLength',
        );
      }
      _setPosixMode(tempFile.path, 0x124); // 0o444 read-only
      final committed = await _atomicCommitTemp(
        tempFile: tempFile,
        targetFile: targetFile,
        versionKey: versionKey,
        fileName: fileName,
        writtenLength: totalWritten,
      );
      if (pinInUse) {
        markVersionInUse(versionKey);
      }
      return committed;
    } catch (_) {
      await _bestEffortDelete(tempFile);
      rethrow;
    }
  }

  /// Atomically stages an existing local file via streaming copy so the source
  /// file can be safely mutated or removed afterward without risking `SIGBUS`.
  Future<PocketStagedAsset> stageFromFile({
    required String versionKey,
    required String fileName,
    required File sourceFile,
    bool pinInUse = false,
  }) async {
    final stat = await sourceFile.stat();
    if (stat.type != FileSystemEntityType.file || stat.size <= 0) {
      throw FileSystemException(
        'source file must exist and be non-empty',
        sourceFile.path,
      );
    }
    return stageFromStream(
      versionKey: versionKey,
      fileName: fileName,
      byteStream: sourceFile.openRead(),
      expectedLength: stat.size,
      pinInUse: pinInUse,
    );
  }

  /// Removes stale unpinned version directories under [rootDirectory], while
  /// preserving any version in [keepVersionKeys], any version currently pinned
  /// via [markVersionInUse], and up to [maxRetainedVersions] newest unpinned
  /// versions.
  ///
  /// Returns the list of pruned version keys.
  Future<List<String>> pruneStaleVersions({
    Set<String> keepVersionKeys = const <String>{},
    int maxRetainedVersions = 2,
  }) async {
    if (maxRetainedVersions < 0) {
      throw ArgumentError.value(
        maxRetainedVersions,
        'maxRetainedVersions',
        'maxRetainedVersions must be >= 0',
      );
    }
    if (!await rootDirectory.exists()) {
      return const <String>[];
    }

    final candidates = <_VersionDirEntry>[];
    await for (final entity in rootDirectory.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }
      final name = _baseName(entity.path);
      if (keepVersionKeys.contains(name) || isVersionInUse(name)) {
        continue;
      }
      final modified = await _latestModifiedTime(entity);
      candidates.add(_VersionDirEntry(name: name, directory: entity, modified: modified));
    }

    candidates.sort((a, b) => b.modified.compareTo(a.modified));
    final toDelete = candidates.skip(maxRetainedVersions).toList(growable: false);
    final pruned = <String>[];
    for (final entry in toDelete) {
      // Re-check pin state right before deletion in case an async load pinned it.
      if (keepVersionKeys.contains(entry.name) || isVersionInUse(entry.name)) {
        continue;
      }
      await _deleteDirectoryRelaxingReadOnly(entry.directory);
      pruned.add(entry.name);
    }
    return pruned;
  }

  PocketStagedAsset? _checkExistingImmutableSync({
    required File targetFile,
    required String versionKey,
    required String fileName,
    required int? expectedLength,
  }) {
    final stat = targetFile.statSync();
    if (stat.type == FileSystemEntityType.notFound) {
      return null;
    }
    if (stat.type != FileSystemEntityType.file) {
      throw StateError('staged target path is not a regular file: ${targetFile.path}');
    }
    if (stat.size <= 0) {
      throw StateError(
        'existing staged asset is empty and cannot be overwritten in place: ${targetFile.path}',
      );
    }
    if (expectedLength != null && stat.size != expectedLength) {
      throw StateError(
        'refusing to overwrite or truncate immutable staged asset $versionKey/$fileName '
        '(existing ${stat.size} bytes != requested $expectedLength bytes); use a new versionKey',
      );
    }
    _setPosixMode(targetFile.path, 0x124);
    return PocketStagedAsset(
      versionKey: versionKey,
      fileName: fileName,
      path: targetFile.path,
      byteLength: stat.size,
      cacheHit: true,
    );
  }

  Future<PocketStagedAsset?> _checkExistingImmutable({
    required File targetFile,
    required String versionKey,
    required String fileName,
    required int? expectedLength,
  }) async {
    final stat = await targetFile.stat();
    if (stat.type == FileSystemEntityType.notFound) {
      return null;
    }
    if (stat.type != FileSystemEntityType.file) {
      throw StateError('staged target path is not a regular file: ${targetFile.path}');
    }
    if (stat.size <= 0) {
      throw StateError(
        'existing staged asset is empty and cannot be overwritten in place: ${targetFile.path}',
      );
    }
    if (expectedLength != null && stat.size != expectedLength) {
      throw StateError(
        'refusing to overwrite or truncate immutable staged asset $versionKey/$fileName '
        '(existing ${stat.size} bytes != requested $expectedLength bytes); use a new versionKey',
      );
    }
    _setPosixMode(targetFile.path, 0x124);
    return PocketStagedAsset(
      versionKey: versionKey,
      fileName: fileName,
      path: targetFile.path,
      byteLength: stat.size,
      cacheHit: true,
    );
  }

  PocketStagedAsset _atomicCommitTempSync({
    required File tempFile,
    required File targetFile,
    required String versionKey,
    required String fileName,
    required int writtenLength,
  }) {
    // Re-check before rename so we never replace an already-committed immutable
    // file (even if another caller raced us).
    final existing = _checkExistingImmutableSync(
      targetFile: targetFile,
      versionKey: versionKey,
      fileName: fileName,
      expectedLength: writtenLength,
    );
    if (existing != null) {
      _bestEffortDeleteSync(tempFile);
      return existing;
    }
    tempFile.renameSync(targetFile.path);
    _setPosixMode(targetFile.path, 0x124);
    return PocketStagedAsset(
      versionKey: versionKey,
      fileName: fileName,
      path: targetFile.path,
      byteLength: writtenLength,
      cacheHit: false,
    );
  }

  Future<PocketStagedAsset> _atomicCommitTemp({
    required File tempFile,
    required File targetFile,
    required String versionKey,
    required String fileName,
    required int writtenLength,
  }) async {
    final existing = await _checkExistingImmutable(
      targetFile: targetFile,
      versionKey: versionKey,
      fileName: fileName,
      expectedLength: writtenLength,
    );
    if (existing != null) {
      await _bestEffortDelete(tempFile);
      return existing;
    }
    await tempFile.rename(targetFile.path);
    _setPosixMode(targetFile.path, 0x124);
    return PocketStagedAsset(
      versionKey: versionKey,
      fileName: fileName,
      path: targetFile.path,
      byteLength: writtenLength,
      cacheHit: false,
    );
  }

  String _normalizedRootPath() {
    var path = rootDirectory.absolute.path;
    while (path.length > 1 && path.endsWith(Platform.pathSeparator)) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  void _assertContainedInRoot(String rootPath, String candidatePath) {
    final prefix = '$rootPath${Platform.pathSeparator}';
    if (!candidatePath.startsWith(prefix)) {
      throw ArgumentError('staged path escapes root directory: $candidatePath');
    }
  }

  String _nextTempPath(String versionDirPath, String fileName) {
    _tempSequence += 1;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    return '$versionDirPath${Platform.pathSeparator}.stage.$fileName.$pid.$stamp.$_tempSequence.tmp';
  }

  static String _baseName(String path) {
    var trimmed = path;
    while (trimmed.length > 1 && trimmed.endsWith(Platform.pathSeparator)) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final sepIndex = trimmed.lastIndexOf(Platform.pathSeparator);
    return sepIndex >= 0 ? trimmed.substring(sepIndex + 1) : trimmed;
  }

  static void _bestEffortDeleteSync(File file) {
    try {
      if (file.existsSync()) {
        _setPosixMode(file.path, 0x180); // 0o600
        file.deleteSync();
      }
    } catch (_) {
      // Ignore cleanup errors for transient temp files.
    }
  }

  static Future<void> _bestEffortDelete(File file) async {
    try {
      if (await file.exists()) {
        _setPosixMode(file.path, 0x180); // 0o600
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors for transient temp files.
    }
  }

  static Future<void> _deleteDirectoryRelaxingReadOnly(Directory dir) async {
    if (!await dir.exists()) {
      return;
    }
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        _setPosixMode(entity.path, 0x180); // 0o600
      }
    }
    await dir.delete(recursive: true);
  }

  static Future<DateTime> _latestModifiedTime(Directory dir) async {
    var latest = (await dir.stat()).modified;
    var hasFile = false;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        final fileModified = (await entity.stat()).modified;
        if (!hasFile || fileModified.isAfter(latest)) {
          latest = fileModified;
          hasFile = true;
        }
      }
    }
    return latest;
  }
}

final class _VersionDirEntry {
  const _VersionDirEntry({
    required this.name,
    required this.directory,
    required this.modified,
  });

  final String name;
  final Directory directory;
  final DateTime modified;
}
