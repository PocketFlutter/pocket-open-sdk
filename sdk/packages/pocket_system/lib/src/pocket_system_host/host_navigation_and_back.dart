part of '../pocket_system_host.dart';

extension _PocketSystemHostNavigation on _PocketSystemHostState {
  bool get _lifecycleResumed =>
      _lifecycleState == null || _lifecycleState == AppLifecycleState.resumed;

  bool get _catalogMatchesMountedGeneration =>
      widget.catalogLoader == null ||
      (_catalogReady &&
          _catalogGeneration != null &&
          _catalogGeneration == _systemUIInstance.session.generation);

  Future<bool> _requestBack() {
    final gesture = _backGesture;
    if (gesture != null) {
      _updateBackGesture(<String, dynamic>{
        ...gesture.start,
        'phase': 'cancel',
      });
    }
    final active = _activeBackRequest;
    if (active != null) return active;
    late final Future<bool> tracked;
    tracked = _dispatchBackRequest().whenComplete(() {
      if (identical(_activeBackRequest, tracked)) _activeBackRequest = null;
    });
    _activeBackRequest = tracked;
    return tracked;
  }

  Future<bool> _beginBackGesture(
    Map<String, dynamic> input, {
    bool skipFocusedChild = false,
  }) async {
    final previous = _backGesture;
    if (previous != null) {
      _updateBackGesture(<String, dynamic>{
        ...previous.start,
        'phase': 'cancel',
      });
    }
    if (_disposed || !_catalogMatchesMountedGeneration) return false;
    final focused = _focusedBackInputRuntime;
    final gesture = _NativeBackGesture(Map<String, dynamic>.of(input), focused);
    _backGesture = gesture;
    final targets = <_RuntimeInstance>[
      // A guest with no registered interactive handler cannot answer start.
      // Skip the timeout and let SystemUI preview its existing app-call stack.
      if (!skipFocusedChild &&
          focused != null &&
          focused.backGestureGeneration == focused.session.generation)
        focused,
      _systemUIInstance,
    ];
    for (final target in targets) {
      final generation = target.session.generation;
      final handled = await _sendBackGestureStart(target, input);
      if (!identical(_backGesture, gesture)) {
        if (handled &&
            _isCurrent(target) &&
            target.session.generation == generation) {
          target.session.controller.send(
            method: _nativeBackGestureEvent,
            params: <String, dynamic>{...input, 'phase': 'cancel'},
          );
        }
        return true; // A superseded contact must never close a newer page.
      }
      if (!_isCurrent(target) ||
          target.session.generation != generation ||
          !_backInputFocusMatches(gesture) ||
          _disposed) {
        if (handled &&
            _isCurrent(target) &&
            target.session.generation == generation) {
          target.session.controller.send(
            method: _nativeBackGestureEvent,
            params: <String, dynamic>{...input, 'phase': 'cancel'},
          );
        }
        _backGesture = null;
        return true;
      }
      // Also retires a start whose response arrived after the time budget.
      if (!handled && _lifecycleResumed && _hostActive) {
        target.session.controller.send(
          method: _nativeBackGestureEvent,
          params: <String, dynamic>{...input, 'phase': 'cancel'},
        );
        continue;
      }
      if (!handled) {
        continue;
      }
      gesture.target = target;
      gesture.generation = generation;
      final latest = gesture.latest;
      if (latest != null) _updateBackGesture(latest);
      return true;
    }
    if (identical(_backGesture, gesture)) _backGesture = null;
    return !_lifecycleResumed || gesture.latest?['phase'] == 'cancel';
  }

  void _updateBackGesture(Map<String, dynamic> input) {
    final gesture = _backGesture;
    if (gesture == null || input['gestureId'] != gesture.start['gestureId'])
      return;
    input = <String, dynamic>{...gesture.latest ?? gesture.start, ...input};
    gesture.latest = input;
    final target = gesture.target;
    if (target == null) {
      return; // Coalesce movement while start is negotiated.
    }
    if (_disposed ||
        !_isCurrent(target) ||
        target.session.generation != gesture.generation ||
        !_backInputFocusMatches(gesture)) {
      if (!_disposed &&
          _isCurrent(target) &&
          target.session.generation == gesture.generation) {
        target.session.controller.send(
          method: _nativeBackGestureEvent,
          params: <String, dynamic>{...input, 'phase': 'cancel'},
        );
      }
      _backGesture = null;
      return;
    }
    target.session.controller.send(
      method: _nativeBackGestureEvent,
      params: input,
    );
    if (input['phase'] == 'end' || input['phase'] == 'cancel')
      _backGesture = null;
  }

