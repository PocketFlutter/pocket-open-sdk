part of '../pocket_view.dart';

extension _PocketViewStateStartupAndRuntime on _PocketViewState {
  Future<void> _start() async {
    PocketRuntime? startupRuntime;
    try {
      if (widget.runtime != null && widget.recordingFactory != null) {
        throw ArgumentError(
          'An injected runtime owns its recording configuration',
        );
      }
      _refreshHz = _readRefreshRate();
      if (_refreshHz.isFinite && _refreshHz > 0) {
        // This is only the first-ticker fallback. Subsequent callbacks use
        // their actual elapsed timestamps; no 120-Hz work is fabricated on a
        // 60-Hz display. Native tickHz remains the bundle/core rate.
        _firstFrameDeltaMs = 1000.0 / _refreshHz;
      }
      final runtimeViewport = _desiredRuntimeViewport;
      if (widget.runtime == null && !_isUsableSize(runtimeViewport)) {
        throw ArgumentError.value(
          runtimeViewport,
          'viewport',
          'must have finite positive dimensions',
        );
      }
      if (widget.tickHz < 1 || widget.tickHz > 120) {
        throw RangeError.range(widget.tickHz, 1, 120, 'tickHz');
      }
      final usedDebugSelfOwnedFactory =
          widget.runtime == null && debugPocketSelfOwnedRuntimeFactory != null;
      final runtime = startupRuntime =
          widget.runtime ??
          (usedDebugSelfOwnedFactory
              ? debugPocketSelfOwnedRuntimeFactory!(runtimeViewport!)
              : FfiPocketRuntime.open(
                  recording: (() {
                    final controller = widget.recordingFactory?.call();
                    _ownedRecordingController?.removeAfterFinishListener(
                      _onOwnedRecordingFinished,
                    );
                    _ownedRecordingController = controller;
                    controller?.addAfterFinishListener(
                      _onOwnedRecordingFinished,
                    );
                    return controller;
                  })(),
                  memoryLimits: widget.memoryLimits,
                  guestSecurity: widget.guestSecurity,
                  width: runtimeViewport!.width,
                  height: runtimeViewport.height,
                  rasterDensity: pocketRasterDensity(
                    View.of(context).devicePixelRatio *
                        _projectionScaleForHostWidth(
                          _hostConstraints?.width ?? runtimeViewport.width,
                        ),
                  ),
                  tickHz: widget.tickHz,
                ));
      if (!widget.memoryLimits.isEmpty &&
          !usedDebugSelfOwnedFactory &&
          (runtime is! FfiPocketRuntime ||
              runtime.memoryLimits != widget.memoryLimits)) {
        throw UnsupportedError(
          'An injected runtime must enforce the requested memory limits at creation',
        );
      }
      // Host font metrics first: a recording locks its font snapshot with the first recorded transaction, and compositor,
      // offload, worker and auxiliary configuration are transactions. Syncing after them would be deferred until the
      // recording finishes, and a bytecode package that needs native text layout could not load.
      syncPocketHostFonts(
        runtime,
        fontFamilyFallback: widget.fontFamilyFallback,
      );
      if (widget.compositorSurfaces.isNotEmpty) {
        if (runtime is! PocketCompositorRuntime) {
          throw UnsupportedError(
            'Runtime does not support compositor registration',
          );
        }
        (runtime as PocketCompositorRuntime).configureCompositor(
          widget.compositorSurfaces,
        );
      }
      final offloadFactory = widget.offloadProviderFactory;
      if (offloadFactory != null) {
        if (runtime is! PocketOffloadRuntime) {
          throw UnsupportedError('Runtime does not support PocketJS offload');
        }
        final provider = offloadFactory();
        try {
          (runtime as PocketOffloadRuntime).configureOffload(
            provider,
            onWake: () {
              if (mounted && !_isDisposed) _wakeTicker();
            },
          );
        } catch (_) {
          unawaited(provider.close().catchError((Object _) {}));
          rethrow;
        }
      }
      final worker = widget.workerProgram;
      if (worker != null) {
        if (runtime is! PocketWorkerRuntime) {
          throw UnsupportedError('Runtime does not support PocketJS workers');
        }
        (runtime as PocketWorkerRuntime).configureWorker(
          worker,
          onWake: () {
            if (mounted && !_isDisposed) _wakeTicker();
          },
        );
      }
      final ownsRuntime = widget.runtime == null;
      _ownsRuntime = ownsRuntime;
      final auxiliaryViewport = widget.auxiliaryViewport;
      if (auxiliaryViewport != null) {
        if (!auxiliaryViewport.width.isFinite ||
            !auxiliaryViewport.height.isFinite ||
            auxiliaryViewport.width <= 0 ||
            auxiliaryViewport.height <= 0) {
          throw ArgumentError.value(
            auxiliaryViewport,
            'auxiliaryViewport',
            'must have finite positive dimensions',
          );
        }
        runtime.enableAuxiliary(
          auxiliaryViewport.width,
          auxiliaryViewport.height,
        );
      }
      final implicitBytecode =
          widget.bytecodeAsset == null &&
          widget.bytecodeBytes == null &&
          widget.packageSource == null &&
          widget.jsSource == null &&
          widget.pakAsset == null &&
          widget.pakBytes == null &&
          widget.bytecodeMetadataAsset == _PocketViewState._defaultBytecodeMetadataAsset &&
          !widget._jsAssetWasExplicit &&
          widget.jsAsset == _PocketViewState._defaultSourceAsset;
      final bytecodeMode =
          implicitBytecode ||
          widget.bytecodeAsset != null ||
          widget.bytecodeBytes != null;
      final source = bytecodeMode
          ? ''
          : widget.jsSource ??
                (widget.packageSource == null
                    ? await rootBundle.loadString(widget.jsAsset)
                    : '');
      _vectorCache.clear();
      final first = implicitBytecode
          ? await _loadBytecodeAssets(
              runtime,
              bytecodeAsset: _PocketViewState._defaultBytecodeAsset,
              metadataAsset: _PocketViewState._defaultBytecodeMetadataAsset,
              pakAsset: _PocketViewState._defaultPakAsset,
            )
          : await _loadPreparedPackage(runtime, source);
      if (!mounted) {
        _detachRuntime(fallback: runtime);
        return;
      }
      _runtime = runtime;
      // Loading can finish while the app is backgrounded or explicitly hidden.
      // Synchronize native wall-clock accounting before attaching callbacks;
      // the startup load/first frame above remains the one permitted prewarm
      // turn, while all later guest work is gated by effective activity.
      pocketSetSchedulerPaused(runtime, !_effectiveActive);
      _duplexChannel = _openDuplexChannel(runtime);
      _controller._attach(
        runtime,
        () {
          _markSceneNeedsBuild();
        },
        onMessageSent: _wakeTicker,
        onImmediateWork: _scheduleImmediateControlPump,
        duplexChannel: _duplexChannel,
        canSendImmediately: () => _effectiveActive && !_loading,
        onAppActiveChanged: _onControllerActivityChanged,
        captureScene: _capturePocketViewScene,
        captureOffscreenScene: _capturePocketViewOffscreenScene,
        refreshHostFonts: _refreshHostFontsNow,
        textLayoutCacheStats: () => _textLayoutCache.stats,
        videoDiagnosticsSnapshot: _currentVideoDiagnosticsSnapshot,
        lastVideoErrorSummary: _currentLastVideoErrorSummary,
      );
      // Re-publish any source that was updated before the runtime finished
      // loading (keyboard or external provider). A neutral source does not
      // create an unsolicited startup message.
      _controller._setKeyboardButtons(
        widget.keyboardInputEnabled ? _keyboardButtonsForPressedKeys() : 0,
      );
      _controller._publishButtonSources();
      final visualFirst = _visualFrame(first);
      _frame = visualFirst;
      _auxiliaryFrame = visualFirst.auxiliary;
      final waitForInitialImages = _imageAssetsForFrame(first).isNotEmpty;
      if (!mounted) return;
      _beginInvalidationBatch();
      try {
        // Fold video commands into the registration state before resource
        // coordination. A first-frame command may intentionally target a
        // video whose DrawOp is still culled; loading must observe that final
        // intent instead of falling back to autoplay.
        _handleVideoEvents(first.events);
        // Keep the loading surface visible until image/mask resources used by
        // the first DrawList have become paintable. Later frames continue to
        // use the existing demand-driven, non-blocking resource path.
        if (waitForInitialImages) {
          await _requestResources(
            first,
            waitForInitialImages: true,
            startupStage: PocketStartupStage.decodingInitialResources,
          );
          _setStartupProgress(
            const PocketStartupProgress(
              stage: PocketStartupStage.applyingDisplayGeometry,
            ),
          );
          await _flushPendingStartupResizes();
          if (!mounted || _isDisposed) return;
        } else {
          // Do not insert an async turn before controller events and the first
          // ticker wake when there is no image/mask to gate. The loading
          // surface remains visible until display geometry has produced its
          // zero-time layout frame below.
          unawaited(_requestResources(first));
        }
        // Keep non-video event dispatch (including text input and onEvent)
        // at its established point after the resource request is scheduled.
        _handleEvents(first.events);
      } finally {
        _endInvalidationBatch();
      }
      if (!mounted || _isDisposed) return;

      _setStartupProgress(
        const PocketStartupProgress(
          stage: PocketStartupStage.applyingDisplayGeometry,
        ),
      );

      if (ownsRuntime && _pendingResize != null) {
        await _flushPendingStartupResizes();
        if (!mounted || _isDisposed) return;
      }

      // The initial guest frame was evaluated before Flutter could publish its
      // host display facts. Keep it behind the existing loading surface while
      // the existing display.viewport event updates the guest at zero elapsed
      // time. No runtime message is sent until resources and first-frame
      // events above have been consumed, so their resource ledger and events
      // remain ordered and single-shot.
      _loading = false;
      final safeAreaSentImmediately = _reportSafeArea();
      if (_runtime == null || _error != null) return;
      final initialEventsSentImmediately = _sendInitialEvents();
      if (_runtime == null || _error != null) return;
      if (safeAreaSentImmediately || initialEventsSentImmediately) {
        final deltaFn = debugPocketFrameDeltaAtOverride ?? pocketFrameDeltaAt;
        final geometryFrame = deltaFn(runtime, 0);
        _idleWakeCreditMicroseconds = 0;
        if (geometryFrame != null) {
          _applyFrame(geometryFrame, requestResources: false);
          // _applyFrame may change the first visible DrawList. Reuse the same
          // loading gate while its newly referenced images are admitted.
          _loading = true;
          await _requestResources(
            geometryFrame,
            waitForInitialImages: true,
            startupStage: PocketStartupStage.applyingDisplayGeometry,
          );
          if (!mounted || _isDisposed) return;
          _loading = false;
        }
      }
      if (!mounted || _isDisposed) return;
      widget.onReady?.call(_controller);
      if (!mounted) return;
      _reportAccessibilityPreferences();
      _setViewState(() {});
      _scheduleSafeAreaReport();
      _ticker = createTicker(_onTick);
      // Runtime loading/evaluation and the first frame above are startup
      // work, not display samples. Begin the bounded performance window only
      // when the post-startup ticker is about to run.
      _lastSchedulerTimestamp =
          SchedulerBinding.instance.currentSystemFrameTimeStamp;
      _resetPerformanceWindow();
      if (_effectiveActive) {
        pocketSetSchedulerPaused(runtime, false);
        final hadPendingMessages = _controller.pendingMessageCount > 0;
        if (hadPendingMessages) {
          _controller._flushPendingMessages();
        }
        final wakePending =
            _wakePendingUntilTickerCreated || hadPendingMessages;
        _wakePendingUntilTickerCreated = false;
        if (wakePending) {
          _ticker!.start();
        } else {
          _applyRuntimeScheduleAfterGuestTurn();
        }
      } else {
        // A hidden/prewarmed view may have emitted an IME or video event from
        // its initial frame. Close/pause those platform resources now that
        // startup has completed, while retaining the guest's visual frame.
        _pauseGuestForActivity();
      }
    } catch (error) {
      _detachRuntime(fallback: startupRuntime);
      if (!mounted) return;
      _setViewState(() {
        _loading = false;
        _error = error;
      });
      widget.onError?.call(error);
    }
  }

