part of '../pocket_runtime.dart';

typedef PocketReplayRuntimeFactory =
    FfiPocketRuntime Function(PocketRecordingMetadata metadata);

/// Replays a host transaction tape against a fresh native guest. The runner
/// never opens paths from the tape and never installs hardware/plugin
/// providers; file lanes are resolved from [PocketReplayAssets].
final class PocketReplayRunner {
  const PocketReplayRunner({this.runtimeFactory});

  final PocketReplayRuntimeFactory? runtimeFactory;

  Future<PocketReplayResult> run(
    PocketRecording recording, {
    required PocketReplayAssets assets,
  }) async {
    if (!recording.replayable) {
      return PocketReplayResult(
        matched: false,
        replayable: false,
        entriesReplayed: 0,
        framesCompared: 0,
        rejection: recording.incompleteReason ?? 'recording is incomplete',
      );
    }
    if (recording.entries.isEmpty) {
      return const PocketReplayResult(
        matched: false,
        replayable: false,
        entriesReplayed: 0,
        framesCompared: 0,
        rejection: 'recording contains no transactions',
      );
    }
    final evidenceMismatch = _validateReplayEvidence(recording);
    if (evidenceMismatch != null) {
      return PocketReplayResult(
        matched: false,
        replayable: false,
        entriesReplayed: 0,
        framesCompared: 0,
        firstMismatch: evidenceMismatch,
        rejection: evidenceMismatch.reason,
      );
    }
    FfiPocketRuntime? runtime;
    PocketDuplexEndpoint? endpoint;
    var frameIndex = 0;
    var heldEgressCount = 0;
    var entriesReplayed = 0;
    try {
      final factory = runtimeFactory;
      runtime = factory == null
          ? FfiPocketRuntime.open(
              width: recording.metadata.width,
              height: recording.metadata.height,
              rasterDensity: recording.metadata.density,
              tickHz: recording.metadata.tickHz,
              memoryLimits: recording.metadata.memoryLimits,
            )
          : factory(recording.metadata);
      if (runtime.memoryLimits != recording.metadata.memoryLimits) {
        return PocketReplayResult(
          matched: false,
          replayable: true,
          entriesReplayed: 0,
          framesCompared: 0,
          firstMismatch: PocketReplayMismatch(
            entryIndex: -1,
            transaction: 'runtime.open',
            reason: 'runtime memory limits mismatch',
            expected: recording.metadata.memoryLimits.toJson(),
            actual: runtime.memoryLimits.toJson(),
          ),
        );
      }
      final recordedHostFonts = recording.metadata.hostFonts;
      if (recordedHostFonts != null) {
        runtime.installHostFontSnapshot(recordedHostFonts);
      }
      final hasTraceClock = recording.entries.any(
        (entry) => entry.result['traceClock'] != null,
      );
      if (hasTraceClock) runtime._setTraceClockMode(2);
      final expectedAbi = recording.metadata.engineAbi;
      final actualAbi = runtime.actualAbi;
      if (expectedAbi != null && actualAbi != expectedAbi) {
        return PocketReplayResult(
          matched: false,
          replayable: true,
          entriesReplayed: 0,
          framesCompared: 0,
          firstMismatch: PocketReplayMismatch(
            entryIndex: -1,
            transaction: 'runtime.open',
            reason: 'engine ABI mismatch',
            expected: expectedAbi,
            actual: actualAbi,
          ),
        );
      }
      final metadataMismatch = _validateMetadataAssets(
        recording.metadata,
        assets,
      );
      if (metadataMismatch != null) {
        return PocketReplayResult(
          matched: false,
          replayable: true,
          entriesReplayed: 0,
          framesCompared: 0,
          firstMismatch: metadataMismatch,
        );
      }
      for (final entry in recording.entries) {
        final mismatch = await _runEntry(
          runtime,
          entry,
          assets,
          endpoint: endpoint,
          heldEgressCount: heldEgressCount,
          frameIndex: frameIndex,
        );
        endpoint = mismatch.endpoint;
        heldEgressCount = mismatch.heldEgressCount;
        if (mismatch.frameCompared) frameIndex++;
        entriesReplayed++;
        if (mismatch.mismatch != null) {
          return PocketReplayResult(
            matched: false,
            replayable: true,
            entriesReplayed: entriesReplayed,
            framesCompared: frameIndex,
            firstMismatch: mismatch.mismatch,
          );
        }
      }
      if (heldEgressCount != 0) {
        return PocketReplayResult(
          matched: false,
          replayable: true,
          entriesReplayed: entriesReplayed,
          framesCompared: frameIndex,
          firstMismatch: PocketReplayMismatch(
            entryIndex: recording.entries.length - 1,
            transaction: 'duplex.egress.consume',
            reason: 'egress peek was not consumed',
          ),
        );
      }
      return PocketReplayResult(
        matched: true,
        replayable: true,
        entriesReplayed: entriesReplayed,
        framesCompared: frameIndex,
      );
    } catch (error) {
      return PocketReplayResult(
        matched: false,
        replayable: true,
        entriesReplayed: entriesReplayed,
        framesCompared: frameIndex,
        firstMismatch: PocketReplayMismatch(
          entryIndex: entriesReplayed,
          transaction: 'runner',
          frameIndex: frameIndex,
          reason: '$error',
        ),
      );
    } finally {
      endpoint?.close();
      runtime?.dispose();
    }
  }

