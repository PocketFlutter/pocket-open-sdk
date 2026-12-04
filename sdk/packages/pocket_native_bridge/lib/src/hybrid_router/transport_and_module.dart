part of '../hybrid_router.dart';

/// MethodChannel / EventChannel transport for native hybrid router handoff.
///
/// Falls back gracefully when no native channel is registered (such as widget
/// tests, desktop targets, or simulators without platform handlers).
final class MethodChannelPocketHybridRouterTransport
    implements PocketHybridRouterTransport {
  MethodChannelPocketHybridRouterTransport({
    MethodChannel? methods,
    EventChannel? events,
  }) : _methods = methods ?? const MethodChannel(pocketHybridRouterMethodChannelName),
       _eventChannel =
           events ?? const EventChannel(pocketHybridRouterEventChannelName);

  final MethodChannel _methods;
  final EventChannel _eventChannel;
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  StreamSubscription<Object?>? _nativeSub;
  bool _nativeEventsAttached = false;
  bool _nativeUnavailable = false;
  bool _disposed = false;

  /// Whether the platform channel was unavailable on this host.
  bool get nativeUnavailable => _nativeUnavailable;

  void _attachNativeEvents() {
    if (_nativeEventsAttached || _disposed || _nativeUnavailable) return;
    _nativeEventsAttached = true;
    try {
      _nativeSub = _eventChannel.receiveBroadcastStream().listen(
        (raw) {
          if (_disposed || _eventsController.isClosed) return;
          if (raw is Map) {
            _eventsController.add(_coerceMap(raw));
          }
        },
        onError: (Object error) {
          if (error is MissingPluginException) {
            _nativeUnavailable = true;
          }
        },
      );
    } on MissingPluginException {
      _nativeUnavailable = true;
    }
  }

  @override
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  @override
  Future<Map<String, dynamic>> push({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? presentation,
    String? title,
  }) async {
    if (_nativeUnavailable) {
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
    try {
      final raw = await _methods.invokeMethod<Object?>('push', <String, dynamic>{
        'entryId': entryId,
        'uri': uri,
        'params': params,
        if (presentation != null) 'presentation': presentation,
        if (title != null) 'title': title,
      });
      _attachNativeEvents();
      if (raw is Map) return _coerceMap(raw);
      return const <String, dynamic>{'accepted': true, 'presented': false};
    } on MissingPluginException {
      _nativeUnavailable = true;
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
  }

  @override
  Future<Map<String, dynamic>> pop({
    String? entryId,
    Object? result,
    bool cancelled = false,
    String? reason,
  }) async {
    if (_nativeUnavailable) {
      return const <String, dynamic>{
        'popped': true,
        'nativeAvailable': false,
      };
    }
    try {
      final raw = await _methods.invokeMethod<Object?>('pop', <String, dynamic>{
        if (entryId != null) 'entryId': entryId,
        'result': result,
        'cancelled': cancelled,
        if (reason != null) 'reason': reason,
      });
      _attachNativeEvents();
      if (raw is Map) return _coerceMap(raw);
      return const <String, dynamic>{'popped': true};
    } on MissingPluginException {
      _nativeUnavailable = true;
      return const <String, dynamic>{
        'popped': true,
        'nativeAvailable': false,
      };
    }
  }

  @override
  Future<Map<String, dynamic>> replace({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? title,
  }) async {
    if (_nativeUnavailable) {
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
    try {
      final raw = await _methods.invokeMethod<Object?>(
        'replace',
        <String, dynamic>{
          'entryId': entryId,
          'uri': uri,
          'params': params,
          if (title != null) 'title': title,
        },
      );
      _attachNativeEvents();
      if (raw is Map) return _coerceMap(raw);
      return const <String, dynamic>{'accepted': true, 'presented': false};
    } on MissingPluginException {
      _nativeUnavailable = true;
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
  }

  @override
  Future<void> setCanPop(bool canPop, {String? routeId}) async {
    if (_nativeUnavailable) return;
    try {
      await _methods.invokeMethod<void>('setCanPop', <String, dynamic>{
        'canPop': canPop,
        if (routeId != null) 'routeId': routeId,
      });
      _attachNativeEvents();
    } on MissingPluginException {
      _nativeUnavailable = true;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final nativeSub = _nativeSub;
    _nativeSub = null;
    if (nativeSub != null) {
      try {
        await nativeSub.cancel();
      } on MissingPluginException {
        // Channel has no platform handler in headless tests or unsupported hosts.
      } on PlatformException {
        // Ignore platform tear-down cancellation failures.
      }
    }
    await _eventsController.close();
  }

  static Map<String, dynamic> _coerceMap(Map<Object?, Object?> raw) {
    final result = <String, dynamic>{};
    for (final entry in raw.entries) {
      final key = entry.key;
      if (key is String) {
        result[key] = _coerceValue(entry.value);
      }
    }
    return result;
  }

  static Object? _coerceValue(Object? value) {
    if (value is Map) return _coerceMap(value);
    if (value is List) return value.map(_coerceValue).toList(growable: false);
    return value;
  }
}

/// Zero-`MethodChannel` direct FFI/JNI transport for hybrid router handoff.
final class DirectPocketHybridRouterTransport
    implements PocketHybridRouterTransport {
  DirectPocketHybridRouterTransport({
    required PocketNativeDirectChannel directChannel,
  }) : _channel = directChannel;

  final PocketNativeDirectChannel _channel;
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  StreamSubscription<PocketNativeDirectEvent>? _directSub;
  bool _listening = false;
  bool _disposed = false;

  void _ensureListening() {
    if (_listening || _disposed || !_channel.isAvailable) return;
    _listening = true;
    _directSub = _channel.eventsFor('router').listen((event) {
      if (_disposed || _eventsController.isClosed) return;
      _eventsController.add(Map<String, dynamic>.from(event.payload));
    });
  }

  @override
  Stream<Map<String, dynamic>> get events {
    _ensureListening();
    return _eventsController.stream;
  }

  @override
  Future<Map<String, dynamic>> push({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? presentation,
    String? title,
  }) async {
    _ensureListening();
    if (!_channel.isAvailable) {
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
    try {
      return await _channel.invoke('router', 'push', <String, dynamic>{
        'entryId': entryId,
        'uri': uri,
        'params': params,
        if (presentation != null) 'presentation': presentation,
        if (title != null) 'title': title,
      });
    } on PocketCapabilityException catch (error) {
      if (error.code == 'direct_transport_unavailable' ||
          error.code == 'plugin_unavailable') {
        return const <String, dynamic>{
          'accepted': true,
          'presented': false,
          'nativeAvailable': false,
        };
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> pop({
    String? entryId,
    Object? result,
    bool cancelled = false,
    String? reason,
  }) async {
    _ensureListening();
    if (!_channel.isAvailable) {
      return const <String, dynamic>{
        'popped': true,
        'nativeAvailable': false,
      };
    }
    try {
      return await _channel.invoke('router', 'pop', <String, dynamic>{
        if (entryId != null) 'entryId': entryId,
        'result': result,
        'cancelled': cancelled,
        if (reason != null) 'reason': reason,
      });
    } on PocketCapabilityException catch (error) {
      if (error.code == 'direct_transport_unavailable' ||
          error.code == 'plugin_unavailable') {
        return const <String, dynamic>{
          'popped': true,
          'nativeAvailable': false,
        };
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> replace({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? title,
  }) async {
    _ensureListening();
    if (!_channel.isAvailable) {
      return const <String, dynamic>{
        'accepted': true,
        'presented': false,
        'nativeAvailable': false,
      };
    }
    try {
      return await _channel.invoke('router', 'replace', <String, dynamic>{
        'entryId': entryId,
        'uri': uri,
        'params': params,
        if (title != null) 'title': title,
      });
    } on PocketCapabilityException catch (error) {
      if (error.code == 'direct_transport_unavailable' ||
          error.code == 'plugin_unavailable') {
        return const <String, dynamic>{
          'accepted': true,
          'presented': false,
          'nativeAvailable': false,
        };
      }
      rethrow;
    }
  }

  @override
  Future<void> setCanPop(bool canPop, {String? routeId}) async {
    _ensureListening();
    if (!_channel.isAvailable) return;
    try {
      await _channel.invoke('router', 'setCanPop', <String, dynamic>{
        'canPop': canPop,
        if (routeId != null) 'routeId': routeId,
      });
    } on PocketCapabilityException catch (error) {
      if (error.code != 'direct_transport_unavailable' &&
          error.code != 'plugin_unavailable') {
        rethrow;
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final directSub = _directSub;
    _directSub = null;
    if (directSub != null) {
      unawaited(directSub.cancel());
    }
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }
}

/// Selects direct FFI/JNI or `MethodChannel` transport for `native.router.*`.
PocketHybridRouterTransport createPocketHybridRouterTransport({
  PocketNativeTransportMode mode = PocketNativeTransportMode.auto,
  PocketNativeDirectChannel? directChannel,
}) {
  final direct =
      directChannel ??
      (mode == PocketNativeTransportMode.methodChannel
          ? null
          : PocketNativeDirectChannel.shared);
  final useDirect =
      mode == PocketNativeTransportMode.direct ||
      (mode == PocketNativeTransportMode.auto && (direct?.isAvailable ?? false));
  if (useDirect && direct != null) {
    return DirectPocketHybridRouterTransport(directChannel: direct);
  }
  return MethodChannelPocketHybridRouterTransport();
}

/// Module exposing `native.router.*` capabilities and the `'hybrid_route'`
/// container factory.
final class PocketHybridRouterModule implements PocketNativeModule {
  factory PocketHybridRouterModule({
    PocketHybridRouterController? controller,
    GlobalKey<NavigatorState>? navigatorKey,
    PocketHybridRouterTransport? transport,
    PocketNativeTransportMode transportMode = PocketNativeTransportMode.auto,
    PocketNativeDirectChannel? directChannel,
    Map<String, PocketHybridRouteWidgetBuilder> routeBuilders =
        const <String, PocketHybridRouteWidgetBuilder>{},
  }) {
    if (controller != null) {
      return PocketHybridRouterModule._(
        ownsController: false,
        controller: controller,
        methodTransport: transport is MethodChannelPocketHybridRouterTransport
            ? transport
            : null,
        directChannel: directChannel,
      );
    }
    final resolvedChannel =
        transport == null &&
            directChannel == null &&
            transportMode != PocketNativeTransportMode.methodChannel
        ? PocketNativeDirectChannel.shared
        : directChannel;
    final resolvedTransport =
        transport ??
        createPocketHybridRouterTransport(
          mode: transportMode,
          directChannel: resolvedChannel,
        );
    return PocketHybridRouterModule._(
      ownsController: true,
      controller: PocketHybridRouterController(
        navigatorKey: navigatorKey,
        transport: resolvedTransport,
        routeBuilders: routeBuilders,
      ),
      methodTransport: resolvedTransport is MethodChannelPocketHybridRouterTransport
          ? resolvedTransport
          : null,
      directTransport: resolvedTransport is DirectPocketHybridRouterTransport
          ? resolvedTransport
          : null,
      directChannel: resolvedTransport is DirectPocketHybridRouterTransport
          ? resolvedChannel
          : null,
      ownedDirectChannel: null,
    );
  }

  PocketHybridRouterModule._({
    required bool ownsController,
    required PocketHybridRouterController controller,
    MethodChannelPocketHybridRouterTransport? methodTransport,
    DirectPocketHybridRouterTransport? directTransport,
    PocketNativeDirectChannel? directChannel,
    PocketNativeDirectChannel? ownedDirectChannel,
  }) : _ownsController = ownsController,
       _controller = controller,
       _methodTransport = methodTransport,
       _directTransport = directTransport,
       _directChannel = directChannel,
       _ownedDirectChannel = ownedDirectChannel;

  final bool _ownsController;
  final PocketHybridRouterController _controller;
  final MethodChannelPocketHybridRouterTransport? _methodTransport;
  final DirectPocketHybridRouterTransport? _directTransport;
  final PocketNativeDirectChannel? _directChannel;
  final PocketNativeDirectChannel? _ownedDirectChannel;

  /// Canonical hybrid router controller owned or wrapped by this module.
  PocketHybridRouterController get controller => _controller;

  @override
  String get id => 'pocket.native.hybrid_router';

  @override
  String get description =>
      'Canonical LIFO hybrid navigation across Pocket, Flutter, and Native pages.';

  @override
  void registerInto(PocketNativeRegistry registry) {
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.routerPush,
      (params) => _controller.push(
        uri: _requireString(params['uri'], 'uri'),
        params: _optionalMap(params['params']),
        presentation: params['presentation'] as String?,
        title: params['title'] as String?,
      ),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.routerPop,
      (params) => _controller.pop(
        entryId: params['entryId'] as String?,
        result: params['result'],
        cancelled: params['cancelled'] == true,
        reason: params['reason'] as String?,
      ),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.routerReplace,
      (params) => _controller.replace(
        uri: _requireString(params['uri'], 'uri'),
        params: _optionalMap(params['params']),
        title: params['title'] as String?,
      ),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.routerStack,
      (_) => _controller.stackSnapshot.toJson(),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.routerSetCanPop,
      (params) {
        final canPop = params['canPop'];
        if (canPop is! bool) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'canPop must be a boolean',
          );
        }
        return _controller.setPocketCanPop(
          canPop,
          routeId: params['routeId'] as String?,
        );
      },
    );
    registry.registerStreamHandler(
      PocketNativeBridgeCapabilities.routerEvents,
      (_) => _controller.events,
    );
    registry.registerContainerFactory(
      PocketNativeContainerFactory(
        descriptor: const PocketNativeContainerDescriptor(
          type: 'hybrid_route',
          title: 'Hybrid Native/Flutter Route',
          description:
              'Container lifecycle handle bound to a PocketHybridRouterController route.',
        ),
        creator: (containerId, options, _) => _HybridRouteContainer(
          containerId: containerId,
          controller: _controller,
          options: options,
        ),
      ),
    );
    final methodTransport = _methodTransport;
    final directChannel = _directChannel;
    if (methodTransport != null) {
      registry.onActivate((_) async {
        await methodTransport.setCanPop(_controller.canPopInPocket);
      });
    } else if (directChannel != null && directChannel.isAvailable) {
      final directTransport = _directTransport;
      registry.onActivate((_) async {
        directChannel.ensureListening();
        if (directTransport != null) {
          await directTransport.setCanPop(_controller.canPopInPocket);
        }
      });
    }
    if (_ownsController || _ownedDirectChannel != null) {
      registry.onDispose(() async {
        if (_ownsController) {
          await _controller.dispose();
        }
        await _ownedDirectChannel?.dispose();
      });
    }
  }

  static String _requireString(Object? value, String name) {
    if (value is! String || value.trim().isEmpty) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be a non-empty string',
      );
    }
    return value.trim();
  }

  static Map<String, dynamic> _optionalMap(Object? value) {
    if (value == null) return const <String, dynamic>{};
    if (value is! Map) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'params must be an object',
      );
    }
    return Map<String, dynamic>.from(value);
  }
}

final class _HybridRouteContainer extends PocketNativeContainer {
  _HybridRouteContainer({
    required this.containerId,
    required PocketHybridRouterController controller,
    Map<String, dynamic> options = const <String, dynamic>{},
  }) : _controller = controller,
       _options = Map<String, dynamic>.from(options) {
    _sub = _controller.events.listen((event) {
      if (_closed || _eventsController.isClosed) return;
      if (event['type'] == 'result' &&
          _entryId != null &&
          event['entryId'] == _entryId) {
        _state = 'closed';
      }
      _eventsController.add(event);
    });
  }

  @override
  final String containerId;

  @override
  String get type => 'hybrid_route';

  final PocketHybridRouterController _controller;
  final Map<String, dynamic> _options;
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  late final StreamSubscription<Map<String, dynamic>> _sub;

  String? _entryId;
  String _state = 'created';
  bool _closed = false;

  @override
  String get state => _state;

  @override
  Map<String, dynamic> get info => <String, dynamic>{
    'containerId': containerId,
    'type': type,
    if (_entryId != null) 'entryId': _entryId,
    'options': _options,
  };

  @override
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  @override
  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    switch (method) {
      case 'push':
      case 'open':
        final uri = (args['uri'] ?? _options['uri']) as String?;
        if (uri == null || uri.trim().isEmpty) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'uri is required to open hybrid_route',
          );
        }
        final res = await _controller.push(
          uri: uri,
          title: (args['title'] ?? _options['title']) as String?,
          presentation:
              (args['presentation'] ?? _options['presentation']) as String?,
          params: args['params'] is Map
              ? Map<String, dynamic>.from(args['params'] as Map)
              : const <String, dynamic>{},
        );
        _entryId = res['entryId'] as String?;
        _state = 'active';
        return res;
      case 'pop':
      case 'close':
        final targetId = (args['entryId'] as String?) ?? _entryId;
        final res = await _controller.pop(
          entryId: targetId,
          result: args['result'],
          cancelled: args['cancelled'] == true,
          reason: args['reason'] as String?,
        );
        _state = 'closed';
        return res;
      case 'setCanPop':
        final canPop = args['canPop'];
        if (canPop is! bool) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'canPop must be a boolean',
          );
        }
        return _controller.setPocketCanPop(
          canPop,
          routeId: (args['routeId'] as String?) ?? _entryId,
        );
      case 'stack':
        return _controller.stackSnapshot.toJson();
      default:
        throw PocketCapabilityException(
          'unsupported_method',
          'Unknown container method "$method" on $type',
        );
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _state = 'closed';
    final entryId = _entryId;
    if (entryId != null &&
        !_controller.isDisposed &&
        _controller.stack.any((e) => e.entryId == entryId)) {
      await _controller.pop(
        entryId: entryId,
        cancelled: true,
        reason: 'container_closed',
      );
    }
    unawaited(_sub.cancel());
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }
}
