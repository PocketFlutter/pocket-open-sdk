import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pocket_bridge/pocket_bridge.dart'
    show PocketCapabilityException;

export 'package:pocket_bridge/pocket_bridge.dart'
    show PocketCapabilityException;

part 'pocket_platform_data/platform_data_engine.dart';

/// Persistent, app-scoped JSON storage for the thin System host.
///
/// App routing, mailboxes and their policy live exclusively in the JS SystemUI.
///
/// Storage is kept in one host-owned JSON file below [directory]. Keeping a
/// single file is deliberate: app IDs, keys, and namespaces never become
/// filesystem path components, which removes an entire path traversal and
/// child-symlink class of bugs. Writes use a same-directory temporary file and
/// an atomic rename.
final class PocketPlatformData {
  PocketPlatformData({
    required Directory directory,
    this.maxValueBytes = 65536,
    this.maxAppBytes = 1048576,
  }) : _engine = _PlatformDataEngine(
         directory: directory.absolute,
         maxValueBytes: maxValueBytes,
         maxAppBytes: maxAppBytes,
       ),
       _slot = null {
    _validateQuotaLimits(maxValueBytes, maxAppBytes);
  }

  PocketPlatformData._({
    required _PlatformDataEngine engine,
    required _SharedPlatformDataSlot slot,
  }) : _engine = engine,
       _slot = slot,
       maxValueBytes = engine.maxValueBytes,
       maxAppBytes = engine.maxAppBytes;

  static const int _formatVersion = 1;
  static const String _storeFileName = 'pocket_platform_data.json';
  static const String _temporarySuffix = '.tmp';
  static const int _maxIdentifierBytes = 256;
  static const int maxBatchOperations = 256;

  static final Map<String, _SharedPlatformDataSlot> _sharedSlots =
      <String, _SharedPlatformDataSlot>{};

  /// Opens a process-wide shared platform data lease for [directory].
  ///
  /// Concurrent leases on the same normalized directory share the in-memory
  /// values and serialized disk queue while isolating per-lease app ACL
  /// registrations.
  static Future<PocketPlatformData> openShared({
    required Directory directory,
    int maxValueBytes = 65536,
    int maxAppBytes = 1048576,
  }) async {
    _validateQuotaLimits(maxValueBytes, maxAppBytes);
    final normalizedPath = _normalizeDirectoryPath(directory);

    while (true) {
      final existing = _sharedSlots[normalizedPath];
      if (existing != null && existing.closingFuture != null) {
        await existing.closingFuture;
        continue;
      }
      if (existing != null && existing.leaseCount > 0) {
        if (existing.engine.maxValueBytes != maxValueBytes ||
            existing.engine.maxAppBytes != maxAppBytes) {
          throw const PocketCapabilityException(
            'registration_conflict',
            'Shared platform data is already open with different quota limits',
          );
        }
        existing.leaseCount += 1;
        final lease = PocketPlatformData._(
          engine: existing.engine,
          slot: existing,
        );
        try {
          await existing.engine.initialize();
        } catch (_) {
          await lease.close();
          rethrow;
        }
        return lease;
      }

      final engine = _PlatformDataEngine(
        directory: Directory(normalizedPath),
        maxValueBytes: maxValueBytes,
        maxAppBytes: maxAppBytes,
      );
      final slot = _SharedPlatformDataSlot(
        key: normalizedPath,
        engine: engine,
        leaseCount: 1,
      );
      _sharedSlots[normalizedPath] = slot;
      final lease = PocketPlatformData._(engine: engine, slot: slot);
      try {
        await slot.engine.initialize();
      } catch (_) {
        await lease.close();
        rethrow;
      }
      return lease;
    }
  }

  static void _validateQuotaLimits(int maxValueBytes, int maxAppBytes) {
    if (maxValueBytes < 0) {
      throw ArgumentError.value(
        maxValueBytes,
        'maxValueBytes',
        'must be non-negative',
      );
    }
    if (maxAppBytes < 0) {
      throw ArgumentError.value(
        maxAppBytes,
        'maxAppBytes',
        'must be non-negative',
      );
    }
  }

  static String _normalizeDirectoryPath(Directory directory) {
    var path = Directory(
      directory.absolute.uri.normalizePath().toFilePath(
        windows: Platform.isWindows,
      ),
    ).path;
    final sep = Platform.pathSeparator;
    while (path.length > 1 && path.endsWith(sep) && !_isFilesystemRoot(path)) {
      path = path.substring(0, path.length - sep.length);
    }
    return path;
  }

