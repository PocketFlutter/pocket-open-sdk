part of '../pocket_runtime.dart';

typedef _CreateNative = Pointer<Void> Function(Double width, Double height);
typedef _CreateDart = Pointer<Void> Function(double width, double height);
typedef _CreateDensityNative = Pointer<Void> Function(Double, Double, Uint32);
typedef _CreateDensityDart = Pointer<Void> Function(double, double, int);
typedef _CreateDensityTickNative =
    Pointer<Void> Function(Double, Double, Uint32, Uint32);
typedef _CreateDensityTickDart =
    Pointer<Void> Function(double, double, int, int);
typedef _CreateMemoryNative =
    Pointer<Void> Function(Double, Double, Uint32, Uint32, Uint64, Uint64);
typedef _CreateMemoryDart =
    Pointer<Void> Function(double, double, int, int, int, int);
typedef _EvalNative = Int32 Function(Pointer<Void>, Pointer<Utf8> source);
typedef _EvalDart = int Function(Pointer<Void>, Pointer<Utf8> source);
typedef _LoadNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8> source,
      Pointer<Uint8> pak,
      IntPtr pakLength,
    );
typedef _LoadDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8> source,
      Pointer<Uint8> pak,
      int pakLength,
    );
typedef _LoadFilesNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8> sourcePath,
      Pointer<Utf8> pakPath,
    );
typedef _LoadFilesDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8> sourcePath,
      Pointer<Utf8> pakPath,
    );
typedef _LoadBytecodeNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8> bytecode,
      IntPtr bytecodeLength,
      Pointer<Uint8> pak,
      IntPtr pakLength,
    );
typedef _LoadBytecodeDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8> bytecode,
      int bytecodeLength,
      Pointer<Uint8> pak,
      int pakLength,
    );
typedef _LoadBytecodeFilesNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8> bytecodePath,
      Pointer<Utf8> pakPath,
    );
typedef _LoadBytecodeFilesDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8> bytecodePath,
      Pointer<Utf8> pakPath,
    );
typedef _LoadBytecodeBundleFilesNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Pointer<Utf8>> depBytecodePaths,
      UintPtr depBytecodeCount,
      Pointer<Utf8> appBytecodePath,
      Pointer<Pointer<Utf8>> depPakPaths,
      UintPtr depPakCount,
      Pointer<Utf8> appPakPath,
    );
typedef _LoadBytecodeBundleFilesDart =
    int Function(
      Pointer<Void>,
      Pointer<Pointer<Utf8>> depBytecodePaths,
      int depBytecodeCount,
      Pointer<Utf8> appBytecodePath,
      Pointer<Pointer<Utf8>> depPakPaths,
      int depPakCount,
      Pointer<Utf8> appPakPath,
    );
typedef _BindingGenerationNative = Uint32 Function();
typedef _BindingGenerationDart = int Function();
typedef _FrameBinaryNative =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Double deltaMs,
      Pointer<Uint64> outByteLength,
    );
typedef _FrameBinaryDart =
    Pointer<Uint8> Function(
      Pointer<Void>,
      double deltaMs,
      Pointer<Uint64> outByteLength,
    );
typedef _FrameDeltaBinaryV2Native =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Double deltaMs,
      Uint64 baseFrame,
      Pointer<Uint64> outByteLength,
    );
typedef _FrameDeltaBinaryV2Dart =
    Pointer<Uint8> Function(
      Pointer<Void>,
      double deltaMs,
      int baseFrame,
      Pointer<Uint64> outByteLength,
    );
typedef _NextWakeDelayNative = Double Function(Pointer<Void>);
typedef _NextWakeDelayDart = double Function(Pointer<Void>);
typedef _SetSchedulerPausedNative = Void Function(Pointer<Void>, Int32 paused);
typedef _SetSchedulerPausedDart = void Function(Pointer<Void>, int paused);
typedef _TraceClockModeNative = Int32 Function(Pointer<Void>, Uint32 mode);
typedef _TraceClockModeDart = int Function(Pointer<Void>, int mode);
typedef _TraceClockBeginNative =
    Int32 Function(Pointer<Void>, Pointer<Utf8> envelope);
typedef _TraceClockBeginDart =
    int Function(Pointer<Void>, Pointer<Utf8> envelope);
typedef _TraceClockEndNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _TraceClockEndDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _WorkerWakeNative = Void Function();
typedef _ConfigureWorkerNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Uint8>,
      UintPtr,
      Pointer<Utf8>,
      Pointer<NativeFunction<_WorkerWakeNative>>,
    );
