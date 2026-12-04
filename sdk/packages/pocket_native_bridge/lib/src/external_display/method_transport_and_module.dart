part of '../external_display.dart';

/// MethodChannel/EventChannel external display transport with transparent
/// fallback to [SimulatedExternalDisplayTransport] when no native channel or
/// physical display is present.
final class MethodChannelPocketExternalDisplayTransport
    implements PocketExternalDisplayTransport {
  MethodChannelPocketExternalDisplayTransport({
    MethodChannel? methods,
    EventChannel? events,
    SimulatedExternalDisplayTransport? simulation,
    List<PocketExternalDisplayTarget>? simulatedTargets,
    this.allowSimulatedFallback = true,
  }) : _methods =
           methods ?? const MethodChannel(pocketExternalDisplayMethodChannelName),
       _eventChannel =
           events ?? const EventChannel(pocketExternalDisplayEventChannelName),
       _simulation =
           simulation ??
           SimulatedExternalDisplayTransport(targets: simulatedTargets);

  final MethodChannel _methods;
  final EventChannel _eventChannel;
  final SimulatedExternalDisplayTransport _simulation;
  final bool allowSimulatedFallback;

  final StreamController<PocketExternalDisplayEvent> _eventsController =
      StreamController<PocketExternalDisplayEvent>.broadcast(sync: true);
  StreamSubscription<Object?>? _nativeSub;
  StreamSubscription<PocketExternalDisplayEvent>? _simSub;
  bool _simListening = false;
  bool _nativeListening = false;
  bool _nativeUnavailable = false;
  bool _usingSimulatedSession = false;

  void _ensureSimulationListening() {
    if (_simListening) return;
    _simListening = true;
    _simSub = _simulation.events.listen((event) {
      if (!_eventsController.isClosed &&
          (_nativeUnavailable || _usingSimulatedSession)) {
        _eventsController.add(event);
      }
    });
  }

  void _ensureNativeListening() {
    if (_nativeListening || _nativeUnavailable) return;
    _nativeListening = true;
    try {
      _nativeSub = _eventChannel.receiveBroadcastStream().listen(
        (raw) {
          if (_eventsController.isClosed || _usingSimulatedSession) return;
          try {
            _eventsController.add(
              _normalizeNativeEvent(PocketExternalDisplayEvent.fromMap(raw)),
            );
          } on Object {
            // Ignore malformed native display frames.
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

  PocketExternalDisplayEvent _normalizeNativeEvent(
    PocketExternalDisplayEvent event,
  ) {
    if (event is PocketDisplayChangedEvent &&
        allowSimulatedFallback &&
        event.targets.isEmpty) {
      final sim = _simulation.currentStatus();
      return PocketDisplayChangedEvent(
        sim.presenting ? PocketExternalDisplayState.presenting : sim.state,
        targets: sim.targets,
        selectedTargetId: _usingSimulatedSession
            ? sim.selectedTargetId
            : event.selectedTargetId ?? sim.selectedTargetId,
        requestId: _usingSimulatedSession ? sim.requestId : event.requestId,
        simulated: true,
      );
    }
    return event;
  }

  @override
  Stream<PocketExternalDisplayEvent> get events {
    _ensureSimulationListening();
    return _eventsController.stream;
  }

  Future<PocketExternalDisplayStatus> _withSimulatedFallback(
    PocketExternalDisplayStatus nativeStatus,
  ) async {
    if (!allowSimulatedFallback || nativeStatus.targets.isNotEmpty) {
      return nativeStatus;
    }
    final sim = await _simulation.status();
    return PocketExternalDisplayStatus(
      state: sim.presenting
          ? PocketExternalDisplayState.presenting
          : sim.state,
      available: sim.available,
      presenting: sim.presenting,
      simulated: true,
      targets: sim.targets,
      selectedTargetId: _usingSimulatedSession
          ? sim.selectedTargetId
          : nativeStatus.selectedTargetId ?? sim.selectedTargetId,
      requestId: _usingSimulatedSession ? sim.requestId : nativeStatus.requestId,
    );
  }

  @override
  Future<PocketExternalDisplayStatus> status() async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      return _simulation.status();
    }
    try {
      final raw = await _methods.invokeMethod<Object?>('status');
      _ensureNativeListening();
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on MissingPluginException {
      _nativeUnavailable = true;
      return _simulation.status();
    }
  }

  @override
  Future<PocketExternalDisplayStatus> selectTarget(String targetId) async {
    _ensureSimulationListening();
    if (_nativeUnavailable ||
        (allowSimulatedFallback && _simulation.hasTarget(targetId))) {
      _usingSimulatedSession = true;
      return _simulation.selectTarget(targetId);
    }
    _usingSimulatedSession = false;
    try {
      final raw = await _methods.invokeMethod<Object?>(
        'selectTarget',
        targetId,
      );
      _ensureNativeListening();
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on MissingPluginException {
      _nativeUnavailable = true;
      return _simulation.selectTarget(targetId);
    }
  }

  @override
  Future<PocketExternalDisplayStatus> start({String? requestId}) async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      return _simulation.start(requestId: requestId);
    }
    try {
      final raw = await _methods.invokeMethod<Object?>(
        'start',
        requestId == null ? null : <String, String>{'requestId': requestId},
      );
      _ensureNativeListening();
      final parsed = PocketExternalDisplayStatus.fromMap(raw);
      if (!parsed.presenting &&
          allowSimulatedFallback &&
          parsed.targets.isEmpty) {
        _usingSimulatedSession = true;
        return await _simulation.start(requestId: requestId);
      }
      return parsed;
    } on MissingPluginException {
      _nativeUnavailable = true;
      return _simulation.start(requestId: requestId);
    }
  }

  @override
  Future<PocketExternalDisplayStatus> stop({String? requestId}) async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      final result = await _simulation.stop(requestId: requestId);
      if (!result.presenting) {
        _usingSimulatedSession = false;
      }
      return result;
    }
    try {
      final raw = await _methods.invokeMethod<Object?>(
        'stop',
        requestId == null ? null : <String, String>{'requestId': requestId},
      );
      _ensureNativeListening();
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on MissingPluginException {
      _nativeUnavailable = true;
      return _simulation.stop(requestId: requestId);
    }
  }

  @override
  Future<void> setControlState(PocketExternalDisplayControlState state) async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      await _simulation.setControlState(state);
      return;
    }
    try {
      await _methods.invokeMethod<void>('setControlState', state.toMap());
      _ensureNativeListening();
    } on MissingPluginException {
      _nativeUnavailable = true;
      await _simulation.setControlState(state);
    }
  }

  @override
  Future<void> showControllerPreview() async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      await _simulation.showControllerPreview();
      return;
    }
    try {
      await _methods.invokeMethod<void>('showControllerPreview');
      _ensureNativeListening();
    } on MissingPluginException {
      _nativeUnavailable = true;
      await _simulation.showControllerPreview();
    }
  }

  @override
  Future<void> hideControllerPreview() async {
    _ensureSimulationListening();
    if (_nativeUnavailable || _usingSimulatedSession) {
      await _simulation.hideControllerPreview();
      return;
    }
    try {
      await _methods.invokeMethod<void>('hideControllerPreview');
      _ensureNativeListening();
    } on MissingPluginException {
      _nativeUnavailable = true;
      await _simulation.hideControllerPreview();
    }
  }

  @override
  Future<void> dispose() async {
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
    final simSub = _simSub;
    _simSub = null;
    if (simSub != null) {
      unawaited(simSub.cancel());
    }
    await _simulation.dispose();
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }
}

