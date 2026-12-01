part of '../pocket_runtime.dart';

extension _FfiPocketRuntimeRecording on FfiPocketRuntime {
  void _captureStopBoundary() {
    if (!_traceClockConfigured) return;
    final controller = _recordingController;
    if (controller == null) return;
    if (!_workerConfigured &&
        _offloadBinding == null &&
        !_offloadReplayConfigured) {
      // A pure UI realm cannot execute between host transactions. Its last
      // completed transaction already is the final prefix; keep v1 archives.
      try {
        _setTraceClockMode(0);
      } on Object catch (error) {
        controller.markIncomplete('native trace clock stop failed: $error');
      }
      return;
    }
    if (!controller.isRecording) {
      try {
        _setTraceClockMode(0);
      } on Object catch (error) {
        controller.markIncomplete('native trace clock stop failed: $error');
      }
      return;
    }

    try {
      _traceTransactionBegin();
      final traceClock = _traceTransactionEnd();
      if (traceClock == null) {
        controller.markIncomplete('native capture stop trace is unavailable');
      } else {
        _recordTransaction(
          'captureStop',
          args: const <String, dynamic>{},
          result: const <String, dynamic>{'captured': true},
          traceClock: traceClock,
        );
      }
    } on Object catch (error) {
      controller.markIncomplete('native capture stop failed: $error');
    } finally {
      try {
        _setTraceClockMode(0);
      } on Object catch (error) {
        controller.markIncomplete('native trace clock stop failed: $error');
      }
    }
  }

  Map<String, dynamic> _captureStopForReplay() {
    if (!_traceClockReplayMode) {
      throw StateError('capture stop requires trace replay mode');
    }
    _traceTransactionBegin();
    final traceClock = _traceTransactionEnd();
    if (traceClock == null) {
      throw const PocketRuntimeException(
        'native capture stop trace is unavailable',
      );
    }
    _setTraceClockMode(0);
    return traceClock;
  }

  void _stopAsyncForDispose() {
    final controller = _recordingController;
    final shouldRecord = _recordingEnabled;
    final replaying = _traceClockReplayMode;
    if (replaying && !shouldRecord) {
      try {
        _setTraceClockMode(0);
      } on Object {
        // Continue to native destroy even if replay mode cannot be reset.
      }
      try {
        _lookupStopAsync()?.call(_handle);
        _asyncStopped = true;
      } on Object {
        // pocket_destroy retains the final safety-net teardown.
      }
      return;
    }
    var traceOpened = false;
    var stopped = false;
    Object? failure;
    if (shouldRecord) {
      try {
        _traceTransactionBegin();
        traceOpened = _traceTransactionActive;
      } on Object catch (error) {
        failure = error;
        controller?.markIncomplete(
          'native async stop trace begin failed: $error',
        );
      }
    }
    try {
      final stop = _lookupStopAsync();
      if (stop == null) {
        throw UnsupportedError('pocket_stop_async is unavailable');
      }
      if (stop(_handle) != 0) _throwLastError('pocket_stop_async failed');
      stopped = true;
      _asyncStopped = true;
    } catch (error) {
      failure = error;
    } finally {
      if (shouldRecord) {
        Map<String, dynamic>? traceClock;
        if (traceOpened) {
          try {
            traceClock = _traceTransactionEnd();
          } on Object catch (error) {
            failure ??= error;
          }
        }
        if (traceClock != null && controller?.isRecording == true) {
          try {
            _recordTransaction(
              'asyncStop',
              args: const <String, dynamic>{},
              result: <String, dynamic>{'stopped': stopped},
              error: _errorSummary(failure),
              traceClock: traceClock,
            );
          } on Object catch (error) {
            controller!.markIncomplete(
              'async stop could not be recorded: $error',
            );
          }
        } else if (controller?.isRecording == true) {
          controller!.markIncomplete('native async stop trace is unavailable');
        }
      }
      if (!stopped && controller?.isRecording == true) {
        controller!.markIncomplete('native async stop failed: $failure');
      }
    }
  }

  void _stopAsyncForReplay() {
    _checkAlive();
    if (!_traceClockReplayMode) {
      throw StateError('async replay stop requires trace replay mode');
    }
    if (_asyncStopped) throw StateError('async services are already stopped');
    _traceTransactionBegin();
    try {
      final stop = _lookupStopAsync();
      if (stop == null) {
        throw UnsupportedError('pocket_stop_async is unavailable');
      }
      if (stop(_handle) != 0) _throwLastError('pocket_stop_async failed');
      _asyncStopped = true;
    } finally {
      _traceTransactionEnd();
    }
  }

