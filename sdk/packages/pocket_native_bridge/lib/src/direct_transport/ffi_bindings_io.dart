import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import '../direct_transport.dart';

typedef _DirectVersionC = Int32 Function();
typedef _DirectVersionDart = int Function();

typedef _DirectAllocC = Pointer<Uint8> Function(Int32 size);
typedef _DirectAllocDart = Pointer<Uint8> Function(int size);

typedef _DirectFreeC = Void Function(Pointer<Uint8> ptr);
typedef _DirectFreeDart = void Function(Pointer<Uint8> ptr);

typedef _DirectInvokeC =
    Pointer<Uint8> Function(
      Pointer<Uint8> domain,
      Pointer<Uint8> method,
      Pointer<Uint8> payloadJson,
    );
typedef _DirectInvokeDart =
    Pointer<Uint8> Function(
      Pointer<Uint8> domain,
      Pointer<Uint8> method,
      Pointer<Uint8> payloadJson,
    );

typedef _DirectEventCallbackC =
    Void Function(Pointer<Uint8> domain, Pointer<Uint8> payloadJson);

typedef _DirectSetEventCallbackC =
    Void Function(Pointer<NativeFunction<_DirectEventCallbackC>> callback);
typedef _DirectSetEventCallbackDart =
    void Function(Pointer<NativeFunction<_DirectEventCallbackC>> callback);

const String _kVersionSymbol = 'pocket_native_bridge_direct_version';
const String _kAllocSymbol = 'pocket_native_bridge_direct_alloc';
const String _kFreeSymbol = 'pocket_native_bridge_direct_free';
const String _kInvokeSymbol = 'pocket_native_bridge_direct_invoke';
const String _kSetEventCallbackSymbol =
    'pocket_native_bridge_direct_set_event_callback';
const String _kSharedLibraryName = 'libpocket_native_bridge_direct.so';

/// Whether the current IO runtime is HarmonyOS (`ohos`).
bool get isOhosOperatingSystem => Platform.operatingSystem == 'ohos';

/// Probes the current process (iOS/macOS) or Android/OHOS shared library for
/// the direct 5-symbol C ABI, returning `null` when unavailable.
PocketNativeDirectBindings? tryCreatePlatformDirectBindings() {
  DynamicLibrary? lib;
  if (Platform.isIOS || Platform.isMacOS) {
    final processLib = DynamicLibrary.process();
    if (!processLib.providesSymbol(_kVersionSymbol)) {
      return null;
    }
    lib = processLib;
  } else if (Platform.isAndroid) {
    try {
      lib = DynamicLibrary.open(_kSharedLibraryName);
    } on ArgumentError {
      return null;
    }
  } else if (Platform.operatingSystem == 'ohos') {
    try {
      lib = DynamicLibrary.open(_kSharedLibraryName);
    } on ArgumentError {
      return null;
    }
  } else {
    return null;
  }

  for (final symbol in const <String>[
    _kVersionSymbol,
    _kAllocSymbol,
    _kFreeSymbol,
    _kInvokeSymbol,
    _kSetEventCallbackSymbol,
  ]) {
    if (!lib.providesSymbol(symbol)) {
      return null;
    }
  }

  final bindings = _FfiNativeDirectBindings(lib);
  if (bindings.version < 1) {
    bindings.dispose();
    return null;
  }
  return bindings;
}

final class _FfiNativeDirectBindings implements PocketNativeDirectBindings {
  _FfiNativeDirectBindings(DynamicLibrary library)
    : _versionFn = library
          .lookup<NativeFunction<_DirectVersionC>>(_kVersionSymbol)
          .asFunction(),
      _allocFn = library
          .lookup<NativeFunction<_DirectAllocC>>(_kAllocSymbol)
          .asFunction(),
      _freeFn = library
          .lookup<NativeFunction<_DirectFreeC>>(_kFreeSymbol)
          .asFunction(),
      _invokeFn = library
          .lookup<NativeFunction<_DirectInvokeC>>(_kInvokeSymbol)
          .asFunction(),
      _setCallbackFn = library
          .lookup<NativeFunction<_DirectSetEventCallbackC>>(
            _kSetEventCallbackSymbol,
          )
          .asFunction();

  final _DirectVersionDart _versionFn;
  final _DirectAllocDart _allocFn;
  final _DirectFreeDart _freeFn;
  final _DirectInvokeDart _invokeFn;
  final _DirectSetEventCallbackDart _setCallbackFn;

  NativeCallable<_DirectEventCallbackC>? _eventCallable;
  PocketNativeDirectEventListener? _listener;
  bool _disposed = false;

  @override
  int get version => _versionFn();

  @override
  String invokeSync(String domain, String method, String payloadJson) {
    if (_disposed) {
      throw StateError('FfiNativeDirectBindings is disposed');
    }
    final domainPtr = _toNativeUtf8(domain);
    final methodPtr = _toNativeUtf8(method);
    final payloadPtr = _toNativeUtf8(payloadJson);
    Pointer<Uint8> resultPtr = nullptr;
    try {
      resultPtr = _invokeFn(domainPtr, methodPtr, payloadPtr);
      return _fromNativeUtf8(resultPtr);
    } finally {
      _freePtr(domainPtr);
      _freePtr(methodPtr);
      _freePtr(payloadPtr);
      _freePtr(resultPtr);
    }
  }

  @override
  void setEventListener(PocketNativeDirectEventListener? listener) {
    if (_disposed) return;
    _listener = listener;
    if (listener == null) {
      _setCallbackFn(nullptr);
      _eventCallable?.close();
      _eventCallable = null;
      return;
    }
    _eventCallable ??= NativeCallable<_DirectEventCallbackC>.listener(
      _onNativeEvent,
    );
    _setCallbackFn(_eventCallable!.nativeFunction);
  }

  void _onNativeEvent(Pointer<Uint8> domainPtr, Pointer<Uint8> payloadPtr) {
    try {
      final listener = _listener;
      if (_disposed || listener == null) return;
      final domain = _fromNativeUtf8(domainPtr);
      final payload = _fromNativeUtf8(payloadPtr);
      listener(domain, payload);
    } finally {
      _freePtr(domainPtr);
      _freePtr(payloadPtr);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _listener = null;
    _setCallbackFn(nullptr);
    _eventCallable?.close();
    _eventCallable = null;
  }

  Pointer<Uint8> _toNativeUtf8(String value) {
    final encoded = utf8.encode(value);
    final ptr = _allocFn(encoded.length + 1);
    if (ptr == nullptr) {
      throw StateError('pocket_native_bridge_direct_alloc returned nullptr');
    }
    ptr.asTypedList(encoded.length + 1)
      ..setRange(0, encoded.length, encoded)
      ..[encoded.length] = 0;
    return ptr;
  }

  String _fromNativeUtf8(Pointer<Uint8> ptr) {
    if (ptr == nullptr) return '';
    var length = 0;
    while (ptr[length] != 0) {
      length++;
    }
    if (length == 0) return '';
    return utf8.decode(ptr.asTypedList(length), allowMalformed: true);
  }

  void _freePtr(Pointer<Uint8> ptr) {
    if (ptr != nullptr) {
      _freeFn(ptr);
    }
  }
}
