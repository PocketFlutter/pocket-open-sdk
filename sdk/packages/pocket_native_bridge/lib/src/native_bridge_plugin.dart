import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_flutter/pocket_flutter.dart';

import 'capabilities.dart';
import 'direct_transport.dart';
import 'native_registry.dart';

part 'native_bridge_plugin/host_and_system.dart';
part 'native_bridge_plugin/dispatch_handlers.dart';
part 'native_bridge_plugin/ohos_platform_view.dart';

/// Modular [PocketPlugin] exposing native views, objects, containers, display
/// handoff, system APIs, and host-to-guest RPC to PocketJS guests.
final class PocketNativeBridgePlugin extends PocketPlugin {
  PocketNativeBridgePlugin({
    required PocketViewController controller,
    List<PocketNativeModule> modules = const <PocketNativeModule>[],
    PocketNativeSystemTransport? systemTransport,
    PocketNativeBridgeHostController? hostController,
    PocketNativeTransportMode transportMode = PocketNativeTransportMode.auto,
    PocketNativeDirectChannel? directChannel,
  }) : _viewController = controller,
       _ownsHostController = hostController == null,
       _hostController = hostController ?? PocketNativeBridgeHostController(),
       _transportMode = transportMode,
       _ownsDirectChannel = false,
       _directChannel = directChannel ?? PocketNativeDirectChannel.shared,
       _registry = PocketNativeRegistry() {
    final systemModule = PocketSystemCapabilitiesModule(
      transport: systemTransport,
      transportMode: _transportMode,
      directChannel: _directChannel,
    );
    systemModule.registerInto(_registry);
    _moduleIds.add(systemModule.id);
    for (final module in modules) {
      module.registerInto(_registry);
      if (!_moduleIds.contains(module.id)) {
        _moduleIds.add(module.id);
      }
    }
    _hostContext = _PluginHostContext(this);
  }

  final PocketViewController _viewController;
  final bool _ownsHostController;
  final PocketNativeBridgeHostController _hostController;
  final PocketNativeTransportMode _transportMode;
  final bool _ownsDirectChannel;
  final PocketNativeDirectChannel _directChannel;
  final PocketNativeRegistry _registry;
  final List<String> _moduleIds = <String>[];
  late final _PluginHostContext _hostContext;

  final Map<String, PocketNativeViewController> _activeViewControllers =
      <String, PocketNativeViewController>{};
  final Map<String, PocketNativeObject> _activeObjects =
      <String, PocketNativeObject>{};
  final Map<String, StreamSubscription<Map<String, dynamic>>> _objectSubs =
      <String, StreamSubscription<Map<String, dynamic>>>{};
  final Map<String, PocketNativeContainer> _activeContainers =
      <String, PocketNativeContainer>{};
  final Map<String, StreamSubscription<Map<String, dynamic>>> _containerSubs =
      <String, StreamSubscription<Map<String, dynamic>>>{};