  void _checkAlive() {
    if (_disposed) {
      throw const PocketRuntimeException('Pocket runtime is disposed');
    }
  }

  void _retainDeltaBase(PocketFrame frame) {
    _deltaBaseFrame = _PocketFrameDeltaBase(
      width: frame.width,
      height: frame.height,
      ops: frame.ops,
      sequence: frame.sequence,
    );
  }

  void _invalidateDeltaBase() {
    _deltaBaseFrame = null;
  }

  Never _throwLastError(String fallback) {
    throw PocketRuntimeException(lastError ?? fallback);
  }

  /// Load/eval use this direct full-frame call so the first frame is one
  /// transaction with the admission operation rather than an invisible
  /// nested `frame(0)` transaction.
  PocketFrame _loadFrame() {
    _invalidateDeltaBase();
    return _readBinaryFullFrame(_frameBinary, 0.0);
  }

  bool get _recordingEnabled =>
      _recordingController?.enabled == true &&
      _recordingController!.isStarted &&
      !_recordingController.isFinished &&
      !_recordingController.isIncomplete;

  void _recordTransaction(
    String kind, {
    required Map<String, dynamic> args,
    required Map<String, dynamic> result,
    Object? error,
    Map<String, dynamic>? traceClock,
  }) {
    final controller = _recordingController;
    if (controller == null || !_recordingEnabled) return;
    final tracedResult = <String, dynamic>{...result};
    if (traceClock != null) tracedResult['traceClock'] = traceClock;
    try {
      controller.add(
        PocketRecordingEntry(
          index: 0,
          kind: kind,
          args: args,
          result: tracedResult,
          error: error is Map<String, dynamic> ? error : null,
        ),
      );
    } on Object catch (recordingError) {
      controller.markIncomplete('invalid transaction: $recordingError');
    }
  }

  void _recordDuplexTransaction(
    String operation,
    int maxMessages,
    int count,
    Uint8List? bytes,
    Object? failure,
  ) {
    final traceClock = _traceTransactionEnd();
    if (!_recordingEnabled) return;
    final kind = switch (operation) {
      'ingress.publish' => 'duplexIngressPublish',
      'egress.peek' => 'duplexEgressPeek',
      'egress.consume' => 'duplexEgressConsume',
      _ => operation,
    };
    final payload = bytes == null ? null : base64Encode(bytes);
    _recordTransaction(
      kind,
      args: <String, dynamic>{
        'maxMessages': maxMessages,
        'count': count,
        if (payload != null) 'payloadBase64': payload,
        if (bytes != null) 'payloadSha256': pocketSha256(bytes),
      },
      result: <String, dynamic>{
        'count': count,
        if (bytes != null && operation != 'egress.consume')
          'payloadSha256': pocketSha256(bytes),
      },
      error: _errorSummary(failure),
      traceClock: traceClock,
    );
  }

  void _beginDuplexTransaction(String operation) {
    if (!_recordingEnabled && !_traceClockConfigured) return;
    _traceTransactionBegin();
  }

  Map<String, dynamic> _inlineAsset(String source) {
    if (!_recordingEnabled) return <String, dynamic>{};
    final bytes = Uint8List.fromList(utf8.encode(source));
    final digest = pocketSha256(bytes);
    _retainReplayAsset('source:${digest.substring(0, 16)}', bytes);
    return <String, dynamic>{
      'encoding': 'utf8',
      'bytes': bytes.length,
      'sha256': digest,
      'key': 'source:${digest.substring(0, 16)}',
    };
  }

  Map<String, dynamic> _bytesAsset(Uint8List bytes, {required String key}) {
    if (!_recordingEnabled) return <String, dynamic>{};
    final digest = pocketSha256(bytes);
    _retainReplayAsset('$key:${digest.substring(0, 16)}', bytes);
    return <String, dynamic>{
      'bytes': bytes.length,
      'sha256': digest,
      'key': '$key:${digest.substring(0, 16)}',
    };
  }

