import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_flutter/pocket_flutter.dart';

/// Descriptor for a registered Flutter or native view factory.
@immutable
final class PocketNativeViewDescriptor {
  const PocketNativeViewDescriptor({
    required this.type,
    required this.title,
    required this.surfaceKind,
    this.interactive = true,
    this.description = '',
  });

  final String type;
  final String title;

  /// `'flutter'` or `'native'`.
  final String surfaceKind;
  final bool interactive;
  final String description;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type,
    'title': title,
    'surfaceKind': surfaceKind,
    'interactive': interactive,
    if (description.isNotEmpty) 'description': description,
  };
}

/// Controller attached to a mounted native/Flutter view instance.
abstract interface class PocketNativeViewController {
  FutureOr<Object?> invoke(String method, Map<String, dynamic> args);
  FutureOr<void> dispose();
}

typedef PocketNativeViewWidgetBuilder =
    Widget? Function(
      BuildContext context,
      PocketNativeViewSlot slot,
      PocketNativeBridgeHostContext hostContext,
    );

/// Factory creating widgets for a [PocketNativeViewSlot].
class PocketNativeViewFactory {
  PocketNativeViewFactory({
    required this.descriptor,
    PocketNativeViewWidgetBuilder? builder,
  }) : _builder = builder;

  final PocketNativeViewDescriptor descriptor;
  final PocketNativeViewWidgetBuilder? _builder;

  Widget? buildWidget(
    BuildContext context,
    PocketNativeViewSlot slot,
    PocketNativeBridgeHostContext hostContext,
  ) => _builder?.call(context, slot, hostContext);
}

/// Descriptor for a stateful native object type.
@immutable
final class PocketNativeObjectDescriptor {
  const PocketNativeObjectDescriptor({
    required this.type,
    this.methods = const <String>[],
    this.events = const <String>[],
    this.description = '',
  });

  final String type;
  final List<String> methods;
  final List<String> events;
  final String description;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type,
    'methods': List<String>.unmodifiable(methods),
    'events': List<String>.unmodifiable(events),
    if (description.isNotEmpty) 'description': description,
  };
}

/// Stateful native object instance owned by the host bridge.
abstract class PocketNativeObject {
  String get handleId;
  String get type;
  Stream<Map<String, dynamic>> get events;
  FutureOr<Object?> invoke(String method, Map<String, dynamic> args);
  FutureOr<void> dispose();
}

typedef PocketNativeObjectCreator =
    FutureOr<PocketNativeObject> Function(
      String handleId,
      Map<String, dynamic> args,
      PocketNativeBridgeHostContext hostContext,
    );

/// Factory creating [PocketNativeObject] instances.
class PocketNativeObjectFactory {
  PocketNativeObjectFactory({
    required this.descriptor,
    PocketNativeObjectCreator? creator,
  }) : _creator = creator;

  final PocketNativeObjectDescriptor descriptor;
  final PocketNativeObjectCreator? _creator;

  FutureOr<PocketNativeObject> create(
    String handleId,
    Map<String, dynamic> args,
    PocketNativeBridgeHostContext hostContext,
  ) {
    final creator = _creator;
    if (creator == null) {
      throw UnimplementedError(
        'PocketNativeObjectFactory(${descriptor.type}) must provide a creator or override create()',
      );
    }
    return creator(handleId, args, hostContext);
  }
}

/// Descriptor for a native host container (modal sheet, external display, etc.).
@immutable
final class PocketNativeContainerDescriptor {
  const PocketNativeContainerDescriptor({
    required this.type,
    required this.title,
    this.supported = true,
    this.description = '',
  });

  final String type;
  final String title;
  final bool supported;
  final String description;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type,
    'title': title,
    'supported': supported,
    if (description.isNotEmpty) 'description': description,
  };
}

/// Stateful host container instance controlled over the native bridge.
abstract class PocketNativeContainer {
  String get containerId;
  String get type;
  String get state;
  Map<String, dynamic> get info;
  Stream<Map<String, dynamic>> get events;
  FutureOr<Object?> invoke(String method, Map<String, dynamic> args);
  FutureOr<void> close();
}

typedef PocketNativeContainerCreator =
    FutureOr<PocketNativeContainer> Function(
      String containerId,
      Map<String, dynamic> options,
      PocketNativeBridgeHostContext hostContext,
    );

/// Factory creating [PocketNativeContainer] instances.
class PocketNativeContainerFactory {
  PocketNativeContainerFactory({
    required this.descriptor,
    PocketNativeContainerCreator? creator,
  }) : _creator = creator;

  final PocketNativeContainerDescriptor descriptor;
  final PocketNativeContainerCreator? _creator;

  FutureOr<PocketNativeContainer> create(
    String containerId,
    Map<String, dynamic> options,
    PocketNativeBridgeHostContext hostContext,
  ) {
    final creator = _creator;
    if (creator == null) {
      throw UnimplementedError(
        'PocketNativeContainerFactory(${descriptor.type}) must provide a creator or override create()',
      );
    }
    return creator(containerId, options, hostContext);
  }
}

/// Pluggable capability module registered with [PocketNativeBridgePlugin].
abstract interface class PocketNativeModule {
  String get id;
  String get description;
  void registerInto(PocketNativeRegistry registry);
}