typedef _ConfigureWorkerDart =
    int Function(
      Pointer<Void>,
      Pointer<Uint8>,
      int,
      Pointer<Utf8>,
      Pointer<NativeFunction<_WorkerWakeNative>>,
    );
typedef _StopAsyncNative = Int32 Function(Pointer<Void>);
typedef _StopAsyncDart = int Function(Pointer<Void>);

typedef _ConfigureCompositorNative =
    Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _ConfigureCompositorDart = int Function(Pointer<Void>, Pointer<Utf8>);

typedef _ConfigureGuestSecurityNative =
    Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _ConfigureGuestSecurityDart =
    int Function(Pointer<Void>, Pointer<Utf8>);

typedef _EnableAuxiliaryNative =
    Int32 Function(Pointer<Void>, Double width, Double height);
typedef _EnableAuxiliaryDart =
    int Function(Pointer<Void>, double width, double height);
typedef _ResizeViewportNative =
    Int32 Function(Pointer<Void>, Double width, Double height);
typedef _ResizeViewportDart =
    int Function(Pointer<Void>, double width, double height);
typedef _SendBinaryNative =
    Int32 Function(Pointer<Void>, Pointer<Uint8> data, UintPtr len);
typedef _SendBinaryDart =
    int Function(Pointer<Void>, Pointer<Uint8> data, int len);
typedef _DestroyNative = Void Function(Pointer<Void>);
typedef _DestroyDart = void Function(Pointer<Void>);
typedef _StringNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _StringDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _AbiNative = Pointer<Utf8> Function();
typedef _AbiDart = Pointer<Utf8> Function();
typedef _DuplexStepNative = Int32 Function(Pointer<Void>);
typedef _DuplexStepDart = int Function(Pointer<Void>);
typedef _DuplexEndpointAcquireNative = Pointer<Void> Function(Pointer<Void>);
typedef _DuplexEndpointAcquireDart = Pointer<Void> Function(Pointer<Void>);
typedef _DuplexEndpointReleaseNative = Void Function(Pointer<Void>);
typedef _DuplexEndpointReleaseDart = void Function(Pointer<Void>);
typedef _DuplexReserveNative =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Uint32 maxMessages,
      Pointer<Uint32> outCount,
    );
typedef _DuplexReserveDart =
    Pointer<Uint8> Function(
      Pointer<Void>,
      int maxMessages,
      Pointer<Uint32> outCount,
    );
typedef _DuplexCommitNative = Int32 Function(Pointer<Void>, Uint32 count);
typedef _DuplexCommitDart = int Function(Pointer<Void>, int count);
typedef _DuplexPeekNative =
    Pointer<Uint8> Function(
      Pointer<Void>,
      Uint32 maxMessages,
      Pointer<Uint32> outCount,
    );
typedef _DuplexPeekDart =
    Pointer<Uint8> Function(
      Pointer<Void>,
      int maxMessages,
      Pointer<Uint32> outCount,
    );
typedef _DuplexU32Native = Uint32 Function();
typedef _DuplexU32Dart = int Function();
typedef _SetPerfSamplingNative = Void Function(Uint32 enabled);
typedef _SetPerfSamplingDart = void Function(int enabled);
typedef _LastFrameStageTimingsNative =
    Uint32 Function(Pointer<Void> handle, Pointer<Uint64> outTimings);
typedef _LastFrameStageTimingsDart =
    int Function(Pointer<Void> handle, Pointer<Uint64> outTimings);
typedef _HostGlyphMeasureNative =
    Float Function(UintPtr userData, Uint8 slot, Uint32 codepoint);
typedef _HostTextMeasureNative =
    Float Function(
      UintPtr userData,
      Uint8 slot,
      Float tracking,
      Pointer<Uint8> utf8Ptr,
      Size utf8Len,
    );

// Dart 3.9.2's FFI transformer requires a named const for this negative
// double exceptional return; the equivalent literal is rejected at compile time.
const double _hostFontCallbackExceptionalReturn = -1.0;

typedef _SetHostFontMetricsNative =
    Int32 Function(
      Pointer<Void> handle,
      Uint32 slotCount,
      Pointer<Float> lineHeights,
      Pointer<Float> cjkAdvances,
      Pointer<Float> asciiAdvances,
    );
typedef _SetHostFontMetricsDart =
    int Function(
      Pointer<Void> handle,
      int slotCount,
      Pointer<Float> lineHeights,
      Pointer<Float> cjkAdvances,
      Pointer<Float> asciiAdvances,
    );