  Map<String, dynamic> _fileAsset(String path, {required String key}) {
    if (!_recordingEnabled) return <String, dynamic>{};
    // The path itself never enters a tape. It is only used to derive a stable
    // opaque resolver key and, when available, a content digest.
    final pathDigest = pocketSha256(utf8.encode(path));
    Uint8List? bytes;
    try {
      bytes = File(path).readAsBytesSync();
    } on Object {
      bytes = null;
      // A file descriptor without content cannot reconstruct the load on an
      // offline runner. Preserve the native load's own error/return semantics
      // but make the tape explicitly non-replayable.
      _recordingController?.markIncomplete('file replay asset unavailable');
    }
    final digest = bytes == null ? null : pocketSha256(bytes);
    if (bytes != null) _retainReplayAsset('$key:$pathDigest', bytes);
    return <String, dynamic>{
      'key': '$key:$pathDigest',
      'bytes': bytes?.length,
      'sha256': digest,
    };
  }

  void _recordContentHash(String name, String value) {
    if (!_recordingEnabled) return;
    _recordContentHashBytes(name, Uint8List.fromList(utf8.encode(value)));
  }

  void _recordContentHashBytes(String name, Uint8List bytes) {
    if (!_recordingEnabled) return;
    _recordingController!.setContentHash(name, pocketSha256(bytes));
  }

  void _recordContentHashDescriptor(
    String name,
    Map<String, dynamic> descriptor,
  ) {
    if (!_recordingEnabled) return;
    final digest = descriptor['sha256'];
    if (digest is String) _recordingController!.setContentHash(name, digest);
  }

  void _retainReplayAsset(String key, Uint8List bytes) {
    if (!_recordingEnabled) return;
    _recordingController!.retainAsset(key, bytes);
  }

  Map<String, dynamic>? _errorSummary(Object? error) {
    if (error == null) return null;
    return <String, dynamic>{
      'type': error.runtimeType.toString(),
      'message': '$error',
    };
  }

  Map<String, dynamic> _sanitizeMessage(Map<String, dynamic> message) {
    if (!_recordingEnabled) return <String, dynamic>{};
    _messageWasRedacted = false;
    try {
      final sanitized =
          _snapshotJsonObject(message, 0, redactPrivateKeys: true)
              as Map<String, dynamic>;
      if (_messageWasRedacted) {
        _recordingController!.markIncomplete(
          'send contained a redacted private key field',
        );
      }
      return sanitized;
    } on Object catch (error) {
      // Preserve the binary message encoding error while ensuring recording itself
      // cannot leak or throw from a finally block.
      _recordingController!.markIncomplete('send snapshot failed: $error');
      return <String, dynamic>{'invalid': true};
    }
  }

  Object? _snapshotJsonObject(
    Object? value,
    int depth, {
    bool redactPrivateKeys = false,
  }) {
    if (depth > 16) throw const FormatException('message nesting is too deep');
    if (value == null || value is bool || value is String || value is int)
      return value;
    if (value is Uint8List) {
      return <String, dynamic>{'__pocketBytesBase64': base64Encode(value)};
    }
    if (value is double) {
      if (!value.isFinite)
        throw const FormatException('message number is not finite');
      return value;
    }
    if (value is num) {
      if (!value.isFinite)
        throw const FormatException('message number is not finite');
      return value.toDouble();
    }
    if (value is Map) {
      final result = <String, dynamic>{};
      for (final item in value.entries) {
        if (item.key is! String)
          throw const FormatException('message key is not string');
        final key = item.key as String;
        if (redactPrivateKeys && _isPrivateKeyField(key)) {
          _messageWasRedacted = true;
          result[key] = '<redacted>';
        } else {
          result[key] = _snapshotJsonObject(
            item.value,
            depth + 1,
            redactPrivateKeys: redactPrivateKeys,
          );
        }
      }
      if (result.length == 1 &&
          (result.containsKey('__pocketBytesBase64') ||
              result.containsKey('__pocketEscapedMap'))) {
        return <String, dynamic>{'__pocketEscapedMap': result};
      }
      return result;
    }
    if (value is Iterable) {
      return value
          .map(
            (item) => _snapshotJsonObject(
              item,
              depth + 1,
              redactPrivateKeys: redactPrivateKeys,
            ),
          )
          .toList(growable: false);
    }
    throw const FormatException('unsupported message value');
  }

