part of '../native_bridge_plugin.dart';

extension _PocketNativeBridgeDispatch on PocketNativeBridgePlugin {
  Map<String, dynamic> _handleCapabilities(Map<String, dynamic> _) {
    final views = _registry.viewDescriptors
        .map((d) => d.toJson())
        .toList(growable: false);
    final objects = _registry.objectDescriptors
        .map((d) => d.toJson())
        .toList(growable: false);
    final containers = _registry.containerDescriptors
        .map((d) => d.toJson())
        .toList(growable: false);
    final hostPlatformName = isPocketOhosHost
        ? 'ohos'
        : defaultTargetPlatform.name;
    return <String, dynamic>{
      'pluginId': pocketNativeBridgePluginId,
      'platform': hostPlatformName,
      'os': hostPlatformName,
      'transportMode': _transportMode.name,
      'activeTransport': usesDirectTransport ? 'direct_ffi' : 'method_channel',
      'modules': List<String>.unmodifiable(_moduleIds),
      'capabilities': descriptor.capabilities.keys.toList()..sort(),
      'views': views,
      'viewTypes': views,
      'objects': objects,
      'objectTypes': objects,
      'containers': containers,
      'containerTypes': containers,
      'guestMethods': _hostController.exposedGuestMethods.toList()..sort(),
    };
  }

  Map<String, dynamic> _handleViewListTypes(Map<String, dynamic> _) =>
      <String, dynamic>{
        'types': _registry.viewDescriptors
            .map((d) => d.toJson())
            .toList(growable: false),
      };

  Future<Object?> _handleViewInvoke(Map<String, dynamic> params) async {
    final instanceId = _requireString(params['instanceId'], 'instanceId');
    final method = _requireString(params['method'], 'method');
    final args = _optionalArgs(params['args']);
    final controller = _activeViewControllers[instanceId];
    if (controller == null) {
      throw PocketCapabilityException(
        'view_not_found',
        'No active view controller for instanceId "$instanceId"',
      );
    }
    final result = await controller.invoke(method, args);
    return <String, dynamic>{
      'instanceId': instanceId,
      'method': method,
      'result': result,
    };
  }

  Map<String, dynamic> _handleObjectListTypes(Map<String, dynamic> _) =>
      <String, dynamic>{
        'types': _registry.objectDescriptors
            .map((d) => d.toJson())
            .toList(growable: false),
      };

  Future<Object?> _handleObjectCreate(Map<String, dynamic> params) async {
    final type = _requireString(params['type'], 'type');
    final factory = _registry.objectFactoryFor(type);
    if (factory == null) {
      throw PocketCapabilityException(
        'object_type_not_found',
        'Unknown native object type "$type"',
      );
    }
    final rawHandleId = params['handleId'];
    final handleId = rawHandleId is String && rawHandleId.trim().isNotEmpty
        ? rawHandleId.trim()
        : 'obj-${++_nextHandleId}';
    if (_activeObjects.containsKey(handleId)) {
      throw PocketCapabilityException(
        'duplicate_handle',
        'Object handle "$handleId" already exists',
      );
    }
    final instance = await factory.create(
      handleId,
      _optionalArgs(params['args']),
      _hostContext,
    );
    if (_disposed) {
      await instance.dispose();
      throw StateError('$pocketNativeBridgePluginId is disposed');
    }
    if (_activeObjects.containsKey(handleId)) {
      await instance.dispose();
      throw PocketCapabilityException(
        'duplicate_handle',
        'Object handle "$handleId" already exists',
      );
    }
    _activeObjects[handleId] = instance;
    _objectSubs[handleId] = instance.events.listen((event) {
      if (!_disposed && !_objectEventsController.isClosed) {
        _objectEventsController.add(<String, dynamic>{
          'handleId': handleId,
          'type': instance.type,
          ...event,
        });
      }
    });
    return <String, dynamic>{
      'handleId': handleId,
      'type': instance.type,
      'methods': factory.descriptor.methods,
      'events': factory.descriptor.events,
    };
  }

  Future<Object?> _handleObjectInvoke(Map<String, dynamic> params) async {
    final handleId = _requireString(params['handleId'], 'handleId');
    final method = _requireString(params['method'], 'method');
    final instance = _activeObjects[handleId];
    if (instance == null) {
      throw PocketCapabilityException(
        'object_not_found',
        'Native object "$handleId" not found',
      );
    }
    final result = await instance.invoke(method, _optionalArgs(params['args']));
    return <String, dynamic>{
      'handleId': handleId,
      'method': method,
      'result': result,
    };
  }

  Future<Object?> _handleObjectDispose(Map<String, dynamic> params) async {
    final handleId = _requireString(params['handleId'], 'handleId');
    final sub = _objectSubs.remove(handleId);
    if (sub != null) unawaited(sub.cancel());
    final instance = _activeObjects.remove(handleId);
    if (instance != null) await instance.dispose();
    return <String, dynamic>{
      'handleId': handleId,
      'disposed': instance != null,
    };
  }