  void _watchBackGestureRegistration(_RuntimeInstance instance) {
    String? forwardedGestureId;
    double forwardedInitialLeft = 0.0;
    double forwardedPeakDx = 0.0;
    instance.session.addEventListener((event) {
      if (!_isCurrent(instance)) return;
      if (event.method == _nativeBackGestureReadyEvent &&
          event.params['ready'] is bool) {
        instance.backGestureGeneration = event.params['ready'] == true
            ? instance.session.generation
            : null;
        return;
      }
      if (event.method == _nativeBackGestureForwardEvent &&
          !identical(instance, _systemUIInstance) &&
          identical(_focusedBackInputRuntime, instance)) {
        final gestureId = event.params['gestureId'];
        final phase = event.params['phase'];
        if (gestureId is! String || gestureId.isEmpty || phase is! String) {
          return;
        }
        if (phase == 'start') {
          forwardedGestureId = gestureId;
          forwardedInitialLeft = instance.compositorBounds?.left ?? 0.0;
          final startDx = event.params['dx'] is num
              ? math.max(0.0, (event.params['dx'] as num).toDouble())
              : 0.0;
          forwardedPeakDx = startDx;
          unawaited(
            _beginBackGesture(
              Map<String, dynamic>.of(event.params),
              skipFocusedChild: true,
            ),
          );
          return;
        }
        if (forwardedGestureId != gestureId) return;
        final shiftX =
            (instance.compositorBounds?.left ?? 0.0) - forwardedInitialLeft;
        final rawDx = event.params['dx'] is num
            ? (event.params['dx'] as num).toDouble()
            : 0.0;
        final width = event.params['width'] is num
            ? math.max(1.0, (event.params['width'] as num).toDouble())
            : 390.0;
        final velocity = event.params['velocity'] is num
            ? (event.params['velocity'] as num).toDouble()
            : 0.0;
        final effectiveDx = math.max(0.0, rawDx + shiftX);
        forwardedPeakDx = math.max(forwardedPeakDx, effectiveDx);
        final effectiveProgress = (effectiveDx / width).clamp(0.0, 1.0);
        final adjusted = <String, dynamic>{
          ...event.params,
          'dx': effectiveDx,
          'progress': effectiveProgress,
        };
        if (phase == 'end' && shiftX.abs() > 0.5) {
          final reversed =
              effectiveDx < forwardedPeakDx - 10.0 || velocity < -60.0;
          if (reversed) {
            adjusted['commit'] = false;
          } else if (effectiveProgress > 0.5 ||
              (effectiveDx >= 24.0 && velocity >= 260.0) ||
              (effectiveDx + velocity * 0.22 > width * 0.45 &&
                  velocity >= 180.0)) {
            adjusted['commit'] = true;
          }
        }
        if (phase == 'end' || phase == 'cancel') {
          forwardedGestureId = null;
          forwardedPeakDx = 0.0;
        }
        _updateBackGesture(adjusted);
      }
    });
  }

  _RuntimeInstance? get _focusedBackInputRuntime {
    for (final instance in _applications.values) {
      if (instance.compositorVisible && instance.compositorFocused)
        return instance;
    }
    return null;
  }

  bool _backInputFocusMatches(_NativeBackGesture gesture) {
    final focused = _focusedBackInputRuntime;
    return identical(focused, gesture.focused) &&
        (focused == null ||
            focused.session.generation == gesture.focusedGeneration);
  }

  Future<bool> _sendBackGestureStart(
    _RuntimeInstance target,
    Map<String, dynamic> input,
  ) async {
    if (!_isCurrent(target) ||
        target.closing ||
        !target.firstFrameReady ||
        target.session.failure != null ||
        !target.session.controller.isReady)
      return false;
    final session = target.session;
    final generation = session.generation;
    final response = Completer<bool>();
    void listener(PocketEvent event) {
      if (event.method == _nativeBackGestureResponseEvent &&
          event.params['gestureId'] == input['gestureId'] &&
          event.params['handled'] is bool &&
          session.generation == generation &&
          _isCurrent(target) &&
          !response.isCompleted) {
        response.complete(event.params['handled'] as bool);
      }
    }

    session.addEventListener(listener);
    try {
      if (!session.controller.send(
        method: _nativeBackGestureEvent,
        params: input,
      ))
        return false;
      return await response.future.timeout(
        _nativeBackRequestTimeout,
        onTimeout: () {
          return false;
        },
      );
    } catch (error) {
      return false;
    } finally {
      session.removeEventListener(listener);
    }
  }