typedef _SetHostGlyphCallbackNative =
    Int32 Function(
      Pointer<Void> handle,
      Pointer<NativeFunction<_HostGlyphMeasureNative>> callback,
      UintPtr userData,
    );
typedef _SetHostGlyphCallbackDart =
    int Function(
      Pointer<Void> handle,
      Pointer<NativeFunction<_HostGlyphMeasureNative>> callback,
      int userData,
    );
typedef _SetHostTextCallbackNative =
    Int32 Function(
      Pointer<Void> handle,
      Pointer<NativeFunction<_HostTextMeasureNative>> callback,
      UintPtr userData,
    );
typedef _SetHostTextCallbackDart =
    int Function(
      Pointer<Void> handle,
      Pointer<NativeFunction<_HostTextMeasureNative>> callback,
      int userData,
    );

/// Per-frame native stage durations in microseconds (`pocket.native`).
@immutable
final class PocketNativeStageTimings {
  const PocketNativeStageTimings({
    this.jsTickUs = 0,
    this.live2dUpdateUs = 0,
    this.live2dEmitUs = 0,
    this.relayoutUs = 0,
    this.drawDecodeUs = 0,
    this.spliceUs = 0,
    this.encodeUs = 0,
    this.otherUs = 0,
  });

  static const PocketNativeStageTimings zero = PocketNativeStageTimings();

  final int jsTickUs;
  final int live2dUpdateUs;
  final int live2dEmitUs;
  final int relayoutUs;
  final int drawDecodeUs;
  final int spliceUs;
  final int encodeUs;
  final int otherUs;

  double get jsTickMs => jsTickUs / Duration.microsecondsPerMillisecond;
  double get live2dUpdateMs =>
      live2dUpdateUs / Duration.microsecondsPerMillisecond;
  double get live2dEmitMs => live2dEmitUs / Duration.microsecondsPerMillisecond;
  double get relayoutMs => relayoutUs / Duration.microsecondsPerMillisecond;
  double get drawDecodeMs => drawDecodeUs / Duration.microsecondsPerMillisecond;
  double get spliceMs => spliceUs / Duration.microsecondsPerMillisecond;
  double get encodeMs => encodeUs / Duration.microsecondsPerMillisecond;
  double get otherMs => otherUs / Duration.microsecondsPerMillisecond;
}

/// FFI binding to the PocketJS host. Apple targets link the static archive into
/// the runner process; Android packages the shared library in the APK.
/// Test hook returning a symbol-name -> C function address map.
@visibleForTesting
typedef PocketAbiFallbackTableProvider = Map<String, int> Function();

final class _PocketNativeSymbolResolver {
  static Map<String, int>? _cachedObjcAbiTable;
  static bool _objcAbiLoaded = false;
  static PocketAbiFallbackTableProvider? _testFallbackProvider;

  static void setTestFallbackProvider(PocketAbiFallbackTableProvider? provider) {
    _testFallbackProvider = provider;
    _cachedObjcAbiTable = null;
    _objcAbiLoaded = false;
  }

  static Map<String, int> _loadFallbackTable() {
    final testProvider = _testFallbackProvider;
    if (testProvider != null) {
      return testProvider();
    }
    if (_objcAbiLoaded) {
      return _cachedObjcAbiTable ?? const <String, int>{};
    }
    _objcAbiLoaded = true;
    if (!Platform.isIOS && !Platform.isMacOS) {
      return _cachedObjcAbiTable = const <String, int>{};
    }
    try {
      final objc = DynamicLibrary.open('/usr/lib/libobjc.A.dylib');
      final getClass = objc.lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>)
      >('objc_getClass');
      final registerSel = objc.lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>)
      >('sel_registerName');
      final msgSendInt = objc.lookupFunction<
        IntPtr Function(Pointer<Void>, Pointer<Void>),
        int Function(Pointer<Void>, Pointer<Void>)
      >('objc_msgSend');