  PocketReplayMismatch? _validateMetadataAssets(
    PocketRecordingMetadata metadata,
    PocketReplayAssets assets,
  ) {
    for (final item in metadata.contentHashes.entries) {
      Uint8List? bytes;
      if (item.key == 'source' && assets.source != null) {
        bytes = Uint8List.fromList(utf8.encode(assets.source!));
      } else if (item.key == 'bytecode') {
        bytes = assets.bytecode;
      } else if (item.key == 'pak') {
        bytes = assets.pak;
      }
      bytes ??= assets.byHash[item.value];
      // A zero-length asset has no retained bytes to resolve, but its SHA is
      // still part of the ABI and must be checked like every other asset.
      if (bytes == null && item.value == pocketSha256(Uint8List(0))) {
        bytes = Uint8List(0);
      }
      if (bytes == null) {
        return PocketReplayMismatch(
          entryIndex: -1,
          transaction: 'runtime.assets',
          reason: 'metadata content asset unavailable',
          expected: item.value,
        );
      }
      if (pocketSha256(bytes) != item.value) {
        return PocketReplayMismatch(
          entryIndex: -1,
          transaction: 'runtime.assets',
          reason: 'metadata content SHA-256 mismatch',
          expected: item.value,
          actual: pocketSha256(bytes),
        );
      }
    }
    return null;
  }

