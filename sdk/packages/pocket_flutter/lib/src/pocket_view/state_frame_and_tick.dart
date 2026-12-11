part of '../pocket_view.dart';

extension _PocketViewStateFrameAndTick on _PocketViewState {
  void _onTick(Duration _) {
    _immediateControlPumpsThisFrame = 0;
    final runtime = _runtime;
    if (runtime == null || !mounted) return;
    if (!_effectiveActive) {
      _ticker?.stop();
      return;
    }
    _wakePendingUntilTickerCreated = false;
    final clockElapsed = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final previous = _lastSchedulerTimestamp;
    _lastSchedulerTimestamp = clockElapsed;
    // Preserve the scheduler's fractional delta.  Truncating a 16.667ms
    // display interval to 16ms slowly starves a fixed 60/120Hz native clock;
    // pocketFrameDeltaAt keeps the old integer seam for injected tests but
    // forwards the precise value through the real FFI ABI.
    final delta = previous == null
        ? _firstFrameDeltaMs
        : (clockElapsed - previous).inMicroseconds /
              Duration.microsecondsPerSecond *
              1000.0;
    final frameDelta = delta.isFinite && delta > 0 ? delta : 0.0;
    try {
      widget.onBeforeFrame?.call();
      _controller._flushPendingMessages();
      // A pointer edge that fell back because the duplex ring was full must
      // reach the native queue before this frame boundary. Otherwise the
      // post-frame outside-editor dismiss can enqueue `textInput.dismiss`
      // first, and the guest may process the dismiss/re-layout before the
      // pending pointer-up snapshot is consumed by its next frame.
      _flushPendingPointerMessages();
      final collectingPerformance = _performanceCollectionEnabled;
      if (collectingPerformance) {
        _flushPendingFrameStageDurations();
        _currentTickDiffMicroseconds = 0;
      }
      final ffiRuntime = runtime is FfiPocketRuntime ? runtime : null;
      if (ffiRuntime != null) {
        ffiRuntime.collectDecodeTiming = collectingPerformance;
        ffiRuntime.lastDecodeMicroseconds = 0;
        ffiRuntime.lastNativeStageTimings = PocketNativeStageTimings.zero;
      }
      final stopwatch = collectingPerformance ? (Stopwatch()..start()) : null;
      PocketFrame? next;
      try {
        // This public seam measures the whole renderer bridge path: FFI,
        // compact binary frame copy and decode for the real runtime.
        // Keep the compatibility sample key `nativeMsP95`, but do not read it
        // as a pure native-CPU measurement.
        final deltaFn = debugPocketFrameDeltaAtOverride ?? pocketFrameDeltaAt;
        next = developer.Timeline.timeSync(
          'pocket.native',
          () => deltaFn(runtime, frameDelta),
        );
      } finally {
        stopwatch?.stop();
      }
      final decodeMicroseconds = ffiRuntime?.lastDecodeMicroseconds ?? 0;
      final nativeStages =
          ffiRuntime?.lastNativeStageTimings ?? PocketNativeStageTimings.zero;
      // Scheduling is independent of DrawList equality: a guest can retain the
      // same pixels while a timeout needs a future turn, and a host callback
      // can publish new work after this native frame captured its status.
      _beginGuestOutputDelivery();
      try {
        if (next != null) {
          _applyFrame(next);
          if (stopwatch != null) {
            _recordPerformanceTick(
              clockElapsed,
              debugPocketNativeFrameDurationOverride?.call() ??
                  stopwatch.elapsed,
              decodeMicroseconds: decodeMicroseconds,
              diffMicroseconds: _currentTickDiffMicroseconds,
              nativeStages: nativeStages,
            );
          }
        }
        _drainDuplexEvents();
      } finally {
        _finishGuestOutputDelivery();
      }
    } catch (error) {
      _failRuntime(error);
    }
  }

  PocketFrame _visualFrame(PocketFrame frame) {
    if (frame.events.isEmpty &&
        frame.resources.isEmpty &&
        frame.releasedResources.isEmpty &&
        frame.vectorResources.isEmpty &&
        frame.releasedVectors.isEmpty) {
      return frame;
    }
    return PocketFrame(
      width: frame.width,
      height: frame.height,
      ops: frame.ops,
      events: const <PocketEvent>[],
      resources: const <PocketImageResource>[],
      releasedResources: const <String>[],
      vectorResources: const <PocketVectorResource>[],
      releasedVectors: const <String>[],
      auxiliary: frame.auxiliary,
    );
  }

  bool _surfaceVisualEquals(
    double firstWidth,
    double firstHeight,
    List<PocketOp> firstOps,
    double secondWidth,
    double secondHeight,
    List<PocketOp> secondOps,
  ) {
    final stopwatch = _performanceCollectionEnabled
        ? (Stopwatch()..start())
        : null;
    try {
      return developer.Timeline.timeSync(
        'pocket.diff',
        () => _surfaceVisualEqualsBody(
          firstWidth,
          firstHeight,
          firstOps,
          secondWidth,
          secondHeight,
          secondOps,
        ),
      );
    } finally {
      if (stopwatch != null) {
        stopwatch.stop();
        _currentTickDiffMicroseconds += stopwatch.elapsedMicroseconds;
      }
    }
  }