  static bool _isFilesystemRoot(String path) {
    if (path == '/') return true;
    if (Platform.isWindows) {
      if (RegExp(r'^[A-Za-z]:[\\/]$').hasMatch(path)) return true;
      if (path == r'\\') return true;
    }
    return false;
  }

  final _PlatformDataEngine _engine;
  final _SharedPlatformDataSlot? _slot;
  final int maxValueBytes;
  final int maxAppBytes;

  final Map<String, _AppRegistration> _registrations =
      <String, _AppRegistration>{};
  bool _leaseClosed = false;
  bool _leaseClosing = false;
  Future<void>? _closeFuture;

  /// Opens the host-owned store. Multiple concurrent calls share one future.
  Future<void> initialize() {
    if (_isClosedOrClosing) return Future<void>.error(_closedError);
    return _engine.initialize();
  }

  /// Registers a host-owned app and its explicit shared-area IO grants.
  ///
  /// Re-registering with the same ACLs is idempotent. Changing ACLs for an
  /// existing app is rejected so an old app instance cannot silently gain
  /// access when a caller accidentally reuses its ID.
  void registerApp(
    String appId, {
    Set<String> sharedNamespaces = const <String>{},
    int? quotaBytes,
  }) {
    _ensureReadySync();
    _validateAppId(appId);
    if (quotaBytes != null && quotaBytes < 0) {
      throw ArgumentError.value(
        quotaBytes,
        'quotaBytes',
        'must be non-negative',
      );
    }
    final shared = _validatedSet(sharedNamespaces, 'namespace');
    final existing = _registrations[appId];
    if (existing != null) {
      if (!existing.sharedNamespaces.containsAll(shared) ||
          !shared.containsAll(existing.sharedNamespaces)) {
        throw const PocketCapabilityException(
          'registration_conflict',
          'App is already registered with different permissions',
        );
      }
      if (quotaBytes != null && existing.quotaBytes != quotaBytes) {
        _registrations[appId] = _AppRegistration(
          shared,
          quotaBytes: quotaBytes,
        );
      }
      return;
    }
    _registrations[appId] = _AppRegistration(shared, quotaBytes: quotaBytes);
    _engine._privateValues.putIfAbsent(appId, () => <String, Object?>{});
  }

  int _quotaLimitFor(String appId, String? namespace) {
    if (namespace != null) return maxAppBytes;
    return _registrations[appId]?.quotaBytes ?? maxAppBytes;
  }

  /// Reads a cloned JSON value. Missing keys and stored null both return null.
  Future<Object?> read(String appId, String key, {String? namespace}) {
    if (_isClosedOrClosing) {
      return Future<Object?>.error(_closedError);
    }
    return _engine._enqueue<Object?>(() async {
      _ensureReady();
      final bucket = _bucketFor(appId, key, namespace);
      return _cloneJson(bucket[key]);
    });
  }

  /// Writes a JSON value after validating snapshots and both value/scope quota.
  Future<void> write(
    String appId,
    String key,
    Object? value, {
    String? namespace,
  }) {
    if (_isClosedOrClosing) return Future<void>.error(_closedError);
    return _engine._enqueue<void>(() async {
      _ensureReady();
      final bucket = _bucketFor(appId, key, namespace);
      final snapshot = _engine._snapshotJson(value);
      final valueBytes = _engine._jsonBytes(snapshot);
      if (valueBytes > maxValueBytes) {
        throw PocketCapabilityException(
          'value_too_large',
          'Value for "$key" is $valueBytes bytes; limit is $maxValueBytes',
        );
      }

      final hadValue = bucket.containsKey(key);
      final oldValue = bucket[key];
      bucket[key] = snapshot;
      final newUsage = _engine._bucketBytes(bucket);
      if (newUsage > _quotaLimitFor(appId, namespace)) {
        if (hadValue) {
          bucket[key] = oldValue;
        } else {
          bucket.remove(key);
        }
        throw PocketCapabilityException(
          'quota_exceeded',
          'Storage quota exceeded for ${_scopeDescription(appId, namespace)}',
        );
      }
      try {
        await _engine._persist();
      } catch (error, stack) {
        if (hadValue) {
          bucket[key] = oldValue;
        } else {
          bucket.remove(key);
        }
        Error.throwWithStackTrace(error, stack);
      }
    });
  }