  Future<_ReplayStep> _runEntry(
    FfiPocketRuntime runtime,
    PocketRecordingEntry entry,
    PocketReplayAssets assets, {
    required PocketDuplexEndpoint? endpoint,
    required int heldEgressCount,
    required int frameIndex,
  }) async {
    final expectedError = entry.error;
    Map<String, dynamic>? actualResult;
    Object? actualError;
    PocketDuplexEndpoint? currentEndpoint = endpoint;
    var currentHeldEgress = heldEgressCount;
    var frameCompared = false;
    try {
      runtime._setReplayTraceEnvelope(entry.result['traceClock']);
      switch (entry.kind) {
        case 'eval':
          final source = _sourceBytes(entry.args['source'], assets);
          final frame = runtime.eval(utf8.decode(source));
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'load':
          final source = _sourceBytes(entry.args['source'], assets);
          final pak = _assetBytes(entry.args['pak'], assets);
          final frame = runtime.load(utf8.decode(source), pak);
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'loadBytecode':
          final bytecode = _assetBytes(entry.args['bytecode'], assets);
          final pak = _assetBytes(entry.args['pak'], assets);
          final frame = runtime.loadBytecode(
            bytecode,
            pak,
            expectedRuntimeAbi: entry.args['expectedRuntimeAbi'] as String?,
          );
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'loadFiles':
          final source = _sourceBytes(entry.args['source'], assets);
          final pak = _assetBytes(entry.args['pak'], assets);
          final frame = await runtime.load(utf8.decode(source), pak);
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'loadBytecodeFiles':
          final bytecode = _assetBytes(entry.args['bytecode'], assets);
          final pak = _assetBytes(entry.args['pak'], assets);
          final frame = runtime.loadBytecode(
            bytecode,
            pak,
            expectedRuntimeAbi: entry.args['expectedRuntimeAbi'] as String?,
          );
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'frame':
          final frame = runtime.frameAt(
            _finiteArg(entry.args['deltaMs'], 'deltaMs'),
          );
          actualResult = <String, dynamic>{
            'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'frameDelta':
          final frame = runtime.frameDeltaAt(
            _finiteArg(entry.args['deltaMs'], 'deltaMs'),
          );
          actualResult = <String, dynamic>{
            'mode': runtime._lastFrameDeltaMode,
            'unchanged': frame == null,
            if (frame != null) 'frame': runtime._frameSummary(frame),
          };
          frameCompared = true;
        case 'send':
          final message = entry.args['message'];
          if (message is! Map)
            throw const FormatException(
              'recorded send message is not an object',
            );
          final restored = _restoreRecordedMessage(message, 0);
          if (restored is! Map<String, dynamic>) {
            throw const FormatException(
              'recorded send message is not an object',
            );
          }
          runtime.send(restored);
          actualResult = <String, dynamic>{'sent': true};
        case 'resize':
          final resized = runtime.resizeViewport(
            _finiteArg(entry.args['width'], 'width'),
            _finiteArg(entry.args['height'], 'height'),
          );
          actualResult = <String, dynamic>{'resized': resized};
        case 'compositor':
          final applications = entry.args['applications'];
          if (applications is! Map ||
              applications.values.any((v) => v is! int)) {
            throw const FormatException('Invalid recorded compositor registry');
          }
          runtime.configureCompositor(Map<String, int>.from(applications));
          actualResult = <String, dynamic>{'configured': true};
        case 'offloadConfigure':
          final config = entry.args['config'];
          if (config is! Map) {
            throw const FormatException('recorded offload config is invalid');
          }
          runtime._configureOffloadForReplay(Map<String, dynamic>.from(config));
          actualResult = <String, dynamic>{'configured': true};
        case 'workerConfigure':
          final config = entry.args['config'];
          if (config is! Map) {
            throw const FormatException('recorded worker config is invalid');
          }
          final fields = Map<String, dynamic>.from(config);
          final program = _workerProgram(
            fields,
            entry.args['workerBytecode'],
            assets,
          );
          runtime._configureWorkerForReplay(
            program,
            nativeGeneration: _integerArg(
              fields['nativeGeneration'],
              'nativeGeneration',
            ),
          );
          actualResult = <String, dynamic>{'configured': true};
        case 'externalWork':
          final source = entry.args['source'];
          if (source is! String) {
            throw const FormatException(
              'recorded external work source is invalid',
            );
          }
          runtime._notifyExternalWork(source: source);
          actualResult = <String, dynamic>{'notified': true};
        case 'asyncStop':
          runtime._stopAsyncForReplay();
          actualResult = <String, dynamic>{'stopped': true};
        case 'captureStop':
          final traceClock = runtime._captureStopForReplay();
          actualResult = <String, dynamic>{
            'captured': true,
            'traceClock': traceClock,
          };
        case 'auxiliary':
          runtime.enableAuxiliary(
            _finiteArg(entry.args['width'], 'width'),
            _finiteArg(entry.args['height'], 'height'),
          );
          actualResult = <String, dynamic>{'enabled': true};
        case 'schedulerPause':
          final paused = entry.args['paused'];
          if (paused is! bool)
            throw const FormatException('recorded paused flag is invalid');
          final supported = runtime._lookupSetSchedulerPaused() != null;
          runtime.setSchedulerPaused(paused);
          actualResult = <String, dynamic>{
            'supported': supported,
            'paused': paused,
          };
        case 'duplexIngressPublish':
          currentEndpoint ??= runtime.duplexEndpoint;
          if (currentEndpoint == null)
            throw UnsupportedError('duplex endpoint unavailable');
          final count = expectedError == null
              ? _integerArg(entry.args['count'], 'count')
              : _signedIntegerArg(entry.args['count'], 'count');
          final reservation = _signedIntegerArg(
            entry.args['maxMessages'],
            'maxMessages',
          );
          if (reservation < 0) {
            throw const FormatException('negative ingress reservation');
          }
          final bytes =
              entry.args['payloadBase64'] == null && expectedError != null
              ? Uint8List(0)
              : _base64Bytes(entry.args['payloadBase64']);
          if (expectedError == null &&
              bytes.length != count * PocketDuplexEndpoint.messageByteSize) {
            throw const FormatException(
              'duplex ingress payload length mismatch',
            );
          }
          final view = reservation == 0
              ? null
              : currentEndpoint.reserveIngress(reservation);
          if ((expectedError == null && view == null) ||
              (view?.length ?? 0) < bytes.length) {
            throw StateError('duplex ingress reservation unavailable');
          }
          view?.setAll(0, bytes);
          currentEndpoint.publishIngress(count);
          actualResult = <String, dynamic>{
            'count': count,
            'payloadSha256': pocketSha256(bytes),
          };
        case 'duplexStep':
          final processed = runtime.duplexStep();
          actualResult = <String, dynamic>{'processed': processed};
        case 'duplexEgressPeek':
          currentEndpoint ??= runtime.duplexEndpoint;
          if (currentEndpoint == null)
            throw UnsupportedError('duplex endpoint unavailable');
          final maxMessages = _integerArg(
            entry.args['maxMessages'],
            'maxMessages',
          );
          final view = currentEndpoint.peekEgress(maxMessages);
          final bytes = view == null ? Uint8List(0) : Uint8List.fromList(view);
          final actualCount =
              bytes.length ~/ PocketDuplexEndpoint.messageByteSize;
          currentHeldEgress = actualCount;
          if (actualCount > 0 && (view == null || bytes.isEmpty)) {
            throw StateError('expected duplex egress payload is absent');
          }
          actualResult = <String, dynamic>{
            'count': actualCount,
            if (bytes.isNotEmpty) 'payloadSha256': pocketSha256(bytes),
          };
        case 'duplexEgressConsume':
          currentEndpoint ??= runtime.duplexEndpoint;
          if (currentEndpoint == null)
            throw UnsupportedError('duplex endpoint unavailable');
          final count = expectedError == null
              ? _integerArg(entry.args['count'], 'count')
              : _signedIntegerArg(entry.args['count'], 'count');
          currentEndpoint.consumeEgress(count);
          currentHeldEgress = 0;
          actualResult = <String, dynamic>{'count': count};
      }
    } catch (error) {
      actualError = error;
      if (entry.kind == 'duplexIngressPublish' ||
          entry.kind == 'duplexEgressConsume') {
        currentEndpoint?.close();
        currentEndpoint = null;
        currentHeldEgress = 0;
      }
    }
    final replayTrace = runtime._lastCompletedTraceClock;
    if (replayTrace != null) {
      actualResult ??= <String, dynamic>{};
      actualResult['traceClock'] = replayTrace;
    }
    final mismatch = _compareEntry(
      entry,
      expectedError,
      actualError,
      actualResult,
      frameIndex,
    );
    return _ReplayStep(
      endpoint: currentEndpoint,
      heldEgressCount: currentHeldEgress,
      frameCompared: frameCompared,
      mismatch: mismatch,
    );
  }

  PocketReplayMismatch? _compareEntry(
    PocketRecordingEntry entry,
    Map<String, dynamic>? expectedError,
    Object? actualError,
    Map<String, dynamic>? actualResult,
    int frameIndex,
  ) {
    if (expectedError != null) {
      if (actualError == null) {
        return PocketReplayMismatch(
          entryIndex: entry.index,
          transaction: entry.kind,
          frameIndex: frameIndex,
          reason: 'expected transaction error but replay succeeded',
          expected: expectedError,
        );
      }
      final expectedMessage = expectedError['message'];
      final actualMessage = '$actualError';
      if (expectedError['type'] != actualError.runtimeType.toString() ||
          expectedMessage != actualMessage) {
        return PocketReplayMismatch(
          entryIndex: entry.index,
          transaction: entry.kind,
          frameIndex: frameIndex,
          reason: 'transaction error differs',
          expected: expectedError,
          actual: <String, dynamic>{
            'type': actualError.runtimeType.toString(),
            'message': actualMessage,
          },
        );
      }
      return _traceMismatch(entry, actualResult, frameIndex);
    }
    if (actualError != null) {
      return PocketReplayMismatch(
        entryIndex: entry.index,
        transaction: entry.kind,
        frameIndex: frameIndex,
        reason: 'replay transaction threw',
        expected: entry.result,
        actual: '$actualError',
      );
    }
    final expectedFrame = entry.result['frame'];
    final actualFrame = actualResult?['frame'];
    if (_requiresFrameSummary(entry.kind, entry.result) &&
        (!_hasFrameSummary(expectedFrame) || !_hasFrameSummary(actualFrame))) {
      return PocketReplayMismatch(
        entryIndex: entry.index,
        transaction: entry.kind,
        frameIndex: frameIndex,
        reason: 'frame summary is missing or invalid',
        expected: expectedFrame,
        actual: actualFrame,
      );
    }
    if (expectedFrame is Map && actualFrame is Map) {
      if (expectedFrame['sha256'] != actualFrame['sha256']) {
        return PocketReplayMismatch(
          entryIndex: entry.index,
          transaction: entry.kind,
          frameIndex: frameIndex,
          reason: 'first frame output mismatch',
          expected: Map<String, dynamic>.from(expectedFrame),
          actual: Map<String, dynamic>.from(actualFrame),
        );
      }
    }
    final clockMismatch = _traceMismatch(entry, actualResult, frameIndex);
    if (clockMismatch != null) return clockMismatch;
    final expectedComparable = Map<String, dynamic>.from(entry.result)
      ..remove('frame')
      ..remove('traceClock');
    final actualComparable =
        Map<String, dynamic>.from(actualResult ?? const <String, dynamic>{})
          ..remove('frame')
          ..remove('traceClock');
    if (pocketCanonicalJson(expectedComparable) !=
        pocketCanonicalJson(actualComparable)) {
      return PocketReplayMismatch(
        entryIndex: entry.index,
        transaction: entry.kind,
        frameIndex: frameIndex,
        reason: 'transaction result differs',
        expected: expectedComparable,
        actual: actualComparable,
      );
    }
    return null;
  }

  /// A recording remains parseable when an old v1 archive omits diagnostic
  /// evidence, but it must not be reported as a deterministic match. The
  /// native replay runner is the only place that can make that distinction
  /// without adding another schema/state machine to the archive model.
  PocketReplayMismatch? _validateReplayEvidence(PocketRecording recording) {
    final activeWorkerTurns = <String, int>{};
    for (final entry in recording.entries) {
      if (entry.result['traceClock'] is! Map) {
        return PocketReplayMismatch(
          entryIndex: entry.index,
          transaction: entry.kind,
          reason: 'recording clock envelope is missing; replay is unverified',
          expected: 'traceClock',
        );
      }
      final traceClock = entry.result['traceClock'] as Map;
      final workerEvents = traceClock['workerEvents'];
      if (workerEvents is List) {
        for (final rawEvent in workerEvents) {
          if (rawEvent is! Map) continue;
          final kind = rawEvent['kind']?.toString() ?? '';
          final session = rawEvent['session']?.toString() ?? '';
          if (kind == 'turn.begin') {
            if (activeWorkerTurns.containsKey(session)) {
              return PocketReplayMismatch(
                entryIndex: entry.index,
                transaction: entry.kind,
                reason:
                    'worker turn.begin occurred while a turn was already active; replay is unverified',
              );
            }
            activeWorkerTurns[session] = entry.index;
          } else if (kind == 'turn.end' || kind == 'worker.exit') {
            if (kind == 'turn.end' && !activeWorkerTurns.containsKey(session)) {
              return PocketReplayMismatch(
                entryIndex: entry.index,
                transaction: entry.kind,
                reason:
                    'worker turn.end occurred without matching turn.begin; replay is unverified',
              );
            }
            activeWorkerTurns.remove(session);
          }
        }
      }
      if (entry.error != null) continue;
      if (entry.kind == 'frameDelta') {
        final unchanged = entry.result['unchanged'];
        if (unchanged is! bool) {
          return PocketReplayMismatch(
            entryIndex: entry.index,
            transaction: entry.kind,
            reason: 'frame delta outcome is missing; replay is unverified',
            expected: 'result.unchanged',
          );
        }
        if (!unchanged && !_hasFrameSummary(entry.result['frame'])) {
          return PocketReplayMismatch(
            entryIndex: entry.index,
            transaction: entry.kind,
            reason: 'recording frame summary is missing; replay is unverified',
            expected: 'result.frame.sha256',
          );
        }
      } else if (_requiresFrameSummary(entry.kind, entry.result) &&
          !_hasFrameSummary(entry.result['frame'])) {
        return PocketReplayMismatch(
          entryIndex: entry.index,
          transaction: entry.kind,
          reason: 'recording frame summary is missing; replay is unverified',
          expected: 'result.frame.sha256',
        );
      }
    }
    if (activeWorkerTurns.isNotEmpty) {
      final unclosedIndex = activeWorkerTurns.values.first;
      final unclosedEntry = recording.entries.firstWhere(
        (e) => e.index == unclosedIndex,
        orElse: () => recording.entries.last,
      );
      return PocketReplayMismatch(
        entryIndex: unclosedIndex,
        transaction: unclosedEntry.kind,
        reason:
            'worker turn was not closed before recording ended; replay is unverified',
        expected: const <String, Object?>{'workerTurnClosed': true},
        actual: <String, Object?>{
          'activeSessions': activeWorkerTurns.keys.toList(growable: false),
        },
      );
    }
    return null;
  }

  bool _requiresFrameSummary(String kind, Map<String, dynamic> result) {
    if (const <String>{
      'eval',
      'load',
      'loadBytecode',
      'loadFiles',
      'loadBytecodeFiles',
      'frame',
    }.contains(kind)) {
      return true;
    }
    if (kind != 'frameDelta') return false;
    final unchanged = result['unchanged'];
    return unchanged is bool && !unchanged;
  }

  bool _hasFrameSummary(Object? value) {
    if (value is! Map) return false;
    final digest = value['sha256'];
    return digest is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(digest);
  }

  PocketReplayMismatch? _traceMismatch(
    PocketRecordingEntry entry,
    Map<String, dynamic>? actualResult,
    int frameIndex,
  ) {
    final expected = entry.result['traceClock'];
    final actual = actualResult?['traceClock'];
    if (expected == null || _traceEnvelopeMatches(expected, actual))
      return null;
    return PocketReplayMismatch(
      entryIndex: entry.index,
      transaction: entry.kind,
      frameIndex: frameIndex,
      reason: 'transaction clock envelope mismatch',
      expected: expected,
      actual: actual,
    );
  }

  bool _traceEnvelopeMatches(Object? expected, Object? actual) {
    if (expected is! Map || actual is! Map) return false;
    return pocketCanonicalJson(expected) == pocketCanonicalJson(actual);
  }

  double _finiteArg(Object? value, String field) {
    if (value is! num || !value.isFinite)
      throw FormatException('$field is not finite');
    return value.toDouble();
  }

  int _integerArg(Object? value, String field) {
    if (value is! int || value < 1) throw FormatException('$field is invalid');
    return value;
  }

  int _signedIntegerArg(Object? value, String field) {
    if (value is! int) throw FormatException('$field is invalid');
    return value;
  }

  Uint8List _sourceBytes(Object? descriptor, PocketReplayAssets assets) {
    final map = _assetDescriptor(descriptor);
    final digest = map['sha256'] as String?;
    final direct = assets.source == null
        ? null
        : Uint8List.fromList(utf8.encode(assets.source!));
    return _verifyAsset(
      map,
      direct ?? assets.resolve(key: map['key'] as String?, sha256: digest),
    );
  }

  PocketWorkerProgram _workerProgram(
    Map<String, dynamic> config,
    Object? bytecodeDescriptor,
    PocketReplayAssets assets,
  ) {
    final declaration = config['declaration'];
    final policy = config['policy'];
    final limits = config['limits'];
    if (declaration is! Map || policy is! Map || limits is! Map) {
      throw const FormatException('recorded worker config is incomplete');
    }
    final policyFields = Map<String, dynamic>.from(policy);
    final limitFields = Map<String, dynamic>.from(limits);
    final capabilities = policyFields['requiredCapabilities'];
    final origins = policyFields['allowedHttpOrigins'];
    if (capabilities is! List ||
        capabilities.any((value) => value is! String) ||
        origins is! List ||
        origins.any((value) => value is! String)) {
      throw const FormatException('recorded worker grants are invalid');
    }
    return PocketWorkerProgram(
      bytecode: _assetBytes(bytecodeDescriptor, assets),
      declaration: Map<String, Object?>.from(declaration),
      expectedRuntimeAbi: config['expectedRuntimeAbi'] as String,
      bindingGeneration: _integerArg(
        config['bindingGeneration'],
        'bindingGeneration',
      ),
      tickHz: _integerArg(config['tickHz'], 'tickHz'),
      requiredCapabilities: capabilities.cast<String>(),
      allowedHttpOrigins: origins.cast<String>(),
      protocolVersion: _integerArg(
        config['protocolVersion'],
        'protocolVersion',
      ),
      limits: PocketWorkerLimits(
        heapBytes: _integerArg(limitFields['heapBytes'], 'heapBytes'),
        stackBytes: _integerArg(limitFields['stackBytes'], 'stackBytes'),
        turnBudgetMicros: _integerArg(
          limitFields['turnBudgetMicros'],
          'turnBudgetMicros',
        ),
        windowMicros: _integerArg(limitFields['windowMicros'], 'windowMicros'),
        quotaMicros: _integerArg(limitFields['quotaMicros'], 'quotaMicros'),
      ),
    );
  }

  Uint8List _assetBytes(Object? descriptor, PocketReplayAssets assets) {
    final map = _assetDescriptor(descriptor);
    final key = map['key'] as String?;
    final digest = map['sha256'] as String?;
    Uint8List? direct;
    if (key?.startsWith('bytecode:') == true) direct = assets.bytecode;
    if (key?.startsWith('pak:') == true) direct = assets.pak;
    return _verifyAsset(
      map,
      direct ?? assets.resolve(key: key, sha256: digest),
    );
  }

  Map<String, dynamic> _assetDescriptor(Object? value) {
    if (value is! Map)
      throw const FormatException('asset descriptor is not an object');
    final map = Map<String, dynamic>.from(value);
    for (final key in map.keys) {
      if (key != 'key' &&
          key != 'bytes' &&
          key != 'sha256' &&
          key != 'encoding') {
        throw FormatException('asset descriptor has unknown field: $key');
      }
    }
    if (map['key'] != null &&
        (map['key'] is! String || (map['key'] as String).length > 4096)) {
      throw const FormatException('asset key is invalid');
    }
    if (map['bytes'] != null &&
        (map['bytes'] is! int ||
            (map['bytes'] as int) < 0 ||
            (map['bytes'] as int) > 64 * 1024 * 1024)) {
      throw const FormatException('asset byte length is invalid');
    }
    final sha = map['sha256'];
    if (sha != null && sha is! String)
      throw const FormatException('asset digest is invalid');
    if (sha is String &&
        (sha.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha))) {
      throw const FormatException('asset digest is invalid');
    }
    return map;
  }

