part of '../pocket_recording.dart';

final class PocketRecordingController {
  PocketRecordingController({
    this.enabled = true,
    int maxEntries = pocketRecordingDefaultMaxEntries,
    int maxBytes = pocketRecordingDefaultMaxBytes,
    this.retainReplayAssets = false,
    int maxAssetBytes = 16 * 1024 * 1024,
  }) : maxEntries = _positiveLimit(maxEntries, 'maxEntries'),
       maxBytes = _positiveLimit(maxBytes, 'maxBytes'),
       maxAssetBytes = _positiveLimit(maxAssetBytes, 'maxAssetBytes');

  final bool enabled;
  final int maxEntries;
  final int maxBytes;
  final bool retainReplayAssets;
  final int maxAssetBytes;

  PocketRecordingMetadata? _metadata;
  final List<PocketRecordingEntry> _entries = <PocketRecordingEntry>[];
  int _bytes = 0;
  String? _incompleteReason;
  bool _started = false;
  bool _finished = false;
  int _version = 1;
  int _asyncEventCount = 0;
  int _asyncEventBytes = 0;
  void Function()? _beforeFinish;
  final List<void Function()> _afterFinishListeners = <void Function()>[];
  PocketRecording? _recording;
  int _retainedAssetBytes = 0;
  final Map<String, Uint8List> _replayAssets = <String, Uint8List>{};

  bool get isStarted => _started;
  bool get isFinished => _finished;
  bool get isRecording => enabled && _started && !_finished && !isIncomplete;
  bool get isIncomplete => _incompleteReason != null;
  PocketRecording? get recording => _recording;
  int get entryCount => _entries.length;
  int get recordedBytes => _bytes;
  int get bytes => _bytes;
  int get retainedAssetBytes => _retainedAssetBytes;
  PocketReplayAssets get replayAssets => PocketReplayAssets(
    byKey: _replayAssets,
    byHash: <String, Uint8List>{
      for (final value in _replayAssets.values) pocketSha256(value): value,
    },
  );

  /// Runtime integrations call this before the first load transaction.
  void start(PocketRecordingMetadata metadata) {
    if (!enabled) return;
    if (_started || _finished) {
      throw StateError('Pocket recording controller has already started');
    }
    _metadata = metadata;
    _started = true;
  }

  /// Installs the single native boundary needed to freeze an active trace.
  /// Product-level stop policy remains with the embedding host.
  void bindBeforeFinish(void Function() boundary) {
    if (!_started || _finished) {
      throw StateError('Pocket recording controller is not active');
    }
    if (_beforeFinish != null) {
      throw StateError('Pocket recording controller already has a runtime');
    }
    _beforeFinish = boundary;
  }

  /// Detaches a native boundary before its runtime handle is destroyed.
  void clearBeforeFinish() {
    _beforeFinish = null;
  }

  /// Registers a callback invoked once after [finish] seals the recording.
  void addAfterFinishListener(void Function() listener) {
    if (!enabled || _finished) return;
    if (!_afterFinishListeners.contains(listener)) {
      _afterFinishListeners.add(listener);
    }
  }

  /// Removes a previously registered post-finish listener.
  void removeAfterFinishListener(void Function() listener) {
    _afterFinishListeners.remove(listener);
  }