  Future<PocketFrame> _loadPreparedPackage(
    PocketRuntime runtime,
    String source,
  ) async {
    final packageSource = widget.packageSource;
    // A prepared package is authoritative when present. This matters when a
    // host also supplies its built-in bytecode asset as a UI fallback: the
    // signed package must win, and a bytecode entry must never be decoded as
    // UTF-8 source.
    if (packageSource != null) {
      if (packageSource.entryFormat == 'quickjs-bytecode' ||
          packageSource.entryFormat == 'bytecode') {
        final effectiveRuntimeDeps = widget.runtimeDependencies.isNotEmpty
            ? widget.runtimeDependencies
            : packageSource.runtimeDependencies;
        final effectiveResourceDeps = widget.resourceDependencies.isNotEmpty
            ? widget.resourceDependencies
            : packageSource.resourceDependencies;
        if (effectiveRuntimeDeps.isNotEmpty &&
            widget.runtimeDepResolver != null &&
            runtime is PocketBundledBytecodeRuntime) {
          return _loadBytecodeFilesWithRuntimeDeps(
            runtime as PocketBundledBytecodeRuntime,
            bytecodeRuntime: runtime,
            appBytecodePath: packageSource.entryPath,
            appPakPath: packageSource.pakPath,
            runtimeDependencies: effectiveRuntimeDeps,
            resourceDependencies: effectiveResourceDeps,
            expectedRuntimeAbi: packageSource.runtimeAbi,
          );
        }
        if (runtime is FfiPocketRuntime) {
          return runtime.loadBytecodeFiles(
            bytecodePath: packageSource.entryPath,
            pakPath: packageSource.pakPath,
            expectedRuntimeAbi: packageSource.runtimeAbi,
          );
        }
        final bytes = await File(packageSource.entryPath).readAsBytes();
        return runtime.loadBytecode(
          bytes,
          await _readPakFile(packageSource.pakPath),
          expectedRuntimeAbi: packageSource.runtimeAbi,
        );
      }
      if (runtime is FfiPocketRuntime) {
        try {
          return await runtime.loadFiles(
            sourcePath: packageSource.entryPath,
            pakPath: packageSource.pakPath,
          );
        } on UnsupportedError {
          // Older mobile binaries predate the path ABI. Fall through to the
          // safe, compatible byte-copy path below.
        }
      }
      final fallbackSource = source.isEmpty
          ? await File(packageSource.entryPath).readAsString()
          : source;
      return runtime.load(
        fallbackSource,
        await _readPakFile(packageSource.pakPath),
      );
    }
    final bytecodeAsset = widget.bytecodeAsset;
    final bytecodeBytes = widget.bytecodeBytes;
    if (bytecodeAsset != null || bytecodeBytes != null) {
      final metadata = widget.bytecodeMetadata;
      final metadataAsset = widget.bytecodeMetadataAsset;
      final pak = widget.pakBytes;
      final pakAsset = widget.pakAsset;
      final borrowAssetBuffer = runtime is FfiPocketRuntime;
      return _loadBundledBytecode(
        runtime,
        bytecodeBytes != null
            ? Future.value(bytecodeBytes)
            : _loadBinaryAsset(bytecodeAsset!, borrow: borrowAssetBuffer),
        metadata != null
            ? Future.value(metadata)
            : metadataAsset != null
            ? rootBundle.loadString(metadataAsset)
            : Future.error(
                const PocketRuntimeException(
                  'bytecode metadata asset is required; source fallback is disabled',
                ),
              ),
        pak != null || pakAsset == null
            ? Future.value(pak)
            : _loadBinaryAsset(pakAsset, borrow: borrowAssetBuffer),
      );
    }
    final pakAsset = widget.pakAsset;
    final pak =
        widget.pakBytes ??
        (pakAsset == null
            ? null
            : await _loadBinaryAsset(pakAsset, borrow: false));
    return pak == null ? runtime.eval(source) : runtime.load(source, pak);
  }

