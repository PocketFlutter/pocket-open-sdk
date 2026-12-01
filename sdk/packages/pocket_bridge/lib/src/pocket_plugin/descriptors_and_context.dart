part of '../pocket_plugin.dart';

final class PocketPluginCapability {
  const PocketPluginCapability({
    required this.name,
    required this.kind,
    this.description = '',
    this.permissions,
    this.optionalPermissions = const <String>{},
    this.schema,
  });

  final String name;
  final PocketCapabilityKind kind;
  final String description;
  final Set<String>? permissions;
  final Set<String> optionalPermissions;
  final PocketPluginCapabilitySchema? schema;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'name': name,
    'kind': kind.name,
    if (description.isNotEmpty) 'description': description,
    if (permissions != null && permissions!.isNotEmpty)
      'permissions': permissions!.toList()..sort(),
    if (optionalPermissions.isNotEmpty)
      'optionalPermissions': optionalPermissions.toList()..sort(),
    if (schema != null && !schema!.isEmpty) 'schema': schema!.toJson(),
  };
}

typedef PocketPluginMethod = PocketPluginCapability;

final class PocketPluginLimits {
  const PocketPluginLimits({
    this.memoryMb,
    this.maxConcurrentRequests,
    this.maxActiveStreams,
    this.maxResponseBytes,
    this.maxStreamEvents,
    this.maxStreamEventBytes,
  });

  final int? memoryMb;
  final int? maxConcurrentRequests;
  final int? maxActiveStreams;
  final int? maxResponseBytes;
  final int? maxStreamEvents;
  final int? maxStreamEventBytes;

  bool get isEmpty =>
      memoryMb == null &&
      maxConcurrentRequests == null &&
      maxActiveStreams == null &&
      maxResponseBytes == null &&
      maxStreamEvents == null &&
      maxStreamEventBytes == null;

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (memoryMb != null) 'memoryMb': memoryMb,
    if (maxConcurrentRequests != null)
      'maxConcurrentRequests': maxConcurrentRequests,
    if (maxActiveStreams != null) 'maxActiveStreams': maxActiveStreams,
    if (maxResponseBytes != null) 'maxResponseBytes': maxResponseBytes,
    if (maxStreamEvents != null) 'maxStreamEvents': maxStreamEvents,
    if (maxStreamEventBytes != null) 'maxStreamEventBytes': maxStreamEventBytes,
  };
}

final class PocketPluginDescriptor {
  const PocketPluginDescriptor({
    required this.id,
    required this.version,
    required this.capabilities,
    this.protocolVersion = currentProtocolVersion,
    this.kind = 'capability',
    this.permissions = const <String>{},
    this.optionalPermissions = const <String>{},
    this.limits = const PocketPluginLimits(),
    this.description = '',
    this.types = const <String, PocketPluginSchema>{},
  });

  static const int currentProtocolVersion = 1;

  final int protocolVersion;
  final String id;
  final String version;
  final String kind;
  final Set<String> permissions;
  final Set<String> optionalPermissions;
  final PocketPluginLimits limits;
  final Map<String, PocketPluginCapability> capabilities;
  final String description;
  final Map<String, PocketPluginSchema> types;

  Map<String, dynamic> toJson() {
    validateSchemas();
    return <String, dynamic>{
      'protocolVersion': protocolVersion,
      'id': id,
      'version': version,
      'kind': kind,
      if (permissions.isNotEmpty) 'permissions': permissions.toList()..sort(),
      if (optionalPermissions.isNotEmpty)
        'optionalPermissions': optionalPermissions.toList()..sort(),
      if (!limits.isEmpty) 'limits': limits.toJson(),
      if (description.isNotEmpty) 'description': description,
      if (types.isNotEmpty)
        'types': <String, dynamic>{
          for (final name in types.keys.toList()..sort())
            name: types[name]!._toJsonUnchecked(),
        },
      'capabilities': capabilities.values
          .map((item) => item.toJson())
          .toList(growable: false),
    };
  }

  /// Validates schema metadata without changing permission or lifecycle
  /// semantics.  Called at serialization and plugin admission boundaries.
  void validateSchemas() {
    if (types.length > 128) {
      throw ArgumentError('plugin schema type count exceeds 128');
    }
    for (final entry in types.entries) {
      if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,63}$').hasMatch(entry.key)) {
        throw ArgumentError.value(
          entry.key,
          'plugin.types',
          'invalid type name',
        );
      }
      entry.value.validate();
    }
    final references = <String>{};
    for (final entry in types.entries) {
      _collectSchemaReferences(entry.value, references);
    }
    for (final capability in capabilities.values) {
      final schema = capability.schema;
      if (schema == null) continue;
      for (final node in <PocketPluginSchema?>[
        schema.parameters,
        schema.result,
        schema.streamItem,
      ]) {
        if (node != null) _collectSchemaReferences(node, references);
      }
    }
    final missing = references.difference(types.keys.toSet());
    if (missing.isNotEmpty) {
      throw ArgumentError(
        'plugin schema references are not declared: ${missing.toList()..sort()}',
      );
    }
    final encoded = utf8.encode(
      jsonEncode(<String, dynamic>{
        'types': <String, dynamic>{
          for (final name in types.keys.toList()..sort())
            name: types[name]!._toJsonUnchecked(),
        },
        'capabilities': capabilities.values
            .map((item) => item.toJson())
            .toList(growable: false),
      }),
    );
    if (encoded.length > 64 * 1024) {
      throw ArgumentError('plugin schema metadata exceeds 64KiB');
    }
  }
}