      final className = 'PocketNativeAbiBridge'.toNativeUtf8(allocator: calloc);
      final selAddrName = 'abiTableAddress'.toNativeUtf8(allocator: calloc);
      final selCountName = 'abiTableCount'.toNativeUtf8(allocator: calloc);
      try {
        final bridgeClass = getClass(className);
        if (bridgeClass.address == 0) {
          return _cachedObjcAbiTable = const <String, int>{};
        }
        final selAddr = registerSel(selAddrName);
        final selCount = registerSel(selCountName);
        if (selAddr.address == 0 || selCount.address == 0) {
          return _cachedObjcAbiTable = const <String, int>{};
        }
        final count = msgSendInt(bridgeClass, selCount);
        final tableAddr = msgSendInt(bridgeClass, selAddr);
        if (count <= 0 || tableAddr == 0) {
          return _cachedObjcAbiTable = const <String, int>{};
        }
        final words = Pointer<IntPtr>.fromAddress(tableAddr);
        final table = <String, int>{};
        for (var i = 0; i < count; i++) {
          final nameAddr = words[i * 2];
          final fnAddr = words[i * 2 + 1];
          if (nameAddr == 0 || fnAddr == 0) continue;
          final name = Pointer<Utf8>.fromAddress(nameAddr).toDartString();
          if (name.isNotEmpty) {
            table[name] = fnAddr;
          }
        }
        return _cachedObjcAbiTable = Map<String, int>.unmodifiable(table);
      } finally {
        calloc.free(className);
        calloc.free(selAddrName);
        calloc.free(selCountName);
      }
    } on Object {
      return _cachedObjcAbiTable = const <String, int>{};
    }
  }

  static int? lookupAddress(String symbolName) {
    final table = _loadFallbackTable();
    return table[symbolName];
  }
}

/// Overrides the iOS/macOS Objective-C fallback ABI symbol table in unit tests.
@visibleForTesting
void setPocketAbiFallbackTableForTest(
  PocketAbiFallbackTableProvider? provider,
) {
  _PocketNativeSymbolResolver.setTestFallbackProvider(provider);
}

/// Resolves a C ABI function via [primaryLookup] with synchronous fallback to
/// [PocketNativeAbiBridge] when host stripping hides symbols from `dlsym`.
D _resolvePocketAbi<D extends Function>(
  String symbolName,
  D Function() primaryLookup,
  D Function(int address) bindAddress,
) {
  try {
    return primaryLookup();
  } on ArgumentError {
    final address = _PocketNativeSymbolResolver.lookupAddress(symbolName);
    if (address != null && address != 0) {
      return bindAddress(address);
    }
    rethrow;
  }
}

/// Resolves a raw C ABI pointer with synchronous fallback to [PocketNativeAbiBridge].
P _resolvePocketSymbolPointer<P>(
  String symbolName,
  P Function() primaryLookup,
  P Function(int address) fromAddress,
) {
  try {
    return primaryLookup();
  } on ArgumentError {
    final address = _PocketNativeSymbolResolver.lookupAddress(symbolName);
    if (address != null && address != 0) {
      return fromAddress(address);
    }
    rethrow;
  }
}

/// Resolves a function through [DynamicLibrary.lookupFunction] or the test
/// fallback ABI symbol table for regression verification.
@visibleForTesting
D resolvePocketAbiForTest<D extends Function>(
  String symbolName,
  D Function() primaryLookup,
  D Function(int address) bindAddress,
) => _resolvePocketAbi(symbolName, primaryLookup, bindAddress);

/// Verifies the required binary ABI symbols for tests.
@visibleForTesting
void requirePinnedBinaryAbiForTest(
  DynamicLibrary library, {
  bool simulateMissingPrimarySymbols = false,
}) {
  FfiPocketRuntime._requirePinnedBinaryAbi(
    library,
    simulateMissingPrimarySymbols: simulateMissingPrimarySymbols,
  );
}