  Future<PocketFrame> _loadBytecodeAssets(
    PocketRuntime runtime, {
    required String bytecodeAsset,
    required String metadataAsset,
    required String pakAsset,
  }) async {
    final borrowAssetBuffer = runtime is FfiPocketRuntime;
    return _loadBundledBytecode(
      runtime,
      _loadBinaryAsset(bytecodeAsset, borrow: borrowAssetBuffer),
      rootBundle.loadString(metadataAsset),
      _loadBinaryAsset(pakAsset, borrow: borrowAssetBuffer),
    );
  }

  Future<PocketFrame> _loadBundledBytecode(
    PocketRuntime runtime,
    Future<Uint8List> bytesFuture,
    Future<String> metadataFuture,
    Future<Uint8List?> pakFuture,
  ) async {
    // Reads have started in parallel. Attach error handlers now so a later
    // read can fail safely while the ordered awaits preserve the first error.
    metadataFuture.ignore();
    pakFuture.ignore();
    final bytes = await bytesFuture;
    final metadata = await metadataFuture;
    final pak = await pakFuture;
    if (widget.runtimeDepResolver != null &&
        runtime is PocketBundledBytecodeRuntime &&
        pak != null) {
      final parsedMeta = PocketBytecodeMetadata.fromJsonString(metadata);
      final effectiveRuntimeDeps = widget.runtimeDependencies.isNotEmpty
          ? widget.runtimeDependencies
          : parsedMeta.runtimeDependencies;
      final effectiveResourceDeps = widget.resourceDependencies.isNotEmpty
          ? widget.resourceDependencies
          : parsedMeta.resourceDependencies;
      if (effectiveRuntimeDeps.isNotEmpty) {
        _validateBundledBytecodeMetadata(parsedMeta, bytes, runtime);
        final tempDir = await Directory.systemTemp.createTemp('pocket_rt_app_');
        try {
          final appQjbcFile = File('${tempDir.path}/app.qjbc');
          final appPakFile = File('${tempDir.path}/app.pak');
          await appQjbcFile.writeAsBytes(bytes, flush: true);
          await appPakFile.writeAsBytes(pak, flush: true);
          return await _loadBytecodeFilesWithRuntimeDeps(
            runtime as PocketBundledBytecodeRuntime,
            bytecodeRuntime: runtime,
            appBytecodePath: appQjbcFile.path,
            appPakPath: appPakFile.path,
            runtimeDependencies: effectiveRuntimeDeps,
            resourceDependencies: effectiveResourceDeps,
            expectedRuntimeAbi: parsedMeta.runtimeAbi,
          );
        } finally {
          try {
            if (await tempDir.exists()) await tempDir.delete(recursive: true);
          } catch (_) {}
        }
      }
    }
    return _loadBytecodePayload(runtime, bytes, metadata, pak);
  }

