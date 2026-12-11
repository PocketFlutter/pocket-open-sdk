part of '../platform_plugin.dart';

final class _OrientationOwner {
  _OrientationOwner({
    required this.token,
    required this.displayUi,
    required this.orientations,
  });

  final Object token;
  final PocketPlatformDisplayUi displayUi;
  List<DeviceOrientation> orientations;
}

final class _SystemUiModeOwner {
  _SystemUiModeOwner({
    required this.token,
    required this.displayUi,
    required this.mode,
    required this.overlays,
  });

  final Object token;
  final PocketPlatformDisplayUi displayUi;
  SystemUiMode mode;
  List<SystemUiOverlay>? overlays;
}

final class _PendingOrientationTx {
  _PendingOrientationTx({
    required this.generation,
    required this.orientations,
    required this.axis,
    required this.completer,
  });

  final int generation;
  final List<String> orientations;
  final _AxisRequirement axis;
  final Completer<Map<String, dynamic>> completer;
  Timer? timeoutTimer;
  int stabilityCheckToken = 0;
  bool osApplyFinished = false;
  bool settlingFrameScheduled = false;
  bool completed = false;
}

final class _DisplayModeController {
  _DisplayModeController({
    required Object ownerToken,
    required PocketPlatformDisplayUi displayUi,
    required Duration defaultOrientationTimeout,
    required Future<void> Function() reapplySystemUiStyleIfOwned,
    PocketPlatformViewport? Function()? viewportProvider,
    Stream<PocketPlatformViewport>? viewportStream,
    Future<void> Function()? waitNextFrame,
  }) : _ownerToken = ownerToken,
       _displayUi = displayUi,
       _defaultOrientationTimeout = defaultOrientationTimeout,
       _reapplySystemUiStyleIfOwned = reapplySystemUiStyleIfOwned,
       _viewportProvider = viewportProvider,
       _waitNextFrame = waitNextFrame ?? _defaultWaitNextFrame {
    if (defaultOrientationTimeout.isNegative ||
        defaultOrientationTimeout.inMilliseconds > _maxOrientationTimeoutMs) {
      throw ArgumentError.value(
        defaultOrientationTimeout,
        'defaultOrientationTimeout',
        'must be between 0ms and ${_maxOrientationTimeoutMs}ms',
      );
    }
    if (viewportStream != null) {
      _viewportSub = viewportStream.listen(
        (viewport) => _onViewportChanged(viewport),
      );
    }
  }

  static final List<_OrientationOwner> _orientationOwners =
      <_OrientationOwner>[];
  static final List<_SystemUiModeOwner> _systemUiModeOwners =
      <_SystemUiModeOwner>[];

  final Object _ownerToken;
  final PocketPlatformDisplayUi _displayUi;
  final Duration _defaultOrientationTimeout;
  final Future<void> Function() _reapplySystemUiStyleIfOwned;
  final PocketPlatformViewport? Function()? _viewportProvider;
  final Future<void> Function() _waitNextFrame;

  StreamSubscription<PocketPlatformViewport>? _viewportSub;
  PocketPlatformViewport? _lastReportedViewport;
  int _orientationGeneration = 0;
  _PendingOrientationTx? _pendingOrientation;
  bool _disposed = false;

  /// True while an orientation transition request is in flight or waiting for
  /// the window viewport to settle. Hosts check this flag to suppress spurious
  /// `onWillDisappear` dispatches emitted during Activity/Surface rotation.
  bool get isOrientationTransitionInProgress =>
      _pendingOrientation != null && !_pendingOrientation!.completed;

  void reportViewportMetrics(
    double width,
    double height, {
    String? orientation,
  }) {
    final viewport = PocketPlatformViewport(
      width: width,
      height: height,
      orientation: orientation,
    );
    if (!viewport.isValid) return;
    _onViewportChanged(viewport);
  }