/// Selects direct FFI/JNI or `MethodChannel` transport for `native.display.*`.
PocketExternalDisplayTransport createPocketExternalDisplayTransport({
  PocketNativeTransportMode mode = PocketNativeTransportMode.auto,
  PocketNativeDirectChannel? directChannel,
  List<PocketExternalDisplayTarget>? simulatedTargets,
  bool allowSimulatedFallback = true,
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
    return DirectPocketExternalDisplayTransport(
      directChannel: direct,
      simulatedTargets: simulatedTargets,
      allowSimulatedFallback: allowSimulatedFallback,
    );
  }
  return MethodChannelPocketExternalDisplayTransport(
    simulatedTargets: simulatedTargets,
    allowSimulatedFallback: allowSimulatedFallback,
  );
}

/// Module exposing `native.display.*` capabilities and `'external_display'` /
/// `'split_preview'` containers.
final class PocketExternalDisplayModule implements PocketNativeModule {
  factory PocketExternalDisplayModule({
    PocketExternalDisplayTransport? transport,
    PocketNativeTransportMode transportMode = PocketNativeTransportMode.auto,
    PocketNativeDirectChannel? directChannel,
    List<PocketExternalDisplayTarget>? simulatedTargets,
    bool allowSimulatedFallback = true,
    PocketRemotePointerController? pointerController,
  }) {
    if (transport != null) {
      return PocketExternalDisplayModule._(
        transport: transport,
        pointerController: pointerController,
      );
    }
    final resolvedChannel =
        directChannel == null &&
            transportMode != PocketNativeTransportMode.methodChannel
        ? PocketNativeDirectChannel.shared
        : directChannel;
    return PocketExternalDisplayModule._(
      transport: createPocketExternalDisplayTransport(
        mode: transportMode,
        directChannel: resolvedChannel,
        simulatedTargets: simulatedTargets,
        allowSimulatedFallback: allowSimulatedFallback,
      ),
      ownedDirectChannel: null,
      pointerController: pointerController,
    );
  }