  void _validateBundledBytecodeMetadata(
    PocketBytecodeMetadata metadata,
    Uint8List bytes,
    PocketRuntime runtime,
  ) {
    if (metadata.entryFormat != 'quickjs-bytecode' ||
        metadata.kind != 'script' ||
        metadata.formatVersion != 1 ||
        metadata.bindingGeneration <= 0 ||
        metadata.tickHz != widget.tickHz ||
        metadata.bytecodeBytes != bytes.length) {
      throw const PocketRuntimeException(
        'bytecode metadata does not match host entry',
      );
    }
    final actualAbi = runtime.actualAbi;
    if (actualAbi != null && actualAbi != metadata.runtimeAbi) {
      throw PocketRuntimeException(
        'bytecode runtimeAbi mismatch: package=${metadata.runtimeAbi} host=$actualAbi',
      );
    }
    if (metadata.fonts == 'host' &&
        runtime is FfiPocketRuntime &&
        !runtime.hasHostFonts) {
      throw const PocketRuntimeException(
        'bytecode package requires host-native fonts (text.layout.native), but host font metrics are not installed',
      );
    }
  }

  Future<PocketFrame> _loadBytecodeFilesWithRuntimeDeps(
    PocketBundledBytecodeRuntime bundledRuntime, {
    required PocketRuntime bytecodeRuntime,
    required String appBytecodePath,
    required String appPakPath,
    required Map<String, String> runtimeDependencies,
    required Map<String, String> resourceDependencies,
    String? expectedRuntimeAbi,
  }) async {
    final resolver = widget.runtimeDepResolver!;
    final baseline =
        widget.hostBaseline ??
        PocketHostBaselineIdentity(
          hostSdkVersion: kPocketHostSdkVersion,
          bytecodeAbi: bytecodeRuntime.actualAbi ?? kPocketHostBytecodeAbi,
          bindingGeneration: bundledRuntime.bindingGeneration ?? 12,
        );
    final resolved = await resolver.resolveForDependencies(
      runtimeDependencies,
      resourceDependencies: resourceDependencies,
      hostBaseline: baseline,
      versionOverrides: widget.runtimeDepVersionOverrides,
      forceBaselineOnly: widget.forceBaselineRuntimeDepsOnly,
    );
    try {
      return await bundledRuntime.loadBytecodeBundleFiles(
        depBytecodePaths: resolved.bytecodePaths,
        appBytecodePath: appBytecodePath,
        depPakPaths: resolved.resourcePakPaths,
        appPakPath: appPakPath,
        expectedRuntimeAbi: expectedRuntimeAbi,
      );
    } catch (error) {
      if (!resolved.usedHotUpdate || widget.forceBaselineRuntimeDepsOnly) {
        rethrow;
      }
      await resolver.reportFailure(resolved, error);
      final fallback = await resolver.resolveForDependencies(
        runtimeDependencies,
        resourceDependencies: resourceDependencies,
        hostBaseline: baseline,
        versionOverrides: widget.runtimeDepVersionOverrides,
        forceBaselineOnly: true,
      );
      return await bundledRuntime.loadBytecodeBundleFiles(
        depBytecodePaths: fallback.bytecodePaths,
        appBytecodePath: appBytecodePath,
        depPakPaths: fallback.resourcePakPaths,
        appPakPath: appPakPath,
        expectedRuntimeAbi: expectedRuntimeAbi,
      );
    }
  }