  Future<bool> _dispatchBackRequest() async {
    if (_disposed || !_catalogMatchesMountedGeneration) {
      debugPrint(
        '[PocketBack] dispatch skipped: disposed=$_disposed '
        'catalogReady=$_catalogMatchesMountedGeneration',
      );
      return false;
    }
    final systemGeneration = _systemUIInstance.session.generation;
    _RuntimeInstance? focusedChild;
    for (final instance in _applications.values) {
      if (instance.compositorVisible && instance.compositorFocused) {
        focusedChild = instance;
      }
    }
    if (focusedChild != null) {
      final childGeneration = focusedChild.session.generation;
      if (await _sendBackRequest(focusedChild)) return true;
      if (!_isCurrent(focusedChild) ||
          focusedChild.session.generation != childGeneration) {
        return true;
      }
      if (_disposed ||
          !mounted ||
          !_isCurrent(_systemUIInstance) ||
          _systemUIInstance.session.generation != systemGeneration) {
        return true;
      }
    }
    // SystemUI owns the app invocation stack and is the fallback when the
    // focused child has no in-page route to pop.
    final systemHandled = await _sendBackRequest(_systemUIInstance);
    if (_disposed ||
        !mounted ||
        !_isCurrent(_systemUIInstance) ||
        _systemUIInstance.session.generation != systemGeneration) {
      return true;
    }
    return systemHandled;
  }

  Future<bool> _sendBackRequest(_RuntimeInstance target) async {
    if (!_isCurrent(target) ||
        target.closing ||
        !target.firstFrameReady ||
        target.session.failure != null ||
        !target.session.controller.isReady) {
      debugPrint(
        '[PocketBack] target skipped: id=${target.instanceId} '
        'appId=${target.appId} firstFrameReady=${target.firstFrameReady} '
        'ready=${target.session.controller.isReady}',
      );
      return false;
    }
    final session = target.session;
    final generation = session.generation;
    final requestId = 'native-back-${++_nextBackRequestId}';
    final response = Completer<bool>();
    late final PocketSessionEventListener listener;
    listener = (event) {
      if (event.method != _nativeBackResponseEvent ||
          event.params['requestId'] != requestId ||
          event.params['handled'] is! bool ||
          session.generation != generation ||
          !_isCurrent(target)) {
        return;
      }
      if (!response.isCompleted) {
        response.complete(event.params['handled'] as bool);
      }
    };
    session.addEventListener(listener);
    try {
      final accepted = session.controller.send(
        method: _nativeBackRequestEvent,
        params: <String, dynamic>{
          'requestId': requestId,
          'deadlineAtMs':
              DateTime.now().millisecondsSinceEpoch +
              _nativeBackRequestTimeout.inMilliseconds,
        },
      );
      if (!accepted) {
        debugPrint(
          '[PocketBack] send rejected: id=${target.instanceId} '
          'requestId=$requestId',
        );
        return false;
      }
      var timedOut = false;
      final handled = await response.future.timeout(
        _nativeBackRequestTimeout,
        onTimeout: () {
          timedOut = true;
          return false;
        },
      );
      debugPrint(
        '[PocketBack] reply: id=${target.instanceId} appId=${target.appId} '
        'requestId=$requestId handled=$handled timeout=$timedOut',
      );
      return handled &&
          !_disposed &&
          mounted &&
          session.generation == generation &&
          _isCurrent(target);
    } finally {
      session.removeEventListener(listener);
    }
  }

  void _updateNativeExitRouteListeners(TransitionRoute<dynamic>? nextRoute) {
    if (identical(_observedNativeExitRoute, nextRoute)) return;
    _observedNativeExitRoute?.animation?.removeListener(_syncHostState);
    _observedNativeExitRoute?.secondaryAnimation?.removeListener(_syncHostState);
    _observedNativeExitRoute = nextRoute;
    _observedNativeExitRoute?.animation?.addListener(_syncHostState);
    _observedNativeExitRoute?.secondaryAnimation?.addListener(_syncHostState);
  }