  bool _surfaceVisualEqualsBody(
    double firstWidth,
    double firstHeight,
    List<PocketOp> firstOps,
    double secondWidth,
    double secondHeight,
    List<PocketOp> secondOps,
  ) {
    if (firstWidth != secondWidth ||
        firstHeight != secondHeight ||
        firstOps.length != secondOps.length) {
      return false;
    }
    if (identical(firstOps, secondOps)) return true;
    for (var index = 0; index < firstOps.length; index++) {
      final left = firstOps[index];
      final right = secondOps[index];
      // Resource completion/release invalidates the scene separately. Both
      // frames use the current image table here; avoid allocating two
      // identical image snapshots for every geometry-only guest output.
      if (!_pocketOpEquals(
        left,
        right,
        _images,
        _images,
        _vectorCache.entries,
        _vectorCache.entries,
      )) {
        return false;
      }
      // The shared painter equality predates the optional video fit field;
      // include it here so a texture policy change still invalidates Flutter.
      if (left is PocketVideoOp &&
          right is PocketVideoOp &&
          left.fit != right.fit) {
        return false;
      }
    }
    return true;
  }

  bool _frameVisualEquals(PocketFrame first, PocketFrame second) {
    return first.width == second.width &&
        first.height == second.height &&
        _surfaceVisualEquals(
          first.width,
          first.height,
          first.ops,
          second.width,
          second.height,
          second.ops,
        ) &&
        ((first.auxiliary == null && second.auxiliary == null) ||
            (first.auxiliary != null &&
                second.auxiliary != null &&
                _surfaceVisualEquals(
                  first.auxiliary!.width,
                  first.auxiliary!.height,
                  first.auxiliary!.ops,
                  second.auxiliary!.width,
                  second.auxiliary!.height,
                  second.auxiliary!.ops,
                )));
  }

  bool _needsResourceSync(PocketFrame frame) {
    if (frame.resources.isNotEmpty ||
        frame.releasedResources.isNotEmpty ||
        frame.vectorResources.isNotEmpty ||
        frame.releasedVectors.isNotEmpty ||
        _videos.isNotEmpty ||
        _loadingVideos.isNotEmpty ||
        _videoKnownIds.isNotEmpty ||
        _activeMeshImageAssets.isNotEmpty) {
      return true;
    }
    bool scanOps(List<PocketOp> ops) {
      for (final op in ops) {
        if (op is PocketVideoOp || op is PocketTextureTriangleOp) return true;
        if (op is PocketImageOp &&
            op.asset.isNotEmpty &&
            !_images.containsKey(op.asset) &&
            !_failedImages.contains(op.asset)) {
          return true;
        }
      }
      return false;
    }

    if (scanOps(frame.ops)) return true;
    final auxiliary = frame.auxiliary;
    return auxiliary != null && scanOps(auxiliary.ops);
  }

  void _commitVisualFrame(PocketFrame visual, {required bool visualChanged}) {
    _frame = visual;
    _auxiliaryFrame = visual.auxiliary;
    if (visualChanged) _markSceneNeedsBuild();
  }

  void _applyFrame(PocketFrame next, {bool requestResources = true}) {
    if (identical(_frame, next)) return;
    final visual = _visualFrame(next);
    final visualChanged = !_frameVisualEquals(_frame, visual);
    int? focusedApplication(PocketFrame frame) {
      for (final op in frame.ops.whereType<PocketHostSurfaceOp>()) {
        if (op.kind == 'application' &&
            op.focused &&
            _PocketViewState._isVisibleApplicationSurface(op, frame)) {
          return op.surfaceHandle;
        }
      }
      return null;
    }

    final previousFocus = focusedApplication(_frame);
    final nextFocus = focusedApplication(visual);
    _beginInvalidationBatch();
    try {
      if (nextFocus != null && nextFocus != previousFocus) {
        _cancelPointerSequences();
        _dismissTextInput(reason: 'compositor.focus', rebuild: false);
      }
      // Video events and the DrawOp are one frame transaction. Fold video
      // commands first, then perform one resource scan from the resulting
      // state; otherwise play followed by pause can start an observable
      // intermediate platform operation. Other event dispatch remains after
      // the resource request is scheduled.
      _handleVideoEvents(next.events);
      final useSwapBarrier =
          requestResources &&
          !_loading &&
          next.releasedResources.isNotEmpty &&
          _hasUnreadyImageAssets(next);
      if (useSwapBarrier) {
        unawaited(
          _applyFrameWithSwapBarrier(
            next,
            visual,
            visualChanged: visualChanged,
          ),
        );
      } else {
        _swapFrameGeneration++;
        if (_deferredReleasedImages.isNotEmpty) {
          final keepAssets = _imageAssetsForFrame(next);
          final toRelease = _deferredReleasedImages
              .where((asset) => !keepAssets.contains(asset))
              .toList(growable: false);
          _deferredReleasedImages.clear();
          if (toRelease.isNotEmpty) {
            _releaseImages(toRelease);
          }
        }
        _commitVisualFrame(visual, visualChanged: visualChanged);
        if (requestResources && _needsResourceSync(next)) {
          unawaited(_requestResources(next));
        }
      }
      _handleEvents(next.events);
    } finally {
      _endInvalidationBatch();
    }
    if (_reportedViewport == null ||
        _reportedViewport!.width != visual.width ||
        _reportedViewport!.height != visual.height) {
      _scheduleSafeAreaReport();
    }
  }
}