  void add(PocketRecordingEntry entry) {
    if (!enabled || !_started || _finished || _incompleteReason != null) return;
    if (_entries.length >= maxEntries) {
      _incompleteReason = 'maxEntries exceeded';
      return;
    }
    final indexed = entry.withIndex(_entries.length);
    final entryBytes = utf8
        .encode(pocketCanonicalJson(indexed.toJson()))
        .length;
    if (entryBytes > maxBytes - _bytes) {
      _incompleteReason = 'maxBytes exceeded';
      return;
    }
    final traceClock = indexed.result['traceClock'];
    var workerEvents = 0;
    var offloadEvents = 0;
    var workerEventBytes = 0;
    var offloadEventBytes = 0;
    if (traceClock is Map) {
      final workerLane = traceClock['workerEvents'] as List?;
      final offloadLane = traceClock['offloadEvents'] as List?;
      workerEvents = workerLane?.length ?? 0;
      offloadEvents = offloadLane?.length ?? 0;
      workerEventBytes = _traceEventBytes(workerLane);
      offloadEventBytes = _traceEventBytes(offloadLane);
    }
    if (_asyncEventCount + workerEvents + offloadEvents >
            pocketRecordingMaxTraceLaneEvents ||
        _asyncEventBytes + workerEventBytes + offloadEventBytes >
            pocketRecordingMaxTraceLaneBytes) {
      _incompleteReason = 'Worker or offload trace lane exceeded its limit';
      return;
    }
    _entries.add(indexed);
    _bytes += entryBytes;
    _asyncEventCount += workerEvents + offloadEvents;
    _asyncEventBytes += workerEventBytes + offloadEventBytes;
    if (_entryRequiresRecordingV2(indexed)) _version = 2;
  }

  void setContentHash(String name, String sha256) {
    if (!enabled || !_started || _finished || _metadata == null) return;
    _validateSha256(sha256, 'content hash');
    final hashes = <String, String>{..._metadata!.contentHashes, name: sha256};
    _metadata = PocketRecordingMetadata(
      width: _metadata!.width,
      height: _metadata!.height,
      density: _metadata!.density,
      tickHz: _metadata!.tickHz,
      engineAbi: _metadata!.engineAbi,
      contentHashes: hashes,
      memoryLimits: _metadata!.memoryLimits,
      hostFonts: _metadata!.hostFonts,
    );
  }

  void setHostFonts(PocketHostFontMetricsSnapshot hostFonts) {
    if (!enabled || !_started || _finished || _metadata == null) return;
    _metadata = PocketRecordingMetadata(
      width: _metadata!.width,
      height: _metadata!.height,
      density: _metadata!.density,
      tickHz: _metadata!.tickHz,
      engineAbi: _metadata!.engineAbi,
      contentHashes: _metadata!.contentHashes,
      memoryLimits: _metadata!.memoryLimits,
      hostFonts: hostFonts,
    );
  }

  /// Retains an independently owned asset for replay without embedding it in
  /// JSON. The quota is separate from the trace byte quota and a breach marks
  /// the recording incomplete, so a caller cannot accidentally export a tape
  /// that it cannot replay.
  void retainAsset(String key, Uint8List bytes) {
    if (!enabled || !_started || _finished || !retainReplayAssets) return;
    if (_replayAssets.containsKey(key)) return;
    if (bytes.length > maxAssetBytes - _retainedAssetBytes) {
      _incompleteReason ??= 'maxAssetBytes exceeded';
      return;
    }
    _replayAssets[key] = Uint8List.fromList(bytes);
    _retainedAssetBytes += bytes.length;
  }

  /// Marks a trace unusable while allowing the runtime operation itself to
  /// preserve its native error/return semantics.
  void markIncomplete(String reason) {
    if (!enabled || !_started || _finished) return;
    _incompleteReason ??= reason;
  }

  /// Returns a consistent point-in-time artifact while keeping the live
  /// controller open. [stop] is the terminal form.
  PocketRecording snapshot() {
    if (_recording != null) return _recording!;
    if (!enabled || !_started || _metadata == null) {
      throw StateError(
        'Pocket recording controller was not attached to a runtime',
      );
    }
    return PocketRecording(
      metadata: _metadata!,
      entries: _entries,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      bytes: _bytes,
      incomplete: _incompleteReason != null,
      version: _version,
      incompleteReason: _incompleteReason,
    );
  }