  void _flushOccludedStateIfReady() {
    if (_isCurrent(_systemUIInstance) &&
        _systemUIInstance.firstFrameReady &&
        _systemUIInstance.session.failure == null &&
        _systemUIInstance.session.controller.isReady) {
      final generation = _systemUIInstance.session.generation;
      if (_reportedOccludedGeneration != generation ||
          _lastReportedOccludedValue != _routeOccluded) {
        _reportedOccludedGeneration = generation;
        _lastReportedOccludedValue = _routeOccluded;
        _systemUIInstance.session.controller.send(
          method: 'system.host.occluded',
          params: <String, dynamic>{'occluded': _routeOccluded},
        );
      }
    }
  }

  void _syncHostState() {
    if (_disposed || !mounted) return;
    final route = ModalRoute.of(context);
    final outerRoute = widget.nativeExitRoute;
    final tickerEnabled = TickerMode.of(context);
    final occludedByRoute =
        (route != null && !route.isCurrent) ||
        (outerRoute != null && !outerRoute.isCurrent);
    final occludedActive = _hostActive || tickerEnabled;
    final bool nextOccluded;
    final bool nextHostActive;
    if (widget.active && occludedByRoute && occludedActive) {
      nextOccluded = true;
      nextHostActive = true;
    } else {
      nextOccluded = false;
      nextHostActive = widget.active && tickerEnabled;
    }
    final activeChanged = _hostActive != nextHostActive;
    final occludedChanged = _routeOccluded != nextOccluded;
    if (!activeChanged && !occludedChanged) {
      _flushOccludedStateIfReady();
      return;
    }
    _hostActive = nextHostActive;
    _routeOccluded = nextOccluded;
    final gesture = _backGesture;
    if ((!nextHostActive || nextOccluded) && gesture != null) {
      _updateBackGesture(<String, dynamic>{
        ...gesture.start,
        'phase': 'cancel',
      });
    }
    _evictExpiredPlatformInstances();
    _flushOccludedStateIfReady();
    if (activeChanged) {
      _applyForeground(_systemUIInstance);
      for (final instance in _applications.values.toList(growable: false)) {
        _applyForeground(instance);
      }
      _emitHostLifecycleToSystemUI(_hostActive ? 'active' : 'inactive');
    }
    _publishFacts();
  }

  Widget? _buildCompositorSurface(PocketCompositorSlot slot) {
    if (!_catalogMatchesMountedGeneration) return null;
    final appId = _surfaceAppIds[slot.surfaceHandle];
    if (appId == null) return null;
    _RuntimeInstance? instance;
    for (final candidate in _applications.values) {
      if (candidate.appId == appId) {
        instance = candidate;
        break;
      }
    }
    if (instance == null || !_isCurrent(instance)) return null;
    _observeCompositorSlot(instance, slot);
    final simulated = instance.simulatedDisplay.value;
    return PocketGuestSession(
      key: instance.guestKey,
      config: instance.config,
      session: instance.session,
      inputEnabled: !_routeOccluded && slot.visible && slot.focused,
      enableSceneCapture: instance.session.hasConfiguredCapability(
        _platformImagesCaptureCapability,
      ),
      viewport: simulated?.viewport,
      viewportScale: simulated == null ? slot.viewportScale : null,
      simulatedSafeArea: simulated?.safeArea,
      simulatedReservedRegions: simulated?.reservedRegions,
      simulatedDisplayListenable: instance.simulatedDisplay,
      geometryRevision: instance.compositorGeometryRevision,
      compositorBounds: slot.bounds,
      compositorViewport: slot.logicalViewport,
      preserveCompositorDisplayGeometry: slot.preserveDisplayGeometry,
      onFirstFrame: () => _onFirstFrame(instance!),
    );
  }

