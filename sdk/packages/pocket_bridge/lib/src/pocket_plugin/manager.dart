part of '../pocket_plugin.dart';

final class PocketPluginManager {
  PocketPluginManager({
    required this.host,
    required this.appId,
    required this.sessionId,
    this.budget = const PocketPluginBudget(),
    Set<String> allowedPermissions = const <String>{},
    PocketPermissionRequestHandler? onPermissionRequest,
    this.permissionReason = 'Guest requested a plugin capability',
    this.maxPluginMemoryMb = 64,
  }) : allowedPermissions = Set<String>.unmodifiable(allowedPermissions),
       permissionRequest = onPermissionRequest ?? ((_) => const <String>{}) {
    budget.validate();
    if (maxPluginMemoryMb <= 0)
      throw ArgumentError.value(maxPluginMemoryMb, 'maxPluginMemoryMb');
  }

  final PocketHost host;
  final String appId;
  final String sessionId;
  final PocketPluginBudget budget;
  final Set<String> allowedPermissions;
  final PocketPermissionRequestHandler permissionRequest;
  final String permissionReason;
  final int maxPluginMemoryMb;
  final Map<String, _PluginState> _plugins = <String, _PluginState>{};
  final Map<String, Set<String>> _grantedPermissions = <String, Set<String>>{};
  Set<String>? _guestRequestedPermissions;
  bool _disposed = false;

  Iterable<PocketPluginDescriptor> get descriptors =>
      _plugins.values.map((state) => state.plugin.descriptor);
  bool get isDisposed => _disposed;

  Map<String, dynamic> manifest() => <String, dynamic>{
    'protocolVersion': PocketPluginDescriptor.currentProtocolVersion,
    'appId': appId,
    'plugins': descriptors
        .map((descriptor) => descriptor.toJson())
        .toList(growable: false),
  };

  void register(PocketPlugin plugin) {
    _ensureOpen();
    _validateDescriptor(plugin.descriptor);
    if (_plugins.containsKey(plugin.descriptor.id))
      throw StateError('plugin already registered: ${plugin.descriptor.id}');
    final context = PocketPluginContext(
      plugin: plugin.descriptor,
      appId: appId,
      sessionId: sessionId,
      registry: host.registry,
      budget: _budgetFor(plugin.descriptor),
      grantedPermissionsLookup: () =>
          grantedPermissionsFor(plugin.descriptor.id),
    );
    final state = _PluginState(plugin, context);
    _plugins[plugin.descriptor.id] = state;
    try {
      plugin.register(context);
    } catch (_) {
      _plugins.remove(plugin.descriptor.id);
      context.dispose();
      rethrow;
    }
  }

  PocketCapabilityAvailability negotiate({
    required Iterable<String> required,
    Iterable<String> optional = const <String>[],
    Iterable<String>? requestedPermissions,
  }) {
    _ensureOpen();
    if (requestedPermissions != null) {
      final requested = _validatePermissions(requestedPermissions);
      final declared = _plugins.values.expand((state) {
        final desc = state.plugin.descriptor;
        final methodPerms = desc.capabilities.values.expand(
          (m) => (m.permissions ?? desc.permissions).followedBy(
            m.optionalPermissions,
          ),
        );
        return desc.permissions
            .followedBy(desc.optionalPermissions)
            .followedBy(methodPerms);
      }).toSet();
      final undeclared = requested.difference(declared);
      if (undeclared.isNotEmpty)
        throw PocketCapabilityException(
          'permission_not_declared',
          'undeclared permissions: ${undeclared.toList()..sort()}',
        );
      _guestRequestedPermissions = requested;
    } else {
      _guestRequestedPermissions = null;
    }
    return host.configureGuestCapabilities(
      required: required,
      optional: optional,
    );
  }