  PocketRecording finish() {
    if (_recording != null) return _recording!;
    if (!enabled) {
      throw StateError('disabled PocketRecordingController has no recording');
    }
    if (!_started || _metadata == null) {
      throw StateError(
        'Pocket recording controller was not attached to a runtime',
      );
    }
    final beforeFinish = _beforeFinish;
    _beforeFinish = null;
    if (beforeFinish != null) {
      try {
        beforeFinish();
      } on Object catch (error) {
        _incompleteReason ??= 'recording finish boundary failed: $error';
      }
    }
    _finished = true;
    _recording = PocketRecording(
      metadata: _metadata!,
      entries: _entries,
      maxEntries: maxEntries,
      maxBytes: maxBytes,
      bytes: _bytes,
      incomplete: _incompleteReason != null,
      version: _version,
      incompleteReason: _incompleteReason,
    );
    final listeners = List<void Function()>.of(_afterFinishListeners);
    _afterFinishListeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } on Object {
        // Post-finish host hooks (such as applying deferred font refreshes)
        // must never invalidate an already-sealed recording artifact.
      }
    }
    return _recording!;
  }

  PocketRecording stop() => finish();
}

/// Assets supplied to an offline replay. File paths from a tape are never
/// opened; callers resolve opaque keys or SHA-256 descriptors to bytes.
final class PocketReplayAssets {
  PocketReplayAssets({
    this.source,
    Uint8List? bytecode,
    Uint8List? pak,
    Map<String, Uint8List> byHash = const <String, Uint8List>{},
    Map<String, Uint8List> byKey = const <String, Uint8List>{},
    this.resolver,
  }) : bytecode = bytecode == null ? null : Uint8List.fromList(bytecode),
       pak = pak == null ? null : Uint8List.fromList(pak),
       byHash = _copyBytesMap(byHash),
       byKey = _copyBytesMap(byKey);

  final String? source;
  final Uint8List? bytecode;
  final Uint8List? pak;
  final Map<String, Uint8List> byHash;
  final Map<String, Uint8List> byKey;
  final Uint8List? Function(String key, String? expectedSha256)? resolver;

  Uint8List? resolve({String? key, String? sha256}) {
    if (sha256 != null) {
      final byDigest = byHash[sha256];
      if (byDigest != null) return Uint8List.fromList(byDigest);
    }
    if (key != null) {
      final byOpaqueKey = byKey[key];
      if (byOpaqueKey != null) return Uint8List.fromList(byOpaqueKey);
      final resolved = resolver?.call(key, sha256);
      if (resolved != null) return Uint8List.fromList(resolved);
    }
    return null;
  }
}

final class PocketReplayMismatch {
  const PocketReplayMismatch({
    required this.entryIndex,
    required this.transaction,
    required this.reason,
    this.frameIndex,
    this.expected,
    this.actual,
  });

  final int entryIndex;
  final String transaction;
  final String reason;
  final int? frameIndex;
  final Object? expected;
  final Object? actual;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'entryIndex': entryIndex,
    'transaction': transaction,
    'frameIndex': frameIndex,
    'reason': reason,
    'expected': expected,
    'actual': actual,
  };

  @override
  String toString() =>
      'PocketReplayMismatch(entry=$entryIndex, $transaction: $reason)';
}

final class PocketReplayResult {
  const PocketReplayResult({
    required this.matched,
    required this.replayable,
    required this.entriesReplayed,
    required this.framesCompared,
    this.firstMismatch,
    this.rejection,
  });

  final bool matched;
  final bool replayable;
  final int entriesReplayed;
  final int framesCompared;
  final PocketReplayMismatch? firstMismatch;
  final String? rejection;
  bool get rejected => !replayable;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'matched': matched,
    'replayable': replayable,
    'entriesReplayed': entriesReplayed,
    'framesCompared': framesCompared,
    'firstMismatch': firstMismatch?.toJson(),
    'rejection': rejection,
  };
}

/// Deterministic JSON used for trace accounting and frame/resource digests.