  bool _isPrivateKeyField(String key) {
    final normalized = key
        .toLowerCase()
        .replaceAll('_', '')
        .replaceAll('-', '');
    return normalized == 'privatekey' || normalized == 'privatekeypem';
  }

  Map<String, dynamic> _frameSummary(PocketFrame frame) {
    try {
      return _strictFrameSummary(frame);
    } on Object catch (error) {
      if (!_recordingEnabled) rethrow;
      _recordingController!.markIncomplete('frame snapshot failed: $error');
      return <String, dynamic>{};
    }
  }

  Map<String, dynamic> _strictFrameSummary(PocketFrame frame) {
    final canonical = <String, dynamic>{
      'width': frame.width,
      'height': frame.height,
      'ops': frame.ops.map(_opSummary).toList(growable: false),
      'events': frame.events
          .map(
            (event) => <String, dynamic>{
              'id': event.id,
              'method': event.method,
              'params': _snapshotJsonObject(event.params, 0),
            },
          )
          .toList(growable: false),
      'resources': frame.resources
          .map(
            (resource) => <String, dynamic>{
              'asset': resource.asset,
              'revision': resource.revision,
              'width': resource.width,
              'height': resource.height,
              'psm': resource.psm,
              'linear': resource.linear,
              'pixelsBytes': resource.pixels.length,
              'pixelsSha256': pocketSha256(resource.pixels),
              'paletteBytes': resource.palette?.length,
              'paletteSha256': resource.palette == null
                  ? null
                  : pocketSha256(resource.palette!),
            },
          )
          .toList(growable: false),
      'releasedResources': frame.releasedResources,
      'vectorResources': frame.vectorResources
          .map(
            (vec) => <String, dynamic>{
              'asset': vec.asset,
              'revision': vec.revision,
              'bytesLength': vec.bytes.length,
              'bytesSha256': pocketSha256(vec.bytes),
            },
          )
          .toList(growable: false),
      'releasedVectors': frame.releasedVectors,
      'auxiliary': frame.auxiliary == null
          ? null
          : <String, dynamic>{
              'width': frame.auxiliary!.width,
              'height': frame.auxiliary!.height,
              'ops': frame.auxiliary!.ops
                  .map(_opSummary)
                  .toList(growable: false),
            },
    };
    String digest(Object? value) =>
        pocketSha256(utf8.encode(pocketCanonicalJson(value)));
    return <String, dynamic>{
      'sha256': pocketSha256(utf8.encode(pocketCanonicalJson(canonical))),
      // Keep component digests alongside the aggregate so a replay mismatch
      // identifies the unstable lane (draw ops, events, resources, vectors, or
      // the auxiliary surface) without exposing private host state.
      'opsSha': digest(canonical['ops']),
      'eventsSha': digest(canonical['events']),
      'resourcesSha': digest(canonical['resources']),
      'vectorResourcesSha': digest(canonical['vectorResources']),
      'auxSha': digest(canonical['auxiliary']),
      'width': frame.width,
      'height': frame.height,
      'ops': frame.ops.length,
      'events': frame.events.length,
      'resources': frame.resources.length,
      'releasedResources': frame.releasedResources.length,
      'vectorResources': frame.vectorResources.length,
      'releasedVectors': frame.releasedVectors.length,
      'auxiliaryOps': frame.auxiliary?.ops.length ?? 0,
    };
  }

