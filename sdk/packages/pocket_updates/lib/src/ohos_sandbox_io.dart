import 'dart:io';

import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Validates a single sandbox path segment (such as `appId` or `namespace`)
/// against directory traversal, path separators, drive prefixes, and control
/// characters before joining into the persistent OTA package store path.
String validatePocketUpdateSandboxSegment(String raw, String field) {
  if (raw.isEmpty ||
      raw.trim() != raw ||
      raw == '.' ||
      raw == '..' ||
      raw.contains('/') ||
      raw.contains('\\') ||
      raw.contains(':')) {
    throw FormatException('Invalid $field path segment: $raw');
  }
  for (var i = 0; i < raw.length; i++) {
    final code = raw.codeUnitAt(i);
    if (code <= 0x1f || code == 0x7f) {
      throw FormatException('Invalid control character in $field');
    }
  }
  return raw;
}

Future<Directory> _ensureRealSandboxBaseDirectory(Directory candidate) async {
  final existingType = await FileSystemEntity.type(
    candidate.path,
    followLinks: false,
  );
  if (existingType == FileSystemEntityType.link ||
      existingType == FileSystemEntityType.file) {
    throw FileSystemException(
      'Sandbox base directory must be a real directory',
      candidate.path,
    );
  }
  if (existingType == FileSystemEntityType.notFound) {
    await candidate.create(recursive: true);
  }
  final verifiedType = await FileSystemEntity.type(
    candidate.path,
    followLinks: false,
  );
  if (verifiedType != FileSystemEntityType.directory) {
    throw FileSystemException(
      'Sandbox base directory must be a real directory',
      candidate.path,
    );
  }
  return candidate;
}

/// Resolves the persistent sandbox base directory for OTA packages.
///
/// On HarmonyOS NEXT (`Platform.operatingSystem == 'ohos'`), falls back across
/// `filesDir` / `documents` / `cacheDir` / `tempDir` providers if the active
/// `path_provider` adapter does not implement `getApplicationSupportDirectory`.
Future<Directory> resolvePocketUpdateSupportDirectory({
  String? debugOperatingSystem,
  Future<Directory> Function()? getSupportDir,
  Future<Directory> Function()? getDocumentsDir,
  Future<Directory> Function()? getCacheDir,
  Future<Directory> Function()? getTempDir,
}) async {
  final os = debugOperatingSystem ?? Platform.operatingSystem;
  final primary = getSupportDir ?? getApplicationSupportDirectory;
  if (os != 'ohos') {
    return _ensureRealSandboxBaseDirectory(await primary());
  }

  final providers = <Future<Directory> Function()>[
    primary,
    getDocumentsDir ?? getApplicationDocumentsDirectory,
    getCacheDir ?? getApplicationCacheDirectory,
    getTempDir ?? getTemporaryDirectory,
  ];

  Object? lastError;
  StackTrace? lastStackTrace;
  for (final provider in providers) {
    try {
      final candidate = await provider();
      return await _ensureRealSandboxBaseDirectory(candidate);
    } on UnsupportedError catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
    } on MissingPluginException catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
    } on PlatformException catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
    } on FileSystemException catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
    }
  }
  Error.throwWithStackTrace(
    lastError ??
        const FileSystemException(
          'Unable to resolve HarmonyOS sandbox directory for pocket_updates',
        ),
    lastStackTrace ?? StackTrace.current,
  );
}

/// Resolves `<supportDir>/pocket-packages/<appId>/<namespace>` with strict
/// segment validation and canonical sandbox containment checks.
Future<Directory> resolvePocketUpdatePackageRoot({
  required String appId,
  required String namespace,
  String? debugOperatingSystem,
  Future<Directory> Function()? getSupportDir,
  Future<Directory> Function()? getDocumentsDir,
  Future<Directory> Function()? getCacheDir,
  Future<Directory> Function()? getTempDir,
}) async {
  final safeAppId = validatePocketUpdateSandboxSegment(appId, 'appId');
  final safeNamespace = validatePocketUpdateSandboxSegment(
    namespace,
    'namespace',
  );
  final baseDir = await resolvePocketUpdateSupportDirectory(
    debugOperatingSystem: debugOperatingSystem,
    getSupportDir: getSupportDir,
    getDocumentsDir: getDocumentsDir,
    getCacheDir: getCacheDir,
    getTempDir: getTempDir,
  );
  final canonicalBase = await baseDir.resolveSymbolicLinks();
  final packageRoot = Directory(
    path.join(canonicalBase, 'pocket-packages', safeAppId, safeNamespace),
  );
  final normalizedRoot = path.canonicalize(packageRoot.path);
  final normalizedBase = path.canonicalize(canonicalBase);
  if (!path.isWithin(normalizedBase, normalizedRoot)) {
    throw FileSystemException(
      'Resolved OTA package directory escaped sandbox root',
      packageRoot.path,
    );
  }
  return packageRoot;
}