  /// Removes a value. Removing an absent key is an idempotent no-op.
  Future<void> remove(String appId, String key, {String? namespace}) {
    if (_isClosedOrClosing) return Future<void>.error(_closedError);
    return _engine._enqueue<void>(() async {
      _ensureReady();
      final bucket = _bucketFor(appId, key, namespace);
      if (!bucket.containsKey(key)) return;
      final oldValue = bucket.remove(key);
      try {
        await _engine._persist();
      } catch (error, stack) {
        bucket[key] = oldValue;
        Error.throwWithStackTrace(error, stack);
      }
    });
  }

  /// Applies a unique-key set/remove batch to one private app bucket or one
  /// explicitly granted shared namespace. The entire final bucket is checked
  /// and persisted once before its in-memory bucket is replaced.
  Future<void> batch(
    String appId,
    List<Object?> operations, {
    String? namespace,
  }) {
    if (_isClosedOrClosing) return Future<void>.error(_closedError);
    return _engine._enqueue<void>(() async {
      _ensureReady();
      _validateAppId(appId);
      final registration = _requireRegistered(appId);
      final Map<String, Object?>? existingBucket;
      if (namespace == null) {
        existingBucket = _engine._privateValues[appId];
      } else {
        _validateNamespace(namespace);
        if (!registration.sharedNamespaces.contains(namespace)) {
          throw const PocketCapabilityException(
            'shared_namespace_denied',
            'App is not allowed to access this shared namespace',
          );
        }
        existingBucket = _engine._sharedValues[namespace];
      }

      if (operations.length > maxBatchOperations) {
        throw PocketCapabilityException(
          'too_many_storage_operations',
          'Storage batches are limited to $maxBatchOperations operations',
        );
      }
      if (operations.isEmpty) return;

      final staged = Map<String, Object?>.from(existingBucket ?? const {});
      final seenKeys = <String>{};
      var changed = false;
      for (var index = 0; index < operations.length; index++) {
        final raw = operations[index];
        if (raw is! Map) {
          throw PocketCapabilityException(
            'invalid_storage_operation',
            'Storage batch operation $index must be an object',
          );
        }
        for (final key in raw.keys) {
          if (key is! String) {
            throw PocketCapabilityException(
              'invalid_storage_operation',
              'Storage batch operation $index contains a non-string field',
            );
          }
        }
        final type = raw['type'];
        final key = raw['key'];
        if ((type != 'set' && type != 'remove') || key is! String) {
          throw PocketCapabilityException(
            'invalid_storage_operation',
            'Storage batch operation $index requires a set/remove type and string key',
          );
        }
        final expectedKeys = type == 'set'
            ? const <String>{'type', 'key', 'value'}
            : const <String>{'type', 'key'};
        if (raw.length != expectedKeys.length ||
            raw.keys.any((field) => !expectedKeys.contains(field)) ||
            type == 'set' && !raw.containsKey('value')) {
          throw PocketCapabilityException(
            'invalid_storage_operation',
            'Storage batch operation $index has an invalid shape',
          );
        }
        _validateKey(key);
        if (!seenKeys.add(key)) {
          throw PocketCapabilityException(
            'duplicate_storage_key',
            'Storage batch contains duplicate key "$key"',
          );
        }

        if (type == 'set') {
          final snapshot = _engine._snapshotJson(raw['value']);
          final valueBytes = _engine._jsonBytes(snapshot);
          if (valueBytes > maxValueBytes) {
            throw PocketCapabilityException(
              'value_too_large',
              'Value for "$key" is $valueBytes bytes; limit is $maxValueBytes',
            );
          }
          staged[key] = snapshot;
          changed = true;
        } else if (staged.containsKey(key)) {
          staged.remove(key);
          changed = true;
        }
      }
      if (!changed) return;

      final newUsage = _engine._bucketBytes(staged);
      if (newUsage > _quotaLimitFor(appId, namespace)) {
        throw PocketCapabilityException(
          'quota_exceeded',
          'Storage quota exceeded for ${_scopeDescription(appId, namespace)}',
        );
      }

      final nextPrivate = Map<String, Map<String, Object?>>.of(
        _engine._privateValues,
      );
      final nextShared = Map<String, Map<String, Object?>>.of(
        _engine._sharedValues,
      );
      if (namespace == null) {
        nextPrivate[appId] = staged;
      } else {
        nextShared[namespace] = staged;
      }
      await _engine._persistSnapshot(nextPrivate, nextShared);
      if (namespace == null) {
        _engine._privateValues[appId] = staged;
      } else {
        _engine._sharedValues[namespace] = staged;
      }
    });
  }

