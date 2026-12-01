part of '../pocket_runtime.dart';

extension _FfiPocketRuntimeConfigAndFonts on FfiPocketRuntime {
  void _applyDeferredHostFontRefreshAfterRecordingImpl() {
    final pending = _deferredHostFontFallback;
    if (pending == null || _disposed || _traceClockReplayMode) return;
    _deferredHostFontFallback = null;
    syncHostFonts(fontFamilyFallback: pending);
  }

  void _lookupHostFontAbi() {
    if (_hostFontAbiLookedUp) return;
    _hostFontAbiLookedUp = true;
    try {
      _setHostFontMetrics = _resolvePocketAbi(
        'pocket_set_host_font_metrics',
        () => _library
            .lookupFunction<_SetHostFontMetricsNative, _SetHostFontMetricsDart>(
              'pocket_set_host_font_metrics',
            ),
        (addr) =>
            Pointer<NativeFunction<_SetHostFontMetricsNative>>.fromAddress(
              addr,
            ).asFunction<_SetHostFontMetricsDart>(),
      );
      _setHostGlyphCallback = _resolvePocketAbi(
        'pocket_set_host_glyph_measure_callback',
        () => _library.lookupFunction<
          _SetHostGlyphCallbackNative,
          _SetHostGlyphCallbackDart
        >('pocket_set_host_glyph_measure_callback'),
        (addr) =>
            Pointer<NativeFunction<_SetHostGlyphCallbackNative>>.fromAddress(
              addr,
            ).asFunction<_SetHostGlyphCallbackDart>(),
      );
    } on Object {
      _setHostFontMetrics = null;
      _setHostGlyphCallback = null;
    }
    try {
      _setHostTextCallback = _resolvePocketAbi(
        'pocket_set_host_text_measure_callback',
        () => _library.lookupFunction<
          _SetHostTextCallbackNative,
          _SetHostTextCallbackDart
        >('pocket_set_host_text_measure_callback'),
        (addr) =>
            Pointer<NativeFunction<_SetHostTextCallbackNative>>.fromAddress(
              addr,
            ).asFunction<_SetHostTextCallbackDart>(),
      );
    } on Object {
      _setHostTextCallback = null;
    }
  }

  void _pushNativeHostFontArrays(
    _SetHostFontMetricsDart setMetrics,
    List<double> lineHeights,
    List<double> cjkAdvances,
    List<double> asciiAdvances,
  ) {
    final lhPtr = calloc<Float>(pocketHostFontSlotCount);
    final cjkPtr = calloc<Float>(pocketHostFontSlotCount);
    final asciiCount = pocketHostFontSlotCount * pocketHostAsciiCount;
    final asciiPtr = calloc<Float>(asciiCount);
    try {
      lhPtr.asTypedList(pocketHostFontSlotCount).setAll(0, lineHeights);
      cjkPtr.asTypedList(pocketHostFontSlotCount).setAll(0, cjkAdvances);
      asciiPtr.asTypedList(asciiCount).setAll(0, asciiAdvances);
      final status = setMetrics(
        _handle,
        pocketHostFontSlotCount,
        lhPtr,
        cjkPtr,
        asciiPtr,
      );
      if (status != 0) _throwLastError('pocket_set_host_font_metrics failed');
    } finally {
      calloc.free(lhPtr);
      calloc.free(cjkPtr);
      calloc.free(asciiPtr);
    }
  }

  bool _installHostFontSnapshotImpl(PocketHostFontMetricsSnapshot snapshot) {
    _checkAlive();
    _lookupHostFontAbi();
    final setMetrics = _setHostFontMetrics;
    if (setMetrics == null) return false;
    _pushNativeHostFontArrays(
      setMetrics,
      snapshot.lineHeights,
      snapshot.cjkAdvances,
      snapshot.asciiAdvances,
    );
    _hasHostFonts = true;
    _invalidateDeltaBase();
    return true;
  }

