part of '../pocket_view.dart';

extension _PocketViewStateEventsAndPointer on _PocketViewState {
  void _handleEvents(List<PocketEvent> events) {
    for (final event in events) {
      if (event.method == pocketAccessibilitySnapshotEvent) {
        final snapshot = PocketSemanticsSnapshot.tryFromEvent(event);
        if (snapshot != null &&
            snapshot.generation > _semanticSnapshot.generation) {
          _semanticSnapshot = snapshot;
          _markSceneNeedsBuild();
        }
        continue;
      }
      _handleGestureRegions(event);
      if (event.method == 'input.gesture.regions') continue;
      _handleTextInputEvent(event);
      if (event.method == 'video.inspect') {
        if (!event.params.containsKey('requestId')) {
          // Keep the original uncorrelated aggregate path for diagnostics.
          _sendVideoSnapshot();
        } else {
          final id = _videoEventId(event.params);
          final requestId = _videoRequestId(event.params);
          if (id != null && requestId != null) {
            final requestToken = _videoTokenFromParams(event.params);
            _sendVideoSnapshot(
              requestId: requestId,
              requestedVideoId: id,
              requestToken: requestToken,
              requestError: _videoCommandTokenMatches(id, event.params)
                  ? null
                  : 'Video token is stale.',
            );
          }
        }
      }
      if (event.method == 'video.seek') {
        final id = _videoEventId(event.params);
        final requestId = _videoRequestId(event.params);
        if (id != null && requestId != null) {
          unawaited(
            _seekVideoRequest(
              id: id,
              requestId: requestId,
              requestParams: Map<String, dynamic>.from(event.params),
              rawPositionMs: event.params['positionMs'],
            ),
          );
        }
      }
      if (event.method == 'app.echo') {
        final result = event.params['message'] ?? event.params;
        _controller.sendRaw(<String, dynamic>{
          'type': 'response',
          'id': event.id,
          'ok': true,
          'result': result,
          'payload': event.params,
        });
      }
      widget.onEvent?.call(event);
    }
  }

  void _flushPendingPointerMessages() {
    if (_pendingPointerMessages.isEmpty) return;
    final pending = List<Map<String, dynamic>>.of(_pendingPointerMessages);
    _pendingPointerMessages.clear();
    for (var index = 0; index < pending.length; index++) {
      final params = pending[index];
      try {
        if (_controller._sendEvent(
          method: 'input.pointer',
          params: params,
          wake: false,
          enqueueWhenDontWake: false,
        )) {
          continue;
        }
      } catch (_) {
        // Preserve the event below so a transient bridge failure cannot
        // reorder a later pointer edge.
      }
      _pendingPointerMessages.addAll(pending.sublist(index));
      break;
    }
  }

  void _cancelPointerSequences() {
    if (_runtime == null || _pointerSlots.isEmpty) return;
    _flushPendingPointerMessages();
    for (final entry in _pointerSlots.entries) {
      _controller.send(
        method: 'input.pointer',
        params: <String, dynamic>{
          'phase': 'cancel',
          'id': entry.value,
          'x': 0.0,
          'y': 0.0,
          if ((_pointerSurfaceIds[entry.key] ?? 0) != 0)
            'surface': _pointerSurfaceIds[entry.key],
        },
      );
    }
    _pointerSlots.clear();
    _pointerSurfaceIds.clear();
    _outsideTextInputPointerOrigins.clear();
  }

