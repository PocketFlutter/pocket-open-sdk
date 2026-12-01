part of '../pocket_view.dart';

extension _PocketViewStateKeyboardAndLayout on _PocketViewState {
  void _cancelScheduledWake() {
    _idleWakeTimer?.cancel();
    _idleWakeTimer = null;
  }

  void _wakeTicker() {
    // Guest events are delivered after the native frame has already captured
    // its scheduling snapshot. If one of those callbacks publishes more work,
    // the current ticker callback cannot consume it; remember to keep one
    // following guest turn alive instead of parking on the stale snapshot.
    if (_deliveringGuestOutput) _workPublishedDuringGuestOutput = true;
    _cancelScheduledWake();
    if (_isDisposed || !_effectiveActive || !mounted || _runtime == null)
      return;
    final ticker = _ticker;
    if (ticker == null) {
      // Startup callbacks such as onReady/controller responses can dispatch
      // work before the ticker has been created. Preserve that direct wake.
      _wakePendingUntilTickerCreated = true;
      return;
    }
    if (!ticker.isActive) {
      if (_idleStartedAt != null) _resumedFromIdle = true;
      ticker.start();
    }
  }

  bool get _effectiveActive =>
      widget.active && _controller.appActive && !_lifecyclePaused;

  int? _keyboardButtonFor(LogicalKeyboardKey key) {
    return widget.keyboardButtonMap[key] ?? _PocketViewState._defaultKeyboardButtonMap[key];
  }

  int _keyboardButtonsForPressedKeys() {
    var buttons = 0;
    for (final key in _pressedKeyboardKeys) {
      buttons |= _keyboardButtonFor(key) ?? 0;
    }
    return buttons;
  }

  void _syncKeyboardButtons() {
    final next = _keyboardButtonsForPressedKeys();
    _controller._setKeyboardButtons(next);
  }

  /// Raw mode: forward the key edge to the guest instead of the button mask.
  ///
  /// Printable keys (without Control/Meta) are returned as ignored so the
  /// platform IME still receives them; everything else is handled so Flutter
  /// focus traversal and shortcuts cannot steal it. While a composition is
  /// active the IME owns key presses: only key-up edges are forwarded.
  KeyEventResult _handleRawTextKey(KeyEvent event) {
    final client = _rawTextClient;
    if (client == null) return KeyEventResult.ignored;
    final composing = client.isComposing;
    final modifiers = pocketRawTextModifiers();
    final physical = event.physicalKey;
    // keyDown decides the name; repeat and keyUp reuse it. KeyUpEvent never
    // carries a character, so recomputing would turn "A" into "a" and leave a
    // guest that tracks held keys with a stuck key.
    final String key;
    if (event is KeyDownEvent) {
      key = pocketRawKeyName(event.logicalKey, event.character);
      _rawKeyNames[physical] = key;
    } else {
      key =
          _rawKeyNames[physical] ??
          pocketRawKeyName(event.logicalKey, event.character);
      if (event is KeyUpEvent) _rawKeyNames.remove(physical);
    }
    final control = (modifiers & pocketTextModifierControl) != 0;
    final alt = (modifiers & pocketTextModifierAlt) != 0;
    final meta = (modifiers & pocketTextModifierMeta) != 0;
    final character = event.character;
    final characterPrintable =
        character != null &&
        character.isNotEmpty &&
        character.runes.every(
          (r) => r >= 0x20 && r != 0x7f && !(r >= 0x80 && r < 0xa0),
        );
    // Windows/Linux report AltGr as Control+Alt: the platform produced text,
    // so it belongs to the IME.
    final altGr = control && alt && !meta && characterPrintable;
    final plain =
        !control &&
        !meta &&
        (characterPrintable ||
            (key.runes.length == 1 && key.codeUnitAt(0) >= 0x20));
    final isPrintable = altGr || plain;
    if (!composing || event is KeyUpEvent) {
      if (event is KeyDownEvent && key == 'Enter') {
        client.suppressNextNewline();
      } else if (event is KeyUpEvent && key == 'Enter') {
        client.cancelNewlineSuppression();
      }
      _sendRawText(
        () => _controller.sendTextEvent(
          kind: event is KeyUpEvent ? 'keyUp' : 'keyDown',
          key: key,
          repeat: event is KeyRepeatEvent,
          modifiers: modifiers,
        ),
      );
    }
    if (composing || isPrintable) return KeyEventResult.ignored;
    return KeyEventResult.handled;
  }