  bool _syncHostFontsImpl({
    List<String> fontFamilyFallback = const <String>[],
  }) {
    _checkAlive();
    if (_traceClockReplayMode) return false;
    if (isHostFontRefreshDeferredForRecording) {
      _deferredHostFontFallback = List<String>.unmodifiable(fontFamilyFallback);
      return false;
    }
    _deferredHostFontFallback = null;
    _lookupHostFontAbi();
    final setMetrics = _setHostFontMetrics;
    final setGlyphCallback = _setHostGlyphCallback;
    final setTextCallback = _setHostTextCallback;
    if (setMetrics == null || (setTextCallback == null && setGlyphCallback == null)) {
      return false;
    }

    final metrics = PocketHostFontMetrics.forFallback(fontFamilyFallback);
    final fallbackCopy = List<String>.unmodifiable(fontFamilyFallback);
    _pushNativeHostFontArrays(
      setMetrics,
      metrics.lineHeights,
      metrics.cjkAdvances,
      metrics.asciiAdvances,
    );

    if (setTextCallback != null) {
      final textCallable = NativeCallable<_HostTextMeasureNative>.isolateLocal(
        (
          int _,
          int slot,
          double tracking,
          Pointer<Uint8> utf8Ptr,
          int utf8Len,
        ) => measurePocketHostTextRunUtf8(
          slot,
          tracking,
          utf8Ptr,
          utf8Len,
          fontFamilyFallback: fallbackCopy,
        ),
        exceptionalReturn: _hostFontCallbackExceptionalReturn,
      );
      final status = setTextCallback(_handle, textCallable.nativeFunction, 0);
      if (status != 0) {
        textCallable.close();
        _throwLastError('pocket_set_host_text_measure_callback failed');
      }
      _hostTextCallback?.close();
      _hostTextCallback = textCallable;
    }
    if (setGlyphCallback != null) {
      final glyphCallable = NativeCallable<_HostGlyphMeasureNative>.isolateLocal(
        (int _, int slot, int codepoint) => measurePocketHostScalarAdvance(
          slot,
          codepoint,
          fontFamilyFallback: fallbackCopy,
        ),
        exceptionalReturn: _hostFontCallbackExceptionalReturn,
      );
      final cbStatus = setGlyphCallback(_handle, glyphCallable.nativeFunction, 0);
      if (cbStatus != 0) {
        glyphCallable.close();
        _throwLastError('pocket_set_host_glyph_measure_callback failed');
      }
      _hostGlyphCallback?.close();
      _hostGlyphCallback = glyphCallable;
    }
    _recordingController?.setHostFonts(metrics.toSnapshot());
    _hasHostFonts = true;
    _invalidateDeltaBase();
    return true;
  }

  void _setCollectDecodeTimingImpl(bool value) {
    if (_collectDecodeTiming == value) return;
    _collectDecodeTiming = value;
    _lookupPerfSampling();
    _setPerfSampling?.call(value ? 1 : 0);
  }