  bool _hostSurfaceContainsPoint(PocketHostSurfaceOp op, Offset point) {
    if (!Rect.fromLTWH(op.x, op.y, op.width, op.height).contains(point)) {
      return false;
    }
    final clip = op.clip;
    return clip == null ||
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height).contains(point);
  }

  bool _applicationSurfaceContains(PocketHostSurfaceOp op, Offset point) {
    if (op.kind != 'application' || !op.focused) return false;
    return _hostSurfaceContainsPoint(op, point);
  }

  bool _interactiveNativeViewContains(PocketHostSurfaceOp op, Offset point) {
    if (op.kind != 'nativeView' || op.parameters['interactive'] == false) {
      return false;
    }
    final viewType = op.parameters['viewType'];
    if (viewType is! String || !_controller.hasNativeView(viewType)) {
      return false;
    }
    return _hostSurfaceContainsPoint(op, point);
  }

  /// Mirrors the compositor's paint-order input rule: a focused child or
  /// interactive native view owns a point only when no later root DrawOp
  /// visibly covers that point. The previous geometry-only gate treated a
  /// full-viewport child as an input barrier and dropped root overlay taps
  /// before JS hit testing could see them.
  bool _focusedApplicationOwnsPointerAt(Offset point) {
    final ops = _frame.ops;
    if (ops.isEmpty) return false;
    final tracker = _PocketRoundedClipTracker(
      viewportRect: Rect.fromLTWH(0, 0, _frame.width, _frame.height),
    );
    final pointRect = Rect.fromLTWH(point.dx, point.dy, 0.01, 0.01);
    var owns = false;
    for (var index = 0; index < ops.length; index++) {
      final op = ops[index];
      final rrects = tracker.beforeOp(
        ops,
        index,
        targetBoundsOverride: pointRect,
      );
      final insideRounded = rrects.every((r) => r.contains(point));
      tracker.afterOp(ops, index);
      if (!insideRounded) continue;
      if (op is PocketHostSurfaceOp) {
        if (_applicationSurfaceContains(op, point) ||
            _interactiveNativeViewContains(op, point)) {
          owns = true;
        }
      } else if (owns && _pocketOpPaintsAt(op, point)) {
        owns = false;
      }
    }
    return owns;
  }

  bool _sendPointer({
    required int surface,
    required String phase,
    required int id,
    required Offset localPosition,
    required double actualWidth,
    required double actualHeight,
  }) {
    if (!widget.inputEnabled) return false;
    if (surface != 0 && _auxiliaryFrame == null) return false;
    // PocketFrame and PocketSurfaceFrame intentionally share the same
    // dimensions, but are separate model types. Select the concrete frame
    // before reading its fields so Dart does not widen the conditional to
    // Object.
    final frameWidth = surface == 0 ? _frame.width : _auxiliaryFrame!.width;
    final frameHeight = surface == 0 ? _frame.height : _auxiliaryFrame!.height;
    if (!actualWidth.isFinite ||
        !actualHeight.isFinite ||
        actualWidth <= 0 ||
        actualHeight <= 0 ||
        !frameWidth.isFinite ||
        !frameHeight.isFinite ||
        frameWidth <= 0 ||
        frameHeight <= 0) {
      return false;
    }

    // PointerEvent.localPosition is in the rendered PocketView's coordinates.
    // PocketJS hit testing runs in the frame's logical viewport, so preserve
    // that coordinate space rather than making Dart-side hit-test decisions.
    final rawX = localPosition.dx * frameWidth / actualWidth;
    final rawY = localPosition.dy * frameHeight / actualHeight;
    if (!rawX.isFinite || !rawY.isFinite) return false;

    // A focused nested guest owns its local pointer route only when no later
    // root DrawOp paints over this point. Parent Listener also sees bubbling
    // events, so suppress the duplicate root down only for that case. A root
    // overlay painted after a full-viewport child must still reach its own
    // JS hit-test/FocusScope.
    if (phase == 'down' &&
        surface == 0 &&
        _focusedApplicationOwnsPointerAt(Offset(rawX, rawY))) {
      return false;
    }
    final effectiveTextInputRect = surface == 0
        ? _effectiveTextInputRect()
        : null;

    final outsideTextInputDown =
        phase == 'down' &&
        surface == 0 &&
        _textInputId != null &&
        _textInputRect != null &&
        (effectiveTextInputRect == null ||
            !effectiveTextInputRect.contains(Offset(rawX, rawY)));
    final Offset? outsideTextInputOrigin = phase == 'up' || phase == 'cancel'
        ? _outsideTextInputPointerOrigins.remove(id)
        : null;
    final outsideTextInputContact = outsideTextInputOrigin != null;

    // The Flutter IME editor is a child of this Listener, so the Listener also
    // observes its pointer stream. Keep that stream entirely in Flutter: a
    // down in the logical editor rect must not re-hit the guest Focusable and
    // reopen the same text input. Move/up then naturally have no native slot.
    if (phase == 'down' &&
        surface == 0 &&
        _textInputId != null &&
        effectiveTextInputRect != null) {
      if (effectiveTextInputRect.contains(Offset(rawX, rawY))) return false;
      // Do not dismiss on pointer down. The guest needs the complete
      // down/up pair for a button tap (and the viewport can change as the IME
      // starts closing). TextField.onTapUpOutside handles taps outside this
      // surface after the up edge; the guest's own close event remains the
      // authority for interactions inside the surface.
    }

    // A game surface opts into keyboard buttons without requiring the host to
    // steal focus at startup. Tapping the canvas activates its Focus node;
    // while a real PocketJS text editor owns the IME, leave focus untouched.
    if (phase == 'down' &&
        surface == 0 &&
        (widget.keyboardInputEnabled || _rawTextInputId != null) &&
        _textInputId == null &&
        _textInputFocusNode?.hasFocus != true) {
      _keyboardFocusNode.requestFocus();
    }

    // A pointer route remains attached to Listener after an active contact moves
    // outside the render box (for example dragging past the right bezel or left
    // of a sliding child surface). Reject out-of-bounds down events before
    // allocating a slot, and keep active move/up events on the same slot with
    // clamped viewport coordinates rather than prematurely cancelling the drag.
    final leftViewport =
        rawX < 0 || rawX > frameWidth || rawY < 0 || rawY > frameHeight;
    int? slot = _pointerSlots[id];
    if (phase == 'down') {
      if (slot != null || leftViewport) return false;
      slot = _freePointerSlot();
      if (slot == null) return false;
    } else if (slot == null) {
      return false;
    }

    final outgoingPhase = phase;
    final x = rawX.clamp(0.0, frameWidth).toDouble();
    final y = rawY.clamp(0.0, frameHeight).toDouble();
    // The numeric duplex path is the hot path for drag/move events. Build the
    // JSON envelope only when that path is unavailable or full; otherwise a
    // successful ring write should not allocate a short-lived Map per move.
    Map<String, dynamic> pointerParams() {
      final params = <String, dynamic>{
        'phase': outgoingPhase,
        'id': slot,
        'x': x,
        'y': y,
      };
      if (surface != 0) params['surface'] = surface;
      return params;
    }

    var sent = false;
    var deferredToJson = false;
    var wakeAfterSend = false;
    final duplex = _duplexChannel;
    if (widget.enableDuplexPointerInput && _pendingPointerMessages.isNotEmpty) {
      deferredToJson = true;
    }
    if (widget.enableDuplexPointerInput &&
        duplex != null &&
        !duplex.isClosed &&
        // Once one edge falls back because the ring is full, keep the rest of
        // that contact in the same FIFO until the next frame flushes it. A
        // later edge must never overtake the deferred predecessor.
        _pendingPointerMessages.isEmpty) {
      final flags = switch (outgoingPhase) {
        'down' => _PocketViewState._duplexPointerDown,
        'move' => _PocketViewState._duplexPointerMove,
        'up' => _PocketViewState._duplexPointerUp,
        'cancel' => _PocketViewState._duplexPointerCancel,
        _ => 0,
      };
      if (flags != 0) {
        // targetId carries the native pointer slot. The surface is encoded in
        // the high bit of flags so primary/auxiliary contacts retain one
        // canonical slot namespace without allocating a JSON envelope.
        final transportFlags = surface == 0 ? flags : flags | 0x0100;
        try {
          sent = duplex.pushToPocketJs(
            msgType: _PocketViewState._duplexPointerMessageType,
            flags: transportFlags,
            targetId: slot,
            arg0: x,
            arg1: y,
          );
        } catch (_) {
          // A closed endpoint falls back immediately. A live endpoint only
          // returns false when full, which is deferred until after the next
          // frame drains ingress so JSON cannot overtake an older duplex edge.
          if (!duplex.isClosed) deferredToJson = true;
          if (duplex.isClosed) {
            _duplexChannel = null;
            _controller._clearDuplexChannel(duplex);
          }
          sent = false;
        }
        if (sent) {
          // PocketDuplexChannel invokes the owner callback after publishing
          // the ring record; do not wake a second time here.
        } else if (!duplex.isClosed) {
          deferredToJson = true;
        }
      }
    }
    if (!sent) {
      if (deferredToJson) {
        _pendingPointerMessages.add(pointerParams());
        sent = true;
        wakeAfterSend = true;
      } else {
        sent = _controller.send(
          // Native owns one pointer queue for all surfaces. The surface
          // selector stays in the canonical pointer payload so down/up edges
          // share the same slot and hit-test path on primary and auxiliary
          // outputs.
          method: 'input.pointer',
          params: pointerParams(),
        );
      }
    }
    if (outgoingPhase == 'down') {
      if (sent) {
        _pointerSlots[id] = slot;
        _pointerSurfaceIds[id] = surface;
        if (outsideTextInputDown) {
          _outsideTextInputPointerOrigins[id] = localPosition;
        }
      }
    } else if (outgoingPhase == 'up' || outgoingPhase == 'cancel') {
      _pointerSlots.remove(id);
      _pointerSurfaceIds.remove(id);
    }
    // _PocketViewController.send() and a successful duplex publish already
    // wake through their respective owner callbacks. Only the deferred JSON
    // FIFO needs an explicit wake here; invalid or host-owned events never
    // reach this point.
    if (wakeAfterSend) _wakeTicker();
    if (sent &&
        outsideTextInputContact &&
        outgoingPhase == 'up' &&
        (localPosition - outsideTextInputOrigin).distance <= kTouchSlop) {
      final rect = _effectiveTextInputRect();
      if (_textInputId != null &&
          (rect == null || !rect.contains(Offset(rawX, rawY)))) {
        // Deliver the guest up edge before changing the overlay/focus tree so
        // a button tap cannot lose its action when the IME starts dismissing.
        _scheduleOutsideTextInputDismiss();
      }
    }
    return sent;
  }

  bool _dispatchSurfacePointer({
    required int surface,
    required Size size,
    required String phase,
    required PointerEvent event,
  }) {
    return _sendPointer(
      surface: surface,
      phase: phase,
      id: event.pointer,
      localPosition: event.localPosition,
      actualWidth: size.width,
      actualHeight: size.height,
    );
  }

  Offset _localPointerScrollDelta(PointerScrollEvent event) {
    final transform = event.transform;
    if (transform == null) return event.scrollDelta;
    return PointerEvent.transformDeltaViaPositions(
      transform: transform,
      untransformedDelta: event.scrollDelta,
      untransformedEndPosition: event.position,
      transformedEndPosition: event.localPosition,
    );
  }

  bool _dispatchSurfaceScroll({
    required int surface,
    required Size size,
    required Offset localPosition,
    required Offset localDelta,
    required String phase,
    required String source,
  }) {
    if (!widget.inputEnabled ||
        !_effectiveActive ||
        (surface != 0 && _auxiliaryFrame == null)) {
      return false;
    }
    final frameWidth = surface == 0 ? _frame.width : _auxiliaryFrame!.width;
    final frameHeight = surface == 0 ? _frame.height : _auxiliaryFrame!.height;
    if (!size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0 ||
        size.height <= 0 ||
        !frameWidth.isFinite ||
        !frameHeight.isFinite ||
        frameWidth <= 0 ||
        frameHeight <= 0) {
      return false;
    }

    // Match _sendPointer's conversion so both the hit position and wheel
    // distance use the guest's logical viewport units, even when the Flutter
    // surface is letterboxed or rendered at a different size.
    final scaleX = frameWidth / size.width;
    final scaleY = frameHeight / size.height;
    final rawX = localPosition.dx * scaleX;
    final rawY = localPosition.dy * scaleY;
    final deltaX = localDelta.dx * scaleX;
    final deltaY = localDelta.dy * scaleY;
    if (!rawX.isFinite ||
        !rawY.isFinite ||
        !deltaX.isFinite ||
        !deltaY.isFinite) {
      return false;
    }

    // Embedded focused apps receive their own surface-local event. The root
    // listener also observes bubbled pointer signals, so do not deliver a
    // second scroll to the root guest behind that app.
    if (surface == 0 && _focusedApplicationOwnsPointerAt(Offset(rawX, rawY))) {
      return false;
    }

    return _controller.send(
      method: 'input.scroll',
      params: <String, dynamic>{
        'x': rawX.clamp(0.0, frameWidth).toDouble(),
        'y': rawY.clamp(0.0, frameHeight).toDouble(),
        'deltaX': deltaX,
        'deltaY': deltaY,
        'phase': phase,
        'source': source,
        if (surface != 0) 'surface': surface,
      },
    );
  }

  void _onSurfacePointerSignal({
    required int surface,
    required Size size,
    required PointerSignalEvent event,
  }) {
    if (event is PointerScrollEvent) {
      final delta = _localPointerScrollDelta(event);
      if (delta != Offset.zero) {
        final sent = _dispatchSurfaceScroll(
          surface: surface,
          size: size,
          localPosition: event.localPosition,
          localDelta: delta,
          phase: 'update',
          source: 'wheel',
        );
        if (!sent) _wakeTicker();
      } else {
        _wakeTicker();
      }
      return;
    }
    // Keep existing signal wake behavior for platform signal variants that
    // are not scroll deltas (for example inertia cancellation).
    _wakeTicker();
  }

  void _onSurfacePanZoomStart({
    required int surface,
    required Size size,
    required PointerPanZoomStartEvent event,
  }) {
    _dispatchSurfaceScroll(
      surface: surface,
      size: size,
      localPosition: event.localPosition,
      localDelta: Offset.zero,
      phase: 'start',
      source: 'trackpad',
    );
  }

  void _onSurfacePanZoomUpdate({
    required int surface,
    required Size size,
    required PointerPanZoomUpdateEvent event,
  }) {
    final panDelta = event.localPanDelta;
    if (panDelta == Offset.zero) return; // scale/rotation-only update
    _dispatchSurfaceScroll(
      surface: surface,
      size: size,
      localPosition: event.localPosition,
      localDelta: -panDelta,
      phase: 'update',
      source: 'trackpad',
    );
  }

  void _onSurfacePanZoomEnd({
    required int surface,
    required Size size,
    required PointerPanZoomEndEvent event,
  }) {
    _dispatchSurfaceScroll(
      surface: surface,
      size: size,
      localPosition: event.localPosition,
      localDelta: Offset.zero,
      phase: 'end',
      source: 'trackpad',
    );
  }

  bool _guestGestureForPointer({
    required int surface,
    required Offset localPosition,
    required Offset travel,
    required Size size,
  }) {
    final frameWidth = surface == 0 ? _frame.width : _auxiliaryFrame?.width;
    final frameHeight = surface == 0 ? _frame.height : _auxiliaryFrame?.height;
    if (frameWidth == null ||
        frameHeight == null ||
        !frameWidth.isFinite ||
        !frameHeight.isFinite ||
        frameWidth <= 0 ||
        frameHeight <= 0 ||
        size.width <= 0 ||
        size.height <= 0) {
      return false;
    }
    final point = Offset(
      localPosition.dx * frameWidth / size.width,
      localPosition.dy * frameHeight / size.height,
    );
    return _guestGestureRegions.any(
      (region) => region.surface == surface && region.accepts(point, travel),
    );
  }

  int? _freePointerSlot() {
    for (var slot = 0; slot < _PocketViewState._maxPointerSlots; slot++) {
      if (!_pointerSlots.values.contains(slot)) return slot;
    }
    return null;
  }

  void _pauseForLifecycle() {
    if (_lifecyclePaused) return;
    _lifecyclePaused = true;
    _clearKeyboardButtons();
    _pauseGuestForActivity();
  }

  void _resumeFromLifecycle() {
    if (!_lifecyclePaused) return;
    _lifecyclePaused = false;
    _resumeGuestForActivity();
  }

  void _failRuntime(Object error) {
    _cancelScheduledWake();
    _ticker?.stop();
    _pointerSlots.clear();
    _pendingPointerMessages.clear();
    _dismissTextInput(reason: 'runtime.dispose', rebuild: false);
    _detachRuntime();
    if (!mounted) return;
    _setViewState(() {
      _loading = false;
      _error = error;
    });
    widget.onError?.call(error);
  }

  void _detachRuntime({PocketRuntime? fallback}) {
    _cancelScheduledWake();
    _immediateControlPumpScheduled = false;
    _immediateControlPumpPendingAfterDelivery = false;
    _immediateControlPumpsThisFrame = 0;
    _ownedRecordingController?.removeAfterFinishListener(
      _onOwnedRecordingFinished,
    );
    _ownedRecordingController = null;
    _deferredViewHostFontRefresh = false;
    final runtime = _runtime ?? fallback;
    final shouldDispose = _runtime != null
        ? _ownsRuntime
        : fallback != null && widget.runtime == null;
    _runtime = null;
    _reportedAccessibilityPreferencesKey = null;
    _semanticSnapshot = const PocketSemanticsSnapshot(
      generation: 0,
      nodes: <PocketSemanticsNode>[],
    );
    _ownsRuntime = false;
    _pendingPointerMessages.clear();
    final duplex = _duplexChannel;
    _duplexChannel = null;
    duplex?.close();
    if (runtime == null) return;
    _controller._detach(runtime);
    if (shouldDispose) runtime.dispose();
  }
}