  void _sendRawText(bool Function() send) {
    try {
      send();
    } catch (error, stack) {
      // A rejected event (queue full, malformed) is dropped, never retried.
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'pocket_flutter',
          context: ErrorDescription('while delivering raw text input'),
        ),
      );
      widget.onError?.call(error);
    }
  }

  KeyEventResult _handleKeyboardEvent(FocusNode node, KeyEvent event) {
    if (_rawTextInputId != null &&
        widget.rawTextInputEnabled &&
        widget.inputEnabled &&
        _effectiveActive &&
        _textInputFocusNode?.hasFocus != true) {
      return _handleRawTextKey(event);
    }
    if (!widget.keyboardInputEnabled ||
        !widget.inputEnabled ||
        !_effectiveActive ||
        _rawTextInputId != null ||
        _textInputFocusNode?.hasFocus == true) {
      return KeyEventResult.ignored;
    }
    final mask = _keyboardButtonFor(event.logicalKey);
    if (mask == null) return KeyEventResult.ignored;
    if (event is KeyUpEvent) {
      _pressedKeyboardKeys.remove(event.logicalKey);
    } else {
      // KeyRepeatEvent is deliberately idempotent. Guest button actions derive
      // pressed/released edges from adjacent frame samples, so repeating a key
      // must not synthesize an extra edge or allocate a host-side queue.
      _pressedKeyboardKeys.add(event.logicalKey);
    }
    _syncKeyboardButtons();
    return KeyEventResult.handled;
  }

  void _clearKeyboardButtons() {
    _pressedKeyboardKeys.clear();
    _controller._setKeyboardButtons(0);
  }

  Widget _wrapKeyboardInput(Widget child) {
    if (!widget.keyboardInputEnabled && !widget.rawTextInputEnabled) {
      return child;
    }
    return Focus(
      key: const ValueKey<String>('pocket-keyboard-focus'),
      focusNode: _keyboardFocusNode,
      autofocus: widget.keyboardAutofocus,
      canRequestFocus: true,
      onFocusChange: (focused) {
        if (!focused) {
          _clearKeyboardButtons();
          _rawKeyNames.clear();
          if (_rawTextInputId != null) {
            // Defer: focus listeners run while the manager iterates.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  _rawTextInputId != null &&
                  !_keyboardFocusNode.hasFocus) {
                _dismissRawTextInput(reason: 'blur');
              }
            });
          }
        }
      },
      onKeyEvent: _handleKeyboardEvent,
      child: child,
    );
  }

  void _beginInvalidationBatch() {
    _invalidationBatchDepth++;
  }

  void _endInvalidationBatch() {
    if (_invalidationBatchDepth == 0) return;
    _invalidationBatchDepth--;
    if (_invalidationBatchDepth != 0) return;
    final scenePending = _sceneInvalidationPending;
    final editorPending = _editorInvalidationPending;
    _sceneInvalidationPending = false;
    _editorInvalidationPending = false;
    if (_isDisposed) return;
    if (scenePending) {
      _sceneRevision.value++;
      // A scene rebuild recreates the editor ValueListenableBuilder with the
      // current fields, so avoid a second editor-only build for this turn.
      return;
    }
    if (editorPending) _editorRevision.value++;
  }

  void _markSceneNeedsBuild() {
    if (_isDisposed) return;
    if (_invalidationBatchDepth != 0) {
      _sceneInvalidationPending = true;
      return;
    }
    _sceneRevision.value++;
  }

  void _markEditorNeedsBuild() {
    if (_isDisposed) return;
    if (_invalidationBatchDepth != 0) {
      _editorInvalidationPending = true;
      return;
    }
    _editorRevision.value++;
  }

  void _syncRenderDevicePixelRatio() {
    final ratio = View.maybeOf(context)?.devicePixelRatio;
    if (ratio == null || !ratio.isFinite || ratio <= 0) return;
    final previous = _renderDevicePixelRatio;
    _renderDevicePixelRatio = ratio;
    // View.of depends on FlutterView identity, not individual metrics. A
    // retained scene needs an explicit refresh when only the pixel grid
    // changes; keyboard metrics at the same DPR must keep the scene intact.
    if (previous != null && previous != ratio) _markSceneNeedsBuild();
  }

  void _onSystemFontsChangedImpl() {
    _refreshHostFontsNow();
  }

  void _onOwnedRecordingFinishedImpl() {
    if (_isDisposed || !_deferredViewHostFontRefresh) return;
    _deferredViewHostFontRefresh = false;
    // The owned FfiPocketRuntime already has an after-finish listener that
    // applies its deferred host metrics. This listener only invalidates the
    // view's TextPainter cache and schedules a frame; syncing here as well
    // would replace the same native callbacks twice for one font change.
    PocketHostFontMetrics.clearCache();
    _textLayoutCache.clear();
    _markSceneNeedsBuild();
    _wakeTicker();
  }

  bool _refreshHostFontsNow() {
    if (_isDisposed) return false;
    final runtime = _runtime;
    if (runtime is FfiPocketRuntime &&
        runtime.isHostFontRefreshDeferredForRecording) {
      _deferredViewHostFontRefresh = true;
      syncPocketHostFonts(
        runtime,
        fontFamilyFallback: widget.fontFamilyFallback,
      );
      return false;
    }
    _deferredViewHostFontRefresh = false;
    PocketHostFontMetrics.clearCache();
    _textLayoutCache.clear();
    var synced = false;
    if (runtime != null) {
      synced = syncPocketHostFonts(
        runtime,
        fontFamilyFallback: widget.fontFamilyFallback,
      );
    }
    _markSceneNeedsBuild();
    if (synced) _wakeTicker();
    return synced;
  }

  Future<void> _startDisplayGeometry() async {
    if (_displayGeometryStarted || !mounted) return;
    _displayGeometryStarted = true;
    try {
      final snapshot = await _displayGeometry.start(
        onUpdate: _displayGeometryListener,
      );
      if (!mounted) return;
      _displayGeometrySnapshot = snapshot;
      _scheduleSafeAreaReport();
      _scheduleAccessibilityPreferencesReport();
    } catch (_) {
      // The bridge is optional. Keep the normal safe-area contract when a
      // host has no ReservedRegion provider or the channel is unavailable.
      if (mounted) _scheduleSafeAreaReport();
    }
  }

  void _onDisplayGeometryUpdate(PocketDisplayGeometrySnapshot snapshot) {
    if (!mounted) return;
    _displayGeometrySnapshot = snapshot;
    _scheduleSafeAreaReport();
    _scheduleAccessibilityPreferencesReport();
  }

  Future<void> _stopDisplayGeometry() async {
    try {
      await _displayGeometry.stop(onUpdate: _displayGeometryListener);
    } catch (_) {
      // Geometry is optional and disposal must not surface a late channel
      // failure as an unhandled Future.
    }
  }

  void _onControllerActivityChanged() {
    if (!mounted) return;
    _syncGuestActivity();
  }

  void _syncGuestActivity() {
    if (_effectiveActive) {
      _resumeGuestForActivity();
    } else {
      _pauseGuestForActivity();
    }
  }

  /// Stops every source of guest advancement for a hidden surface. The
  /// scheduler pause is also sent to native so QuickJS timer deadlines do not
  /// accumulate while Flutter has no ticker.
  void _pauseGuestForActivity() {
    final runtime = _runtime;
    _cancelPointerSequences();
    _cancelScheduledWake();
    _ticker?.stop();
    _lastSchedulerTimestamp = null;
    _wakePendingUntilTickerCreated = false;
    _idleStartedAt = null;
    _resumedFromIdle = false;
    _resetPerformanceWindow();
    if (runtime != null) pocketSetSchedulerPaused(runtime, true);
    _dismissTextInput(reason: 'inactive', rebuild: false);
    for (final entry in _videos.entries) {
      _videoDesiredPlayback[entry.key] ??= entry.value.value.isPlaying;
      unawaited(_applyVideoPlayback(entry.key, entry.value));
    }
  }

  /// Resumes only when both public visibility gates and the OS lifecycle allow
  /// it. Hidden messages are flushed in order on this owner isolate before a
  /// single guest turn; no hidden wall-clock time is added to its delta.
  void _resumeGuestForActivity() {
    final runtime = _runtime;
    if (runtime == null || !_effectiveActive || !mounted) return;
    pocketSetSchedulerPaused(runtime, false);
    final desiredViewport = _desiredRuntimeViewport;
    if (_isUsableSize(desiredViewport) &&
        (desiredViewport!.width != _frame.width ||
            desiredViewport.height != _frame.height)) {
      _scheduleResize(desiredViewport);
    }
    if (_loading) return;
    try {
      _controller._flushPendingMessages();
    } catch (error) {
      _failRuntime(error);
      return;
    }
    _lastSchedulerTimestamp = null;
    _refreshHz = _readRefreshRate();
    _firstFrameDeltaMs = 1000.0 / _refreshHz;
    _resetPerformanceWindow();
    final ticker = _ticker ??= createTicker(_onTick);
    _wakePendingUntilTickerCreated = false;
    if (!ticker.isActive) ticker.start();
    for (final entry in _videos.entries) {
      unawaited(_applyVideoPlayback(entry.key, entry.value));
    }
  }

  bool _isUsableSize(Size? size) {
    return size != null &&
        size.width.isFinite &&
        size.height.isFinite &&
        size.width > 0 &&
        size.height > 0;
  }

  bool get _projectsViewport =>
      widget.viewportReferenceWidth != null || widget.viewportScale != null;

  double _projectionScaleForHostWidth(double hostWidth) {
    final scale =
        widget.viewportScale ??
        (widget.viewportReferenceWidth == null
            ? 1.0
            : hostWidth / widget.viewportReferenceWidth!);
    return scale.isFinite && scale > 0 ? scale : 1.0;
  }

  Size? get _desiredRuntimeViewport {
    final viewport = widget.viewport;
    if (viewport != null) return viewport;
    final host = _hostConstraints;
    if (host == null) return null;
    final scale = _projectionScaleForHostWidth(host.width);
    return Size(
      widget.viewportReferenceWidth ?? host.width / scale,
      host.height / scale,
    );
  }

  Size _liveCanvasSize(double hostWidth) =>
      Size(_frame.width, _frame.height) *
      _projectionScaleForHostWidth(hostWidth);

  void _scheduleStartIfReady() {
    if (_started || !mounted) return;
    // A self-owned runtime needs a real bounded host to establish its
    // logical viewport when no fixed preview size was requested. An injected
    // runtime already owns its viewport and can start immediately.
    if (widget.runtime == null &&
        widget.viewport == null &&
        !_isUsableSize(_desiredRuntimeViewport)) {
      return;
    }
    _started = true;
    // LayoutBuilder invokes this method from its layout callback. Starting a
    // self-owned runtime inline is normally harmless, but a synchronous FFI
    // admission failure (for example, a stale native ABI) reaches _start's
    // catch before the first await and would call setState during build. Keep
    // the one-shot _started gate, but enter the async startup after layout so
    // both success and failure publish outside the build/layout phase. The
    // callback reads the current host constraints, so a resize before it runs
    // still uses the latest viewport without another startup state flag.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isDisposed) return;
      unawaited(_start());
    });
  }

  void _observeConstraints(BoxConstraints constraints) {
    if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) return;
    final next = Size(constraints.maxWidth, constraints.maxHeight);
    if (!_isUsableSize(next) || _hostConstraints == next) return;
    final wasKnown = _hostConstraints != null;
    _hostConstraints = next;
    _scheduleSafeAreaReport();
    if (!wasKnown) {
      _scheduleStartIfReady();
      return;
    }
    if (widget.runtime == null &&
        widget.viewport == null &&
        _runtime != null &&
        !_resizeUnavailable) {
      final viewport = _desiredRuntimeViewport;
      if (_isUsableSize(viewport)) _scheduleResize(viewport!);
    }
  }

  void _scheduleResize(Size size) {
    _pendingResize = size;
    if (_resizeScheduled) return;
    _resizeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resizeScheduled = false;
      final next = _pendingResize;
      _pendingResize = null;
      if (!mounted || next == null) return;
      unawaited(_resizeRuntime(next));
    });
  }

  void _setStartupProgress(PocketStartupProgress progress) {
    if (!mounted || _isDisposed || _error != null) return;
    if (_startupProgress == progress) return;
    _startupProgress = progress;
    // _loading can briefly be false while startup synchronously publishes
    // display.geometry. Do not schedule a build in that gap: the first Guest
    // frame must stay behind the existing gate until its geometry frame and
    // any referenced resources have been applied.
    if (_loading) _setViewState(() {});
  }

  void _setStartupResourceProgress(
    PocketStartupStage stage,
    int decoded,
    int total,
  ) {
    _setStartupProgress(
      PocketStartupProgress(
        stage: stage,
        resourcesDecoded: decoded,
        resourcesTotal: total,
      ),
    );
  }

  Future<void> _flushPendingStartupResizes() async {
    while (mounted && !_isDisposed && _pendingResize != null) {
      final next = _pendingResize;
      _pendingResize = null;
      if (next == null) continue;
      await _resizeRuntime(
        next,
        allowWhileLoading: true,
        waitForInitialImages: true,
      );
    }
  }

  Future<void> _resizeRuntime(
    Size size, {
    bool allowWhileLoading = false,
    bool waitForInitialImages = false,
  }) async {
    final runtime = _runtime;
    if (runtime == null) {
      if (widget.runtime == null && !_isDisposed) {
        _pendingResize = size;
      }
      return;
    }
    if (widget.runtime != null) {
      return;
    }
    if (_loading && !allowWhileLoading) {
      // Startup must not publish a post-resize DrawList before the first
      // DrawList's image/mask resources are ready. Keep only the latest host
      // size; [_flushPendingStartupResizes] applies it after that barrier.
      _pendingResize = size;
      return;
    }
    if (!_effectiveActive && !allowWhileLoading) {
      return;
    }
    _wakeTicker();
    try {
      if (!runtime.resizeViewport(size.width, size.height)) {
        // Older native libraries retain their original logical viewport. The
        // Flutter surface still fits that frame, but do not retry this ABI
        // lookup on every layout pass.
        _resizeUnavailable = true;
        _markSceneNeedsBuild();
        _scheduleSafeAreaReport();
        return;
      }
      // The resize event and the new root layout are observable immediately;
      // obtain the first post-resize frame without advancing guest time.
      final deltaFn = debugPocketFrameDeltaAtOverride ?? pocketFrameDeltaAt;
      final next = deltaFn(runtime, 0);
      _idleWakeCreditMicroseconds = 0;
      if (_lastSchedulerTimestamp != null &&
          SchedulerBinding.instance.schedulerPhase ==
              SchedulerPhase.persistentCallbacks) {
        _lastSchedulerTimestamp =
            SchedulerBinding.instance.currentSystemFrameTimeStamp;
      } else {
        _lastSchedulerTimestamp = null;
      }
      // Apply scheduling after decoded frame events and duplex egress callbacks
      // have had a chance to publish new owner-thread work.
      PocketFrame? applied;
      _beginGuestOutputDelivery();
      try {
        if (next != null) {
          applied = next;
          _applyFrame(next, requestResources: !waitForInitialImages);
        }
        _drainDuplexEvents();
      } finally {
        _finishGuestOutputDelivery();
      }
      if (waitForInitialImages && applied != null) {
        await _requestResources(
          applied,
          waitForInitialImages: true,
          startupStage: PocketStartupStage.applyingDisplayGeometry,
        );
      }
      _scheduleSafeAreaReport();
    } catch (error) {
      if (waitForInitialImages) rethrow;
      _failRuntime(error);
    }
  }
}
