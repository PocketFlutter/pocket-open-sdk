part of '../pocket_platform_data.dart';

final class _SharedPlatformDataSlot {
  _SharedPlatformDataSlot({
    required this.key,
    required this.engine,
    required this.leaseCount,
  });

  final String key;
  final _PlatformDataEngine engine;
  int leaseCount;
  Future<void>? closingFuture;
}

final class _PlatformDataEngine {
  _PlatformDataEngine({
    required Directory directory,
    required this.maxValueBytes,
    required this.maxAppBytes,
  }) : _directory = directory;

  final Directory _directory;
  final int maxValueBytes;
  final int maxAppBytes;

  final Map<String, Map<String, Object?>> _privateValues =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> _sharedValues =
      <String, Map<String, Object?>>{};
  Future<void> _operationTail = Future<void>.value();
  Future<void>? _initializeFuture;
  bool _initialized = false;
  bool _closed = false;
  bool _closingRequested = false;

  Future<void> initialize() {
    if (_closed || _closingRequested) {
      return Future<void>.error(PocketPlatformData._closedError);
    }
    if (_initialized) return Future<void>.value();
    final pending = _initializeFuture;
    if (pending != null) return pending;

    final future = _enqueue<void>(() async {
      _ensureNotClosed();
      try {
        await _loadFromDisk();
        _ensureNotClosed();
        _initialized = true;
      } on PocketCapabilityException {
        rethrow;
      } on Object catch (error) {
        throw PocketCapabilityException(
          'storage_unavailable',
          'Unable to initialize platform storage: $error',
        );
      }
    });
    _initializeFuture = future;
    future.then<void>(
      (_) {
        if (identical(_initializeFuture, future)) _initializeFuture = null;
      },
      onError: (Object _, StackTrace __) {
        if (identical(_initializeFuture, future)) _initializeFuture = null;
      },
    );
    return future;
  }