  Object? _restoreRecordedMessage(Object? value, int depth) {
    if (depth > 16) throw const FormatException('message nesting is too deep');
    if (value == null || value is bool || value is String || value is num) {
      return value;
    }
    if (value is Uint8List) return value;
    if (value is Map) {
      if (value.length == 1) {
        final rawBytes = value['__pocketBytesBase64'];
        if (rawBytes is String) {
          return _base64Bytes(rawBytes);
        }
        final escaped = value['__pocketEscapedMap'];
        if (escaped is Map) {
          final restoredEscaped = <String, dynamic>{};
          for (final entry in escaped.entries) {
            if (entry.key is! String) {
              throw const FormatException('message key is not string');
            }
            restoredEscaped[entry.key as String] = _restoreRecordedMessage(
              entry.value,
              depth + 1,
            );
          }
          return restoredEscaped;
        }
      }
      final result = <String, dynamic>{};
      for (final entry in value.entries) {
        if (entry.key is! String) {
          throw const FormatException('message key is not string');
        }
        result[entry.key as String] = _restoreRecordedMessage(
          entry.value,
          depth + 1,
        );
      }
      return result;
    }
    if (value is Iterable) {
      return value
          .map((item) => _restoreRecordedMessage(item, depth + 1))
          .toList(growable: false);
    }
    throw const FormatException('unsupported recorded message value');
  }