  Future<PocketCapabilityAvailability> activate(
    PocketCapabilityAvailability availability,
  ) async {
    _ensureOpen();
    final granted = availability.granted.toSet();
    // Negotiation is not activation. Revoke every inactive provider before
    // the first asynchronous permission decision can yield to guest requests.
    for (final state in _plugins.values.where((state) => !state.active)) {
      state.context.revoke();
      host.revokeCapabilities(state.plugin.descriptor.capabilities.keys);
    }
    try {
      for (final state in _plugins.values) {
        final descriptor = state.plugin.descriptor;
        final names = descriptor.capabilities.keys.toSet();
        final shouldActivate = names.isEmpty
            ? descriptor.permissions.isNotEmpty
            : names.any(granted.contains);
        if (!shouldActivate || state.active) continue;
        final requiredCapability = names.any(availability.required.contains);

        if (_guestRequestedPermissions != null) {
          for (final method in descriptor.capabilities.values) {
            if (!granted.contains(method.name)) continue;
            final methodPerms = method.permissions ?? descriptor.permissions;
            final notDeclared = methodPerms.difference(
              _guestRequestedPermissions!,
            );
            if (notDeclared.isNotEmpty) {
              if (availability.required.contains(method.name)) {
                host.revokeCapabilities(names);
                throw PocketCapabilityException(
                  'permission_not_declared',
                  'plugin ${descriptor.id} capability ${method.name} permissions were not declared',
                );
              } else {
                granted.remove(method.name);
                host.revokeCapabilities(<String>[method.name]);
              }
            }
          }
        }

        final grantedMethods = descriptor.capabilities.values
            .where((m) => granted.contains(m.name))
            .toList();

        if (descriptor.capabilities.isNotEmpty && grantedMethods.isEmpty) {
          if (descriptor.permissions.isEmpty) {
            host.revokeCapabilities(names);
            continue;
          }
        }

        final requestedPermissionsForPlugin = grantedMethods.isNotEmpty
            ? grantedMethods
                  .expand((m) => m.permissions ?? descriptor.permissions)
                  .toSet()
            : (descriptor.capabilities.isEmpty
                  ? descriptor.permissions.intersection(
                      _guestRequestedPermissions ?? descriptor.permissions,
                    )
                  : const <String>{});

        if (descriptor.capabilities.isEmpty &&
            _guestRequestedPermissions != null) {
          final notDeclared = descriptor.permissions.difference(
            _guestRequestedPermissions!,
          );
          if (notDeclared.isNotEmpty) {
            if (requiredCapability) {
              host.revokeCapabilities(names);
              throw PocketCapabilityException(
                'permission_not_declared',
                'plugin ${descriptor.id} permissions were not declared',
              );
            }
            continue;
          }
        }

        var approvedPermissions = const <String>{};
        final pending = requestedPermissionsForPlugin.difference(
          allowedPermissions,
        );
        if (pending.isNotEmpty) {
          final approved = (await permissionRequest(
            PocketPermissionRequest(
              appId: appId,
              pluginId: descriptor.id,
              requested: pending,
              reason: permissionReason,
            ),
          )).toSet();
          if (!pending.containsAll(approved)) {
            throw const PocketCapabilityException(
              'invalid_permission_decision',
              'permission callback widened authority',
            );
          }
          approvedPermissions = approved;
          final denied = pending.difference(approved);
          if (denied.isNotEmpty) {
            for (final method in grantedMethods.toList()) {
              final methodPerms = method.permissions ?? descriptor.permissions;
              if (methodPerms.intersection(denied).isNotEmpty) {
                if (availability.required.contains(method.name)) {
                  throw PocketCapabilityException(
                    'plugin_permission_denied',
                    'denied permissions: ${denied.toList()..sort()}',
                  );
                } else {
                  granted.remove(method.name);
                  host.revokeCapabilities(<String>[method.name]);
                }
              }
            }
            if (descriptor.capabilities.isEmpty && denied.isNotEmpty) {
              if (requiredCapability) {
                throw PocketCapabilityException(
                  'plugin_permission_denied',
                  'denied permissions: ${denied.toList()..sort()}',
                );
              } else {
                continue;
              }
            }
          }
        }

        if (descriptor.capabilities.isNotEmpty &&
            !names.any(granted.contains)) {
          host.revokeCapabilities(names);
          continue;
        }

        final effectiveAllowed = allowedPermissions.union(approvedPermissions);
        final effectiveGranted = _guestRequestedPermissions != null
            ? _guestRequestedPermissions!.intersection(effectiveAllowed)
            : effectiveAllowed;
        _grantedPermissions[descriptor.id] = Set<String>.unmodifiable(
          effectiveGranted,
        );

        try {
          await state.plugin.activate(state.context);
        } catch (_) {
          // A provider may have allocated resources before activate failed.
          try {
            await state.plugin.deactivate(state.context);
          } catch (_) {}
          rethrow;
        }
        state.active = true;
        state.context.restore();
        host.restoreCapabilities(names.where(granted.contains));
        host.revokeCapabilities(names.where((n) => !granted.contains(n)));
      }
      return PocketCapabilityAvailability(
        required: availability.required,
        optional: availability.optional,
        granted: Set<String>.unmodifiable(granted),
        missingRequired: Set<String>.unmodifiable(
          availability.required.difference(granted),
        ),
        unavailableOptional: Set<String>.unmodifiable(
          availability.optional.difference(granted),
        ),
      );
    } catch (_) {
      for (final state in _plugins.values) {
        state.context.revoke();
        host.revokeCapabilities(state.plugin.descriptor.capabilities.keys);
      }
      await deactivate();
      rethrow;
    }
  }

