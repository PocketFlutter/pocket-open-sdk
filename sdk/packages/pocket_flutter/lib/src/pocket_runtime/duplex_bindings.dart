part of '../pocket_runtime.dart';

final class _FfiPocketDuplexBindings {
  const _FfiPocketDuplexBindings({
    required this.acquire,
    required this.release,
    required this.releasePointer,
    required this.reserveIngress,
    required this.publishIngress,
    required this.peekEgress,
    required this.consumeEgress,
    required this.abiVersion,
    required this.messageSize,
    required this.capacity,
  });

  final _DuplexEndpointAcquireDart acquire;
  final _DuplexEndpointReleaseDart release;
  final Pointer<NativeFunction<_DuplexEndpointReleaseNative>> releasePointer;
  final _DuplexReserveDart reserveIngress;
  final _DuplexCommitDart publishIngress;
  final _DuplexPeekDart peekEgress;
  final _DuplexCommitDart consumeEgress;
  final _DuplexU32Dart abiVersion;
  final _DuplexU32Dart messageSize;
  final _DuplexU32Dart capacity;
}

// Keep the native finalizer objects reachable for the lifetime of the isolate.
// The callback pointer belongs to the loaded Pocket library, so one finalizer
// per callback address is sufficient for all endpoint leases in that isolate.
final Map<int, NativeFinalizer> _pocketDuplexNativeFinalizers =
    <int, NativeFinalizer>{};

NativeFinalizer _pocketDuplexNativeFinalizer(
  Pointer<NativeFunction<_DuplexEndpointReleaseNative>> callback,
) => _pocketDuplexNativeFinalizers.putIfAbsent(
  callback.address,
  () => NativeFinalizer(callback),
);

final _pocketDuplexScratchFinalizer = Finalizer<_FfiDuplexScratch>(
  (scratch) => scratch.dispose(),
);

final class _FfiDuplexScratch {
  _FfiDuplexScratch()
    : ingressCount = calloc<Uint32>(),
      egressCount = calloc<Uint32>();

  final Pointer<Uint32> ingressCount;
  final Pointer<Uint32> egressCount;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    calloc.free(ingressCount);
    calloc.free(egressCount);
  }
}

