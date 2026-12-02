part of '../pocket_runtime.dart';

extension _FfiPocketRuntimeBundleLoader on FfiPocketRuntime {
  int? _lookupBindingGenerationImpl() {
    if (_bindingGenerationLookedUp) return _cachedBindingGeneration;
    _bindingGenerationLookedUp = true;
    try {
      final fn = _resolvePocketAbi(
        'pocket_binding_generation',
        () => _library
            .lookupFunction<_BindingGenerationNative, _BindingGenerationDart>(
              'pocket_binding_generation',
              isLeaf: true,
            ),
        (addr) =>
            Pointer<NativeFunction<_BindingGenerationNative>>.fromAddress(
              addr,
            ).asFunction<_BindingGenerationDart>(isLeaf: true),
      );
      _cachedBindingGeneration = fn();
    } on Object {
      _cachedBindingGeneration = null;
    }
    return _cachedBindingGeneration;
  }

  _LoadBytecodeBundleFilesDart? _lookupLoadBytecodeBundleFiles() {
    if (_loadBytecodeBundleFilesLookedUp) return _loadBytecodeBundleFiles;
    _loadBytecodeBundleFilesLookedUp = true;
    try {
      _loadBytecodeBundleFiles = _resolvePocketAbi(
        'pocket_load_bytecode_bundle_files',
        () => _library.lookupFunction<
          _LoadBytecodeBundleFilesNative,
          _LoadBytecodeBundleFilesDart
        >('pocket_load_bytecode_bundle_files'),
        (addr) =>
            Pointer<
              NativeFunction<_LoadBytecodeBundleFilesNative>
            >.fromAddress(addr).asFunction<_LoadBytecodeBundleFilesDart>(),
      );
    } on Object {
      _loadBytecodeBundleFiles = null;
    }
    return _loadBytecodeBundleFiles;
  }

  Future<PocketFrame> _loadBytecodeBundleFilesImpl({
    required List<String> depBytecodePaths,
    required String appBytecodePath,
    List<String> depPakPaths = const <String>[],
    required String appPakPath,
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
    final loadBundle = _lookupLoadBytecodeBundleFiles();
    if (loadBundle == null) {
      if (depBytecodePaths.isEmpty && depPakPaths.isEmpty) {
        return _loadBytecodeFilesImpl(
          bytecodePath: appBytecodePath,
          pakPath: appPakPath,
          expectedRuntimeAbi: expectedRuntimeAbi,
        );
      }
      throw UnsupportedError('pocket_load_bytecode_bundle_files is unavailable');
    }

    final allocatedStrings = <Pointer<Utf8>>[];
    Pointer<Pointer<Utf8>> depBytecodeArray = nullptr;
    Pointer<Pointer<Utf8>> depPakArray = nullptr;
    Pointer<Utf8> appBytecodePtr = nullptr;
    Pointer<Utf8> appPakPtr = nullptr;

    Pointer<Pointer<Utf8>> allocPathArray(List<String> paths) {
      if (paths.isEmpty) return nullptr;
      final array = calloc<Pointer<Utf8>>(paths.length);
      for (var i = 0; i < paths.length; i++) {
        final ptr = paths[i].toNativeUtf8(allocator: calloc);
        allocatedStrings.add(ptr);
        array[i] = ptr;
      }
      return array;
    }

    _traceTransactionBegin();
    PocketFrame? output;
    Object? failure;
    try {
      depBytecodeArray = allocPathArray(depBytecodePaths);
      depPakArray = allocPathArray(depPakPaths);
      appBytecodePtr = appBytecodePath.toNativeUtf8(allocator: calloc);
      appPakPtr = appPakPath.toNativeUtf8(allocator: calloc);

      final result = loadBundle(
        _handle,
        depBytecodeArray,
        depBytecodePaths.length,
        appBytecodePtr,
        depPakArray,
        depPakPaths.length,
        appPakPtr,
      );
      if (result != 0) {
        _throwLastError('pocket_load_bytecode_bundle_files failed');
      }
      output = _loadFrame();
      return output;
    } catch (error) {
      failure = error;
      rethrow;
    } finally {
      for (final ptr in allocatedStrings) {
        calloc.free(ptr);
      }
      if (depBytecodeArray != nullptr) calloc.free(depBytecodeArray);
      if (depPakArray != nullptr) calloc.free(depPakArray);
      if (appBytecodePtr != nullptr) calloc.free(appBytecodePtr);
      if (appPakPtr != nullptr) calloc.free(appPakPtr);
      final appAsset = _fileAsset(appBytecodePath, key: 'bytecode');
      final pakAsset = _fileAsset(appPakPath, key: 'pak');
      _recordContentHashDescriptor('bytecode', appAsset);
      _recordContentHashDescriptor('pak', pakAsset);
      final traceClock = _traceTransactionEnd();
      if (_recordingEnabled) {
        _recordTransaction(
          'loadBytecodeBundleFiles',
          args: <String, dynamic>{
            'depBytecodeCount': depBytecodePaths.length,
            'depPakCount': depPakPaths.length,
            'bytecode': appAsset,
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
  }
}