  final StreamController<Map<String, dynamic>> _viewEventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final StreamController<Map<String, dynamic>> _objectEventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  final StreamController<Map<String, dynamic>> _containerEventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);

  int _nextHandleId = 0;
  int _nextContainerId = 0;
  bool _active = false;
  bool _disposed = false;

  PocketNativeBridgeHostController get hostController => _hostController;
  PocketNativeRegistry get registry => _registry;
  PocketNativeTransportMode get transportMode => _transportMode;
  bool get usesDirectTransport =>
      _transportMode == PocketNativeTransportMode.direct ||
      (_transportMode == PocketNativeTransportMode.auto &&
          _directChannel.isAvailable);

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor {
    final capabilities = <String, PocketPluginCapability>{
      ...buildPocketNativeBridgeCapabilitiesMap(),
      ..._registry.extraCapabilities,
    };
    return PocketPluginDescriptor(
      id: pocketNativeBridgePluginId,
      version: '0.1.0',
      description:
          'Modular native bridge for host views, objects, containers, external display, and guest RPC.',
      limits: const PocketPluginLimits(
        maxConcurrentRequests: 16,
        maxActiveStreams: 16,
        maxResponseBytes: 512 * 1024,
        maxStreamEvents: 10000,
        maxStreamEventBytes: 256 * 1024,
      ),
      capabilities: capabilities,
    );
  }

  @override
  void register(PocketPluginContext context) {
    final builtInRequests = <String, PocketCapabilityRequest>{
      PocketNativeBridgeCapabilities.systemCapabilities: _handleCapabilities,
      PocketNativeBridgeCapabilities.viewListTypes: _handleViewListTypes,
      PocketNativeBridgeCapabilities.viewInvoke: _handleViewInvoke,
      PocketNativeBridgeCapabilities.objectListTypes: _handleObjectListTypes,
      PocketNativeBridgeCapabilities.objectCreate: _handleObjectCreate,
      PocketNativeBridgeCapabilities.objectInvoke: _handleObjectInvoke,
      PocketNativeBridgeCapabilities.objectDispose: _handleObjectDispose,
      PocketNativeBridgeCapabilities.containerListTypes:
          _handleContainerListTypes,
      PocketNativeBridgeCapabilities.containerCreate: _handleContainerCreate,
      PocketNativeBridgeCapabilities.containerInvoke: _handleContainerInvoke,
      PocketNativeBridgeCapabilities.containerClose: _handleContainerClose,
      PocketNativeBridgeCapabilities.guestRegister: _handleGuestRegister,
      PocketNativeBridgeCapabilities.guestRespond: _handleGuestRespond,
    };
    final builtInStreams = <String, PocketCapabilityStream>{
      PocketNativeBridgeCapabilities.viewEvents: (streamContext) {
        final instanceId = streamContext.params['instanceId'];
        final viewType = streamContext.params['viewType'];
        final eventName = streamContext.params['event'];
        return _viewEventsController.stream.where((event) {
          if (instanceId is String &&
              instanceId.isNotEmpty &&
              event['instanceId'] != instanceId) {
            return false;
          }
          if (viewType is String &&
              viewType.isNotEmpty &&
              event['viewType'] != viewType) {
            return false;
          }
          if (eventName is String &&
              eventName.isNotEmpty &&
              event['event'] != eventName) {
            return false;
          }
          return true;
        });
      },
      PocketNativeBridgeCapabilities.objectEvents: (streamContext) {
        final handleId = streamContext.params['handleId'];
        if (handleId is String && handleId.isNotEmpty) {
          return _objectEventsController.stream.where(
            (event) => event['handleId'] == handleId,
          );
        }
        return _objectEventsController.stream;
      },
      PocketNativeBridgeCapabilities.containerEvents: (streamContext) {
        final containerId = streamContext.params['containerId'];
        if (containerId is String && containerId.isNotEmpty) {
          return _containerEventsController.stream.where(
            (event) => event['containerId'] == containerId,
          );
        }
        return _containerEventsController.stream;
      },
    };
    for (final entry in descriptor.capabilities.entries) {
      final name = entry.key;
      if (entry.value.kind == PocketCapabilityKind.request) {
        final handler =
            _registry.requestHandlerFor(name) ??
            builtInRequests[name] ??
            ((_) => throw PocketCapabilityException(
              'capability_unavailable',
              'No module registered handler for $name',
            ));
        context.registerRequest(name, handler);
      } else {
        final handler =
            _registry.streamHandlerFor(name) ??
            builtInStreams[name] ??
            ((_) => Stream<Object?>.error(
              PocketCapabilityException(
                'capability_unavailable',
                'No module registered stream handler for $name',
              ),
            ));
        context.registerStream(name, handler);
      }
    }
  }

  @override
  Future<void> activate(PocketPluginContext context) async {
    if (_disposed) {
      throw StateError('$pocketNativeBridgePluginId is disposed');
    }
    _active = true;
    _hostController.attach(_viewController);
    for (final entry in _registry.viewFactories.entries) {
      final viewType = entry.key;
      final factory = entry.value;
      _viewController.registerNativeView(viewType, (buildContext, slot) {
        final bridgedSlot = PocketNativeViewSlot(
          id: slot.id,
          instanceId: slot.instanceId,
          viewType: slot.viewType,
          surfaceHandle: slot.surfaceHandle,
          bounds: slot.bounds,
          visibleClip: slot.visibleClip,
          logicalViewport: slot.logicalViewport,
          parameters: slot.parameters,
          props: slot.props,
          radius: slot.radius,
          interactive: slot.interactive,
          sendEvent: (event, payload) {
            slot.sendEvent(event, payload);
            _emitViewEvent(slot.instanceId, slot.viewType, event, payload);
          },
        );
        return factory.buildWidget(buildContext, bridgedSlot, _hostContext);
      });
    }
    for (final hook in _registry.activateHooks) {
      await hook(_hostContext);
    }
  }

  @override
  Future<void> deactivate(PocketPluginContext context) async {
    if (!_active && _activeObjects.isEmpty && _activeContainers.isEmpty) {
      return;
    }
    _active = false;
    for (final viewType in _registry.viewFactories.keys) {
      _viewController.unregisterNativeView(viewType);
    }
    await _disposeActiveInstances();
    _hostController.detach();
    for (final hook in _registry.deactivateHooks) {
      await hook(_hostContext);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    for (final viewType in _registry.viewFactories.keys) {
      _viewController.unregisterNativeView(viewType);
    }
    await _disposeActiveInstances();
    if (_ownsHostController) {
      _hostController.dispose();
    } else {
      _hostController.detach();
    }
    if (_ownsDirectChannel) {
      await _directChannel.dispose();
    }
    for (final hook in _registry.disposeHooks) {
      await hook();
    }
    if (!_viewEventsController.isClosed) {
      unawaited(_viewEventsController.close());
    }
    if (!_objectEventsController.isClosed) {
      unawaited(_objectEventsController.close());
    }
    if (!_containerEventsController.isClosed) {
      unawaited(_containerEventsController.close());
    }
  }

  Future<void> _disposeActiveInstances() async {
    for (final sub in _objectSubs.values.toList(growable: false)) {
      unawaited(sub.cancel());
    }
    _objectSubs.clear();
    for (final obj in _activeObjects.values.toList(growable: false)) {
      await obj.dispose();
    }
    _activeObjects.clear();

    for (final sub in _containerSubs.values.toList(growable: false)) {
      unawaited(sub.cancel());
    }
    _containerSubs.clear();
    for (final container in _activeContainers.values.toList(growable: false)) {
      await container.close();
    }
    _activeContainers.clear();

    for (final ctrl in _activeViewControllers.values.toList(growable: false)) {
      await ctrl.dispose();
    }
    _activeViewControllers.clear();
  }

  void _emitViewEvent(
    String instanceId,
    String viewType,
    String event,
    Map<String, dynamic> payload,
  ) {
    if (_disposed || _viewEventsController.isClosed) return;
    _viewEventsController.add(<String, dynamic>{
      'instanceId': instanceId,
      'viewType': viewType,
      'event': event,
      'payload': Map<String, dynamic>.from(payload),
    });
  }
}

final class _PluginHostContext implements PocketNativeBridgeHostContext {
  _PluginHostContext(this._plugin);

  final PocketNativeBridgePlugin _plugin;

  @override
  PocketViewController get viewController => _plugin._viewController;

  @override
  Future<Object?> invokeGuest(
    String method, [
    Map<String, dynamic> params = const <String, dynamic>{},
  ]) => _plugin._hostController.invokeGuest(method, params);

  @override
  void emitViewEvent(
    String instanceId,
    String viewType,
    String event,
    Map<String, dynamic> payload,
  ) => _plugin._emitViewEvent(instanceId, viewType, event, payload);

  @override
  void registerViewController(
    String instanceId,
    PocketNativeViewController controller,
  ) {
    _plugin._activeViewControllers[instanceId] = controller;
  }

  @override
  void unregisterViewController(
    String instanceId, [
    PocketNativeViewController? controller,
  ]) {
    if (controller == null ||
        identical(_plugin._activeViewControllers[instanceId], controller)) {
      _plugin._activeViewControllers.remove(instanceId);
    }
  }

  @override
  PocketNativeViewController? viewControllerFor(String instanceId) =>
      _plugin._activeViewControllers[instanceId];
}