  Uint8List _base64Bytes(Object? value) {
    if (value is! String || value.length > 4 * 1024 * 1024) {
      throw const FormatException('duplex payload is invalid');
    }
    try {
      return Uint8List.fromList(base64Decode(value));
    } on Object {
      throw const FormatException('duplex payload is not valid base64');
    }
  }

  Uint8List _verifyAsset(Map<String, dynamic> descriptor, Uint8List? bytes) {
    if (bytes == null && descriptor['bytes'] == 0) bytes = Uint8List(0);
    if (bytes == null)
      throw const FormatException('replay asset is unavailable');
    final expectedLength = descriptor['bytes'];
    if (expectedLength is int && expectedLength != bytes.length) {
      throw const FormatException('replay asset length mismatch');
    }
    final expectedSha = descriptor['sha256'];
    if (expectedSha is String && pocketSha256(bytes) != expectedSha) {
      throw const FormatException('replay asset SHA-256 mismatch');
    }
    return bytes;
  }
}

final class _ReplayStep {
  const _ReplayStep({
    required this.endpoint,
    required this.heldEgressCount,
    required this.frameCompared,
    required this.mismatch,
  });

  final PocketDuplexEndpoint? endpoint;
  final int heldEgressCount;
  final bool frameCompared;
  final PocketReplayMismatch? mismatch;
}

extension PocketRecordingReplay on PocketRecording {
  Future<PocketReplayResult> replay({
    required PocketReplayAssets assets,
    PocketReplayRuntimeFactory? runtimeFactory,
  }) => PocketReplayRunner(
    runtimeFactory: runtimeFactory,
  ).run(this, assets: assets);
}

/// Convenience entry point for hosts that keep recordings in a separate
/// diagnostics store (and for isolates, where an extension method is less
/// discoverable).
Future<PocketReplayResult> replayPocketRecording(
  PocketRecording recording, {
  required PocketReplayAssets assets,
  PocketReplayRuntimeFactory? runtimeFactory,
}) => PocketReplayRunner(
  runtimeFactory: runtimeFactory,
).run(recording, assets: assets);