  PocketFrame _loadBytecodePayload(
    PocketRuntime runtime,
    Uint8List bytes,
    String metadataSource,
    Uint8List? pak,
  ) {
    if (pak == null) {
      throw const PocketRuntimeException(
        'bytecode loading requires a PAK asset',
      );
    }
    final metadata = PocketBytecodeMetadata.fromJsonString(metadataSource);
    if (metadata.entryFormat != 'quickjs-bytecode' ||
        metadata.kind != 'script' ||
        metadata.formatVersion != 1 ||
        metadata.bindingGeneration <= 0 ||
        metadata.tickHz != widget.tickHz ||
        metadata.bytecodeBytes != bytes.length) {
      throw const PocketRuntimeException(
        'bytecode metadata does not match host entry',
      );
    }
    final actualAbi = runtime.actualAbi;
    if (actualAbi != null && actualAbi != metadata.runtimeAbi) {
      throw PocketRuntimeException(
        'bytecode runtimeAbi mismatch: package=${metadata.runtimeAbi} host=$actualAbi',
      );
    }
    if (metadata.fonts == 'host' &&
        runtime is FfiPocketRuntime &&
        !runtime.hasHostFonts) {
      throw const PocketRuntimeException(
        'bytecode package requires host-native fonts (text.layout.native), but host font metrics are not installed',
      );
    }
    return runtime.loadBytecode(
      bytes,
      pak,
      expectedRuntimeAbi: metadata.runtimeAbi,
    );
  }