/// Runtime context exposed to native views, objects, and containers.
abstract interface class PocketNativeBridgeHostContext {
  PocketViewController get viewController;

  Future<Object?> invokeGuest(
    String method, [
    Map<String, dynamic> params = const <String, dynamic>{},
  ]);

  void emitViewEvent(
    String instanceId,
    String viewType,
    String event,
    Map<String, dynamic> payload,
  );

  void registerViewController(
    String instanceId,
    PocketNativeViewController controller,
  );

  void unregisterViewController(
    String instanceId, [
    PocketNativeViewController? controller,
  ]);

  PocketNativeViewController? viewControllerFor(String instanceId);
}

typedef PocketNativeModuleLifecycleHook =
    FutureOr<void> Function(PocketNativeBridgeHostContext context);

/// Registry populated by [PocketNativeModule] implementations.
final class PocketNativeRegistry {
  final Map<String, PocketNativeViewFactory> _viewFactories =
      <String, PocketNativeViewFactory>{};
  final Map<String, PocketNativeObjectFactory> _objectFactories =
      <String, PocketNativeObjectFactory>{};
  final Map<String, PocketNativeContainerFactory> _containerFactories =
      <String, PocketNativeContainerFactory>{};
  final Map<String, PocketPluginCapability> _extraCapabilities =
      <String, PocketPluginCapability>{};
  final Map<String, PocketCapabilityRequest> _requestHandlers =
      <String, PocketCapabilityRequest>{};
  final Map<String, PocketCapabilityStream> _streamHandlers =
      <String, PocketCapabilityStream>{};
  final List<PocketNativeModuleLifecycleHook> _activateHooks =
      <PocketNativeModuleLifecycleHook>[];
  final List<PocketNativeModuleLifecycleHook> _deactivateHooks =
      <PocketNativeModuleLifecycleHook>[];
  final List<FutureOr<void> Function()> _disposeHooks =
      <FutureOr<void> Function()>[];

  Map<String, PocketNativeViewFactory> get viewFactories =>
      Map<String, PocketNativeViewFactory>.unmodifiable(_viewFactories);

  Map<String, PocketNativeObjectFactory> get objectFactories =>
      Map<String, PocketNativeObjectFactory>.unmodifiable(_objectFactories);

  Map<String, PocketNativeContainerFactory> get containerFactories =>
      Map<String, PocketNativeContainerFactory>.unmodifiable(
        _containerFactories,
      );

  Map<String, PocketPluginCapability> get extraCapabilities =>
      Map<String, PocketPluginCapability>.unmodifiable(_extraCapabilities);

  List<PocketNativeViewDescriptor> get viewDescriptors => _viewFactories.values
      .map((factory) => factory.descriptor)
      .toList(growable: false);

  List<PocketNativeObjectDescriptor> get objectDescriptors => _objectFactories
      .values
      .map((factory) => factory.descriptor)
      .toList(growable: false);

  List<PocketNativeContainerDescriptor> get containerDescriptors =>
      _containerFactories.values
          .map((factory) => factory.descriptor)
          .toList(growable: false);

  void registerViewFactory(PocketNativeViewFactory factory) {
    _viewFactories[factory.descriptor.type] = factory;
  }

  void registerObjectFactory(PocketNativeObjectFactory factory) {
    _objectFactories[factory.descriptor.type] = factory;
  }

  void registerContainerFactory(PocketNativeContainerFactory factory) {
    _containerFactories[factory.descriptor.type] = factory;
  }

  void registerCapability(PocketPluginCapability capability) {
    _extraCapabilities[capability.name] = capability;
  }

  void registerRequestHandler(String capability, PocketCapabilityRequest handler) {
    _requestHandlers[capability] = handler;
  }

  void registerStreamHandler(String capability, PocketCapabilityStream handler) {
    _streamHandlers[capability] = handler;
  }

  void onActivate(PocketNativeModuleLifecycleHook hook) {
    _activateHooks.add(hook);
  }

  void onDeactivate(PocketNativeModuleLifecycleHook hook) {
    _deactivateHooks.add(hook);
  }

  void onDispose(FutureOr<void> Function() hook) {
    _disposeHooks.add(hook);
  }

  PocketNativeViewFactory? viewFactoryFor(String type) => _viewFactories[type];

  PocketNativeObjectFactory? objectFactoryFor(String type) =>
      _objectFactories[type];

  PocketNativeContainerFactory? containerFactoryFor(String type) =>
      _containerFactories[type];

  PocketCapabilityRequest? requestHandlerFor(String capability) =>
      _requestHandlers[capability];

  PocketCapabilityStream? streamHandlerFor(String capability) =>
      _streamHandlers[capability];

  bool hasRequestHandler(String capability) =>
      _requestHandlers.containsKey(capability);

  bool hasStreamHandler(String capability) =>
      _streamHandlers.containsKey(capability);

  List<PocketNativeModuleLifecycleHook> get activateHooks =>
      List<PocketNativeModuleLifecycleHook>.unmodifiable(_activateHooks);

  List<PocketNativeModuleLifecycleHook> get deactivateHooks =>
      List<PocketNativeModuleLifecycleHook>.unmodifiable(_deactivateHooks);

  List<FutureOr<void> Function()> get disposeHooks =>
      List<FutureOr<void> Function()>.unmodifiable(_disposeHooks);
}