  Map<String, dynamic> _opSummary(PocketOp op) {
    final result = <String, dynamic>{
      'type': switch (op) {
        PocketRectOp() => 'rect',
        PocketRoundedOp() => 'rounded',
        PocketArcOp() => 'arc',
        PocketGradientOp() => 'gradient',
        PocketRoundedGradientOp() => 'roundedGradient',
        PocketTriangleOp() => 'triangle',
        PocketTextureTriangleOp() => 'textureTriangle',
        PocketMeshLayerBeginOp() => 'meshLayerBegin',
        PocketMeshMaskBeginOp() => 'meshMaskBegin',
        PocketMeshLayerRestoreOp() => 'meshLayerRestore',
        PocketTextOp() => 'text',
        PocketImageOp() => 'image',
        PocketVectorOp() => 'vector',
        PocketHostSurfaceOp() => 'hostSurface',
        PocketVideoOp() => 'video',
      },
      'x': op.x,
      'y': op.y,
      'width': op.width,
      'height': op.height,
      'clip': op.clip == null
          ? null
          : <String, dynamic>{
              'x': op.clip!.x,
              'y': op.clip!.y,
              'width': op.clip!.width,
              'height': op.clip!.height,
            },
    };
    switch (op) {
      case PocketRectOp value:
        result['color'] = value.color;
      case PocketRoundedOp value:
        result['color'] = value.color;
        result['radius'] = value.radius;
        if (value.borderWidth > 0) result['borderWidth'] = value.borderWidth;
      case PocketArcOp value:
        result['color'] = value.color;
        result['radius'] = value.radius;
        result['strokeWidth'] = value.strokeWidth;
        result['startAngle'] = value.startAngle;
        result['sweepAngle'] = value.sweepAngle;
      case PocketGradientOp value:
        result['fromColor'] = value.fromColor;
        result['toColor'] = value.toColor;
        result['direction'] = value.direction;
      case PocketRoundedGradientOp value:
        result['fromColor'] = value.fromColor;
        result['toColor'] = value.toColor;
        result['direction'] = value.direction;
        result['radius'] = value.radius;
        if (value.viaColor != null) result['viaColor'] = value.viaColor;
        if (value.viaPosition != null)
          result['viaPosition'] = value.viaPosition;
      case PocketTriangleOp value:
        result['points'] = value.points
            .map((point) => <String, dynamic>{'x': point.x, 'y': point.y})
            .toList(growable: false);
        result['colors'] = value.colors;
      case PocketTextureTriangleOp value:
        result['asset'] = value.asset;
        result['color'] = value.color;
        result['points'] = value.points
            .map((point) => <String, dynamic>{'x': point.x, 'y': point.y})
            .toList(growable: false);
        result['uvs'] = value.uvs;
      case PocketMeshLayerBeginOp value:
        result['color'] = value.blend;
        result['uvs'] = <double>[...value.multiplyRgb, ...value.screenRgb];
      case PocketMeshMaskBeginOp value:
        result['color'] = value.inverted ? 1 : 0;
      case PocketMeshLayerRestoreOp():
        break;
      case PocketTextOp value:
        result['text'] = value.text;
        result['size'] = value.size;
        result['color'] = value.color;
        result['fontSlot'] = value.fontSlot;
        result['align'] = value.align;
        if (value.tracking != 0.0) result['tracking'] = value.tracking;
        if (value.affine != null) result['affine'] = value.affine;
      case PocketImageOp value:
        result['asset'] = value.asset;
        result['uv'] = value.uv;
        result['tint'] = value.tint;
      case PocketVectorOp value:
        result['asset'] = value.asset;
        result['fit'] = value.fit;
        result['tint'] = value.tint;
      case PocketHostSurfaceOp value:
        result['id'] = value.id;
        result['kind'] = value.kind;
        result['surfaceHandle'] = value.surfaceHandle;
        result['focused'] = value.focused;
        result['parameters'] = _snapshotJsonObject(value.parameters, 0);
      case PocketVideoOp value:
        result['id'] = value.id;
        result['asset'] = value.asset;
        result['autoplay'] = value.autoplay;
        result['fit'] = value.fit;
    }
    return result;
  }

  /// Selects live (0), record (1), or replay (2) clock mode before loading.
  void _setTraceClockMode(int mode) {
    _lookupTraceClock();
    final setter = _traceClockMode;
    if (setter == null) {
      if (mode != 0) {
        throw const PocketRuntimeException(
          'native trace clock ABI is required for recording and replay',
        );
      }
      _traceClockConfigured = false;
      _traceClockReplayMode = false;
      return;
    }
    final result = setter(_handle, mode);
    if (result != 0) _throwLastError('pocket_trace_clock_mode failed');
    if (mode == 0) {
      // Once recording has stopped, return to the allocation-free disabled
      // path. In particular, do not issue mode(0) on every later transaction.
      _traceClockConfigured = false;
      _traceClockReplayMode = false;
    } else {
      _traceClockConfigured = true;
      _traceClockReplayMode = mode == 2;
    }
  }

  void _setReplayTraceEnvelope(Object? envelope) {
    _lastTraceClock = null;
    _pendingReplayTraceClock = envelope == null
        ? null
        : Map<String, dynamic>.from(envelope as Map);
  }