  PocketExternalDisplayModule._({
    required PocketExternalDisplayTransport transport,
    PocketNativeDirectChannel? ownedDirectChannel,
    PocketRemotePointerController? pointerController,
  }) : _transport = transport,
       _ownedDirectChannel = ownedDirectChannel,
       _pointerController =
           pointerController ??
           PocketRemotePointerController(dispatchGestureBinding: true);

  final PocketExternalDisplayTransport _transport;
  final PocketNativeDirectChannel? _ownedDirectChannel;
  final PocketRemotePointerController _pointerController;
  StreamSubscription<PocketExternalDisplayEvent>? _pointerSub;

  PocketExternalDisplayTransport get transport => _transport;
  PocketRemotePointerController get pointerController => _pointerController;

  @override
  String get id => 'pocket.native.external_display';

  @override
  String get description =>
      'Single-engine external display presentation handoff and phone touchpad control.';

  @override
  void registerInto(PocketNativeRegistry registry) {
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.displayStatus,
      (_) async => (await _transport.status()).toJson(),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.displaySelectTarget,
      (params) async {
        final targetId = params['targetId'];
        if (targetId is! String || targetId.trim().isEmpty) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'targetId must be a non-empty string',
          );
        }
        return (await _transport.selectTarget(targetId.trim())).toJson();
      },
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.displayStart,
      (params) async {
        final targetId = params['targetId'];
        if (targetId is String && targetId.trim().isNotEmpty) {
          await _transport.selectTarget(targetId.trim());
        }
        final status = await _transport.start(
          requestId: params['requestId'] as String?,
        );
        final rawControl = params['controlState'];
        if (rawControl is Map) {
          await _transport.setControlState(
            PocketExternalDisplayControlState.fromMap(rawControl),
          );
        }
        return status.toJson();
      },
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.displayStop,
      (params) async =>
          (await _transport.stop(requestId: params['requestId'] as String?))
              .toJson(),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.displaySetControlState,
      (params) async {
        await _transport.setControlState(
          PocketExternalDisplayControlState.fromMap(params),
        );
        return <String, dynamic>{'updated': true};
      },
    );
    registry.registerStreamHandler(
      PocketNativeBridgeCapabilities.displayEvents,
      (_) => _transport.events.map((event) => event.toJson()),
    );
    registry.registerContainerFactory(
      PocketNativeContainerFactory(
        descriptor: const PocketNativeContainerDescriptor(
          type: 'external_display',
          title: 'External Display Presentation',
          description:
              'Presents the active PocketJS view on an external display or simulated VR glasses.',
        ),
        creator: (containerId, options, _) => _ExternalDisplayContainer(
          containerId: containerId,
          type: 'external_display',
          transport: _transport,
          options: options,
        ),
      ),
    );
    registry.registerContainerFactory(
      PocketNativeContainerFactory(
        descriptor: const PocketNativeContainerDescriptor(
          type: 'split_preview',
          title: 'Dual-Screen Split Preview',
          description:
              'Coordinates dual-screen VR glasses stage + phone controller preview.',
        ),
        creator: (containerId, options, _) => _ExternalDisplayContainer(
          containerId: containerId,
          type: 'split_preview',
          transport: _transport,
          options: options,
        ),
      ),
    );
    _pointerSub?.cancel();
    _pointerSub = _transport.events.listen((event) {
      if (event is PocketDisplayChangedEvent) {
        if (event.presenting && !event.simulated) {
          PocketRemotePointerOverlayRegistry.instance.attach(_pointerController);
        } else if (!event.presenting) {
          PocketRemotePointerOverlayRegistry.instance.detach(_pointerController);
        }
      } else if (event is PocketRemoteTouchEvent) {
        _pointerController.handle(event);
      }
    });
    registry.onDispose(() async {
      await _pointerSub?.cancel();
      _pointerSub = null;
      PocketRemotePointerOverlayRegistry.instance.detach(_pointerController);
      await _transport.dispose();
      await _ownedDirectChannel?.dispose();
    });
  }
}

