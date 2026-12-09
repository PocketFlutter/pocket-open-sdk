import 'dart:async';
import 'dart:convert';

import 'package:pocket_bridge/pocket_bridge.dart';

import 'direct_transport/ffi_bindings_stub.dart'
    if (dart.library.ffi) 'direct_transport/ffi_bindings_io.dart';

/// Selects how [PocketNativeBridgePlugin] and its built-in modules
/// communicate with iOS/Android host implementations.
enum PocketNativeTransportMode {
  /// Uses direct zero-`MethodChannel` FFI/JNI transport when the native direct
  /// bridge symbols are available (Flutter 3.50+), automatically falling back to
  /// `MethodChannel`/`EventChannel` (Flutter 3.35+) otherwise.
  auto,

  /// Forces direct FFI/JNI transport without creating `MethodChannel` or
  /// `EventChannel` bridges.
  direct,

  /// Forces legacy `MethodChannel`/`EventChannel` transport (Flutter 3.35+).
  methodChannel,
}

/// Asynchronous event pushed from native code over [PocketNativeDirectChannel].
final class PocketNativeDirectEvent {
  const PocketNativeDirectEvent({
    required this.domain,
    required this.payload,
  });

  final String domain;
  final Map<String, dynamic> payload;
}

/// Callback invoked when the native direct runtime emits a domain event.
typedef PocketNativeDirectEventListener =
    void Function(String domain, String payloadJson);

/// Abstraction over the C ABI direct native bridge bindings so tests can inject
/// an in-memory implementation without loading a platform `.so`/dylib.
abstract interface class PocketNativeDirectBindings {
  /// Direct C ABI version supported by the loaded native binary.
  int get version;

  /// Invokes [method] in [domain] with JSON-encoded [payloadJson], returning
  /// the JSON-encoded response envelope synchronously.
  String invokeSync(String domain, String method, String payloadJson);

  /// Installs or clears the native event listener callback.
  void setEventListener(PocketNativeDirectEventListener? listener);

  /// Releases native listener/callable resources.
  void dispose();
}

/// Attempts to bind the default platform direct FFI/JNI library for the current
/// process, returning `null` when unavailable.
PocketNativeDirectBindings? tryCreateDefaultDirectBindings() =>
    tryCreatePlatformDirectBindings();

/// Whether the current IO host operating system is HarmonyOS (`ohos`).
bool get isPocketOhosHost => isOhosOperatingSystem;

/// Coordinates synchronous FFI/JNI calls, async pending completion events, and
/// domain event streams for `system`, `display`, and `router`.
final class PocketNativeDirectChannel {
  PocketNativeDirectChannel({
    PocketNativeDirectBindings? bindings,
    bool probeDefaultBindings = true,
  }) : _isShared = false,
       _bindings =
           bindings ??
           (probeDefaultBindings ? tryCreateDefaultDirectBindings() : null);

  PocketNativeDirectChannel._sharedInstance()
    : _isShared = true,
      _bindings = tryCreateDefaultDirectBindings();

  static PocketNativeDirectChannel? _shared;

  /// Process-wide shared direct FFI/JNI channel so multiple modules and
  /// plugin instances share a single native C event callback without
  /// overwriting one another.
  static PocketNativeDirectChannel get shared =>
      _shared ??= PocketNativeDirectChannel._sharedInstance();

  static const String responseDomain = 'response';
  static const Duration defaultInvokeTimeout = Duration(seconds: 30);

  final bool _isShared;
  final PocketNativeDirectBindings? _bindings;
  final Map<String, StreamController<PocketNativeDirectEvent>>
  _domainControllers = <String, StreamController<PocketNativeDirectEvent>>{};
  final Map<String, _PendingDirectCall> _pendingCalls =
      <String, _PendingDirectCall>{};

  bool _listening = false;
  bool _disposed = false;

  /// Whether direct FFI/JNI bindings are bound and ready for calls.
  bool get isAvailable => !_disposed && _bindings != null;

  /// Stream of events for [domain] (`'display'`, `'router'`, `'system'`).
  Stream<PocketNativeDirectEvent> eventsFor(String domain) {
    if (_disposed) {
      return const Stream<PocketNativeDirectEvent>.empty();
    }
    _ensureListening();
    return _domainControllers
        .putIfAbsent(
          domain,
          () => StreamController<PocketNativeDirectEvent>.broadcast(sync: true),
        )
        .stream;
  }

  /// Ensures the native callback listener is attached when bindings exist.
  void ensureListening() => _ensureListening();

  void _ensureListening() {
    if (_listening || _disposed) return;
    final bindings = _bindings;
    if (bindings == null) return;
    _listening = true;
    bindings.setEventListener(_handleNativeEvent);
  }