  void _traceTransactionBegin() {
    if (!_recordingEnabled && !_traceClockReplayMode) {
      if (_traceClockConfigured) {
        _setTraceClockMode(0);
      }
      return;
    }
    _lookupTraceClock();
    final begin = _traceClockBegin;
    if (begin == null) return;
    final envelope =
        _pendingReplayTraceClock ??
        const <String, dynamic>{'idleMs': <dynamic>[], 'scalars': <dynamic>[]};
    _pendingReplayTraceClock = null;
    final pointer = jsonEncode(envelope).toNativeUtf8(allocator: calloc);
    try {
      final result = begin(_handle, pointer);
      if (result != 0) _throwLastError('pocket_trace_clock_begin_json failed');
      _traceTransactionActive = true;
    } finally {
      calloc.free(pointer);
    }
  }

  Map<String, dynamic>? _traceTransactionEnd() {
    _lastTraceClock = null;
    if (!_traceTransactionActive) return null;
    _traceTransactionActive = false;
    _lookupTraceClock();
    final end = _traceClockEnd;
    if (end == null) return null;
    Pointer<Utf8> pointer;
    try {
      pointer = end(_handle);
    } on Object catch (error) {
      if (_recordingEnabled) {
        _recordingController!.markIncomplete(
          'native trace clock end failed: $error',
        );
        return null;
      }
      rethrow;
    }
    final json = _copyString(pointer);
    if (json == null || json.isEmpty) {
      final detail = lastError;
      final message = detail == null || detail.isEmpty
          ? 'native trace clock returned no envelope'
          : 'native trace clock end failed: $detail';
      if (_recordingEnabled) {
        _recordingController!.markIncomplete(message);
        return null;
      }
      throw PocketRuntimeException(message);
    }
    try {
      _lastTraceClock = pocketValidateTraceClockEnvelope(jsonDecode(json));
      return _lastTraceClock;
    } on Object catch (error) {
      if (_recordingEnabled) {
        _recordingController!.markIncomplete(
          'invalid native trace clock envelope: $error',
        );
        return null;
      }
      rethrow;
    }
  }

  Map<String, dynamic>? get _lastCompletedTraceClock => _lastTraceClock;

  void _lookupTraceClock() {
    if (_traceClockLookedUp) return;
    _traceClockLookedUp = true;
    try {
      _traceClockMode = _resolvePocketAbi(
        'pocket_trace_clock_mode',
        () => _library
            .lookupFunction<_TraceClockModeNative, _TraceClockModeDart>(
              'pocket_trace_clock_mode',
            ),
        (addr) => Pointer<NativeFunction<_TraceClockModeNative>>.fromAddress(
          addr,
        ).asFunction<_TraceClockModeDart>(),
      );
      _traceClockBegin = _resolvePocketAbi(
        'pocket_trace_clock_begin_json',
        () => _library
            .lookupFunction<_TraceClockBeginNative, _TraceClockBeginDart>(
              'pocket_trace_clock_begin_json',
            ),
        (addr) => Pointer<NativeFunction<_TraceClockBeginNative>>.fromAddress(
          addr,
        ).asFunction<_TraceClockBeginDart>(),
      );
      _traceClockEnd = _resolvePocketAbi(
        'pocket_trace_clock_end_json',
        () => _library
            .lookupFunction<_TraceClockEndNative, _TraceClockEndDart>(
              'pocket_trace_clock_end_json',
            ),
        (addr) => Pointer<NativeFunction<_TraceClockEndNative>>.fromAddress(
          addr,
        ).asFunction<_TraceClockEndDart>(),
      );
    } on Object {
      _traceClockMode = null;
      _traceClockBegin = null;
      _traceClockEnd = null;
    }
  }

  _StopAsyncDart? _lookupStopAsync() {
    if (_stopAsyncLookedUp) return _stopAsync;
    _stopAsyncLookedUp = true;
    try {
      _stopAsync = _resolvePocketAbi(
        'pocket_stop_async',
        () => _library.lookupFunction<_StopAsyncNative, _StopAsyncDart>(
          'pocket_stop_async',
        ),
        (addr) => Pointer<NativeFunction<_StopAsyncNative>>.fromAddress(
          addr,
        ).asFunction<_StopAsyncDart>(),
      );
    } on Object {
      _stopAsync = null;
    }
    return _stopAsync;
  }
}