  void _observeCompositorSlot(
    _RuntimeInstance instance,
    PocketCompositorSlot slot,
  ) {
    final visible = slot.visible && !slot.visibleClip.isEmpty;
    final focused = visible && slot.focused;
    final geometryChanged =
        instance.compositorBounds != slot.bounds ||
        instance.compositorVisibleClip != slot.visibleClip ||
        instance.compositorLogicalViewport != slot.logicalViewport;
    if (!geometryChanged &&
        instance.compositorVisible == visible &&
        instance.compositorFocused == focused) {
      return;
    }
    final activityChanged =
        instance.compositorVisible != visible ||
        instance.compositorFocused != focused;
    final anchoredPureTranslation =
        slot.preserveDisplayGeometry &&
        !activityChanged &&
        instance.compositorBounds != null &&
        instance.compositorBounds!.size == slot.bounds.size &&
        instance.compositorLogicalViewport == slot.logicalViewport;
    if (geometryChanged) {
      // A child PocketView's RenderBox can move without changing constraints.
      // Carry the physical slot and logical parent viewport so fullscreen
      // compositor children can keep environmental display facts anchored
      // while their bounds animate. Pure translations of a fullscreen slot
      // retain the anchored display facts without forcing per-frame reports.
      if (!anchoredPureTranslation) {
        instance.compositorGeometryRevision++;
      }
      instance.compositorBounds = slot.bounds;
      instance.compositorVisibleClip = slot.visibleClip;
      instance.compositorLogicalViewport = slot.logicalViewport;
    }
    instance.compositorVisible = visible;
    instance.compositorFocused = focused;
    if (visible) {
      _checkFirstVisibleFrame(instance);
    }
    // Slot coordinates are consumed by the child view above. Public facts
    // carry visibility and focus, so a moving slot cannot change them.
    if (!activityChanged) return;
    final generation = instance.session.generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrent(instance) ||
          instance.session.generation != generation ||
          instance.compositorVisible != visible ||
          instance.compositorFocused != focused) {
        return;
      }
      if (_evictIfPlatformPermitExpired(instance)) return;
      _applyForeground(instance);
      _publishFacts();
    });
  }

  _RuntimeInstance? _instanceFor(String instanceId) {
    if (instanceId == _systemInstanceId) return _systemUIInstance;
    return _applications[instanceId];
  }

  void _validateHostConfiguration(
    PocketAppConfig systemUI,
    Map<String, PocketAppConfig> applications,
  ) {
    if (widget.maxInstances < 1) {
      throw ArgumentError.value(
        widget.maxInstances,
        'maxInstances',
        'must be at least one for the resident SystemUI instance',
      );
    }
    if (widget.platformEnv.isEmpty ||
        widget.platformEnv.trim() != widget.platformEnv ||
        widget.platformEnv.contains('/') ||
        widget.platformEnv.contains('\\') ||
        widget.platformEnv.contains('\u0000')) {
      throw ArgumentError.value(
        widget.platformEnv,
        'platformEnv',
        'must be a trimmed non-empty safe policy token',
      );
    }
    if (widget.platformChannel.isEmpty ||
        widget.platformChannel.trim() != widget.platformChannel ||
        widget.platformChannel.contains('/') ||
        widget.platformChannel.contains('\\') ||
        widget.platformChannel.contains('\u0000')) {
      throw ArgumentError.value(
        widget.platformChannel,
        'platformChannel',
        'must be a trimmed non-empty safe policy token',
      );
    }
    systemUI.validate();
    if (applications.containsKey(systemUI.appId)) {
      throw ArgumentError.value(
        systemUI.appId,
        'applications',
        'must not contain the trusted SystemUI app ID',
      );
    }
    for (final appId in systemUI.compositorSurfaces.keys) {
      if (!applications.containsKey(appId)) {
        throw ArgumentError.value(
          appId,
          'systemUI.compositorSurfaces',
          'registry keys must be trusted child app IDs',
        );
      }
    }
    for (final entry in applications.entries) {
      entry.value.validate();
      if (entry.key != entry.value.appId) {
        throw ArgumentError.value(
          entry.key,
          'applications',
          'map keys must match each PocketAppConfig.appId',
        );
      }
      if (entry.value.compositorSurfaces.isNotEmpty) {
        throw ArgumentError.value(
          entry.key,
          'applications',
          'only the trusted SystemUI config may supply the compositor registry',
        );
      }
      if (entry.value.additionalCapabilities.contains(
        _compositorSurfacesCapability,
      )) {
        throw ArgumentError.value(
          entry.key,
          'applications',
          'only the trusted SystemUI receives the compositor capability',
        );
      }
    }
    if (widget.initialLaunch case final launch?) {
      launch.validate(
        systemUIAppId: systemUI.appId,
        applications: widget.catalogLoader == null ? applications : null,
      );
    }
  }

  bool _sameApplications(
    Map<String, PocketAppConfig> left,
    Map<String, PocketAppConfig> right,
  ) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
  }
}