  Future<Uint8List> _loadBinaryAsset(
    String asset, {
    required bool borrow,
  }) async {
    final data = await rootBundle.load(asset);
    final bytes = Uint8List.sublistView(data);
    // Native bytecode loading only reads these bytes into its FFI buffers.
    // Injected and web runtimes retain the existing owned-copy contract.
    return borrow ? bytes : Uint8List.fromList(bytes);
  }

  Future<Uint8List> _readPakFile(String filePath) async {
    return File(filePath).readAsBytes();
  }

  double _readRefreshRate() {
    final refreshRate = View.of(context).display.refreshRate;
    if (refreshRate.isFinite && refreshRate > 0) return refreshRate;
    return 60;
  }

  PocketDuplexChannel? _openDuplexChannel(PocketRuntime runtime) {
    if (runtime is! PocketBinaryDuplexRuntime) return null;
    try {
      return PocketDuplexChannel.fromRuntime(
        runtime as PocketBinaryDuplexRuntime,
        onIngressPublished: _wakeTicker,
      );
    } on UnsupportedError {
      // Native libraries without duplex ABI v2 use the binary message bridge.
      return null;
    } on StateError {
      // A host may have explicitly claimed the endpoint for another
      // embedding. Do not fail guest startup merely because the optional
      // transport is unavailable.
      return null;
    }
  }