  Future<void> deactivate({bool foregroundOnly = false}) async {
    for (final state in _plugins.values.toList(growable: false).reversed) {
      if (!state.active) continue;
      if (foregroundOnly && state.plugin.backgroundSafe) continue;
      final suspendStreams =
          foregroundOnly && state.plugin.closeStreamsGracefullyOnSuspend;
      state.context.revoke(suspendStreams: suspendStreams);
      host.revokeCapabilities(
        state.plugin.descriptor.capabilities.keys,
        suspendStreams: suspendStreams,
      );
      if (foregroundOnly) {
        await state.plugin.suspend(state.context);
      } else {
        await state.plugin.deactivate(state.context);
      }
      state.active = false;
      _grantedPermissions.remove(state.plugin.descriptor.id);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final state in _plugins.values.toList(growable: false).reversed) {
      if (state.active) {
        state.context.revoke();
        host.revokeCapabilities(state.plugin.descriptor.capabilities.keys);
        await state.plugin.deactivate(state.context);
      }
      state.context.dispose();
      await state.plugin.dispose();
    }
    _plugins.clear();
    _grantedPermissions.clear();
  }

  void _ensureOpen() {
    if (_disposed) throw StateError('PocketPluginManager is disposed');
  }

  Set<String> grantedPermissionsFor(String pluginId) =>
      _grantedPermissions[pluginId] ??
      (_guestRequestedPermissions != null
          ? _guestRequestedPermissions!.intersection(allowedPermissions)
          : allowedPermissions);

  Future<Object?> invoke(
    String capabilityName, [
    Map<String, dynamic> params = const <String, dynamic>{},
  ]) async {
    _ensureOpen();
    for (final state in _plugins.values) {
      final method = state.plugin.descriptor.capabilities[capabilityName];
      if (method != null) {
        if (!state.active || !host.isAllowed(capabilityName)) {
          throw PocketCapabilityException(
            'capability_denied',
            'capability $capabilityName is not granted',
          );
        }
        final plugin = state.plugin;
        final effectiveGranted =
            _grantedPermissions[plugin.descriptor.id] ??
            (_guestRequestedPermissions != null
                ? _guestRequestedPermissions!.intersection(allowedPermissions)
                : allowedPermissions);
        final requiredPermissions =
            method.permissions ?? plugin.descriptor.permissions;
        final missingPermissions = requiredPermissions.difference(
          effectiveGranted,
        );
        if (missingPermissions.isNotEmpty) {
          throw PocketCapabilityException(
            'plugin_permission_denied',
            'missing permissions: ${missingPermissions.toList()..sort()}',
          );
        }
        final registration = host.registry.registrationFor(capabilityName);
        if (registration?.request == null) {
          throw const PocketCapabilityException(
            'capability_unavailable',
            'request provider is unavailable',
          );
        }
        return await registration!.request!(params);
      }
    }
    throw PocketCapabilityException(
      'capability_not_found',
      'capability $capabilityName not found',
    );
  }