  void _lookupPerfSampling() {
    if (_perfSamplingLookedUp) return;
    _perfSamplingLookedUp = true;
    try {
      _setPerfSampling = _resolvePocketAbi(
        'pocket_set_perf_sampling_enabled',
        () => _library
            .lookupFunction<_SetPerfSamplingNative, _SetPerfSamplingDart>(
              'pocket_set_perf_sampling_enabled',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_SetPerfSamplingNative>>.fromAddress(
          addr,
        ).asFunction<_SetPerfSamplingDart>(isLeaf: true),
      );
      _lastFrameStageTimings = _resolvePocketAbi(
        'pocket_last_frame_stage_timings_us',
        () => _library.lookupFunction<
          _LastFrameStageTimingsNative,
          _LastFrameStageTimingsDart
        >('pocket_last_frame_stage_timings_us', isLeaf: true),
        (addr) =>
            Pointer<NativeFunction<_LastFrameStageTimingsNative>>.fromAddress(
              addr,
            ).asFunction<_LastFrameStageTimingsDart>(isLeaf: true),
      );
    } on Object {
      _setPerfSampling = null;
      _lastFrameStageTimings = null;
    }
  }

  void _captureLastNativeStageTimings() {
    if (!_collectDecodeTiming || _disposed) {
      lastNativeStageTimings = PocketNativeStageTimings.zero;
      return;
    }
    _lookupPerfSampling();
    final getter = _lastFrameStageTimings;
    if (getter == null) {
      lastNativeStageTimings = PocketNativeStageTimings.zero;
      return;
    }
    final buffer = _stageTimingsBuffer ??= calloc<Uint64>(8);
    if (getter(_handle, buffer) == 8) {
      lastNativeStageTimings = PocketNativeStageTimings(
        jsTickUs: buffer[0],
        live2dUpdateUs: buffer[1],
        live2dEmitUs: buffer[2],
        relayoutUs: buffer[3],
        drawDecodeUs: buffer[4],
        spliceUs: buffer[5],
        encodeUs: buffer[6],
        otherUs: buffer[7],
      );
    } else {
      lastNativeStageTimings = PocketNativeStageTimings.zero;
    }
  }

  void _notifyExternalWork({String source = 'external'}) {
    if (_disposed) return;
    _traceTransactionBegin();
    var notified = false;
    Object? failure;
    try {
      _resolvePocketAbi(
        'pocket_notify_external_work',
        () => _library.lookupFunction<
          Void Function(Pointer<Void>),
          void Function(Pointer<Void>)
        >('pocket_notify_external_work'),
        (addr) =>
            Pointer<NativeFunction<Void Function(Pointer<Void>)>>.fromAddress(
              addr,
            ).asFunction<void Function(Pointer<Void>)>(),
      )(_handle);
      notified = true;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled) {
        _recordTransaction(
          'externalWork',
          args: <String, dynamic>{'source': source},
          result: notified
              ? const <String, dynamic>{'notified': true}
              : const <String, dynamic>{},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
      }
    }
  }

  void _configureOffloadForReplay(Map<String, dynamic> config) {
    _checkAlive();
    if (!_traceClockReplayMode) {
      throw StateError(
        'offload replay configuration requires trace replay mode',
      );
    }
    if (_offloadBinding != null || _offloadReplayConfigured) {
      throw StateError('Offload is already configured');
    }
    final configure = _resolvePocketAbi(
      'pocket_configure_offload',
      () => _library
          .lookupFunction<_ConfigureOffloadNative, _ConfigureOffloadDart>(
            'pocket_configure_offload',
          ),
      (addr) => Pointer<NativeFunction<_ConfigureOffloadNative>>.fromAddress(
        addr,
      ).asFunction<_ConfigureOffloadDart>(),
    );
    final pointer = jsonEncode(config).toNativeUtf8(allocator: malloc);
    final notify = Pointer<NativeFunction<_WorkerWakeNative>>.fromAddress(0);
    _traceTransactionBegin();
    Object? failure;
    var configured = false;
    try {
      if (configure(_handle, pointer, notify) != 0) {
        _throwLastError('pocket_configure_offload replay failed');
      }
      _offloadReplayConfigured = true;
      configured = true;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      malloc.free(pointer);
      if (_recordingEnabled) {
        _recordTransaction(
          'offloadConfigure',
          args: <String, dynamic>{'config': config},
          result: configured
              ? const <String, dynamic>{'configured': true}
              : const <String, dynamic>{},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
      }
    }
  }

  void _configureWorkerForReplay(
    PocketWorkerProgram program, {
    required int nativeGeneration,
  }) {
    _checkAlive();
    if (!_traceClockReplayMode) {
      throw StateError(
        'worker replay configuration requires trace replay mode',
      );
    }
    _configureWorkerNative(
      program,
      nativeGeneration: nativeGeneration,
      onWake: null,
    );
  }

  void _configureWorkerNative(
    PocketWorkerProgram program, {
    required int nativeGeneration,
    required void Function()? onWake,
  }) {
    if (_workerConfigured) throw StateError('Worker is already configured');
    if (program.expectedRuntimeAbi != actualAbi) {
      throw const PocketRuntimeException('Worker runtime ABI mismatch');
    }
    final callback = onWake == null
        ? null
        : NativeCallable<_WorkerWakeNative>.listener(() {
            if (!_disposed) {
              _notifyExternalWork(source: 'worker');
              onWake();
            }
          });
    final bytes = program.bytecode;
    final pointer = malloc<Uint8>(bytes.length);
    final nativeConfig = program.nativeConfigJson(
      nativeGeneration: nativeGeneration,
    );
    final configFields = _recordingEnabled
        ? Map<String, dynamic>.from(jsonDecode(nativeConfig) as Map)
        : const <String, dynamic>{};
    final config = nativeConfig.toNativeUtf8();
    final bytecodeAsset = _bytesAsset(bytes, key: 'workerBytecode');
    _recordContentHashDescriptor('workerBytecode', bytecodeAsset);
    _traceTransactionBegin();
    Object? failure;
    var configured = false;
    try {
      pointer.asTypedList(bytes.length).setAll(0, bytes);
      final configure = _resolvePocketAbi(
        'pocket_configure_worker',
        () => _library
            .lookupFunction<_ConfigureWorkerNative, _ConfigureWorkerDart>(
              'pocket_configure_worker',
            ),
        (addr) => Pointer<NativeFunction<_ConfigureWorkerNative>>.fromAddress(
          addr,
        ).asFunction<_ConfigureWorkerDart>(),
      );
      final notifyPointer =
          callback?.nativeFunction ??
          Pointer<NativeFunction<_WorkerWakeNative>>.fromAddress(0);
      if (configure(_handle, pointer, bytes.length, config, notifyPointer) !=
          0) {
        _throwLastError('pocket_configure_worker failed');
      }
      _workerConfigured = true;
      _workerWake = callback;
      configured = true;
    } catch (error) {
      failure = error;
      callback?.close();
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled) {
        _recordTransaction(
          'workerConfigure',
          args: <String, dynamic>{
            'workerBytecode': bytecodeAsset,
            'config': configFields,
            'configSha256': pocketSha256(
              utf8.encode(pocketCanonicalJson(configFields)),
            ),
          },
          result: configured
              ? const <String, dynamic>{'configured': true}
              : const <String, dynamic>{},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
      }
      malloc.free(config);
      malloc.free(pointer);
    }
  }

  void _configureGuestSecurity(PocketGuestSecurityPolicy policy) {
    _checkAlive();
    final encoded = policy.toJsonString();
    final pointer = encoded.toNativeUtf8(allocator: malloc);
    try {
      final configure = _resolvePocketAbi(
        'pocket_configure_guest_security',
        () => _library.lookupFunction<
          _ConfigureGuestSecurityNative,
          _ConfigureGuestSecurityDart
        >('pocket_configure_guest_security'),
        (addr) =>
            Pointer<NativeFunction<_ConfigureGuestSecurityNative>>.fromAddress(
              addr,
            ).asFunction<_ConfigureGuestSecurityDart>(),
      );
      if (configure(_handle, pointer) != 0) {
        _throwLastError('pocket_configure_guest_security failed');
      }
    } on ArgumentError {
      throw UnsupportedError(
        'pocket_configure_guest_security is unavailable; '
        'rebuild the Pocket native SDK',
      );
    } finally {
      malloc.free(pointer);
    }
  }

  _ResizeViewportDart? _lookupResizeViewport() {
    if (_resizeViewportLookedUp) return _resizeViewport;
    _resizeViewportLookedUp = true;
    try {
      _resizeViewport = _resolvePocketAbi(
        'pocket_resize_viewport',
        () => _library
            .lookupFunction<_ResizeViewportNative, _ResizeViewportDart>(
              'pocket_resize_viewport',
            ),
        (addr) => Pointer<NativeFunction<_ResizeViewportNative>>.fromAddress(
          addr,
        ).asFunction<_ResizeViewportDart>(),
      );
    } on Object {
      _resizeViewport = null;
    }
    return _resizeViewport;
  }

  _FfiPocketDuplexBindings? _lookupDuplexEndpointBindings() {
    if (_duplexEndpointBindingsLookedUp) {
      final acquire = _duplexEndpointAcquire;
      final release = _duplexEndpointRelease;
      final releasePointer = _duplexEndpointReleasePointer;
      final reserveIngress = _duplexIngressReserve;
      final publishIngress = _duplexIngressPublish;
      final peekEgress = _duplexEgressPeek;
      final consumeEgress = _duplexEgressConsume;
      final abiVersion = _duplexAbiVersion;
      final messageSize = _duplexMessageSize;
      final capacity = _duplexCapacity;
      if (acquire == null ||
          release == null ||
          releasePointer == null ||
          reserveIngress == null ||
          publishIngress == null ||
          peekEgress == null ||
          consumeEgress == null ||
          abiVersion == null ||
          messageSize == null ||
          capacity == null) {
        return null;
      }
      return _FfiPocketDuplexBindings(
        acquire: acquire,
        release: release,
        releasePointer: releasePointer,
        reserveIngress: reserveIngress,
        publishIngress: publishIngress,
        peekEgress: peekEgress,
        consumeEgress: consumeEgress,
        abiVersion: abiVersion,
        messageSize: messageSize,
        capacity: capacity,
      );
    }
    _duplexEndpointBindingsLookedUp = true;
    try {
      _duplexEndpointAcquire = _resolvePocketAbi(
        'pocket_duplex_endpoint_acquire',
        () => _library
            .lookupFunction<
              _DuplexEndpointAcquireNative,
              _DuplexEndpointAcquireDart
            >('pocket_duplex_endpoint_acquire'),
        (addr) =>
            Pointer<NativeFunction<_DuplexEndpointAcquireNative>>.fromAddress(
              addr,
            ).asFunction<_DuplexEndpointAcquireDart>(),
      );
      _duplexEndpointRelease = _resolvePocketAbi(
        'pocket_duplex_endpoint_release',
        () => _library
            .lookupFunction<
              _DuplexEndpointReleaseNative,
              _DuplexEndpointReleaseDart
            >('pocket_duplex_endpoint_release'),
        (addr) =>
            Pointer<NativeFunction<_DuplexEndpointReleaseNative>>.fromAddress(
              addr,
            ).asFunction<_DuplexEndpointReleaseDart>(),
      );
      _duplexEndpointReleasePointer = _resolvePocketSymbolPointer(
        'pocket_duplex_endpoint_release',
        () => _library
            .lookup<NativeFunction<_DuplexEndpointReleaseNative>>(
              'pocket_duplex_endpoint_release',
            ),
        (addr) =>
            Pointer<NativeFunction<_DuplexEndpointReleaseNative>>.fromAddress(
              addr,
            ),
      );
      _duplexIngressReserve = _resolvePocketAbi(
        'pocket_duplex_ingress_reserve',
        () => _library
            .lookupFunction<_DuplexReserveNative, _DuplexReserveDart>(
              'pocket_duplex_ingress_reserve',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexReserveNative>>.fromAddress(
          addr,
        ).asFunction<_DuplexReserveDart>(isLeaf: true),
      );
      _duplexIngressPublish = _resolvePocketAbi(
        'pocket_duplex_ingress_publish',
        () => _library
            .lookupFunction<_DuplexCommitNative, _DuplexCommitDart>(
              'pocket_duplex_ingress_publish',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexCommitNative>>.fromAddress(
          addr,
        ).asFunction<_DuplexCommitDart>(isLeaf: true),
      );
      _duplexEgressPeek = _resolvePocketAbi(
        'pocket_duplex_egress_peek',
        () => _library
            .lookupFunction<_DuplexPeekNative, _DuplexPeekDart>(
              'pocket_duplex_egress_peek',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexPeekNative>>.fromAddress(
          addr,
        ).asFunction<_DuplexPeekDart>(isLeaf: true),
      );
      _duplexEgressConsume = _resolvePocketAbi(
        'pocket_duplex_egress_consume',
        () => _library
            .lookupFunction<_DuplexCommitNative, _DuplexCommitDart>(
              'pocket_duplex_egress_consume',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexCommitNative>>.fromAddress(
          addr,
        ).asFunction<_DuplexCommitDart>(isLeaf: true),
      );
      _duplexAbiVersion = _resolvePocketAbi(
        'pocket_duplex_abi_version',
        () => _library
            .lookupFunction<_DuplexU32Native, _DuplexU32Dart>(
              'pocket_duplex_abi_version',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexU32Native>>.fromAddress(
          addr,
        ).asFunction<_DuplexU32Dart>(isLeaf: true),
      );
      _duplexMessageSize = _resolvePocketAbi(
        'pocket_duplex_message_size',
        () => _library
            .lookupFunction<_DuplexU32Native, _DuplexU32Dart>(
              'pocket_duplex_message_size',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexU32Native>>.fromAddress(
          addr,
        ).asFunction<_DuplexU32Dart>(isLeaf: true),
      );
      _duplexCapacity = _resolvePocketAbi(
        'pocket_duplex_capacity',
        () => _library
            .lookupFunction<_DuplexU32Native, _DuplexU32Dart>(
              'pocket_duplex_capacity',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_DuplexU32Native>>.fromAddress(
          addr,
        ).asFunction<_DuplexU32Dart>(isLeaf: true),
      );
    } on Object {
      _duplexEndpointAcquire = null;
      _duplexEndpointRelease = null;
      _duplexEndpointReleasePointer = null;
      _duplexIngressReserve = null;
      _duplexIngressPublish = null;
      _duplexEgressPeek = null;
      _duplexEgressConsume = null;
      _duplexAbiVersion = null;
      _duplexMessageSize = null;
      _duplexCapacity = null;
    }
    return _lookupDuplexEndpointBindings();
  }

  _DuplexStepDart? _lookupDuplexStep() {
    if (_duplexStepLookedUp) return _duplexStep;
    _duplexStepLookedUp = true;
    try {
      _duplexStep = _resolvePocketAbi(
        'pocket_duplex_step',
        () => _library.lookupFunction<_DuplexStepNative, _DuplexStepDart>(
          'pocket_duplex_step',
        ),
        (addr) => Pointer<NativeFunction<_DuplexStepNative>>.fromAddress(
          addr,
        ).asFunction<_DuplexStepDart>(),
      );
    } on Object {
      _duplexStep = null;
    }
    return _duplexStep;
  }
}