final class PocketPluginBudget {
  const PocketPluginBudget({
    this.maxConcurrentRequests = 8,
    this.maxActiveStreams = 8,
    this.maxResponseBytes = 256 * 1024,
    this.maxStreamEvents = 10000,
    this.maxStreamEventBytes = 256 * 1024,
  });

  final int maxConcurrentRequests;
  final int maxActiveStreams;
  final int maxResponseBytes;
  final int maxStreamEvents;
  final int maxStreamEventBytes;

  void validate() {
    if (maxConcurrentRequests <= 0 ||
        maxActiveStreams <= 0 ||
        maxResponseBytes <= 0 ||
        maxStreamEvents <= 0 ||
        maxStreamEventBytes <= 0) {
      throw ArgumentError('plugin budget values must be positive');
    }
  }
}

final class PocketPluginContext {
  PocketPluginContext({
    required this.plugin,
    required this.appId,
    required this.sessionId,
    required this.registry,
    this.budget = const PocketPluginBudget(),
    Set<String> Function()? grantedPermissionsLookup,
  }) : _registered = <String>{},
       _grantedPermissionsLookup = grantedPermissionsLookup {
    budget.validate();
  }

  final PocketPluginDescriptor plugin;
  final String appId;
  final String sessionId;
  final PocketHostRegistry registry;
  final PocketPluginBudget budget;
  Set<String> Function()? _grantedPermissionsLookup;
  set grantedPermissionsLookup(Set<String> Function()? lookup) =>
      _grantedPermissionsLookup = lookup;
  Set<String> get grantedPermissions =>
      _grantedPermissionsLookup?.call() ?? const <String>{};

  final Set<String> _registered;
  final Set<PocketDuplexStream> _ports = <PocketDuplexStream>{};
  final Map<String, StreamSubscription<Object?>> _subscriptions =
      <String, StreamSubscription<Object?>>{};
  int _activeRequests = 0;
  int _activeStreams = 0;
  int _generation = 0;
  bool _revoked = true;
  bool _disposed = false;

  Set<String> get registeredCapabilities =>
      Set<String>.unmodifiable(_registered);
  bool get isRevoked => _revoked;

  void registerRequest(String name, PocketCapabilityRequest handler) {
    _ensureCapability(name, PocketCapabilityKind.request);
    _ensureOpen();
    registry.registerRequest(
      name,
      (params) => _guardRequest(name, handler, params),
    );
    _registered.add(name);
  }

  void registerStream(String name, PocketCapabilityStream handler) {
    _ensureCapability(name, PocketCapabilityKind.stream);
    _ensureOpen();
    registry.registerStream(
      name,
      (remote) => _guardStream(name, handler, remote),
    );
    _registered.add(name);
  }

  void restore() {
    _ensureOpen();
    _revoked = false;
    _generation++;
  }

  void revoke({bool suspendStreams = false}) {
    if (_disposed) return;
    _revoked = true;
    _generation++;
    for (final subscription in _subscriptions.values.toList(growable: false)) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
    for (final port in _ports.toList(growable: false)) {
      if (port.isClosed) continue;
      if (suspendStreams) {
        port.close('plugin suspended');
      } else {
        port.cancel('plugin revoked');
      }
    }
    _ports.clear();
    _activeStreams = 0;
  }

  void dispose() {
    if (_disposed) return;
    revoke();
    _disposed = true;
    for (final name in _registered.toList(growable: false)) {
      registry.unregister(name);
    }
    _registered.clear();
  }

  Future<Object?> _guardRequest(
    String capabilityName,
    PocketCapabilityRequest handler,
    Map<String, dynamic> params,
  ) async {
    if (_revoked) {
      throw const PocketCapabilityException(
        'plugin_revoked',
        'plugin is revoked',
      );
    }
    final method = plugin.capabilities[capabilityName];
    if (method != null) {
      final requiredPerms = method.permissions ?? plugin.permissions;
      final missing = requiredPerms.difference(grantedPermissions);
      if (missing.isNotEmpty) {
        throw PocketCapabilityException(
          'permission_denied',
          'missing permissions: ${missing.toList()..sort()}',
        );
      }
    }
    if (_activeRequests >= budget.maxConcurrentRequests) {
      throw const PocketCapabilityException(
        'plugin_request_quota',
        'request quota exceeded',
      );
    }
    _activeRequests++;
    final generation = _generation;
    try {
      final result = await handler(Map<String, dynamic>.unmodifiable(params));
      if (_revoked || generation != _generation) {
        throw const PocketCapabilityException(
          'plugin_revoked',
          'plugin is revoked',
        );
      }
      _checkPayloadBytes(result, budget.maxResponseBytes, 'plugin response');
      return result;
    } finally {
      _activeRequests--;
    }
  }

