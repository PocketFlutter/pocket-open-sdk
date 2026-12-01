part of '../pocket_runtime.dart';

extension _FfiPocketRuntimeFrameCodec on FfiPocketRuntime {
  Future<PocketFrame> _loadBytecodeFilesImpl({
    required String bytecodePath,
    required String pakPath,
    String? expectedRuntimeAbi,
  }) async {
    _checkAlive();
    _invalidateDeltaBase();
    final actual = actualAbi;
    if (expectedRuntimeAbi != null &&
        (actual == null || actual != expectedRuntimeAbi)) {
      throw PocketRuntimeException(
        'bytecode runtimeAbi mismatch: package=$expectedRuntimeAbi host=${actual ?? '<unavailable>'}',
      );
    }
    final loadFiles = _lookupLoadBytecodeFiles();
    if (loadFiles == null) {
      throw UnsupportedError('pocket_load_bytecode_files is unavailable');
    }
    final bytecodePointer = bytecodePath.toNativeUtf8(allocator: calloc);
    final pakPointer = pakPath.toNativeUtf8(allocator: calloc);
    _traceTransactionBegin();
    PocketFrame? output;
    Object? failure;
    try {
      final result = loadFiles(_handle, bytecodePointer, pakPointer);
      if (result != 0) _throwLastError('pocket_load_bytecode_files failed');
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      calloc.free(bytecodePointer);
      calloc.free(pakPointer);
      final bytecodeAsset = _fileAsset(bytecodePath, key: 'bytecode');
      final pakAsset = _fileAsset(pakPath, key: 'pak');
      _recordContentHashDescriptor('bytecode', bytecodeAsset);
      _recordContentHashDescriptor('pak', pakAsset);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'loadBytecodeFiles',
          args: <String, dynamic>{
            'bytecode': bytecodeAsset,
            'pak': pakAsset,
            'expectedRuntimeAbi': expectedRuntimeAbi,
          },
          result: output == null
              ? const <String, dynamic>{}
              : <String, dynamic>{'frame': _frameSummary(output)},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  _LoadBytecodeDart _lookupRequiredLoadBytecode() {
    try {
      return _resolvePocketAbi(
        'pocket_load_bytecode',
        () => _library.lookupFunction<_LoadBytecodeNative, _LoadBytecodeDart>(
          'pocket_load_bytecode',
        ),
        (addr) => Pointer<NativeFunction<_LoadBytecodeNative>>.fromAddress(
          addr,
        ).asFunction<_LoadBytecodeDart>(),
      );
    } on Object {
      throw UnsupportedError('pocket_load_bytecode is unavailable');
    }
  }

  _LoadBytecodeFilesDart? _lookupLoadBytecodeFiles() {
    if (_loadBytecodeFilesLookedUp) return _loadBytecodeFiles;
    _loadBytecodeFilesLookedUp = true;
    try {
      _loadBytecodeFiles = _resolvePocketAbi(
        'pocket_load_bytecode_files',
        () => _library
            .lookupFunction<_LoadBytecodeFilesNative, _LoadBytecodeFilesDart>(
              'pocket_load_bytecode_files',
            ),
        (addr) =>
            Pointer<NativeFunction<_LoadBytecodeFilesNative>>.fromAddress(
              addr,
            ).asFunction<_LoadBytecodeFilesDart>(),
      );
    } on Object {
      _loadBytecodeFiles = null;
    }
    return _loadBytecodeFiles;
  }

  Future<PocketFrame> _loadFilesImpl({
    required String sourcePath,
    required String pakPath,
  }) async {
    _checkAlive();
    _invalidateDeltaBase();
    final loadFiles = _lookupLoadFiles();
    if (loadFiles == null) {
      throw UnsupportedError('pocket_load_files is unavailable');
    }
    final sourcePointer = sourcePath.toNativeUtf8(allocator: calloc);
    final pakPointer = pakPath.toNativeUtf8(allocator: calloc);
    _traceTransactionBegin();
    PocketFrame? output;
    Object? failure;
    try {
      final result = loadFiles(_handle, sourcePointer, pakPointer);
      if (result != 0) _throwLastError('pocket_load_files failed');
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      calloc.free(sourcePointer);
      calloc.free(pakPointer);
      final sourceAsset = _fileAsset(sourcePath, key: 'source');
      final pakAsset = _fileAsset(pakPath, key: 'pak');
      _recordContentHashDescriptor('source', sourceAsset);
      _recordContentHashDescriptor('pak', pakAsset);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'loadFiles',
          args: <String, dynamic>{'source': sourceAsset, 'pak': pakAsset},
          result: output == null
              ? const <String, dynamic>{}
              : <String, dynamic>{'frame': _frameSummary(output)},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  _LoadFilesDart? _lookupLoadFiles() {
    if (_loadFilesLookedUp) return _loadFiles;
    _loadFilesLookedUp = true;
    try {
      _loadFiles = _resolvePocketAbi(
        'pocket_load_files',
        () => _library.lookupFunction<_LoadFilesNative, _LoadFilesDart>(
          'pocket_load_files',
        ),
        (addr) => Pointer<NativeFunction<_LoadFilesNative>>.fromAddress(
          addr,
        ).asFunction<_LoadFilesDart>(),
      );
    } on Object {
      _loadFiles = null;
    }
    return _loadFiles;
  }

  PocketFrame _frameAtImpl(double deltaMilliseconds) {
    _checkAlive();
    // A full-frame transaction is authoritative even when the previous
    // delta call failed or the guest was reloaded. Do not let a stale base be
    // paired with the next v2 packet if this call throws halfway through.
    _invalidateDeltaBase();
    _traceTransactionBegin();
    final delta = _finiteNonNegativeDelta(deltaMilliseconds);
    PocketFrame? output;
    Object? failure;
    try {
      output = _readFullFrameAtDelta(delta);
      return output;
    } catch (error) {
      failure = error;
      _invalidateDeltaBase();
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'frame',
          args: <String, dynamic>{'deltaMs': delta},
          result: output == null
              ? const <String, dynamic>{}
              : <String, dynamic>{'frame': _frameSummary(output)},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  PocketFrame? _frameDeltaAtImpl(double deltaMilliseconds) {
    _checkAlive();
    _traceTransactionBegin();
    final delta = _finiteNonNegativeDelta(deltaMilliseconds);
    PocketFrame? output;
    Object? failure;
    var mode = 'full';
    try {
      // A missing/invalidated v2 baseline is an explicit resynchronization:
      // base 0 requests the current full PFB1 frame from the same binary ABI.
      final base = _deltaBaseFrame;
      if (base == null || base.sequence == null) {
        _invalidateDeltaBase();
      }
      mode = 'binaryV2';
      final length = _frameLengthBuffer ??= calloc<Uint64>();
      length.value = 0;
      final pointer = _frameDeltaBinaryV2(
        _handle,
        delta,
        base?.sequence ?? 0,
        length,
      );
      if (_collectDecodeTiming) _captureLastNativeStageTimings();
      if (pointer.address == 0 || length.value == 0) {
        final error = lastError;
        if (error != null && error.isNotEmpty) {
          throw PocketRuntimeException(error);
        }
        if (pointer.address != 0 || length.value != 0) {
          throw const FormatException(
            'pocket_frame_delta_binary_v2 returned an invalid empty frame',
          );
        }
        // A null pointer and zero length are the native unchanged marker.
        return null;
      }
      final byteLength = length.value;
      if (byteLength > _pocketMaxBinaryFrameBytes) {
        throw const PocketRuntimeException(
          'pocket_frame_delta_binary_v2 returned an oversized frame',
        );
      }
      // Decode while the native pointer is still borrowed. The parser owns
      // every byte field it retains; only after it returns may lastError
      // cross the FFI boundary and invalidate this view.
      output = _parseBorrowedBinaryFrame(
        pointer.asTypedList(byteLength),
        (bytes) => _decodeBinaryDeltaV2(bytes, base),
      );
      _retainDeltaBase(output);
      return output;
    } catch (error) {
      failure = error;
      // A native failure may have advanced the guest before serialization or
      // validation failed. The old baseline is no longer trustworthy.
      _invalidateDeltaBase();
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'frameDelta',
          args: <String, dynamic>{'deltaMs': delta, 'mode': mode},
          result: <String, dynamic>{
            'mode': mode,
            'unchanged': output == null && failure == null,
            if (output != null) 'frame': _frameSummary(output),
          },
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
      _lastFrameDeltaMode = mode;
    }
  }

  void _setSchedulerPausedImpl(bool paused) {
    _checkAlive();
    _traceTransactionBegin();
    Object? failure;
    var supported = false;
    try {
      final setter = _lookupSetSchedulerPaused();
      supported = setter != null;
      setter?.call(_handle, paused ? 1 : 0);
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'schedulerPause',
          args: <String, dynamic>{'paused': paused},
          result: <String, dynamic>{'supported': supported, 'paused': paused},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  _NextWakeDelayDart? _lookupNextWakeDelay() {
    if (_nextWakeDelayLookedUp) return _nextWakeDelay;
    _nextWakeDelayLookedUp = true;
    try {
      _nextWakeDelay = _resolvePocketAbi(
        'pocket_next_wake_delay_ms',
        () => _library
            .lookupFunction<_NextWakeDelayNative, _NextWakeDelayDart>(
              'pocket_next_wake_delay_ms',
              isLeaf: true,
            ),
        (addr) => Pointer<NativeFunction<_NextWakeDelayNative>>.fromAddress(
          addr,
        ).asFunction<_NextWakeDelayDart>(isLeaf: true),
      );
    } on Object {
      // Older libraries cannot prove that a guest is idle or when a timer is
      // due, so they stay on vsync indefinitely.
      _nextWakeDelay = null;
    }
    return _nextWakeDelay;
  }

  _SetSchedulerPausedDart? _lookupSetSchedulerPaused() {
    if (_setSchedulerPausedLookedUp) return _setSchedulerPaused;
    _setSchedulerPausedLookedUp = true;
    try {
      _setSchedulerPaused = _resolvePocketAbi(
        'pocket_set_scheduler_paused',
        () => _library
            .lookupFunction<_SetSchedulerPausedNative, _SetSchedulerPausedDart>(
              'pocket_set_scheduler_paused',
            ),
        (addr) =>
            Pointer<NativeFunction<_SetSchedulerPausedNative>>.fromAddress(
              addr,
            ).asFunction<_SetSchedulerPausedDart>(),
      );
    } on Object {
      // Older native libraries do not expose scheduler lifecycle control.
      _setSchedulerPaused = null;
    }
    return _setSchedulerPaused;
  }

  PocketFrame _readFullFrameAtDelta(double delta) {
    return _readBinaryFullFrame(_frameBinary, delta);
  }

  PocketFrame _readBinaryFullFrame(_FrameBinaryDart binary, double delta) {
    final length = _frameLengthBuffer ??= calloc<Uint64>();
    length.value = 0;
    final pointer = binary(_handle, delta, length);
    if (_collectDecodeTiming) _captureLastNativeStageTimings();
    if (pointer.address == 0 || length.value == 0) {
      _throwLastError('pocket_frame_binary returned no frame');
    }
    final byteLength = length.value;
    if (byteLength > _pocketMaxBinaryFrameBytes) {
      throw const PocketRuntimeException(
        'pocket_frame_binary returned an oversized frame',
      );
    }
    final frame = _parseBorrowedBinaryFrame(
      pointer.asTypedList(byteLength),
      PocketFrame.fromBinary,
    );
    _retainDeltaBase(frame);
    return frame;
  }

  PocketFrame _parseBorrowedBinaryFrame(
    Uint8List bytes,
    PocketFrame Function(Uint8List) parse,
  ) {
    PocketFrame? frame;
    Object? parseError;
    StackTrace? parseStack;
    final decodeStopwatch = collectDecodeTiming ? (Stopwatch()..start()) : null;
    try {
      frame = developer.Timeline.timeSync('pocket.decode', () => parse(bytes));
    } on Object catch (error, stack) {
      parseError = error;
      parseStack = stack;
    } finally {
      if (decodeStopwatch != null) {
        decodeStopwatch.stop();
        lastDecodeMicroseconds = decodeStopwatch.elapsedMicroseconds;
      }
    }

    // Keep native error precedence from the old copy-then-check sequence.
    // This must be the first FFI call after parsing the borrowed frame.
    final error = lastError;
    if (error != null && error.isNotEmpty) {
      throw PocketRuntimeException(error);
    }
    if (parseError != null) {
      Error.throwWithStackTrace(parseError, parseStack!);
    }
    return frame!;
  }

  PocketFrame _decodeBinaryDeltaV2(
    Uint8List bytes,
    _PocketFrameDeltaBase? base,
  ) {
    if (bytes.length < 4) {
      throw const FormatException(
        'pocket_frame_delta_binary_v2 returned a truncated frame',
      );
    }
    final magic = ByteData.sublistView(bytes).getUint32(0, Endian.little);
    if (magic == _pocketBinaryFrameMagic) {
      return PocketFrame.fromBinary(bytes);
    }
    if (magic != _pocketBinaryFrameDeltaMagic) {
      throw FormatException(
        'pocket_frame_delta_binary_v2 returned unknown magic: '
        '0x${magic.toRadixString(16)}',
      );
    }
    if (base == null) {
      throw const PocketRuntimeException(
        'pocket frame delta has no decoded baseline',
      );
    }
    final packet = _decodePocketFrameDeltaPacket(bytes);
    final patchFrame = packet.frame;
    final baseSequence = base.sequence;
    final patchSequence = patchFrame.sequence;
    if (baseSequence == null) {
      throw const PocketRuntimeException(
        'pocket frame delta has no decoded baseline sequence',
      );
    }
    if (baseSequence != packet.baseSequence) {
      throw PocketRuntimeException(
        'pocket frame delta baseline mismatch: '
        'expected=$baseSequence received=${packet.baseSequence}',
      );
    }
    if (patchSequence == null) {
      throw const FormatException(
        'pocket frame delta payload has no resulting sequence',
      );
    }
    if (patchSequence == baseSequence) {
      throw const FormatException(
        'pocket frame delta resulting sequence did not advance',
      );
    }
    if (patchFrame.width != base.width || patchFrame.height != base.height) {
      throw const PocketRuntimeException(
        'pocket frame delta viewport differs from its baseline',
      );
    }
    if (packet.prefixCount > base.ops.length) {
      throw const FormatException(
        'pocket frame delta prefix exceeds baseline operation count',
      );
    }
    final suffixStart = packet.prefixCount + packet.deleteCount;
    if (suffixStart > base.ops.length) {
      throw const FormatException(
        'pocket frame delta delete range exceeds baseline operation count',
      );
    }
    final resultingLength =
        packet.prefixCount +
        patchFrame.ops.length +
        (base.ops.length - suffixStart);
    if (resultingLength != packet.resultingOpCount) {
      throw FormatException(
        'pocket frame delta resulting operation count mismatch: '
        'header=${packet.resultingOpCount} actual=$resultingLength',
      );
    }
    // An empty splice proves that the native primary DrawOps match this base.
    // PFB1 decoding makes these lists immutable, so share the exact list and
    // let PocketView's existing identity fast path avoid a second O(n) scan.
    final primaryOpsUnchanged =
        packet.prefixCount == base.ops.length &&
        packet.deleteCount == 0 &&
        patchFrame.ops.isEmpty;
    final List<PocketOp> ops;
    if (primaryOpsUnchanged) {
      ops = base.ops;
    } else if (resultingLength == 0) {
      ops = const <PocketOp>[];
    } else {
      final seed = patchFrame.ops.isNotEmpty ? patchFrame.ops[0] : base.ops[0];
      final merged = List<PocketOp>.filled(
        resultingLength,
        seed,
        growable: false,
      );
      if (packet.prefixCount > 0) {
        merged.setRange(0, packet.prefixCount, base.ops, 0);
      }
      final insertEnd = packet.prefixCount + patchFrame.ops.length;
      if (patchFrame.ops.isNotEmpty) {
        merged.setRange(packet.prefixCount, insertEnd, patchFrame.ops);
      }
      if (suffixStart < base.ops.length) {
        merged.setRange(insertEnd, resultingLength, base.ops, suffixStart);
      }
      ops = UnmodifiableListView<PocketOp>(merged);
    }
    final frame = PocketFrame(
      width: patchFrame.width,
      height: patchFrame.height,
      ops: ops,
      // PFP1 metadata after the operation splice is the complete current
      // frame. Never carry transient data from the baseline into this turn.
      events: patchFrame.events,
      resources: patchFrame.resources,
      releasedResources: patchFrame.releasedResources,
      vectorResources: patchFrame.vectorResources,
      releasedVectors: patchFrame.releasedVectors,
      auxiliary: patchFrame.auxiliary,
      sequence: patchSequence,
    );
    return frame;
  }
}