void _requirePinnedBinaryAbiImpl(
  DynamicLibrary library, {
  bool simulateMissingPrimarySymbols = false,
}) {
  final missing = <String>[];

  void check(String symbol, void Function() lookup) {
    try {
      lookup();
    } on Object {
      missing.add(symbol);
    }
  }

  check('pocket_frame_binary', () {
    _resolvePocketAbi(
      'pocket_frame_binary',
      () {
        if (simulateMissingPrimarySymbols) {
          throw ArgumentError('simulated missing primary symbol');
        }
        return library.lookupFunction<_FrameBinaryNative, _FrameBinaryDart>(
          'pocket_frame_binary',
        );
      },
      (addr) => Pointer<NativeFunction<_FrameBinaryNative>>.fromAddress(
        addr,
      ).asFunction<_FrameBinaryDart>(),
    );
  });
  check('pocket_frame_delta_binary_v2', () {
    _resolvePocketAbi(
      'pocket_frame_delta_binary_v2',
      () {
        if (simulateMissingPrimarySymbols) {
          throw ArgumentError('simulated missing primary symbol');
        }
        return library.lookupFunction<
          _FrameDeltaBinaryV2Native,
          _FrameDeltaBinaryV2Dart
        >('pocket_frame_delta_binary_v2');
      },
      (addr) =>
          Pointer<NativeFunction<_FrameDeltaBinaryV2Native>>.fromAddress(
            addr,
          ).asFunction<_FrameDeltaBinaryV2Dart>(),
    );
  });
  check('pocket_send_binary', () {
    _resolvePocketAbi(
      'pocket_send_binary',
      () {
        if (simulateMissingPrimarySymbols) {
          throw ArgumentError('simulated missing primary symbol');
        }
        return library.lookupFunction<_SendBinaryNative, _SendBinaryDart>(
          'pocket_send_binary',
        );
      },
      (addr) => Pointer<NativeFunction<_SendBinaryNative>>.fromAddress(
        addr,
      ).asFunction<_SendBinaryDart>(),
    );
  });

  if (missing.isNotEmpty) {
    throw PocketRuntimeException(
      'Pocket native binary ABI is incomplete; missing required symbol(s): '
      '${missing.join(', ')}. Rebuild the pinned Pocket native SDK before '
      'running this Flutter host.',
    );
  }
}

Pointer<Void> _createRuntimeHandleImpl(
  DynamicLibrary library,
  double width,
  double height,
  int rasterDensity,
  int tickHz,
  PocketMemoryLimits memoryLimits,
) {
  if (!memoryLimits.isEmpty) {
    try {
      return _resolvePocketAbi(
        'pocket_create_with_memory_limits',
        () => library.lookupFunction<_CreateMemoryNative, _CreateMemoryDart>(
          'pocket_create_with_memory_limits',
        ),
        (addr) => Pointer<NativeFunction<_CreateMemoryNative>>.fromAddress(
          addr,
        ).asFunction<_CreateMemoryDart>(),
      )(
        width,
        height,
        rasterDensity,
        tickHz,
        memoryLimits.heapLimitBytes ?? 0,
        memoryLimits.maxPakBytes ?? 0,
      );
    } on ArgumentError {
      throw UnsupportedError(
        'Native library does not support memory limits; rebuild the Pocket native SDK',
      );
    }
  }
  if (tickHz != 60) {
    return _resolvePocketAbi(
      'pocket_create_with_density_and_tick_hz',
      () => library
          .lookupFunction<_CreateDensityTickNative, _CreateDensityTickDart>(
            'pocket_create_with_density_and_tick_hz',
          ),
      (addr) =>
          Pointer<NativeFunction<_CreateDensityTickNative>>.fromAddress(
            addr,
          ).asFunction<_CreateDensityTickDart>(),
    )(width, height, rasterDensity, tickHz);
  }
  if (rasterDensity != 1) {
    return _resolvePocketAbi(
      'pocket_create_with_density',
      () => library.lookupFunction<_CreateDensityNative, _CreateDensityDart>(
        'pocket_create_with_density',
      ),
      (addr) => Pointer<NativeFunction<_CreateDensityNative>>.fromAddress(
        addr,
      ).asFunction<_CreateDensityDart>(),
    )(width, height, rasterDensity);
  }
  final create = _resolvePocketAbi(
    'pocket_create',
    () => library.lookupFunction<_CreateNative, _CreateDart>('pocket_create'),
    (addr) => Pointer<NativeFunction<_CreateNative>>.fromAddress(
      addr,
    ).asFunction<_CreateDart>(),
  );
  return create(width, height);
}

DynamicLibrary _openPocketLibraryImpl() {
  final override = Platform.environment['POCKET_NATIVE_LIBRARY'];
  if (override != null && override.isNotEmpty) {
    return DynamicLibrary.open(override);
  }
  if (Platform.operatingSystem == 'ohos') {
    return DynamicLibrary.open('libpocket_flutter.so');
  }
  if (Platform.isAndroid) return DynamicLibrary.open('libpocket_flutter.so');
  if (Platform.isLinux) return DynamicLibrary.open('libpocket_flutter.so');
  if (Platform.isWindows) return DynamicLibrary.open('pocket_flutter.dll');
  if (Platform.isIOS) return DynamicLibrary.process();
  if (Platform.isMacOS) return DynamicLibrary.process();
  throw UnsupportedError(
    'Pocket Flutter host supports Windows, macOS, Linux, iOS, Android, and HarmonyOS (ohos).',
  );
}