final class _ExternalDisplayContainer extends PocketNativeContainer {
  _ExternalDisplayContainer({
    required this.containerId,
    required this.type,
    required PocketExternalDisplayTransport transport,
    Map<String, dynamic> options = const <String, dynamic>{},
  }) : _transport = transport,
       _options = Map<String, dynamic>.from(options) {
    _sub = _transport.events.listen((event) {
      if (_closed || _eventsController.isClosed) return;
      if (event is PocketDisplayChangedEvent) {
        _state = event.state.name;
      }
      _eventsController.add(event.toJson());
    });
  }

  @override
  final String containerId;
  @override
  final String type;
  final PocketExternalDisplayTransport _transport;
  final Map<String, dynamic> _options;
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  late final StreamSubscription<PocketExternalDisplayEvent> _sub;
  String _state = 'created';
  bool _closed = false;

  @override
  String get state => _state;

  @override
  Map<String, dynamic> get info => <String, dynamic>{
    'containerId': containerId,
    'type': type,
    'options': _options,
  };

  @override
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  @override
  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    switch (method) {
      case 'status':
        final st = await _transport.status();
        _state = st.state.name;
        return st.toJson();
      case 'selectTarget':
        final targetId = args['targetId'] as String?;
        if (targetId == null || targetId.isEmpty) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'targetId is required',
          );
        }
        final st = await _transport.selectTarget(targetId);
        _state = st.state.name;
        return st.toJson();
      case 'start':
        final st = await _transport.start(
          requestId: args['requestId'] as String?,
        );
        _state = st.state.name;
        return st.toJson();
      case 'stop':
        final st = await _transport.stop(
          requestId: args['requestId'] as String?,
        );
        _state = st.state.name;
        return st.toJson();
      case 'setControlState':
        await _transport.setControlState(
          PocketExternalDisplayControlState.fromMap(args),
        );
        return <String, dynamic>{'updated': true};
      case 'showPreview':
        await _transport.showControllerPreview();
        return <String, dynamic>{'visible': true};
      case 'hidePreview':
        await _transport.hideControllerPreview();
        return <String, dynamic>{'visible': false};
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
    unawaited(_sub.cancel());
    await _transport.hideControllerPreview();
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }
}