  void _onViewportChanged(PocketPlatformViewport viewport) {
    if (_disposed || !viewport.isValid) return;
    _lastReportedViewport = viewport;
    final tx = _pendingOrientation;
    if (tx == null || tx.completed || !tx.osApplyFinished) return;
    if (_matchesAxis(viewport, tx.axis)) {
      _maybeScheduleStabilityCheck(tx);
    } else {
      // Transient bounce back to the previous axis cancels pending settlement.
      tx.stabilityCheckToken++;
      tx.settlingFrameScheduled = false;
    }
  }

  PocketPlatformViewport? _currentViewport() {
    final reported = _lastReportedViewport;
    if (reported != null && reported.isValid) return reported;
    final provided = _viewportProvider?.call();
    if (provided != null && provided.isValid) return provided;
    return null;
  }

  bool _matchesAxis(PocketPlatformViewport? viewport, _AxisRequirement axis) {
    switch (axis) {
      case _AxisRequirement.any:
        return true;
      case _AxisRequirement.landscape:
        return viewport != null && viewport.isLandscape;
      case _AxisRequirement.portrait:
        return viewport != null && viewport.isPortrait;
    }
  }

  Future<Map<String, dynamic>> setOrientation(
    Map<String, dynamic> params,
  ) async {
    final reset = _parseDisplayOptionalBool(params['reset'], 'reset') ?? false;
    if (reset) {
      final nextGen = ++_orientationGeneration;
      _supersedePending(nextGen);
      _restoreOrientation();
      return <String, dynamic>{
        'applied': false,
        'reset': true,
        'generation': nextGen,
      };
    }

    final parsed = _parseOrientationRequest(params);
    final waitForSettle =
        _parseDisplayOptionalBool(
          params['waitForViewportSettle'],
          'waitForViewportSettle',
        ) ??
        true;
    final timeoutMs = _parseDisplayTimeoutMs(
      params['timeoutMs'],
      _defaultOrientationTimeout.inMilliseconds,
    );

    final owner = _claimOrientationOwner(parsed.deviceOrientations);
    owner.orientations = parsed.deviceOrientations;
    if (!_isTopOrientationOwner(owner)) {
      return <String, dynamic>{
        'applied': false,
        'queued': true,
        'orientations': parsed.names,
      };
    }

    final generation = ++_orientationGeneration;
    _supersedePending(generation);

    final initialViewport = _currentViewport();
    final initialMatches = _matchesAxis(initialViewport, parsed.axis);
    final tx = _PendingOrientationTx(
      generation: generation,
      orientations: parsed.names,
      axis: parsed.axis,
      completer: Completer<Map<String, dynamic>>(),
    );
    _pendingOrientation = tx;

    try {
      await _displayUi.setPreferredOrientations(parsed.deviceOrientations);
    } catch (_) {
      if (identical(_pendingOrientation, tx)) {
        tx.completed = true;
        _pendingOrientation = null;
      }
      _restoreOrientation();
      rethrow;
    }

    if (_disposed || tx.completed || !identical(_pendingOrientation, tx)) {
      return tx.completer.future;
    }

    tx.osApplyFinished = true;
    final currentViewport = _currentViewport();
    final currentMatches = _matchesAxis(currentViewport, parsed.axis);

    if (!waitForSettle || parsed.axis == _AxisRequirement.any) {
      tx.completed = true;
      _pendingOrientation = null;
      return <String, dynamic>{
        'applied': true,
        'settled': currentMatches,
        'generation': generation,
        'orientations': parsed.names,
        if (currentViewport != null) 'viewport': currentViewport.toJson(),
      };
    }

    if (initialMatches && currentMatches) {
      tx.completed = true;
      _pendingOrientation = null;
      return <String, dynamic>{
        'applied': true,
        'settled': true,
        'generation': generation,
        'orientations': parsed.names,
        if (currentViewport != null) 'viewport': currentViewport.toJson(),
      };
    }

    if (timeoutMs == 0) {
      tx.completed = true;
      _pendingOrientation = null;
      return <String, dynamic>{
        'applied': false,
        'timedOut': true,
        'settled': false,
        'generation': generation,
        'orientations': parsed.names,
        if (currentViewport != null) 'viewport': currentViewport.toJson(),
      };
    }

    tx.timeoutTimer = Timer(
      Duration(milliseconds: timeoutMs),
      () => _completeTimeout(tx),
    );
    if (currentMatches) {
      _maybeScheduleStabilityCheck(tx);
    }
    return tx.completer.future;
  }