  Stream<Object?> _guardStream(
    String capabilityName,
    PocketCapabilityStream handler,
    PocketHostStreamContext remote,
  ) {
    late final StreamController<Object?> controller;
    StreamSubscription<Object?>? source;
    var admitted = false;
    var events = 0;
    var cleaned = false;
    void cleanup() {
      if (cleaned) return;
      cleaned = true;
      if (admitted) _activeStreams--;
      _ports.remove(remote.port);
      _subscriptions.remove(remote.streamId);
    }

    controller = StreamController<Object?>(sync: true);
    controller.onListen = () {
      if (_revoked || _activeStreams >= budget.maxActiveStreams) {
        controller.close();
        return;
      }
      final method = plugin.capabilities[capabilityName];
      if (method != null) {
        final requiredPerms = method.permissions ?? plugin.permissions;
        final missing = requiredPerms.difference(grantedPermissions);
        if (missing.isNotEmpty) {
          controller.addError(
            PocketCapabilityException(
              'permission_denied',
              'missing permissions: ${missing.toList()..sort()}',
            ),
          );
          controller.close();
          return;
        }
      }
      _activeStreams++;
      admitted = true;
      _ports.add(remote.port);
      final generation = _generation;
      try {
        source = handler(remote).listen(
          (value) {
            try {
              if (_revoked || generation != _generation)
                throw const PocketCapabilityException(
                  'plugin_revoked',
                  'plugin is revoked',
                );
              if (++events > budget.maxStreamEvents)
                throw const PocketCapabilityException(
                  'plugin_stream_quota',
                  'stream event quota exceeded',
                );
              _checkPayloadBytes(
                value,
                budget.maxStreamEventBytes,
                'plugin stream event',
              );
              if (!controller.isClosed) controller.add(value);
            } catch (error, stack) {
              if (!controller.isClosed) controller.addError(error, stack);
              cleanup();
              unawaited(source?.cancel() ?? Future<void>.value());
              if (!controller.isClosed) controller.close();
            }
          },
          onError: (Object error, StackTrace stack) {
            if (!controller.isClosed) controller.addError(error, stack);
          },
          onDone: () {
            cleanup();
            if (!controller.isClosed) controller.close();
          },
        );
        _subscriptions[remote.streamId] = source!;
      } catch (error, stack) {
        cleanup();
        controller.addError(error, stack);
        controller.close();
      }
    };
    controller.onCancel = () async {
      final pending = source;
      source = null;
      if (pending != null) await pending.cancel();
      cleanup();
    };
    return controller.stream;
  }

  void _ensureOpen() {
    if (_disposed) throw StateError('PocketPluginContext is disposed');
  }

  void _ensureCapability(String name, PocketCapabilityKind kind) {
    _ensureOpen();
    final declared = plugin.capabilities[name];
    if (declared == null || declared.kind != kind) {
      throw ArgumentError(
        'plugin ${plugin.id} did not declare $kind capability $name',
      );
    }
  }

  // Ordinary values retain their UTF-8 JSON quota. Typed byte buffers use
  // their binary payload size plus the bridge's tag/length header, rather
  // than expanding each byte into a JSON number. Count before transport
  // encoding, without copying buffers or allocating a whole JSON document.
  static void _checkPayloadBytes(Object? value, int limit, String field) {
    var used = 0;
    final ancestors = Set<Object>.identity();
    void add(int bytes) {
      used += bytes;
      if (used > limit) {
        throw PocketCapabilityException(
          'plugin_payload_quota',
          '$field exceeds byte limit',
        );
      }
    }

    void visit(Object? item) {
      if (item is Uint8List) {
        add(5 + item.lengthInBytes);
      } else if (item is List) {
        if (!ancestors.add(item)) throw const FormatException('Cyclic list');
        try {
          add(2 + (item.isEmpty ? 0 : item.length - 1));
          for (final child in item) {
            visit(child);
          }
        } finally {
          ancestors.remove(item);
        }
      } else if (item is Map) {
        if (!ancestors.add(item)) throw const FormatException('Cyclic map');
        try {
          add(2 + (item.isEmpty ? 0 : item.length - 1));
          for (final entry in item.entries) {
            if (entry.key is! String) {
              throw const FormatException('Object keys must be strings');
            }
            add(utf8.encode(jsonEncode(entry.key)).length + 1);
            visit(entry.value);
          }
        } finally {
          ancestors.remove(item);
        }
      } else {
        // Retain JsonEncoder's scalar/toJson validation and escaping.
        add(utf8.encode(jsonEncode(item)).length);
      }
    }

    try {
      visit(value);
    } on PocketCapabilityException {
      rethrow;
    } on Object {
      throw PocketCapabilityException(
        'plugin_payload_invalid',
        '$field is not JSON-safe',
      );
    }
  }
}
