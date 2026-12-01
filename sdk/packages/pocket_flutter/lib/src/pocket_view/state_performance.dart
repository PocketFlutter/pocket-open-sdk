part of '../pocket_view.dart';

extension _PocketViewStatePerformance on _PocketViewState {
  bool get _performanceCollectionEnabled =>
      widget.showDebugFps || widget.onPerformanceSample != null;

  void _syncFrameTimingListener() {
    final shouldAttach = _performanceCollectionEnabled;
    if (shouldAttach && !_frameTimingListenerAttached) {
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
      _frameTimingListenerAttached = true;
    } else if (!shouldAttach && _frameTimingListenerAttached) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
      _frameTimingListenerAttached = false;
    }
  }

  void _onFrameTimingsImpl(List<FrameTiming> timings) {
    if (timings.isEmpty ||
        !_performanceCollectionEnabled ||
        !_effectiveActive) {
      return;
    }
    var queuedParkedLongFrame = false;
    for (final timing in timings) {
      final timingKey = _frameTimingKey(timing);
      // Flutter can deliver a timing batch again after an embedding/test
      // boundary. Keep the handoff bounded and do not duplicate a fact that
      // was already paired or emitted as an unmatched global-view event.
      if (_handledFrameTimingKeys.contains(timingKey) ||
          _pendingFrameTimingKeys.contains(timingKey)) {
        continue;
      }
      final context = _takeFrameContext(_frameTimingTimestamp(timing));
      if (context == null) {
        // A Flutter frame can be expensive even when this PocketView was
        // parked and therefore has no native frame context. Preserve that
        // evidence as a global FlutterView fact, without inventing native or
        // active-gap measurements. While actively ticking, retain the timing
        // for the delayed-context handoff below so a slightly delayed tick
        // context for the same vsync can still pair with it.
        if (_idleStartedAt != null && _recordUnmatchedFrameTiming(timing)) {
          _rememberHandledFrameTiming(timingKey);
          queuedParkedLongFrame = true;
          continue;
        }
        // The engine normally reports timings after the ticker callback. Keep
        // a small handoff queue for test bindings/platforms that report the
        // timing first; unrelated frames are bounded and eventually dropped.
        if (_pendingFrameTimings.length >= 16) {
          final dropped = _pendingFrameTimings.removeAt(0);
          final droppedKey = _frameTimingKey(dropped);
          _pendingFrameTimingKeys.remove(droppedKey);
          if (!_handledFrameTimingKeys.contains(droppedKey) &&
              _recordUnmatchedFrameTiming(dropped)) {
            _rememberHandledFrameTiming(droppedKey);
            if (_idleStartedAt != null) queuedParkedLongFrame = true;
          }
        }
        _pendingFrameTimings.add(timing);
        _pendingFrameTimingKeys.add(timingKey);
        continue;
      }
      if (_recordFrameTiming(context, timing) && _idleStartedAt != null) {
        queuedParkedLongFrame = true;
      }
      _rememberHandledFrameTiming(timingKey);
    }
    if (queuedParkedLongFrame && _idleStartedAt != null) {
      _emitPendingLongFrameSample();
    }
  }

  Duration _frameTimingTimestamp(FrameTiming timing) => Duration(
    microseconds: timing.timestampInMicroseconds(ui.FramePhase.vsyncStart),
  );

  int _frameTimingKey(FrameTiming timing) =>
      timing.timestampInMicroseconds(ui.FramePhase.vsyncStart);

  void _rememberHandledFrameTiming(int key) {
    if (_handledFrameTimingKeys.length >= 256) {
      _handledFrameTimingKeys.remove(_handledFrameTimingKeys.first);
    }
    _handledFrameTimingKeys.add(key);
  }

  _PocketPerformanceFrameContext? _takeFrameContext(Duration timestamp) {
    var bestIndex = -1;
    var bestDistance = 2000;
    for (var index = 0; index < _performanceFrameContexts.length; index++) {
      final distance =
          (_performanceFrameContexts[index].vsyncTimestamp.inMicroseconds -
                  timestamp.inMicroseconds)
              .abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = index;
      }
    }
    if (bestIndex < 0) return null;
    return _performanceFrameContexts.removeAt(bestIndex);
  }

  void _queueFrameContext(_PocketPerformanceFrameContext context) {
    final pendingTimingIndex = _pendingFrameTimings.indexWhere(
      (timing) =>
          (_frameTimingTimestamp(timing).inMicroseconds -
                  context.vsyncTimestamp.inMicroseconds)
              .abs() <=
          2000,
    );
    if (pendingTimingIndex >= 0) {
      final timing = _pendingFrameTimings.removeAt(pendingTimingIndex);
      final timingKey = _frameTimingKey(timing);
      _pendingFrameTimingKeys.remove(timingKey);
      if (!_handledFrameTimingKeys.contains(timingKey)) {
        _recordFrameTiming(context, timing);
        _rememberHandledFrameTiming(timingKey);
      }
      _drainUnmatchedPendingFrameTimings(olderThan: context.vsyncTimestamp);
      return;
    }
    _drainUnmatchedPendingFrameTimings(olderThan: context.vsyncTimestamp);
    if (_performanceFrameContexts.length >= 120) {
      _performanceFrameContexts.removeAt(0);
    }
    _performanceFrameContexts.add(context);
  }

  void _drainUnmatchedPendingFrameTimings({Duration? olderThan}) {
    if (_pendingFrameTimings.isEmpty) return;
    var index = 0;
    while (index < _pendingFrameTimings.length) {
      final timing = _pendingFrameTimings[index];
      if (olderThan != null &&
          _frameTimingTimestamp(timing).inMicroseconds + 2000 >=
              olderThan.inMicroseconds) {
        index++;
        continue;
      }
      _pendingFrameTimings.removeAt(index);
      final timingKey = _frameTimingKey(timing);
      _pendingFrameTimingKeys.remove(timingKey);
      if (_handledFrameTimingKeys.contains(timingKey)) continue;
      if (_recordUnmatchedFrameTiming(timing)) {
        _rememberHandledFrameTiming(timingKey);
      }
    }
  }

  DateTime _nextUnmatchedLongFrameTimestamp() {
    var timestamp = DateTime.now().toUtc();
    final previous = _lastUnmatchedLongFrameTimestamp;
    if (previous != null && !timestamp.isAfter(previous)) {
      timestamp = previous.add(const Duration(microseconds: 1));
    }
    while (_deliveredLongFrameEvents.containsKey(timestamp) ||
        _performanceLongFrameEvents.any(
          (candidate) => candidate.timestamp == timestamp,
        )) {
      timestamp = timestamp.add(const Duration(microseconds: 1));
    }
    _lastUnmatchedLongFrameTimestamp = timestamp;
    return timestamp;
  }

  bool _exceedsLongFrameThreshold(double? value, double budgetMs) =>
      value != null && value > budgetMs * 1.5;

  /// Records a global Flutter frame that arrived without a PocketView context.
  ///
  /// This is intentionally limited to an already-started/parked performance
  /// window. Startup frames and a newly reset collection window remain
  /// excluded until the first real PocketView ticker callback establishes the
  /// baseline. Returning whether a fact was emitted lets the caller suppress
  /// a duplicate timing without hiding an ordinary timing that may still pair
  /// with a delayed native context.
  bool _recordUnmatchedFrameTiming(FrameTiming timing) {
    if (!widget.inputEnabled) return false;
    if (_performanceWindowStart == null && _idleStartedAt == null) return false;
    final buildMs = _PocketViewState._durationMilliseconds(timing.buildDuration);
    final rasterMs = _PocketViewState._durationMilliseconds(timing.rasterDuration);
    final budgetMs = 1000.0 / _refreshHz;
    if (!_exceedsLongFrameThreshold(buildMs, budgetMs) &&
        !_exceedsLongFrameThreshold(rasterMs, budgetMs)) {
      return false;
    }
    _mergeLongFrameEvent(
      PocketLongFrameEvent(
        timestamp: _nextUnmatchedLongFrameTimestamp(),
        refreshHz: _refreshHz,
        budgetMs: budgetMs,
        buildMs: buildMs,
        rasterMs: rasterMs,
        scope: 'flutterView',
      ),
    );
    return true;
  }

  bool _recordFrameTiming(
    _PocketPerformanceFrameContext context,
    FrameTiming timing,
  ) {
    final buildMs = _PocketViewState._durationMilliseconds(timing.buildDuration);
    final rasterMs = _PocketViewState._durationMilliseconds(timing.rasterDuration);
    final budgetMs = 1000.0 / context.refreshHz;
    final flutterLongFrame =
        _exceedsLongFrameThreshold(buildMs, budgetMs) ||
        _exceedsLongFrameThreshold(rasterMs, budgetMs);
    if (!flutterLongFrame &&
        !_exceedsLongFrameThreshold(context.nativeMs, budgetMs) &&
        !_exceedsLongFrameThreshold(context.activeGapMs, budgetMs)) {
      return false;
    }
    _mergeLongFrameEvent(
      PocketLongFrameEvent(
        timestamp: context.wallClock,
        refreshHz: context.refreshHz,
        budgetMs: budgetMs,
        buildMs: buildMs,
        rasterMs: rasterMs,
        nativeMs: context.nativeMs,
        activeGapMs: context.activeGapMs,
        scope: flutterLongFrame ? 'flutterView' : 'pocketView',
      ),
    );
    // A frame can be the final active burst before the native scheduler parks
    // the ticker. Deliver its fact from the timing callback itself instead of
    // waiting for another guest frame that may never be scheduled.
    return !_deliveredLongFrameEvents.containsKey(context.wallClock);
  }

  void _mergeLongFrameEvent(PocketLongFrameEvent event) {
    final delivered = _deliveredLongFrameEvents[event.timestamp];
    if (delivered != null) {
      final merged = _mergeLongFrameEventValues(delivered, event);
      if (merged.scope != delivered.scope ||
          merged.buildMs != delivered.buildMs ||
          merged.rasterMs != delivered.rasterMs) {
        _deliveredLongFrameEvents[event.timestamp] = merged;
        if (_exceedsLongFrameThreshold(event.buildMs, event.budgetMs) ||
            _exceedsLongFrameThreshold(event.rasterMs, event.budgetMs) ||
            merged.buildMs != delivered.buildMs ||
            merged.rasterMs != delivered.rasterMs) {
          _dirtyDeliveredLongFrameTimestamps.add(event.timestamp);
          // If the view has already resumed, make the enrichment part of the
          // current active window immediately. While parked it is held until
          // the next existing wake turn so no diagnostic frame is scheduled.
          if (_idleStartedAt == null && _performanceWindowStart != null) {
            _queueDeliveredLongFrameUpdates();
          }
        }
      }
      return;
    }
    final index = _performanceLongFrameEvents.indexWhere(
      (candidate) => candidate.timestamp == event.timestamp,
    );
    if (index >= 0) {
      _performanceLongFrameEvents[index] = _mergeLongFrameEventValues(
        _performanceLongFrameEvents[index],
        event,
      );
      return;
    }
    if (_performanceLongFrameEvents.length >= 64) {
      _performanceLongFrameEvents.removeAt(0);
    }
    _performanceLongFrameEvents.add(event);
  }

  PocketLongFrameEvent _mergeLongFrameEventValues(
    PocketLongFrameEvent previous,
    PocketLongFrameEvent next,
  ) => PocketLongFrameEvent(
    timestamp: next.timestamp,
    refreshHz: next.refreshHz,
    budgetMs: next.budgetMs,
    buildMs: next.buildMs ?? previous.buildMs,
    rasterMs: next.rasterMs ?? previous.rasterMs,
    nativeMs: next.nativeMs ?? previous.nativeMs,
    activeGapMs: next.activeGapMs ?? previous.activeGapMs,
    context: next.context ?? previous.context,
    scope: previous.scope == 'flutterView' || next.scope == 'flutterView'
        ? 'flutterView'
        : next.scope,
  );

  void _rememberDeliveredLongFrameEvents(
    Iterable<PocketLongFrameEvent> events,
  ) {
    for (final event in events) {
      _deliveredLongFrameEvents[event.timestamp] = event;
    }
    while (_deliveredLongFrameEvents.length > 128) {
      final removedKey = _deliveredLongFrameEvents.keys.first;
      _deliveredLongFrameEvents.remove(removedKey);
      _dirtyDeliveredLongFrameTimestamps.remove(removedKey);
    }
  }

  void _clearPerformanceStageLists() {
    _performanceNativeDurationsMs.clear();
    _performanceDecodeDurationsMs.clear();
    _performanceDiffDurationsMs.clear();
    _performanceBuildDurationsMs.clear();
    _performancePaintDurationsMs.clear();
    _performanceNativeJsTickDurationsMs.clear();
    _performanceNativeLive2dUpdateDurationsMs.clear();
    _performanceNativeLive2dEmitDurationsMs.clear();
    _performanceNativeRelayoutDurationsMs.clear();
    _performanceNativeDrawDecodeDurationsMs.clear();
    _performanceNativeSpliceDurationsMs.clear();
    _performanceNativeEncodeDurationsMs.clear();
    _performanceNativeOtherDurationsMs.clear();
  }

  void _resetPerformanceWindow() {
    _performanceWindowStart = null;
    _performanceLastTick = null;
    _performanceFrames = 0;
    _performanceMaxGapMs = 0;
    _performanceSlowFrames = 0;
    _clearPerformanceStageLists();
    _currentTickDiffMicroseconds = 0;
    _currentFrameBuildMicroseconds = 0;
    _hasCurrentFrameBuild = false;
    _currentFramePaintMicroseconds = 0;
    _hasCurrentFramePaint = false;
    _performanceFrameContexts.clear();
    _pendingFrameTimings.clear();
    _pendingFrameTimingKeys.clear();
    _handledFrameTimingKeys.clear();
    _performanceLongFrameEvents.clear();
    _deliveredLongFrameEvents.clear();
    _dirtyDeliveredLongFrameTimestamps.clear();
    _lastUnmatchedLongFrameTimestamp = null;
  }

  double _nativeDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeDurationsMs);

  double _decodeDurationP95() =>
      _PocketViewState._durationListP95(_performanceDecodeDurationsMs);

  double _diffDurationP95() => _PocketViewState._durationListP95(_performanceDiffDurationsMs);

  double _buildDurationP95() => _PocketViewState._durationListP95(_performanceBuildDurationsMs);

  double _paintDurationP95() => _PocketViewState._durationListP95(_performancePaintDurationsMs);

  double _nativeJsTickDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeJsTickDurationsMs);

  double _nativeLive2dUpdateDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeLive2dUpdateDurationsMs);

  double _nativeLive2dEmitDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeLive2dEmitDurationsMs);

  double _nativeRelayoutDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeRelayoutDurationsMs);

  double _nativeDrawDecodeDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeDrawDecodeDurationsMs);

  double _nativeSpliceDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeSpliceDurationsMs);

  double _nativeEncodeDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeEncodeDurationsMs);

  double _nativeOtherDurationP95() =>
      _PocketViewState._durationListP95(_performanceNativeOtherDurationsMs);

  void _flushPendingFrameStageDurations() {
    double? buildMs;
    double? paintMs;
    if (_hasCurrentFrameBuild) {
      buildMs =
          _currentFrameBuildMicroseconds / Duration.microsecondsPerMillisecond;
      _performanceBuildDurationsMs.add(buildMs);
      _currentFrameBuildMicroseconds = 0;
      _hasCurrentFrameBuild = false;
    }
    if (_hasCurrentFramePaint) {
      paintMs =
          _currentFramePaintMicroseconds / Duration.microsecondsPerMillisecond;
      _performancePaintDurationsMs.add(paintMs);
      _currentFramePaintMicroseconds = 0;
      _hasCurrentFramePaint = false;
    }
    if (buildMs != null || paintMs != null) {
      debugOnPocketFrameStageAttribution?.call(
        buildMs: buildMs,
        paintMs: paintMs,
      );
    }
  }

  void _scheduleFrameStageFlush() {
    if (_frameStageFlushScheduled || !mounted) return;
    _frameStageFlushScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _frameStageFlushScheduled = false;
      if (!_performanceCollectionEnabled) return;
      _flushPendingFrameStageDurations();
    });
  }

  void _onCanvasPaintMicroseconds(int microseconds) {
    if (!_performanceCollectionEnabled) return;
    _currentFramePaintMicroseconds += microseconds;
    _hasCurrentFramePaint = true;
    _scheduleFrameStageFlush();
  }

  void _recordActiveFrameContext({
    required Duration timestamp,
    required Duration nativeDuration,
    double? activeGapMs,
  }) {
    final nativeMs = _PocketViewState._durationMilliseconds(nativeDuration);
    final context = _PocketPerformanceFrameContext(
      vsyncTimestamp: timestamp,
      wallClock: DateTime.now().toUtc(),
      refreshHz: _refreshHz,
      nativeMs: nativeMs,
      activeGapMs: activeGapMs,
    );
    _queueFrameContext(context);
    // FrameTiming is reported asynchronously and is not available on every
    // embedding/test binding. Native/active-gap evidence is still a valid
    // long-frame event; a later FrameTiming callback merges build/raster data
    // into this same timestamp when it exists.
    final budgetMs = 1000.0 / _refreshHz;
    if (_exceedsLongFrameThreshold(nativeMs, budgetMs) ||
        _exceedsLongFrameThreshold(activeGapMs, budgetMs)) {
      _mergeLongFrameEvent(
        PocketLongFrameEvent(
          timestamp: context.wallClock,
          refreshHz: _refreshHz,
          budgetMs: budgetMs,
          nativeMs: nativeMs,
          activeGapMs: activeGapMs,
          scope: 'pocketView',
        ),
      );
      if (_idleStartedAt != null &&
          !_deliveredLongFrameEvents.containsKey(context.wallClock)) {
        _emitPendingLongFrameSample();
      }
    }
  }

  void _deliverPerformanceSample(PocketPerformanceSample sample) {
    final callback = widget.onPerformanceSample;
    if (callback != null) {
      try {
        callback(sample);
      } catch (error, stackTrace) {
        // Diagnostics must never stop the render ticker or turn a callback
        // failure into a runtime rollback. Keep it in Flutter's diagnostics
        // channel instead of invoking the runtime error callback.
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'pocket_flutter',
            context: ErrorDescription(
              'while delivering PocketView.onPerformanceSample',
            ),
          ),
        );
      }
    }
  }

  void _emitPendingLongFrameSample() {
    if (_performanceLongFrameEvents.isEmpty) return;
    _flushPendingFrameStageDurations();
    final events = List<PocketLongFrameEvent>.of(
      _performanceLongFrameEvents,
      growable: false,
    );
    final burstSample = PocketPerformanceSample(
      timestamp: DateTime.now().toUtc(),
      fps: 0,
      frames: 0,
      durationMs: 0,
      maxGapMs: _performanceMaxGapMs,
      slowFrames: _performanceSlowFrames,
      nativeMsP95: _nativeDurationP95(),
      decodeMsP95: _decodeDurationP95(),
      diffMsP95: _diffDurationP95(),
      buildMsP95: _buildDurationP95(),
      paintMsP95: _paintDurationP95(),
      nativeJsTickMsP95: _nativeJsTickDurationP95(),
      nativeLive2dUpdateMsP95: _nativeLive2dUpdateDurationP95(),
      nativeLive2dEmitMsP95: _nativeLive2dEmitDurationP95(),
      nativeRelayoutMsP95: _nativeRelayoutDurationP95(),
      nativeDrawDecodeMsP95: _nativeDrawDecodeDurationP95(),
      nativeSpliceMsP95: _nativeSpliceDurationP95(),
      nativeEncodeMsP95: _nativeEncodeDurationP95(),
      nativeOtherMsP95: _nativeOtherDurationP95(),
      refreshHz: _refreshHz,
      longFrameEvents: events,
    );
    _rememberDeliveredLongFrameEvents(events);
    _performanceLongFrameEvents.clear();
    // The active burst is complete. Start a fresh active window after the
    // next wake; idle wall-clock time must not enter its denominator.
    _performanceWindowStart = null;
    _performanceLastTick = null;
    _performanceFrames = 0;
    _performanceMaxGapMs = 0;
    _performanceSlowFrames = 0;
    _clearPerformanceStageLists();
    _deliverPerformanceSample(burstSample);
  }

  void _queueDeliveredLongFrameUpdates() {
    if (_dirtyDeliveredLongFrameTimestamps.isEmpty) return;
    for (final timestamp in List<DateTime>.of(
      _dirtyDeliveredLongFrameTimestamps,
    )) {
      final event = _deliveredLongFrameEvents.remove(timestamp);
      _dirtyDeliveredLongFrameTimestamps.remove(timestamp);
      if (event == null) continue;
      if (_performanceLongFrameEvents.length >= 64) {
        _performanceLongFrameEvents.removeAt(0);
      }
      _performanceLongFrameEvents.add(event);
    }
  }

  void _recordPerformanceTick(
    Duration elapsed,
    Duration nativeDuration, {
    int decodeMicroseconds = 0,
    int diffMicroseconds = 0,
    PocketNativeStageTimings nativeStages = PocketNativeStageTimings.zero,
  }) {
    final clockElapsed = elapsed;
    // `_idleStartedAt` is the authoritative marker that the scheduler parked
    // after the previous active turn. `_wakeTicker` may run while the ticker
    // is still active (for example when an external callback arrives at the
    // park boundary), so `_resumedFromIdle` alone can miss this transition.
    final resumedFromIdle = _resumedFromIdle || _idleStartedAt != null;
    if (_performanceWindowStart == null) {
      // This baseline is created after runtime loading, so startup
      // evaluation and the initial frame are intentionally excluded.
      _performanceWindowStart = clockElapsed;
      _performanceLastTick = clockElapsed;
      // A known-idle guest may not have produced a ticker callback before its
      // first later wake. In that case no pre-idle performance interval
      // exists to adjust, so establish a fresh baseline here.
      if (resumedFromIdle) {
        _resumedFromIdle = false;
        _idleStartedAt = null;
        _queueDeliveredLongFrameUpdates();
      }
      debugOnPocketTickAttribution?.call(
        nativeMs:
            nativeDuration.inMicroseconds /
            Duration.microsecondsPerSecond *
            1000.0,
        decodeMs: decodeMicroseconds / Duration.microsecondsPerMillisecond,
        diffMs: diffMicroseconds / Duration.microsecondsPerMillisecond,
        nativeStages: nativeStages,
      );
      _recordActiveFrameContext(
        timestamp: clockElapsed,
        nativeDuration: nativeDuration,
      );
      return;
    }
    final previous = _performanceLastTick;
    if (previous == null) return;
    var gapMs = math
        .max(
          0.0,
          (clockElapsed - previous).inMicroseconds /
              Duration.microsecondsPerSecond *
              1000.0,
        )
        .toDouble();
    if (resumedFromIdle) {
      // Idle sleep is intentional and must not be reported as a dropped
      // display frame. Keep the active performance window continuous by
      // removing the sleep interval from its elapsed denominator.
      final idleStarted = _idleStartedAt;
      if (idleStarted != null && _performanceWindowStart != null) {
        _performanceWindowStart =
            _performanceWindowStart! + (clockElapsed - idleStarted);
      }
      _resumedFromIdle = false;
      _idleStartedAt = null;
      gapMs = 0;
    }
    _performanceMaxGapMs = math.max(_performanceMaxGapMs, gapMs).toDouble();
    final frameBudgetMs = 1000.0 / _refreshHz;
    if (gapMs > frameBudgetMs * 1.5) _performanceSlowFrames++;
    _recordActiveFrameContext(
      timestamp: clockElapsed,
      nativeDuration: nativeDuration,
      activeGapMs: gapMs,
    );
    _performanceLastTick = clockElapsed;
    _performanceFrames++;
    final nativeMs =
        nativeDuration.inMicroseconds / Duration.microsecondsPerSecond * 1000.0;
    final decodeMs = decodeMicroseconds / Duration.microsecondsPerMillisecond;
    final diffMs = diffMicroseconds / Duration.microsecondsPerMillisecond;
    _performanceNativeDurationsMs.add(nativeMs);
    _performanceDecodeDurationsMs.add(decodeMs);
    _performanceDiffDurationsMs.add(diffMs);
    _performanceNativeJsTickDurationsMs.add(nativeStages.jsTickMs);
    _performanceNativeLive2dUpdateDurationsMs.add(nativeStages.live2dUpdateMs);
    _performanceNativeLive2dEmitDurationsMs.add(nativeStages.live2dEmitMs);
    _performanceNativeRelayoutDurationsMs.add(nativeStages.relayoutMs);
    _performanceNativeDrawDecodeDurationsMs.add(nativeStages.drawDecodeMs);
    _performanceNativeSpliceDurationsMs.add(nativeStages.spliceMs);
    _performanceNativeEncodeDurationsMs.add(nativeStages.encodeMs);
    _performanceNativeOtherDurationsMs.add(nativeStages.otherMs);
    debugOnPocketTickAttribution?.call(
      nativeMs: nativeMs,
      decodeMs: decodeMs,
      diffMs: diffMs,
      nativeStages: nativeStages,
    );

    final start = _performanceWindowStart!;
    final durationMs =
        (clockElapsed - start).inMicroseconds /
        Duration.microsecondsPerSecond *
        1000.0;
    if (durationMs < 1000 || _performanceFrames == 0) return;

    _flushPendingFrameStageDurations();
    final fps = _performanceFrames * 1000.0 / durationMs;
    final events = List<PocketLongFrameEvent>.of(
      _performanceLongFrameEvents,
      growable: false,
    );
    final sample = PocketPerformanceSample(
      timestamp: DateTime.now().toUtc(),
      fps: fps,
      frames: _performanceFrames,
      durationMs: durationMs,
      maxGapMs: _performanceMaxGapMs,
      slowFrames: _performanceSlowFrames,
      nativeMsP95: _nativeDurationP95(),
      decodeMsP95: _decodeDurationP95(),
      diffMsP95: _diffDurationP95(),
      buildMsP95: _buildDurationP95(),
      paintMsP95: _paintDurationP95(),
      nativeJsTickMsP95: _nativeJsTickDurationP95(),
      nativeLive2dUpdateMsP95: _nativeLive2dUpdateDurationP95(),
      nativeLive2dEmitMsP95: _nativeLive2dEmitDurationP95(),
      nativeRelayoutMsP95: _nativeRelayoutDurationP95(),
      nativeDrawDecodeMsP95: _nativeDrawDecodeDurationP95(),
      nativeSpliceMsP95: _nativeSpliceDurationP95(),
      nativeEncodeMsP95: _nativeEncodeDurationP95(),
      nativeOtherMsP95: _nativeOtherDurationP95(),
      refreshHz: _refreshHz,
      longFrameEvents: events,
    );
    _rememberDeliveredLongFrameEvents(events);
    // Keep only the current one-second window; the host owns persistent
    // history. Preserve the elapsed baseline so a long first gap in the next
    // window remains visible instead of being discarded at this boundary.
    _performanceWindowStart = clockElapsed;
    _performanceLastTick = clockElapsed;
    _performanceFrames = 0;
    _performanceMaxGapMs = 0;
    _performanceSlowFrames = 0;
    _clearPerformanceStageLists();
    _performanceLongFrameEvents.clear();
    _deliverPerformanceSample(sample);
  }
}
