import 'dart:io';

import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:path_provider/path_provider.dart';

Directory _ensureRealBaseDirectorySync(Directory candidate) {
  final existingType = FileSystemEntity.typeSync(
    candidate.path,
    followLinks: false,
  );
  if (existingType == FileSystemEntityType.link ||
      existingType == FileSystemEntityType.file) {
    throw FileSystemException(
      'Diagnostics sandbox base must be a real directory',
      candidate.path,
    );
  }
  if (existingType == FileSystemEntityType.notFound) {
    candidate.createSync(recursive: true);
  }
  final verifiedType = FileSystemEntity.typeSync(
    candidate.path,
    followLinks: false,
  );
  if (verifiedType != FileSystemEntityType.directory) {
    throw FileSystemException(
      'Diagnostics sandbox base must be a real directory',
      candidate.path,
    );
  }
  return candidate;
}

/// Resolves `<supportDir>/pocket-diagnostics` with HarmonyOS NEXT
/// (`Platform.operatingSystem == 'ohos'`) sandbox directory fallback.
Future<Directory> resolvePocketDiagnosticsDirectory({
  String? debugOperatingSystem,
  Future<Directory> Function()? getSupportDir,
  Future<Directory> Function()? getDocumentsDir,
  Future<Directory> Function()? getCacheDir,
  Future<Directory> Function()? getTempDir,
}) async {
  final os = debugOperatingSystem ?? Platform.operatingSystem;
  final primary = getSupportDir ?? getApplicationSupportDirectory;
  if (os != 'ohos') {
    final base = _ensureRealBaseDirectorySync(await primary());
    final resolvedBase = base.resolveSymbolicLinksSync();
    return Directory('$resolvedBase${Platform.pathSeparator}pocket-diagnostics');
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
      final candidate = _ensureRealBaseDirectorySync(await provider());
      final resolvedBase = candidate.resolveSymbolicLinksSync();
      return Directory(
        '$resolvedBase${Platform.pathSeparator}pocket-diagnostics',
      );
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
          'Unable to resolve HarmonyOS sandbox directory for pocket_diagnostics',
        ),
    lastStackTrace ?? StackTrace.current,
  );
}