  Map<String, dynamic> _handleContainerListTypes(Map<String, dynamic> _) =>
      <String, dynamic>{
        'types': _registry.containerDescriptors
            .map((d) => d.toJson())
            .toList(growable: false),
      };

  Future<Object?> _handleContainerCreate(Map<String, dynamic> params) async {
    final type = _requireString(params['type'], 'type');
    final factory = _registry.containerFactoryFor(type);
    if (factory == null) {
      throw PocketCapabilityException(
        'container_type_not_found',
        'Unknown native container type "$type"',
      );
    }
    final rawId = params['containerId'];
    final containerId = rawId is String && rawId.trim().isNotEmpty
        ? rawId.trim()
        : 'ctr-${++_nextContainerId}';
    if (_activeContainers.containsKey(containerId)) {
      throw PocketCapabilityException(
        'duplicate_container',
        'Container "$containerId" already exists',
      );
    }
    final rawOptions = params['options'];
    final Map<String, dynamic> options;
    if (rawOptions != null) {
      options = _optionalArgs(rawOptions);
    } else {
      final nested = _optionalArgs(params['params'] ?? params['args']);
      options = <String, dynamic>{
        if (params['title'] is String) 'title': params['title'],
        ...nested,
      };
    }
    final container = await factory.create(
      containerId,
      options,
      _hostContext,
    );
    if (_disposed) {
      await container.close();
      throw StateError('$pocketNativeBridgePluginId is disposed');
    }
    if (_activeContainers.containsKey(containerId)) {
      await container.close();
      throw PocketCapabilityException(
        'duplicate_container',
        'Container "$containerId" already exists',
      );
    }
    _activeContainers[containerId] = container;
    _containerSubs[containerId] = container.events.listen((event) {
      if (!_disposed && !_containerEventsController.isClosed) {
        _containerEventsController.add(<String, dynamic>{
          'containerId': containerId,
          'type': container.type,
          ...event,
        });
      }
    });
    return <String, dynamic>{
      'containerId': containerId,
      'type': container.type,
      'state': container.state,
      'info': container.info,
    };
  }

  Future<Object?> _handleContainerInvoke(Map<String, dynamic> params) async {
    final containerId = _requireString(params['containerId'], 'containerId');
    final method = _requireString(params['method'], 'method');
    final container = _activeContainers[containerId];
    if (container == null) {
      throw PocketCapabilityException(
        'container_not_found',
        'Native container "$containerId" not found',
      );
    }
    final result = await container.invoke(method, _optionalArgs(params['args']));
    return <String, dynamic>{
      'containerId': containerId,
      'method': method,
      'result': result,
    };
  }

  Future<Object?> _handleContainerClose(Map<String, dynamic> params) async {
    final containerId = _requireString(params['containerId'], 'containerId');
    final sub = _containerSubs.remove(containerId);
    if (sub != null) unawaited(sub.cancel());
    final container = _activeContainers.remove(containerId);
    if (container != null) await container.close();
    return <String, dynamic>{
      'containerId': containerId,
      'closed': container != null,
    };
  }

  Map<String, dynamic> _handleGuestRegister(Map<String, dynamic> params) {
    final rawMethods = params['methods'];
    if (rawMethods is! List || rawMethods.length > 128) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'methods must be an array of up to 128 strings',
      );
    }
    final methods = <String>[];
    for (final item in rawMethods) {
      if (item is! String || item.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'each guest method name must be a non-empty string',
        );
      }
      methods.add(item.trim());
    }
    _hostController.registerGuestMethods(methods);
    return <String, dynamic>{'registered': methods};
  }

  Map<String, dynamic> _handleGuestRespond(Map<String, dynamic> params) {
    final callId = _requireString(params['callId'], 'callId');
    final rawOk = params['ok'];
    if (rawOk != null && rawOk is! bool) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'ok must be a boolean when provided',
      );
    }
    final rawError = params['error'];
    final hasError = rawError is Map;
    final ok = (rawOk as bool?) ?? !hasError;
    String? errorCode;
    String? errorMessage;
    if (rawError is Map) {
      errorCode = rawError['code'] as String?;
      errorMessage = rawError['message'] as String?;
    }
    final matched = _hostController.handleGuestResponse(
      callId: callId,
      ok: ok,
      result: params['result'],
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
    return <String, dynamic>{'callId': callId, 'accepted': matched};
  }

  String _requireString(Object? value, String name) {
    if (value is! String || value.trim().isEmpty) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be a non-empty string',
      );
    }
    return value.trim();
  }

  Map<String, dynamic> _optionalArgs(Object? value) {
    if (value == null) return const <String, dynamic>{};
    if (value is! Map) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'arguments must be an object',
      );
    }
    return Map<String, dynamic>.from(value);
  }
}