  void _maybeScheduleStabilityCheck(_PendingOrientationTx tx) {
    if (tx.completed || tx.settlingFrameScheduled) return;
    tx.settlingFrameScheduled = true;
    final token = ++tx.stabilityCheckToken;
    unawaited(_confirmStableFrame(tx, token));
  }

  Future<void> _confirmStableFrame(_PendingOrientationTx tx, int token) async {
    try {
      await _waitNextFrame();
    } catch (_) {
      // Fall through to verify the current viewport state.
    }
    if (_disposed ||
        tx.completed ||
        !identical(_pendingOrientation, tx) ||
        tx.stabilityCheckToken != token) {
      return;
    }
    final latest = _currentViewport();
    if (_matchesAxis(latest, tx.axis)) {
      tx.timeoutTimer?.cancel();
      tx.completed = true;
      _pendingOrientation = null;
      tx.completer.complete(<String, dynamic>{
        'applied': true,
        'settled': true,
        'generation': tx.generation,
        'orientations': tx.orientations,
        if (latest != null) 'viewport': latest.toJson(),
      });
    } else {
      tx.settlingFrameScheduled = false;
    }
  }

  void _completeTimeout(_PendingOrientationTx tx) {
    if (tx.completed || !identical(_pendingOrientation, tx)) return;
    tx.completed = true;
    tx.stabilityCheckToken++;
    _pendingOrientation = null;
    final latest = _currentViewport();
    tx.completer.complete(<String, dynamic>{
      'applied': false,
      'timedOut': true,
      'settled': false,
      'generation': tx.generation,
      'orientations': tx.orientations,
      if (latest != null) 'viewport': latest.toJson(),
    });
  }

  void _supersedePending(int supersededByGeneration) {
    final prev = _pendingOrientation;
    if (prev == null || prev.completed) return;
    prev.timeoutTimer?.cancel();
    prev.completed = true;
    prev.stabilityCheckToken++;
    _pendingOrientation = null;
    final latest = _currentViewport();
    if (!prev.completer.isCompleted) {
      prev.completer.complete(<String, dynamic>{
        'applied': false,
        'superseded': true,
        'settled': false,
        'generation': prev.generation,
        'supersededBy': supersededByGeneration,
        'orientations': prev.orientations,
        if (latest != null) 'viewport': latest.toJson(),
      });
    }
  }

  void _cancelPending() {
    final prev = _pendingOrientation;
    if (prev == null || prev.completed) return;
    prev.timeoutTimer?.cancel();
    prev.completed = true;
    prev.stabilityCheckToken++;
    _pendingOrientation = null;
    final latest = _currentViewport();
    if (!prev.completer.isCompleted) {
      prev.completer.complete(<String, dynamic>{
        'applied': false,
        'cancelled': true,
        'settled': false,
        'generation': prev.generation,
        'orientations': prev.orientations,
        if (latest != null) 'viewport': latest.toJson(),
      });
    }
  }