  /// Calls [method] in [domain] via synchronous C ABI dispatch, resolving
  /// async native UI completions (such as alert/share) via `"response"` events.
  Future<Map<String, dynamic>> invoke(
    String domain,
    String method, [
    Map<String, dynamic> args = const <String, dynamic>{},
    Duration? timeout = defaultInvokeTimeout,
  ]) {
    if (_disposed) {
      return Future<Map<String, dynamic>>.error(
        StateError('PocketNativeDirectChannel is disposed'),
      );
    }
    final bindings = _bindings;
    if (bindings == null) {
      return Future<Map<String, dynamic>>.error(
        const PocketCapabilityException(
          'direct_transport_unavailable',
          'Direct native bridge library is not available on this host',
        ),
      );
    }
    _ensureListening();

    final rawResponse = bindings.invokeSync(domain, method, jsonEncode(args));
    final envelope = _decodeMap(rawResponse);
    if (envelope['ok'] == true) {
      if (envelope['pending'] == true) {
        final callId = envelope['callId'];
        if (callId is! String || callId.isEmpty) {
          return Future<Map<String, dynamic>>.error(
            const PocketCapabilityException(
              'invalid_response',
              'Pending direct invocation response missed callId',
            ),
          );
        }
        final completer = Completer<Map<String, dynamic>>();
        Timer? timer;
        if (timeout != null && timeout > Duration.zero) {
          timer = Timer(timeout, () {
            final pending = _pendingCalls.remove(callId);
            if (pending != null && !pending.completer.isCompleted) {
              pending.completer.completeError(
                PocketCapabilityException(
                  'timeout',
                  'Native direct invocation $domain.$method timed out',
                ),
              );
            }
          });
        }
        _pendingCalls[callId] = _PendingDirectCall(completer, timer);
        return completer.future;
      }
      return Future<Map<String, dynamic>>.value(_coerceMap(envelope['result']));
    }

    final error = _coerceMap(envelope['error']);
    final code = error['code'] is String && (error['code'] as String).isNotEmpty
        ? error['code'] as String
        : 'native_error';
    final message = error['message'] is String
        ? error['message'] as String
        : 'Native direct invocation $domain.$method failed';
    return Future<Map<String, dynamic>>.error(
      PocketCapabilityException(code, message),
    );
  }

  void _handleNativeEvent(String domain, String payloadJson) {
    if (_disposed) return;
    final payload = _decodeMap(payloadJson);
    if (domain == responseDomain) {
      final callId = payload['callId'];
      if (callId is! String) return;
      final pending = _pendingCalls.remove(callId);
      if (pending == null) return;
      pending.timer?.cancel();
      final completer = pending.completer;
      if (completer.isCompleted) return;
      if (payload['ok'] == true) {
        completer.complete(_coerceMap(payload['result']));
      } else {
        final error = _coerceMap(payload['error']);
        final code =
            error['code'] is String && (error['code'] as String).isNotEmpty
            ? error['code'] as String
            : 'native_error';
        final message = error['message'] is String
            ? error['message'] as String
            : 'Native direct async call failed';
        completer.completeError(PocketCapabilityException(code, message));
      }
      return;
    }

    final controller = _domainControllers[domain];
    if (controller != null && !controller.isClosed) {
      controller.add(PocketNativeDirectEvent(domain: domain, payload: payload));
    }
  }

  /// Detaches the native listener, cancels pending calls, and closes streams.
  Future<void> dispose() async {
    if (_isShared || _disposed) return;
    _disposed = true;
    final pending = _pendingCalls.values.toList(growable: false);
    _pendingCalls.clear();
    for (final entry in pending) {
      entry.timer?.cancel();
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(
          const PocketCapabilityException(
            'cancelled',
            'PocketNativeDirectChannel disposed',
          ),
        );
      }
    }
    if (_listening) {
      _listening = false;
      _bindings?.setEventListener(null);
    }
    _bindings?.dispose();
    for (final controller in _domainControllers.values) {
      await controller.close();
    }
    _domainControllers.clear();
  }

  static Map<String, dynamic> _decodeMap(String rawJson) {
    if (rawJson.trim().isEmpty) return const <String, dynamic>{};
    try {
      final decoded = jsonDecode(rawJson);
      return _coerceMap(decoded);
    } on FormatException {
      return const <String, dynamic>{};
    }
  }

  static Map<String, dynamic> _coerceMap(Object? value) {
    if (value is! Map) return const <String, dynamic>{};
    final out = <String, dynamic>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is String) {
        out[key] = _coerceValue(entry.value);
      }
    }
    return out;
  }

  static Object? _coerceValue(Object? value) {
    if (value is Map) return _coerceMap(value);
    if (value is List) return value.map(_coerceValue).toList(growable: false);
    return value;
  }
}

final class _PendingDirectCall {
  const _PendingDirectCall(this.completer, this.timer);

  final Completer<Map<String, dynamic>> completer;
  final Timer? timer;
}