  PocketPluginBudget _budgetFor(PocketPluginDescriptor descriptor) {
    final limits = descriptor.limits;
    int min(int base, int? value) => value == null
        ? base
        : (value > 0
              ? (base < value ? base : value)
              : (throw ArgumentError('plugin limit must be positive')));
    return PocketPluginBudget(
      maxConcurrentRequests: min(
        budget.maxConcurrentRequests,
        limits.maxConcurrentRequests,
      ),
      maxActiveStreams: min(budget.maxActiveStreams, limits.maxActiveStreams),
      maxResponseBytes: min(budget.maxResponseBytes, limits.maxResponseBytes),
      maxStreamEvents: min(budget.maxStreamEvents, limits.maxStreamEvents),
      maxStreamEventBytes: min(
        budget.maxStreamEventBytes,
        limits.maxStreamEventBytes,
      ),
    );
  }

  static Set<String> _validatePermissions(Iterable<String> values) {
    final result = <String>{};
    for (final value in values) {
      if (!PocketPermissionName.isValid(value))
        throw ArgumentError.value(value, 'permission');
      result.add(value);
    }
    return result;
  }

  static void _validateDescriptor(PocketPluginDescriptor descriptor) {
    if (descriptor.protocolVersion !=
            PocketPluginDescriptor.currentProtocolVersion ||
        !RegExp(r'^[a-z][a-z0-9._-]{1,63}$').hasMatch(descriptor.id) ||
        descriptor.version.trim().isEmpty) {
      throw ArgumentError('invalid plugin descriptor');
    }
    if (descriptor.limits.memoryMb != null &&
        (descriptor.limits.memoryMb! <= 0 ||
            descriptor.limits.memoryMb! > 512)) {
      throw ArgumentError('invalid plugin memory limit');
    }
    for (final permission in descriptor.permissions) {
      if (!PocketPermissionName.isValid(permission))
        throw ArgumentError.value(permission, 'plugin.permissions');
    }
    for (final permission in descriptor.optionalPermissions) {
      if (!PocketPermissionName.isValid(permission))
        throw ArgumentError.value(permission, 'plugin.optionalPermissions');
    }
    for (final capability in descriptor.capabilities.values) {
      if (!PocketCapabilityName.isValid(capability.name))
        throw ArgumentError.value(capability.name, 'plugin.capabilities');
      if (capability.permissions != null) {
        for (final permission in capability.permissions!) {
          if (!PocketPermissionName.isValid(permission)) {
            throw ArgumentError.value(permission, 'capability.permissions');
          }
        }
      }
      for (final permission in capability.optionalPermissions) {
        if (!PocketPermissionName.isValid(permission)) {
          throw ArgumentError.value(
            permission,
            'capability.optionalPermissions',
          );
        }
      }
    }
    descriptor.validateSchemas();
  }
}

typedef PocketPluginRegistry = PocketPluginManager;

final class PocketPluginSession {
  PocketPluginSession(this.manager);

  final PocketPluginManager manager;
  bool _disposed = false;
  bool get isDisposed => _disposed || manager.isDisposed;

  Future<PocketCapabilityAvailability> mountGuest({
    required Iterable<String> required,
    Iterable<String> optional = const <String>[],
    Iterable<String>? requestedPermissions,
  }) async {
    if (_disposed) throw StateError('PocketPluginSession is disposed');
    final availability = manager.negotiate(
      required: required,
      optional: optional,
      requestedPermissions: requestedPermissions,
    );
    if (!availability.satisfied) {
      await manager.deactivate();
      throw PocketCapabilityException(
        'required_capability_unavailable',
        'missing: ${availability.missingRequired.toList()..sort()}',
      );
    }
    return manager.activate(availability);
  }

  Future<void> unmountGuest() => manager.deactivate();

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await manager.dispose();
  }
}

final class _PluginState {
  _PluginState(this.plugin, this.context);

  final PocketPlugin plugin;
  final PocketPluginContext context;
  bool active = false;
}