  Future<Map<String, dynamic>> setSystemUiMode(
    Map<String, dynamic> params,
  ) async {
    final reset = _parseDisplayOptionalBool(params['reset'], 'reset') ?? false;
    if (reset) {
      _restoreSystemUiMode();
      await _reapplySystemUiStyleIfOwned();
      return <String, dynamic>{'applied': false, 'reset': true};
    }

    final parsed = _parseSystemUiModeRequest(params);
    final owner = _claimSystemUiModeOwner(parsed.mode, parsed.overlays);
    owner.mode = parsed.mode;
    owner.overlays = parsed.overlays;
    if (!_isTopSystemUiModeOwner(owner)) {
      return <String, dynamic>{
        'applied': false,
        'queued': true,
        'mode': parsed.modeName,
      };
    }

    try {
      await _displayUi.setEnabledSystemUIMode(
        parsed.mode,
        overlays: parsed.overlays,
      );
      if (parsed.modeName != PocketPlatformSystemUiModes.immersiveSticky) {
        await _reapplySystemUiStyleIfOwned();
      }
      return <String, dynamic>{
        'applied': true,
        'mode': parsed.modeName,
        if (parsed.overlayNames != null) 'overlays': parsed.overlayNames,
      };
    } catch (_) {
      _restoreSystemUiMode();
      rethrow;
    }
  }

  void deactivate() {
    _cancelPending();
    _restoreOrientation();
    _restoreSystemUiMode();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelPending();
    _restoreOrientation();
    _restoreSystemUiMode();
    await _viewportSub?.cancel();
    _viewportSub = null;
  }

  _OrientationOwner _claimOrientationOwner(
    List<DeviceOrientation> orientations,
  ) {
    for (final owner in _orientationOwners) {
      if (identical(owner.token, _ownerToken)) return owner;
    }
    final owner = _OrientationOwner(
      token: _ownerToken,
      displayUi: _displayUi,
      orientations: orientations,
    );
    _orientationOwners.add(owner);
    return owner;
  }

  bool _isTopOrientationOwner(_OrientationOwner owner) =>
      _orientationOwners.isNotEmpty && identical(_orientationOwners.last, owner);

  void _restoreOrientation() {
    final index = _orientationOwners.indexWhere(
      (owner) => identical(owner.token, _ownerToken),
    );
    if (index < 0) return;
    final wasTop = index == _orientationOwners.length - 1;
    final removed = _orientationOwners.removeAt(index);
    if (!wasTop) return;
    if (_orientationOwners.isNotEmpty) {
      final next = _orientationOwners.last;
      unawaited(next.displayUi.setPreferredOrientations(next.orientations));
      return;
    }
    unawaited(
      removed.displayUi.setPreferredOrientations(const <DeviceOrientation>[]),
    );
  }

  _SystemUiModeOwner _claimSystemUiModeOwner(
    SystemUiMode mode,
    List<SystemUiOverlay>? overlays,
  ) {
    for (final owner in _systemUiModeOwners) {
      if (identical(owner.token, _ownerToken)) return owner;
    }
    final owner = _SystemUiModeOwner(
      token: _ownerToken,
      displayUi: _displayUi,
      mode: mode,
      overlays: overlays,
    );
    _systemUiModeOwners.add(owner);
    return owner;
  }

  bool _isTopSystemUiModeOwner(_SystemUiModeOwner owner) =>
      _systemUiModeOwners.isNotEmpty &&
      identical(_systemUiModeOwners.last, owner);

  void _restoreSystemUiMode() {
    final index = _systemUiModeOwners.indexWhere(
      (owner) => identical(owner.token, _ownerToken),
    );
    if (index < 0) return;
    final wasTop = index == _systemUiModeOwners.length - 1;
    final removed = _systemUiModeOwners.removeAt(index);
    if (!wasTop) return;
    if (_systemUiModeOwners.isNotEmpty) {
      final next = _systemUiModeOwners.last;
      unawaited(
        next.displayUi.setEnabledSystemUIMode(
          next.mode,
          overlays: next.overlays,
        ),
      );
      return;
    }
    unawaited(removed.displayUi.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  static Future<void> _defaultWaitNextFrame() {
    try {
      final completer = Completer<void>();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!completer.isCompleted) completer.complete();
      });
      SchedulerBinding.instance.scheduleFrame();
      return completer.future;
    } catch (_) {
      return Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }
}
