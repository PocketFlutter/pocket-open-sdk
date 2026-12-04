part of '../external_display.dart';

/// Direct FFI/JNI external display transport with transparent fallback to
/// [SimulatedExternalDisplayTransport] when direct bindings or physical
/// displays are unavailable — without touching `MethodChannel`/`EventChannel`.
final class DirectPocketExternalDisplayTransport
    implements PocketExternalDisplayTransport {
  DirectPocketExternalDisplayTransport({
    required PocketNativeDirectChannel directChannel,
    SimulatedExternalDisplayTransport? simulation,
    List<PocketExternalDisplayTarget>? simulatedTargets,
    this.allowSimulatedFallback = true,
  }) : _channel = directChannel,
       _simulation =
           simulation ??
           SimulatedExternalDisplayTransport(targets: simulatedTargets);

  final PocketNativeDirectChannel _channel;
  final SimulatedExternalDisplayTransport _simulation;
  final bool allowSimulatedFallback;

  final StreamController<PocketExternalDisplayEvent> _eventsController =
      StreamController<PocketExternalDisplayEvent>.broadcast(sync: true);
  StreamSubscription<PocketNativeDirectEvent>? _directSub;
  StreamSubscription<PocketExternalDisplayEvent>? _simSub;
  bool _listening = false;
  bool _usingSimulatedSession = false;
  bool _disposed = false;

  void _ensureListening() {
    if (_listening || _disposed) return;
    _listening = true;
    _simSub = _simulation.events.listen((event) {
      if (!_disposed &&
          !_eventsController.isClosed &&
          (!_channel.isAvailable || _usingSimulatedSession)) {
        _eventsController.add(event);
      }
    });
    if (_channel.isAvailable) {
      _directSub = _channel.eventsFor('display').listen((event) {
        if (_disposed || _eventsController.isClosed || _usingSimulatedSession) {
          return;
        }
        try {
          _eventsController.add(
            _normalizeNativeEvent(
              PocketExternalDisplayEvent.fromMap(event.payload),
            ),
          );
        } on Object {
          // Ignore malformed direct display events.
        }
      });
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
    _ensureListening();
    return _eventsController.stream;
  }

  bool _isUnavailableError(PocketCapabilityException error) =>
      error.code == 'direct_transport_unavailable' ||
      error.code == 'plugin_unavailable';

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
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      return _simulation.status();
    }
    try {
      final raw = await _channel.invoke('display', 'status');
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        return _simulation.status();
      }
      rethrow;
    }
  }

  @override
  Future<PocketExternalDisplayStatus> selectTarget(String targetId) async {
    _ensureListening();
    if (!_channel.isAvailable ||
        (allowSimulatedFallback && _simulation.hasTarget(targetId))) {
      _usingSimulatedSession = true;
      return _simulation.selectTarget(targetId);
    }
    _usingSimulatedSession = false;
    try {
      final raw = await _channel.invoke(
        'display',
        'selectTarget',
        <String, dynamic>{'targetId': targetId},
      );
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        _usingSimulatedSession = true;
        return _simulation.selectTarget(targetId);
      }
      rethrow;
    }
  }

  @override
  Future<PocketExternalDisplayStatus> start({String? requestId}) async {
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      return _simulation.start(requestId: requestId);
    }
    try {
      final raw = await _channel.invoke(
        'display',
        'start',
        <String, dynamic>{if (requestId != null) 'requestId': requestId},
      );
      final parsed = PocketExternalDisplayStatus.fromMap(raw);
      if (!parsed.presenting &&
          allowSimulatedFallback &&
          parsed.targets.isEmpty) {
        _usingSimulatedSession = true;
        return await _simulation.start(requestId: requestId);
      }
      return parsed;
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        _usingSimulatedSession = true;
        return _simulation.start(requestId: requestId);
      }
      rethrow;
    }
  }

  @override
  Future<PocketExternalDisplayStatus> stop({String? requestId}) async {
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      final result = await _simulation.stop(requestId: requestId);
      if (!result.presenting) {
        _usingSimulatedSession = false;
      }
      return result;
    }
    try {
      final raw = await _channel.invoke(
        'display',
        'stop',
        <String, dynamic>{if (requestId != null) 'requestId': requestId},
      );
      return await _withSimulatedFallback(
        PocketExternalDisplayStatus.fromMap(raw),
      );
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        final result = await _simulation.stop(requestId: requestId);
        if (!result.presenting) {
          _usingSimulatedSession = false;
        }
        return result;
      }
      rethrow;
    }
  }

  @override
  Future<void> setControlState(PocketExternalDisplayControlState state) async {
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      await _simulation.setControlState(state);
      return;
    }
    try {
      await _channel.invoke('display', 'setControlState', state.toMap());
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        await _simulation.setControlState(state);
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> showControllerPreview() async {
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      await _simulation.showControllerPreview();
      return;
    }
    try {
      await _channel.invoke('display', 'showControllerPreview');
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        await _simulation.showControllerPreview();
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> hideControllerPreview() async {
    _ensureListening();
    if (!_channel.isAvailable || _usingSimulatedSession) {
      await _simulation.hideControllerPreview();
      return;
    }
    try {
      await _channel.invoke('display', 'hideControllerPreview');
    } on PocketCapabilityException catch (error) {
      if (_isUnavailableError(error)) {
        await _simulation.hideControllerPreview();
        return;
      }
      rethrow;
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