  Future<void> close() {
    if (_closed) return Future<void>.value();
    if (_closingRequested) return _operationTail;
    _closingRequested = true;
    return _enqueue<void>(() async {
      _closed = true;
      _initialized = false;
    });
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = Completer<T>();

    Future<void> run() async {
      try {
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    }

    _operationTail = _operationTail.then<void>(
      (_) => run(),
      onError: (Object _, StackTrace __) => run(),
    );
    return result.future;
  }

  Future<void> _loadFromDisk() async {
    final type = await FileSystemEntity.type(
      _directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      await _directory.create(recursive: true);
    } else if (type != FileSystemEntityType.directory) {
      throw const PocketCapabilityException(
        'storage_symlink',
        'Storage root must be a real directory',
      );
    }
    final finalType = await FileSystemEntity.type(
      _directory.path,
      followLinks: false,
    );
    if (finalType != FileSystemEntityType.directory) {
      throw const PocketCapabilityException(
        'storage_symlink',
        'Storage root must be a real directory',
      );
    }

    final file = _storeFile;
    final fileType = await FileSystemEntity.type(file.path, followLinks: false);
    if (fileType == FileSystemEntityType.link) {
      throw const PocketCapabilityException(
        'storage_symlink',
        'Platform data file must not be a symbolic link',
      );
    }
    if (fileType == FileSystemEntityType.notFound) {
      _privateValues.clear();
      _sharedValues.clear();
      await _persist();
      return;
    }
    if (fileType != FileSystemEntityType.file) {
      throw const PocketCapabilityException(
        'storage_unavailable',
        'Platform data file is not a regular file',
      );
    }

    final String content;
    try {
      content = await file.readAsString();
    } on Object catch (error) {
      throw PocketCapabilityException(
        'storage_unavailable',
        'Unable to read platform data: $error',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } on Object catch (error) {
      throw PocketCapabilityException(
        'storage_corrupt',
        'Platform data is not valid JSON: $error',
      );
    }
    if (decoded is! Map) {
      throw const PocketCapabilityException(
        'storage_corrupt',
        'Platform data root must be a JSON object',
      );
    }
    final version = decoded['version'];
    if (version != PocketPlatformData._formatVersion) {
      throw PocketCapabilityException(
        'storage_corrupt',
        'Unsupported platform data version: $version',
      );
    }
    final private = decoded['private'];
    final shared = decoded['shared'];
    if (private is! Map || shared is! Map) {
      throw const PocketCapabilityException(
        'storage_corrupt',
        'Platform data must contain private and shared objects',
      );
    }

    final restoredPrivate = _decodeScopeMap(private, isNamespace: false);
    final restoredShared = _decodeScopeMap(shared, isNamespace: true);
    _privateValues
      ..clear()
      ..addAll(restoredPrivate);
    _sharedValues
      ..clear()
      ..addAll(restoredShared);
  }

  Future<void> _persist() async {
    await _persistSnapshot(_privateValues, _sharedValues);
  }

  Future<void> _persistSnapshot(
    Map<String, Map<String, Object?>> privateValues,
    Map<String, Map<String, Object?>> sharedValues,
  ) async {
    final encoded = jsonEncode(<String, Object?>{
      'version': PocketPlatformData._formatVersion,
      'private': privateValues,
      'shared': sharedValues,
    });
    final file = _storeFile;
    final temporary = File('${file.path}${PocketPlatformData._temporarySuffix}');
    final tempType = await FileSystemEntity.type(
      temporary.path,
      followLinks: false,
    );
    if (tempType == FileSystemEntityType.link) {
      throw const PocketCapabilityException(
        'storage_symlink',
        'Platform data temporary file must not be a symbolic link',
      );
    }
    if (tempType != FileSystemEntityType.notFound) {
      try {
        await temporary.delete();
      } on Object catch (error) {
        throw PocketCapabilityException(
          'storage_unavailable',
          'Unable to replace platform data temporary file: $error',
        );
      }
    }
    try {
      await temporary.writeAsString(encoded, flush: true);
      await temporary.rename(file.path);
    } on Object catch (error) {
      throw PocketCapabilityException(
        'storage_unavailable',
        'Unable to persist platform data: $error',
      );
    }
  }

  Object? _snapshotJson(Object? value, [Set<Object>? ancestors]) {
    if (value == null || value is bool || value is String) return value;
    if (value is num) {
      if (!value.isFinite) {
        throw const PocketCapabilityException(
          'invalid_value',
          'JSON numbers must be finite',
        );
      }
      return value;
    }
    final active = ancestors ?? Set<Object>.identity();
    if (value is List) {
      if (!active.add(value)) {
        throw const PocketCapabilityException(
          'invalid_value',
          'Cyclic JSON values are not supported',
        );
      }
      try {
        return <Object?>[for (final item in value) _snapshotJson(item, active)];
      } finally {
        active.remove(value);
      }
    }
    if (value is Map) {
      if (!active.add(value)) {
        throw const PocketCapabilityException(
          'invalid_value',
          'Cyclic JSON values are not supported',
        );
      }
      try {
        final result = <String, Object?>{};
        for (final entry in value.entries) {
          if (entry.key is! String) {
            throw const PocketCapabilityException(
              'invalid_value',
              'JSON object keys must be strings',
            );
          }
          result[entry.key as String] = _snapshotJson(entry.value, active);
        }
        return result;
      } finally {
        active.remove(value);
      }
    }
    throw PocketCapabilityException(
      'invalid_value',
      'Value of type ${value.runtimeType} is not JSON-compatible',
    );
  }

  int _jsonBytes(Object? value) {
    try {
      return utf8.encode(jsonEncode(value)).length;
    } on PocketCapabilityException {
      rethrow;
    } on Object catch (error) {
      throw PocketCapabilityException(
        'invalid_value',
        'Value cannot be encoded as JSON: $error',
      );
    }
  }

  int _bucketBytes(Map<String, Object?> bucket) {
    var total = 0;
    for (final entry in bucket.entries) {
      total += _jsonBytes(<String, Object?>{entry.key: entry.value});
    }
    return total;
  }

  Map<String, Map<String, Object?>> _decodeScopeMap(
    Map<dynamic, dynamic> scopes, {
    required bool isNamespace,
  }) {
    final result = <String, Map<String, Object?>>{};
    for (final entry in scopes.entries) {
      if (entry.key is! String) {
        throw const PocketCapabilityException(
          'storage_corrupt',
          'Platform data scope IDs must be strings',
        );
      }
      final scope = entry.key as String;
      try {
        if (isNamespace) {
          PocketPlatformData._validateNamespace(scope);
        } else {
          PocketPlatformData._validateAppId(scope);
        }
      } on PocketCapabilityException catch (error) {
        throw PocketCapabilityException(
          'storage_corrupt',
          'Invalid platform data scope "$scope": ${error.message}',
        );
      }
      if (entry.value is! Map) {
        throw PocketCapabilityException(
          'storage_corrupt',
          'Storage scope "$scope" must be a JSON object',
        );
      }
      final values = <String, Object?>{};
      for (final valueEntry in (entry.value as Map).entries) {
        if (valueEntry.key is! String) {
          throw const PocketCapabilityException(
            'storage_corrupt',
            'Storage keys must be strings',
          );
        }
        final key = valueEntry.key as String;
        try {
          PocketPlatformData._validateKey(key);
          final snapshot = _snapshotJson(valueEntry.value);
          if (_jsonBytes(snapshot) > maxValueBytes) {
            throw const PocketCapabilityException(
              'storage_corrupt',
              'Stored value exceeds the configured value limit',
            );
          }
          values[key] = snapshot;
        } on PocketCapabilityException catch (error) {
          if (error.code == 'storage_corrupt') rethrow;
          throw PocketCapabilityException(
            'storage_corrupt',
            'Invalid value for storage key "$key": ${error.message}',
          );
        }
      }
      if (_bucketBytes(values) > maxAppBytes) {
        throw PocketCapabilityException(
          'storage_corrupt',
          'Storage scope "$scope" exceeds the configured quota',
        );
      }
      result[scope] = values;
    }
    return result;
  }

  void _ensureNotClosed() {
    if (_closed) throw PocketPlatformData._closedError;
  }

  File get _storeFile => File(
    '${_directory.path}${Platform.pathSeparator}${PocketPlatformData._storeFileName}',
  );
}

final class _AppRegistration {
  const _AppRegistration(this.sharedNamespaces, {this.quotaBytes});

  final Set<String> sharedNamespaces;
  final int? quotaBytes;
}

Object? _cloneJson(Object? value, [Set<Object>? ancestors]) {
  if (value == null || value is bool || value is num || value is String) {
    return value;
  }
  final active = ancestors ?? Set<Object>.identity();
  if (value is List) {
    if (!active.add(value)) throw StateError('Cyclic JSON value');
    try {
      return <Object?>[for (final item in value) _cloneJson(item, active)];
    } finally {
      active.remove(value);
    }
  }
  if (value is Map) {
    if (!active.add(value)) throw StateError('Cyclic JSON value');
    try {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        if (entry.key is! String) throw StateError('Non-string JSON key');
        result[entry.key as String] = _cloneJson(entry.value, active);
      }
      return result;
    } finally {
      active.remove(value);
    }
  }
  throw StateError('Non-JSON value in Pocket platform data');
}