  /// Lists keys visible to [appId] in sorted order.
  Future<List<String>> keys(String appId, {String? namespace}) {
    if (_isClosedOrClosing) {
      return Future<List<String>>.error(_closedError);
    }
    return _engine._enqueue<List<String>>(() async {
      _ensureReady();
      final bucket = _bucketFor(appId, '', namespace, validateKey: false);
      return List<String>.from(bucket.keys)..sort();
    });
  }

  /// Closes after queued IO completes. Values remain on disk.
  Future<void> close() {
    if (_leaseClosed) return Future<void>.value();
    final existingClose = _closeFuture;
    if (existingClose != null) return existingClose;

    _leaseClosing = true;
    final slot = _slot;
    if (slot == null) {
      final future = _engine.close().then<void>((_) {
        _leaseClosed = true;
      });
      _closeFuture = future;
      return future;
    }

    slot.leaseCount -= 1;
    if (slot.leaseCount == 0) {
      final closing = _engine.close().whenComplete(() {
        if (identical(_sharedSlots[slot.key], slot)) {
          _sharedSlots.remove(slot.key);
        }
      });
      slot.closingFuture = closing;
      final future = closing.then<void>((_) {
        _leaseClosed = true;
      });
      _closeFuture = future;
      return future;
    }

    final future = _engine._enqueue<void>(() async {
      _leaseClosed = true;
    });
    _closeFuture = future;
    return future;
  }

  Map<String, Object?> _bucketFor(
    String appId,
    String key,
    String? namespace, {
    bool validateKey = true,
  }) {
    _validateAppId(appId);
    if (validateKey) _validateKey(key);
    final registration = _requireRegistered(appId);
    if (namespace == null) {
      return _engine._privateValues.putIfAbsent(
        appId,
        () => <String, Object?>{},
      );
    }
    _validateNamespace(namespace);
    if (!registration.sharedNamespaces.contains(namespace)) {
      throw const PocketCapabilityException(
        'shared_namespace_denied',
        'App is not allowed to access this shared namespace',
      );
    }
    return _engine._sharedValues.putIfAbsent(
      namespace,
      () => <String, Object?>{},
    );
  }

  _AppRegistration _requireRegistered(String appId) {
    final registration = _registrations[appId];
    if (registration == null) {
      throw const PocketCapabilityException(
        'app_not_registered',
        'App is not registered',
      );
    }
    return registration;
  }

  Set<String> _validatedSet(Set<String> values, String kind) {
    final result = <String>{};
    for (final value in values) {
      if (kind == 'namespace') {
        _validateNamespace(value);
      } else {
        _validateAppId(value);
      }
      result.add(value);
    }
    return Set<String>.unmodifiable(result);
  }

  bool get _isClosedOrClosing =>
      _leaseClosed ||
      _leaseClosing ||
      _engine._closed ||
      _engine._closingRequested;

  void _ensureReady() {
    if (_leaseClosed || _engine._closed) throw _closedError;
    if (!_engine._initialized) {
      throw const PocketCapabilityException(
        'not_initialized',
        'Platform data has not been initialized',
      );
    }
  }

  void _ensureReadySync() {
    if (_isClosedOrClosing) throw _closedError;
    _ensureReady();
  }

  static const PocketCapabilityException _closedError =
      PocketCapabilityException('closed', 'Platform data is closed');

  static void _validateAppId(String value) {
    if (!_appIdPattern.hasMatch(value) ||
        utf8.encode(value).length > _maxIdentifierBytes) {
      throw PocketCapabilityException(
        'invalid_app_id',
        'Invalid Pocket app ID: $value',
      );
    }
  }

  static void _validateNamespace(String value) {
    if (!_appIdPattern.hasMatch(value) ||
        utf8.encode(value).length > _maxIdentifierBytes) {
      throw PocketCapabilityException(
        'invalid_namespace',
        'Invalid namespace: $value',
      );
    }
  }

  static void _validateKey(String value) {
    if (value.isEmpty ||
        value == '.' ||
        value == '..' ||
        value.contains('/') ||
        value.contains('\\') ||
        value.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f) ||
        utf8.encode(value).length > _maxIdentifierBytes) {
      throw PocketCapabilityException(
        'invalid_key',
        'Invalid storage key: $value',
      );
    }
  }

  String _scopeDescription(String appId, String? namespace) =>
      namespace == null ? 'app $appId' : 'shared namespace $namespace';

  static final RegExp _appIdPattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
  );
}