  void _drainDuplexEvents() {
    final channel = _duplexChannel;
    if (channel == null || channel.isClosed) return;
    try {
      final events = channel.drainFromPocketJs();
      if (events.isEmpty) return;
      for (final event in events) {
        _controller._dispatchDuplexEvent(event);
        final callback = widget.onDuplexEvent;
        if (callback != null) {
          try {
            callback(event);
          } catch (error, stackTrace) {
            FlutterError.reportError(
              FlutterErrorDetails(
                exception: error,
                stack: stackTrace,
                library: 'pocket_flutter',
                context: ErrorDescription(
                  'while delivering PocketView.onDuplexEvent',
                ),
              ),
            );
          }
        }
      }
    } catch (error) {
      // A stale endpoint can race a reload/dispose. Close it and keep the
      // regular binary frame path alive; endpoint errors must not tear down the
      // guest that owns the view.
      channel.close();
      _duplexChannel = null;
      _controller._clearDuplexChannel(channel);
      if (mounted)
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            library: 'pocket_flutter',
            context: ErrorDescription('while draining Pocket duplex events'),
          ),
        );
    }
  }

  void _markRuntimeSleeping() {
    // Keep the first timestamp across arbitrarily long idle/deadline waits so
    // FPS accounting excludes the entire intentional sleep interval.
    final alreadyIdle = _idleStartedAt != null;
    _idleStartedAt ??= _lastSchedulerTimestamp;
    if (!alreadyIdle) _resumedFromIdle = false;
    _drainUnmatchedPendingFrameTimings();
    // A demand-driven guest can stop immediately after a long active burst.
    // Flush the bounded event through the existing performance callback now;
    // no extra ticker, timer or disk write is introduced here.
    _emitPendingLongFrameSample();
  }

  /// Applies the native scheduling snapshot after a completed guest turn.
  /// Injected/legacy runtimes default to continuous vsync because they cannot
  /// prove that the guest has no pending deadline.
  void _applyRuntimeScheduleAfterGuestTurn() {
    final runtime = _runtime;
    if (_isDisposed || !_effectiveActive || !mounted || runtime == null) {
      _cancelScheduledWake();
      _ticker?.stop();
      return;
    }

    final delayMs = pocketNextWakeDelayMilliseconds(runtime);
    if (!delayMs.isFinite || delayMs == 0) {
      // Zero and invalid snapshots are conservatively treated as continuous.
      _cancelScheduledWake();
      final ticker = _ticker;
      if (ticker != null && !ticker.isActive) ticker.start();
      return;
    }

    _cancelScheduledWake();
    // Park before publishing the diagnostic burst. The callback can send a
    // synchronous guest message, and _wakeTicker must observe the parked
    // ticker so that ingress gets a real turn instead of being followed by
    // this stale deadline.
    final ticker = _ticker;
    ticker?.stop();
    _markRuntimeSleeping();
    if (_isDisposed ||
        !_effectiveActive ||
        !mounted ||
        !identical(_runtime, runtime)) {
      _cancelScheduledWake();
      ticker?.stop();
      return;
    }
    // _markRuntimeSleeping can synchronously publish a sample and restart the
    // ticker through _wakeTicker. In that case the newly queued ingress owns
    // the next frame; never arm the pre-callback deadline as well.
    if (ticker?.isActive == true) {
      _cancelScheduledWake();
      return;
    }
    if (delayMs < 0) return;

    final scheduledRuntime = runtime;
    final microseconds = (delayMs * 1000).ceil();
    late final Timer scheduledWake;
    scheduledWake = Timer(
      Duration(microseconds: microseconds < 1 ? 1 : microseconds),
      () {
        if (!identical(_idleWakeTimer, scheduledWake) ||
            !identical(_runtime, scheduledRuntime)) {
          return;
        }
        _idleWakeTimer = null;
        _wakeTicker();
      },
    );
    _idleWakeTimer = scheduledWake;
  }

  void _scheduleImmediateControlPump() {
    if (_isDisposed ||
        !mounted ||
        !_effectiveActive ||
        _loading ||
        _runtime is! FfiPocketRuntime) {
      return;
    }
    if (_deliveringGuestOutput) {
      _immediateControlPumpPendingAfterDelivery = true;
      return;
    }
    if (_immediateControlPumpScheduled ||
        _immediateControlPumpsThisFrame >= _PocketViewState._maxImmediateControlPumpsPerFrame) {
      return;
    }
    _immediateControlPumpScheduled = true;
    scheduleMicrotask(_runImmediateControlPump);
  }

  void _runImmediateControlPump() {
    _immediateControlPumpScheduled = false;
    final runtime = _runtime;
    if (runtime is! FfiPocketRuntime ||
        _isDisposed ||
        !mounted ||
        !_effectiveActive ||
        _loading) {
      return;
    }
    if (_deliveringGuestOutput) {
      _immediateControlPumpPendingAfterDelivery = true;
      return;
    }
    if (_immediateControlPumpsThisFrame >= _PocketViewState._maxImmediateControlPumpsPerFrame) {
      _wakeTicker();
      return;
    }
    _immediateControlPumpsThisFrame++;
    if (!_immediateControlPumpResetScheduled) {
      _immediateControlPumpResetScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _immediateControlPumpResetScheduled = false;
        _immediateControlPumpsThisFrame = 0;
      });
    }
    try {
      _controller._flushPendingMessages();
      final deltaFn = debugPocketFrameDeltaAtOverride ?? pocketFrameDeltaAt;
      final next = deltaFn(runtime, 0);
      _beginGuestOutputDelivery();
      try {
        if (next != null) {
          _applyFrame(next);
        }
        _drainDuplexEvents();
      } finally {
        _finishGuestOutputDelivery();
      }
    } catch (error) {
      _failRuntime(error);
    }
  }

  void _beginGuestOutputDelivery() {
    _workPublishedDuringGuestOutput = false;
    _deliveringGuestOutput = true;
  }

  void _finishGuestOutputDelivery() {
    _deliveringGuestOutput = false;
    final immediatePending = _immediateControlPumpPendingAfterDelivery;
    _immediateControlPumpPendingAfterDelivery = false;
    final publishedWork = _workPublishedDuringGuestOutput;
    _workPublishedDuringGuestOutput = false;
    if (!publishedWork) {
      _applyRuntimeScheduleAfterGuestTurn();
      if (immediatePending) _scheduleImmediateControlPump();
      return;
    }

    // A host callback sent a response or published a duplex record after the
    // native capture. Give that ingress one owner-thread frame before asking
    // the native scheduler for a fresh snapshot.
    _cancelScheduledWake();
    if (_isDisposed || !_effectiveActive || !mounted || _runtime == null) {
      _ticker?.stop();
      return;
    }
    final ticker = _ticker;
    if (ticker == null) {
      _wakePendingUntilTickerCreated = true;
    } else if (!ticker.isActive) {
      if (_idleStartedAt != null) _resumedFromIdle = true;
      ticker.start();
    }
    if (immediatePending) _scheduleImmediateControlPump();
  }
}
