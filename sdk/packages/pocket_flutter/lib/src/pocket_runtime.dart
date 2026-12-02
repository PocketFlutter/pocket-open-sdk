import 'dart:async';
import 'dart:collection' show UnmodifiableListView;
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ffi';
import 'dart:io' show File, Platform;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show immutable, visibleForTesting;

import 'pocket_binary_codec.dart';
import 'pocket_duplex.dart';
import 'pocket_guest_security.dart';
import 'pocket_host_fonts.dart';
import 'pocket_model.dart';
import 'pocket_memory_limits.dart';
import 'pocket_offload_runtime.dart';
import 'pocket_recording.dart';
import 'pocket_worker_runtime.dart';


part 'pocket_offload_binding.dart';
part 'pocket_runtime/interfaces_and_models.dart';
part 'pocket_runtime/ffi_bindings.dart';
part 'pocket_runtime/runtime_host_fonts_and_perf.dart';
part 'pocket_runtime/runtime_frame_codec.dart';
part 'pocket_runtime/runtime_bundle_loader.dart';
part 'pocket_runtime/runtime_recording_and_trace.dart';
part 'pocket_runtime/replay_runner.dart';
part 'pocket_runtime/duplex_bindings.dart';

final class FfiPocketRuntime
    implements
        PocketRuntime,
        PocketRuntimeScheduling,
        PocketCompositorRuntime,
        PocketWorkerRuntime,
        PocketOffloadRuntime,
        PocketBytecodeRuntime,
        PocketBundledBytecodeRuntime,
        PocketBinaryDuplexRuntime {
  FfiPocketRuntime._({
    required DynamicLibrary library,
    required Pointer<Void> handle,
    PocketRecordingController? recording,
    this.memoryLimits = const PocketMemoryLimits(),
    this.guestSecurity = const PocketGuestSecurityPolicy(),
  }) : _library = library,
       _handle = handle,
       _recordingController = recording?.enabled == true ? recording : null,
       _eval = _resolvePocketAbi(
         'pocket_eval',
         () => library.lookupFunction<_EvalNative, _EvalDart>('pocket_eval'),
         (addr) => Pointer<NativeFunction<_EvalNative>>.fromAddress(
           addr,
         ).asFunction<_EvalDart>(),
       ),
       _frameBinary = _resolvePocketAbi(
         'pocket_frame_binary',
         () => library.lookupFunction<_FrameBinaryNative, _FrameBinaryDart>(
           'pocket_frame_binary',
         ),
         (addr) => Pointer<NativeFunction<_FrameBinaryNative>>.fromAddress(
           addr,
         ).asFunction<_FrameBinaryDart>(),
       ),
       _frameDeltaBinaryV2 = _resolvePocketAbi(
         'pocket_frame_delta_binary_v2',
         () => library.lookupFunction<
           _FrameDeltaBinaryV2Native,
           _FrameDeltaBinaryV2Dart
         >('pocket_frame_delta_binary_v2'),
         (addr) =>
             Pointer<NativeFunction<_FrameDeltaBinaryV2Native>>.fromAddress(
               addr,
             ).asFunction<_FrameDeltaBinaryV2Dart>(),
       ),
       _sendBinary = _resolvePocketAbi(
         'pocket_send_binary',
         () => library.lookupFunction<_SendBinaryNative, _SendBinaryDart>(
           'pocket_send_binary',
         ),
         (addr) => Pointer<NativeFunction<_SendBinaryNative>>.fromAddress(
           addr,
         ).asFunction<_SendBinaryDart>(),
       ),
       _destroy = _resolvePocketAbi(
         'pocket_destroy',
         () => library.lookupFunction<_DestroyNative, _DestroyDart>(
           'pocket_destroy',
         ),
         (addr) => Pointer<NativeFunction<_DestroyNative>>.fromAddress(
           addr,
         ).asFunction<_DestroyDart>(),
       ),
       _lastError = _resolvePocketAbi(
         'pocket_last_error',
         () => library.lookupFunction<_StringNative, _StringDart>(
           'pocket_last_error',
           isLeaf: true,
         ),
         (addr) => Pointer<NativeFunction<_StringNative>>.fromAddress(
           addr,
         ).asFunction<_StringDart>(isLeaf: true),
       );

  final DynamicLibrary _library;

  final PocketMemoryLimits memoryLimits;

  final PocketGuestSecurityPolicy guestSecurity;

  final Pointer<Void> _handle;

  final PocketRecordingController? _recordingController;

  final _EvalDart _eval;

  final _FrameBinaryDart _frameBinary;

  final _FrameDeltaBinaryV2Dart _frameDeltaBinaryV2;

  _PocketFrameDeltaBase? _deltaBaseFrame;

  String _lastFrameDeltaMode = 'full';

  _NextWakeDelayDart? _nextWakeDelay;

  bool _nextWakeDelayLookedUp = false;

  _SetSchedulerPausedDart? _setSchedulerPaused;

  bool _setSchedulerPausedLookedUp = false;

  _TraceClockModeDart? _traceClockMode;

  _TraceClockBeginDart? _traceClockBegin;

  _TraceClockEndDart? _traceClockEnd;

  _StopAsyncDart? _stopAsync;

  bool _traceClockLookedUp = false;

  bool _stopAsyncLookedUp = false;

  bool _traceClockConfigured = false;

  bool _traceClockReplayMode = false;

  bool _traceTransactionActive = false;

  Map<String, dynamic>? _pendingReplayTraceClock;

  Map<String, dynamic>? _lastTraceClock;

  bool _messageWasRedacted = false;

  _EnableAuxiliaryDart? _enableAuxiliary;

  _ResizeViewportDart? _resizeViewport;

  bool _resizeViewportLookedUp = false;

  final _SendBinaryDart _sendBinary;

  final _DestroyDart _destroy;

  final _StringDart _lastError;

  _LoadDart? _load;

  _LoadFilesDart? _loadFiles;

  bool _loadFilesLookedUp = false;

  _LoadBytecodeDart? _loadBytecode;

  _LoadBytecodeFilesDart? _loadBytecodeFiles;

  bool _loadBytecodeFilesLookedUp = false;

  _LoadBytecodeBundleFilesDart? _loadBytecodeBundleFiles;

  bool _loadBytecodeBundleFilesLookedUp = false;

  int? _cachedBindingGeneration;

  bool _bindingGenerationLookedUp = false;

  _AbiDart? _actualAbi;

  bool _actualAbiLookedUp = false;

  _DuplexStepDart? _duplexStep;

  bool _duplexStepLookedUp = false;

  _DuplexEndpointAcquireDart? _duplexEndpointAcquire;

  _DuplexEndpointReleaseDart? _duplexEndpointRelease;

  Pointer<NativeFunction<_DuplexEndpointReleaseNative>>?
  _duplexEndpointReleasePointer;

  _DuplexReserveDart? _duplexIngressReserve;

  _DuplexCommitDart? _duplexIngressPublish;

  _DuplexPeekDart? _duplexEgressPeek;

  _DuplexCommitDart? _duplexEgressConsume;

  _DuplexU32Dart? _duplexAbiVersion;

  _DuplexU32Dart? _duplexMessageSize;

  _DuplexU32Dart? _duplexCapacity;

  bool _duplexEndpointBindingsLookedUp = false;

  bool _duplexAbiValidated = false;

  final List<_FfiPocketDuplexEndpoint> _duplexEndpoints =
      <_FfiPocketDuplexEndpoint>[];

  bool _disposed = false;

  NativeCallable<_WorkerWakeNative>? _workerWake;

  bool _workerConfigured = false;

  bool _asyncStopped = false;

  _PocketOffloadBinding? _offloadBinding;

  bool _offloadReplayConfigured = false;

  bool _collectDecodeTiming = false;

  int lastDecodeMicroseconds = 0;

  PocketNativeStageTimings lastNativeStageTimings =
      PocketNativeStageTimings.zero;

  _SetPerfSamplingDart? _setPerfSampling;

  _LastFrameStageTimingsDart? _lastFrameStageTimings;

  bool _perfSamplingLookedUp = false;

  _SetHostFontMetricsDart? _setHostFontMetrics;

  _SetHostGlyphCallbackDart? _setHostGlyphCallback;

  _SetHostTextCallbackDart? _setHostTextCallback;

  bool _hostFontAbiLookedUp = false;

  bool _hasHostFonts = false;

  List<String>? _deferredHostFontFallback;

  NativeCallable<_HostGlyphMeasureNative>? _hostGlyphCallback;

  NativeCallable<_HostTextMeasureNative>? _hostTextCallback;

  Pointer<Uint64>? _stageTimingsBuffer;

  Pointer<Uint64>? _frameLengthBuffer;

  Pointer<Uint8>? _sendBuffer;

  int _sendBufferCapacity = 0;

  static const int _maxRetainedSendBufferBytes = 64 * 1024;

  static void _requirePinnedBinaryAbi(
    DynamicLibrary library, {
    bool simulateMissingPrimarySymbols = false,
  }) => _requirePinnedBinaryAbiImpl(
    library,
    simulateMissingPrimarySymbols: simulateMissingPrimarySymbols,
  );

  /// Opens a real QuickJS/PocketJS host. [tickHz] must match the bundle's
  /// compiler `--hz` value; it is not the display refresh rate. The native
  /// fixed-step clock uses the fractional delta supplied by [frameAt] and may
  /// advance multiple 120-Hz guest turns on a 60-Hz Flutter ticker.
  static FfiPocketRuntime open({
    double width = 360,
    double height = 640,
    int rasterDensity = 1,
    int tickHz = 60,
    PocketRecordingController? recording,
    PocketMemoryLimits memoryLimits = const PocketMemoryLimits(),
    PocketGuestSecurityPolicy guestSecurity = const PocketGuestSecurityPolicy(),
  }) {
    memoryLimits.validate();
    guestSecurity.validate();
    if (rasterDensity < 1 || rasterDensity > 4) {
      throw RangeError.range(rasterDensity, 1, 4, 'rasterDensity');
    }
    if (tickHz < 1 || tickHz > 120) {
      throw RangeError.range(tickHz, 1, 120, 'tickHz');
    }
    final library = _openLibrary();
    _requirePinnedBinaryAbi(library);
    final handle = FfiPocketRuntime._createHandle(
      library,
      width,
      height,
      rasterDensity,
      tickHz,
      memoryLimits,
    );
    if (handle.address == 0) {
      throw const PocketRuntimeException(
        'pocket_create returned a null handle',
      );
    }
    // Native creation can return an opaque handle carrying an initialization
    // error (for example, when the compositor capability could not be
    // installed). Do not let an unusable handle escape into the widget tree.
    final runtime = FfiPocketRuntime._(
      library: library,
      handle: handle,
      recording: recording,
      memoryLimits: memoryLimits,
      guestSecurity: guestSecurity,
    );
    final error = runtime.lastError;
    if (error != null && error.isNotEmpty) {
      runtime.dispose();
      throw PocketRuntimeException('pocket_create failed: $error');
    }
    if (!guestSecurity.isDefault) {
      try {
        runtime._configureGuestSecurity(guestSecurity);
      } catch (_) {
        // A requested hardening policy must never silently degrade to an
        // unconfigured guest on an older native library.
        runtime.dispose();
        rethrow;
      }
    }
    if (recording?.enabled == true) {
      try {
        runtime._setTraceClockMode(1);
        recording!.start(
          PocketRecordingMetadata(
            width: width,
            height: height,
            density: rasterDensity,
            tickHz: tickHz,
            engineAbi: runtime.actualAbi,
            memoryLimits: memoryLimits,
          ),
        );
        recording.bindBeforeFinish(runtime._captureStopBoundary);
        recording.addAfterFinishListener(
          runtime._applyDeferredHostFontRefreshAfterRecording,
        );
      } catch (_) {
        runtime.dispose();
        rethrow;
      }
    }
    return runtime;
  }

  static Pointer<Void> _createHandle(
    DynamicLibrary library,
    double width,
    double height,
    int rasterDensity,
    int tickHz,
    PocketMemoryLimits memoryLimits,
  ) => _createRuntimeHandleImpl(
    library,
    width,
    height,
    rasterDensity,
    tickHz,
    memoryLimits,
  );

  static DynamicLibrary _openLibrary() => _openPocketLibraryImpl();

  @override
  PocketFrame eval(String source) {
    _checkAlive();
    final sourcePointer = source.toNativeUtf8(allocator: calloc);
    _traceTransactionBegin();
    PocketFrame? output;
    Object? failure;
    try {
      final result = _eval(_handle, sourcePointer);
      if (result != 0) _throwLastError('pocket_eval failed');
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      _invalidateDeltaBase();
      rethrow;
    } finally {
      calloc.free(sourcePointer);
      _recordContentHash('source', source);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'eval',
          args: <String, dynamic>{'source': _inlineAsset(source)},
          result: output == null
              ? const <String, dynamic>{}
              : <String, dynamic>{'frame': _frameSummary(output)},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  PocketFrame load(String source, Uint8List pak) {
    _checkAlive();
    _invalidateDeltaBase();
    // Resolve lazily so source-only and injected test runtimes can still
    // use a host library built before pocket_load was added.
    final load = _load ??= _resolvePocketAbi(
      'pocket_load',
      () => _library.lookupFunction<_LoadNative, _LoadDart>('pocket_load'),
      (addr) => Pointer<NativeFunction<_LoadNative>>.fromAddress(
        addr,
      ).asFunction<_LoadDart>(),
    );
    final sourcePointer = source.toNativeUtf8(allocator: calloc);
    Pointer<Uint8> pakPointer = Pointer<Uint8>.fromAddress(0);
    if (pak.isNotEmpty) {
      pakPointer = malloc<Uint8>(pak.length);
      pakPointer.asTypedList(pak.length).setAll(0, pak);
    }
    _traceTransactionBegin();
    PocketFrame? output;
    Object? failure;
    try {
      final result = load(_handle, sourcePointer, pakPointer, pak.length);
      if (result != 0) _throwLastError('pocket_load failed');
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      calloc.free(sourcePointer);
      if (pakPointer.address != 0) malloc.free(pakPointer);
      _recordContentHash('source', source);
      _recordContentHashBytes('pak', pak);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'load',
          args: <String, dynamic>{
            'source': _inlineAsset(source),
            'pak': _bytesAsset(pak, key: 'pak'),
          },
          result: output == null
              ? const <String, dynamic>{}
              : <String, dynamic>{'frame': _frameSummary(output)},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  PocketFrame loadBytecode(
    Uint8List bytecode,
    Uint8List pak, {
    String? expectedRuntimeAbi,
  }) {
    _checkAlive();
    _invalidateDeltaBase();
    if (bytecode.isEmpty) {
      throw const PocketRuntimeException('bytecode envelope is empty');
    }
    if (pak.isEmpty) {
      throw const PocketRuntimeException(
        'bytecode loading requires a non-empty PAK',
      );
    }
    final actual = actualAbi;
    if (expectedRuntimeAbi != null &&
        (actual == null || actual != expectedRuntimeAbi)) {
      throw PocketRuntimeException(
        'bytecode runtimeAbi mismatch: package=$expectedRuntimeAbi host=${actual ?? '<unavailable>'}',
      );
    }
    final load = _loadBytecode ??= _lookupRequiredLoadBytecode();
    _traceTransactionBegin();
    final bytecodePointer = malloc<Uint8>(bytecode.length);
    Pointer<Uint8> pakPointer = nullptr;
    PocketFrame? output;
    Object? failure;
    try {
      pakPointer = malloc<Uint8>(pak.length);
      bytecodePointer.asTypedList(bytecode.length).setAll(0, bytecode);
      pakPointer.asTypedList(pak.length).setAll(0, pak);
      final result = load(
        _handle,
        bytecodePointer,
        bytecode.length,
        pakPointer,
        pak.length,
      );
      if (result != 0) _throwLastError('pocket_load_bytecode failed');
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      malloc.free(bytecodePointer);
      if (pakPointer != nullptr) malloc.free(pakPointer);
      _recordContentHashBytes('bytecode', bytecode);
      _recordContentHashBytes('pak', pak);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'loadBytecode',
          args: <String, dynamic>{
            'bytecode': _bytesAsset(bytecode, key: 'bytecode'),
            'pak': _bytesAsset(pak, key: 'pak'),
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

  @override
  String? get actualAbi {
    if (!_actualAbiLookedUp) {
      _actualAbiLookedUp = true;
      try {
        _actualAbi = _resolvePocketAbi(
          'pocket_bytecode_runtime_abi',
          () => _library.lookupFunction<_AbiNative, _AbiDart>(
            'pocket_bytecode_runtime_abi',
            isLeaf: true,
          ),
          (addr) => Pointer<NativeFunction<_AbiNative>>.fromAddress(
            addr,
          ).asFunction<_AbiDart>(isLeaf: true),
        );
      } on Object {
        _actualAbi = null;
      }
    }
    final getter = _actualAbi;
    return getter == null ? null : _copyString(getter());
  }

  @override
  PocketFrame frame(int deltaMilliseconds) {
    return frameAt(deltaMilliseconds.toDouble());
  }

  @override
  double get nextWakeDelayMilliseconds {
    _checkAlive();
    return _lookupNextWakeDelay()?.call(_handle) ?? 0.0;
  }

  @override
  void configureOffload(
    PocketOffloadProvider? provider, {
    required void Function() onWake,
  }) {
    _checkAlive();
    if (_offloadBinding != null)
      throw StateError('Offload provider is already configured');
    if (provider == null) return;
    _offloadBinding = _PocketOffloadBinding(this, provider, onWake: onWake);
  }

  @override
  void configureWorker(
    PocketWorkerProgram program, {
    required void Function() onWake,
  }) {
    _checkAlive();
    _configureWorkerNative(program, nativeGeneration: 1, onWake: onWake);
  }

  @override
  void configureCompositor(Map<String, int> applications) {
    _checkAlive();
    _traceTransactionBegin();
    Object? failure;
    final encoded = jsonEncode(applications);
    final pointer = encoded.toNativeUtf8();
    try {
      final configure = _resolvePocketAbi(
        'pocket_configure_compositor',
        () => _library
            .lookupFunction<
              _ConfigureCompositorNative,
              _ConfigureCompositorDart
            >('pocket_configure_compositor'),
        (addr) =>
            Pointer<NativeFunction<_ConfigureCompositorNative>>.fromAddress(
              addr,
            ).asFunction<_ConfigureCompositorDart>(),
      );
      if (configure(_handle, pointer) != 0) {
        _throwLastError('pocket_configure_compositor failed');
      }
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      malloc.free(pointer);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled) {
        _recordTransaction(
          'compositor',
          args: <String, dynamic>{'applications': applications},
          result: const <String, dynamic>{'configured': true},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
      }
    }
  }

  @override
  void enableAuxiliary(double width, double height) {
    _checkAlive();
    _traceTransactionBegin();
    Object? failure;
    try {
      final enable = _enableAuxiliary ??= _resolvePocketAbi(
        'pocket_enable_auxiliary',
        () => _library
            .lookupFunction<_EnableAuxiliaryNative, _EnableAuxiliaryDart>(
              'pocket_enable_auxiliary',
            ),
        (addr) => Pointer<NativeFunction<_EnableAuxiliaryNative>>.fromAddress(
          addr,
        ).asFunction<_EnableAuxiliaryDart>(),
      );
      final result = enable(_handle, width, height);
      if (result != 0) _throwLastError('pocket_enable_auxiliary failed');
      _invalidateDeltaBase();
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'auxiliary',
          args: <String, dynamic>{'width': width, 'height': height},
          result: const <String, dynamic>{'enabled': true},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  bool resizeViewport(double width, double height) {
    _checkAlive();
    _traceTransactionBegin();
    final resize = _lookupResizeViewport();
    // This is an optional ABI addition. A library built before live viewport
    // support remains usable with its original fixed logical surface.
    var resized = false;
    Object? failure;
    try {
      if (resize == null) return false;
      final result = resize(_handle, width, height);
      if (result != 0) _throwLastError('pocket_resize_viewport failed');
      // The next frame is laid out against a different viewport. Native drops
      // its DrawOps cache, so it will return a full PFB1 packet instead of an
      // operation splice. Keep the decoded frame sequence here: echoing it
      // lets native acknowledge the caller's resource ledger even though the
      // operation baseline is no longer spliceable.
      resized = true;
      return true;
    } catch (error) {
      failure = error;
      _invalidateDeltaBase();
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'resize',
          args: <String, dynamic>{'width': width, 'height': height},
          result: <String, dynamic>{'resized': resized},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  bool get duplexRuntimeAlive => !_disposed;

  /// Returns the retained native SPSC endpoint when all atomic reserve/commit
  /// symbols are present. Older libraries return null and are rejected by
  /// [PocketDuplexChannel.fromRuntime] instead of falling back to a raw ring
  /// view. The native header/cursors are never exposed to Dart.
  @override
  PocketDuplexEndpoint? get duplexEndpoint {
    _checkAlive();
    final bindings = _lookupDuplexEndpointBindings();
    if (bindings == null) return null;
    if (!_duplexAbiValidated) {
      final abiVersion = bindings.abiVersion();
      final messageSize = bindings.messageSize();
      final capacity = bindings.capacity();
      if (abiVersion != 2 ||
          messageSize != PocketDuplexChannel.messageByteSize ||
          capacity != PocketDuplexChannel.ringCapacity - 1) {
        throw PocketRuntimeException(
          'Pocket duplex ABI mismatch: version=$abiVersion '
          'messageSize=$messageSize capacity=$capacity',
        );
      }
      _duplexAbiValidated = true;
    }

    // Deliberately acquire on every channel construction. Native owns both
    // SPSC role claims in this retained endpoint; a second endpoint must be
    // rejected by those atomics, including construction in another isolate.
    // A Dart-side cached bool would not provide that guarantee.
    final endpoint = bindings.acquire(_handle);
    if (endpoint.address == 0) {
      throw StateError(
        'Pocket native duplex endpoint claim rejected; '
        'the SPSC producer/consumer lease is already in use',
      );
    }
    final retained = _FfiPocketDuplexEndpoint(
      handle: endpoint,
      release: bindings.release,
      releasePointer: bindings.releasePointer,
      reserveIngress: bindings.reserveIngress,
      publishIngress: bindings.publishIngress,
      peekEgress: bindings.peekEgress,
      consumeEgress: bindings.consumeEgress,
      isRecording: () => _recordingEnabled,
      onDuplexTransactionBegin: _beginDuplexTransaction,
      onDuplexTransaction: _recordDuplexTransaction,
    );
    _duplexEndpoints.add(retained);
    return retained;
  }

  @override
  int duplexStep() {
    _checkAlive();
    _traceTransactionBegin();
    var result = 0;
    Object? failure;
    try {
      final step = _lookupDuplexStep();
      if (step == null) return 0;
      result = step(_handle);
      if (result < 0) _throwLastError('pocket_duplex_step failed');
      return result;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'duplexStep',
          args: const <String, dynamic>{},
          result: <String, dynamic>{'processed': result},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  void send(Map<String, dynamic> message) {
    _checkAlive();
    _traceTransactionBegin();
    Object? failure;
    try {
      final encodedBytes = PocketBinaryCodec.encodeMessage(message);
      final byteLen = encodedBytes.length;
      if (byteLen > 0 && byteLen <= _maxRetainedSendBufferBytes) {
        var scratch = _sendBuffer;
        if (scratch == null || _sendBufferCapacity < byteLen) {
          if (scratch != null) calloc.free(scratch);
          var nextCap = _sendBufferCapacity == 0 ? 1024 : _sendBufferCapacity * 2;
          while (nextCap < byteLen) {
            nextCap *= 2;
          }
          if (nextCap > _maxRetainedSendBufferBytes) {
            nextCap = _maxRetainedSendBufferBytes;
          }
          scratch = calloc<Uint8>(nextCap);
          _sendBuffer = scratch;
          _sendBufferCapacity = nextCap;
        }
        scratch.asTypedList(byteLen).setRange(0, byteLen, encodedBytes);
        final result = _sendBinary(_handle, scratch, byteLen);
        if (result != 0) _throwLastError('pocket_send_binary failed');
      } else {
        final pointer = calloc<Uint8>(byteLen == 0 ? 1 : byteLen);
        try {
          if (byteLen > 0) {
            pointer.asTypedList(byteLen).setRange(0, byteLen, encodedBytes);
          }
          final result = _sendBinary(_handle, pointer, byteLen);
          if (result != 0) _throwLastError('pocket_send_binary failed');
        } finally {
          calloc.free(pointer);
        }
      }
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled)
        _recordTransaction(
          'send',
          args: <String, dynamic>{'message': _sanitizeMessage(message)},
          result: const <String, dynamic>{'sent': true},
          error: _errorSummary(failure),
          traceClock: traceClock,
        );
    }
  }

  @override
  String? get lastError => _copyString(_lastError(_handle));

  /// Whether 21-slot host font metrics have been installed into this runtime.
  bool get hasHostFonts => _hasHostFonts;

  /// Whether an active recording already owns a locked host-font snapshot, so
  /// mid-recording font refreshes must be deferred until [PocketRecordingController.finish].
  bool get isHostFontRefreshDeferredForRecording =>
      (_recordingController?.isRecording ?? false) &&
      (_hasHostFonts || (_recordingController?.entryCount ?? 0) > 0);

  /// Installs a previously recorded [PocketHostFontMetricsSnapshot] for
  /// deterministic replay without consulting the local machine's OS fonts.
  bool installHostFontSnapshot(PocketHostFontMetricsSnapshot snapshot) =>
      _installHostFontSnapshotImpl(snapshot);

  /// Synchronizes pre-warmed 21-slot host font metrics and a synchronous
  /// on-demand UTF-8 shaped text measurer into the native runtime.
  bool syncHostFonts({
    List<String> fontFamilyFallback = const <String>[],
  }) => _syncHostFontsImpl(fontFamilyFallback: fontFamilyFallback);

  bool get collectDecodeTiming => _collectDecodeTiming;

  set collectDecodeTiming(bool value) => _setCollectDecodeTimingImpl(value);

  /// The completed trace, when this runtime was opened with a recording
  /// controller and has since been disposed/finished.
  PocketRecording? get recording => _recordingController?.recording;

  /// Loads bytecode from already-admitted native-owned package files.
  Future<PocketFrame> loadBytecodeFiles({
    required String bytecodePath,
    required String pakPath,
    String? expectedRuntimeAbi,
  }) => _loadBytecodeFilesImpl(
    bytecodePath: bytecodePath,
    pakPath: pakPath,
    expectedRuntimeAbi: expectedRuntimeAbi,
  );

  @override
  int? get bindingGeneration => _lookupBindingGenerationImpl();

  @override
  Future<PocketFrame> loadBytecodeBundleFiles({
    required List<String> depBytecodePaths,
    required String appBytecodePath,
    List<String> depPakPaths = const <String>[],
    required String appPakPath,
    String? expectedRuntimeAbi,
  }) => _loadBytecodeBundleFilesImpl(
    depBytecodePaths: depBytecodePaths,
    appBytecodePath: appBytecodePath,
    depPakPaths: depPakPaths,
    appPakPath: appPakPath,
    expectedRuntimeAbi: expectedRuntimeAbi,
  );

  /// Loads already verified package files directly from native-owned paths.
  Future<PocketFrame> loadFiles({
    required String sourcePath,
    required String pakPath,
  }) => _loadFilesImpl(sourcePath: sourcePath, pakPath: pakPath);

  /// Native-only fractional entry point used by [pocketFrameAt].
  PocketFrame frameAt(double deltaMilliseconds) =>
      _frameAtImpl(deltaMilliseconds);

  /// Calls the pinned PFP1 delta ABI.
  PocketFrame? frameDeltaAt(double deltaMilliseconds) =>
      _frameDeltaAtImpl(deltaMilliseconds);

  void _applyDeferredHostFontRefreshAfterRecording() =>
      _applyDeferredHostFontRefreshAfterRecordingImpl();

  /// Informs newer native hosts that the Flutter app is backgrounded.
  void setSchedulerPaused(bool paused) => _setSchedulerPausedImpl(paused);

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _invalidateDeltaBase();
    if (!_asyncStopped &&
        (_workerConfigured ||
            _offloadBinding != null ||
            _offloadReplayConfigured)) {
      _stopAsyncForDispose();
    }
    final controller = _recordingController;
    controller?.clearBeforeFinish();
    controller?.removeAfterFinishListener(
      _applyDeferredHostFontRefreshAfterRecording,
    );
    _deferredHostFontFallback = null;
    if (_traceClockConfigured) {
      try {
        _setTraceClockMode(0);
      } on Object catch (error) {
        if (controller?.isRecording == true) {
          controller!.markIncomplete('native trace clock stop failed: $error');
        }
      }
    }
    for (final endpoint in _duplexEndpoints) {
      endpoint.close();
    }
    _duplexEndpoints.clear();
    _offloadBinding?.disposeBeforeNative();
    if (_collectDecodeTiming) {
      _setPerfSampling?.call(0);
      _collectDecodeTiming = false;
    }
    final stageBuffer = _stageTimingsBuffer;
    _stageTimingsBuffer = null;
    if (stageBuffer != null) {
      calloc.free(stageBuffer);
    }
    final frameLenBuffer = _frameLengthBuffer;
    _frameLengthBuffer = null;
    if (frameLenBuffer != null) {
      calloc.free(frameLenBuffer);
    }
    final sendScratch = _sendBuffer;
    _sendBuffer = null;
    _sendBufferCapacity = 0;
    if (sendScratch != null) {
      calloc.free(sendScratch);
    }
    _destroy(_handle);
    _hostTextCallback?.close();
    _hostTextCallback = null;
    _hostGlyphCallback?.close();
    _hostGlyphCallback = null;
    _offloadBinding?.disposeAfterNative();
    _offloadBinding = null;
    _workerWake?.close();
    _workerWake = null;
    if (controller != null && controller.isStarted && !controller.isFinished) {
      controller.finish();
    }
  }
}