/// FFI adapter for the retained native SPSC endpoint. Native owns cursor
/// publication; Dart only receives borrowed payload views and commits counts
/// through atomic native calls. The endpoint contains no `ByteData` cursor
/// access. Its lease is not transferable through Dart isolates: an embedding
/// that needs a background producer/consumer must expose an opaque native
/// retain/claim token and reconstruct the endpoint there. The QuickJS step
/// remains owner-thread-only.
final class _FfiPocketDuplexEndpoint
    implements PocketDuplexEndpoint, Finalizable {
  _FfiPocketDuplexEndpoint({
    required Pointer<Void> handle,
    required _DuplexEndpointReleaseDart release,
    required Pointer<NativeFunction<_DuplexEndpointReleaseNative>>
    releasePointer,
    required _DuplexReserveDart reserveIngress,
    required _DuplexCommitDart publishIngress,
    required _DuplexPeekDart peekEgress,
    required _DuplexCommitDart consumeEgress,
    required bool Function() isRecording,
    required void Function(String operation) onDuplexTransactionBegin,
    required void Function(
      String operation,
      int maxMessages,
      int count,
      Uint8List? bytes,
      Object? failure,
    )
    onDuplexTransaction,
  }) : _handle = handle,
       _release = release,
       _reserveIngress = reserveIngress,
       _publishIngress = publishIngress,
       _peekEgress = peekEgress,
       _consumeEgress = consumeEgress,
       _isRecording = isRecording,
       _onDuplexTransactionBegin = onDuplexTransactionBegin,
       _onDuplexTransaction = onDuplexTransaction,
       _scratch = _FfiDuplexScratch(),
       _nativeFinalizer = _pocketDuplexNativeFinalizer(releasePointer) {
    _nativeFinalizer.attach(this, handle, detach: this);
    _pocketDuplexScratchFinalizer.attach(this, _scratch, detach: this);
  }

  final Pointer<Void> _handle;
  final _DuplexEndpointReleaseDart _release;
  final _DuplexReserveDart _reserveIngress;
  final _DuplexCommitDart _publishIngress;
  final _DuplexPeekDart _peekEgress;
  final _DuplexCommitDart _consumeEgress;
  final bool Function() _isRecording;
  final void Function(String operation) _onDuplexTransactionBegin;
  final void Function(
    String operation,
    int maxMessages,
    int count,
    Uint8List? bytes,
    Object? failure,
  )
  _onDuplexTransaction;
  final _FfiDuplexScratch _scratch;
  final NativeFinalizer _nativeFinalizer;
  // Keep scratch counts separate for the two lanes. They are allocated once
  // per endpoint, never per message/call. This endpoint remains isolate-affine;
  // independent lanes do not authorize concurrent calls on the same handle.
  bool _closed = false;
  Uint8List? _borrowedIngress;
  Uint8List? _borrowedEgress;

  @override
  bool get isNativeZeroCopy => true;

  @override
  Uint8List? reserveIngress(int maxMessages) {
    _ensureOpen();
    if (maxMessages < 1) throw RangeError.value(maxMessages, 'maxMessages');
    _scratch.ingressCount.value = 0;
    final pointer = _reserveIngress(
      _handle,
      maxMessages,
      _scratch.ingressCount,
    );
    final view = _view(
      pointer,
      _scratch.ingressCount.value,
      maxMessages,
      'ingress',
    );
    _borrowedIngress = view;
    return view;
  }

  @override
  void publishIngress(int messageCount) {
    _ensureOpen();
    _onDuplexTransactionBegin('ingress.publish');
    final view = _borrowedIngress;
    final byteLength = messageCount > 0
        ? messageCount * PocketDuplexEndpoint.messageByteSize
        : 0;
    final reservedCount =
        (view?.length ?? 0) ~/ PocketDuplexEndpoint.messageByteSize;
    final bytes = !_isRecording() || view == null || byteLength > view.length
        ? null
        : Uint8List.fromList(view.sublist(0, byteLength));
    // Copying happens before the native publish and only while recording is
    // enabled (the endpoint callback is a no-op for disabled runtimes).
    _borrowedIngress = null;
    try {
      _commit(_publishIngress, messageCount, 'ingress publish');
    } catch (error, stack) {
      try {
        _onDuplexTransaction(
          'ingress.publish',
          reservedCount,
          messageCount,
          bytes,
          error,
        );
      } on Object {
        // Recording diagnostics must not hide the native commit error.
      }
      // A native reservation has no rollback ABI. Releasing this endpoint
      // drops the producer token and aborts the pending reservation without
      // publishing an uninitialized slot.
      close();
      Error.throwWithStackTrace(error, stack);
    }
    _onDuplexTransaction(
      'ingress.publish',
      reservedCount,
      messageCount,
      bytes,
      null,
    );
  }

  @override
  Uint8List? peekEgress(int maxMessages) {
    _ensureOpen();
    if (maxMessages < 1) throw RangeError.value(maxMessages, 'maxMessages');
    _onDuplexTransactionBegin('egress.peek');
    _scratch.egressCount.value = 0;
    final pointer = _peekEgress(_handle, maxMessages, _scratch.egressCount);
    final view = _view(
      pointer,
      _scratch.egressCount.value,
      maxMessages,
      'egress',
    );
    _borrowedEgress = !_isRecording() || view == null
        ? null
        : Uint8List.fromList(view);
    _onDuplexTransaction(
      'egress.peek',
      maxMessages,
      _scratch.egressCount.value,
      _borrowedEgress,
      null,
    );
    return view;
  }

  @override
  void consumeEgress(int messageCount) {
    _ensureOpen();
    _onDuplexTransactionBegin('egress.consume');
    final bytes = _borrowedEgress;
    _borrowedEgress = null;
    try {
      _commit(_consumeEgress, messageCount, 'egress consume');
    } catch (error, stack) {
      try {
        _onDuplexTransaction(
          'egress.consume',
          messageCount,
          messageCount,
          bytes,
          error,
        );
      } on Object {
        // Recording diagnostics must not hide the native commit error.
      }
      // A native egress reservation has no rollback ABI; dropping the
      // endpoint releases its pending consumer token without consuming data.
      close();
      Error.throwWithStackTrace(error, stack);
    }
    _onDuplexTransaction(
      'egress.consume',
      messageCount,
      messageCount,
      bytes,
      null,
    );
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _nativeFinalizer.detach(this);
    _pocketDuplexScratchFinalizer.detach(this);
    _release(_handle);
    _scratch.dispose();
  }

  void _ensureOpen() {
    if (_closed) throw StateError('Pocket duplex endpoint is closed');
  }

  static Uint8List? _view(
    Pointer<Uint8> pointer,
    int count,
    int requested,
    String lane,
  ) {
    if (pointer.address == 0 || count == 0) return null;
    if (count > requested) {
      throw StateError('native $lane reservation exceeds requested batch');
    }
    return pointer.asTypedList(count * PocketDuplexEndpoint.messageByteSize);
  }

  void _commit(_DuplexCommitDart commit, int count, String operation) {
    if (count < 1) throw RangeError.value(count, 'messageCount');
    final result = commit(_handle, count);
    if (result != 1) throw PocketRuntimeException('$operation failed');
  }
}

/// Pauses or resumes native scheduler wall-clock accounting when supported.
/// Injected runtimes and legacy hosts keep their existing no-op lifecycle
/// behavior without taking on another [PocketRuntime] member.
void pocketSetSchedulerPaused(PocketRuntime runtime, bool paused) {
  if (runtime case FfiPocketRuntime ffiRuntime) {
    ffiRuntime.setSchedulerPaused(paused);
  }
}

String? _copyString(Pointer<Utf8> pointer) {
  if (pointer.address == 0) return null;
  // `toDart` copies the native NUL-terminated string before the next FFI call.
  return pointer.toDartString();
}
