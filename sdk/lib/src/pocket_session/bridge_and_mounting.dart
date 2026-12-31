part of '../pocket_session.dart';

extension _PocketSessionBridgeAndMount on PocketSession {
  Future<void> _configureBridgeUnlocked(PocketAdmittedPackage? package) async {
    final oldPlugins = _plugins;
    final oldHost = _host;
    _plugins = null;
    _negotiatedCapabilities = null;
    _host = null;
    await oldPlugins?.dispose();
    oldHost?.dispose();
    if (_disposed) return;
    final manifest =
        package?.guestManifest ?? _embeddedManifest;
    final descriptor = package == null
        ? _metadata['worker']
        : package.worker;
    if (config.disallowWorker &&
        (package?.worker != null ||
            _metadata['worker'] != null ||
            manifest.declaredCapabilities.contains('runtime.worker') ||
            manifest.declaredCapabilities.contains('net.http'))) {
      throw const PocketCapabilityException(
        'third_party_worker_disabled',
        'Third-party apps cannot declare worker or network capabilities',
      );
    }
    final providers = <PocketPlugin>[
      for (final factory in config.pluginFactories) factory(controller),
    ];
    final registeredIds = <String>{
      for (final provider in providers) provider.descriptor.id,
    };
    final registeredCapabilities = <String>{
      for (final provider in providers) ...provider.descriptor.capabilities.keys,
    };
    for (final factory in config.defaultPluginFactories) {
      final candidate = factory(controller);
      final pluginDescriptor = candidate.descriptor;
      final capNames = pluginDescriptor.capabilities.keys;
      final conflicts =
          registeredIds.contains(pluginDescriptor.id) ||
          capNames.any(registeredCapabilities.contains);
      final permittedByCeiling =
          capNames.isEmpty || capNames.any(_permitsSessionCapability);
      if (conflicts || !permittedByCeiling) {
        await candidate.dispose();
        if (_disposed) {
          for (final provider in providers) {
            await provider.dispose();
          }
          return;
        }
        continue;
      }
      providers.add(candidate);
      registeredIds.add(pluginDescriptor.id);
      registeredCapabilities.addAll(capNames);
    }
    final registry = PocketHostRegistry();
    final includesAppPrivateImages = providers.any(
      (provider) =>
          provider.descriptor.capabilities.containsKey(
            'platform.images.read',
          ) ||
          provider.descriptor.capabilities.containsKey(
            'platform.screenRecorder.frame',
          ),
    );
    final rawAllowedCapabilities = <String>{
      ...capabilities,
      for (final provider in providers)
        ...provider.descriptor.capabilities.keys,
    };
    final effectiveAllowedCapabilities = rawAllowedCapabilities
        .where(_permitsSessionCapability)
        .toSet();
    final host = PocketHost(
      registry: registry,
      streams: PocketStreamBridge(send: _send),
      allowedCapabilities: effectiveAllowedCapabilities,
      send: _send,
      builtInCapabilities: _builtInCapabilities
          .where(_permitsSessionCapability)
          .toSet(),
      sendRaw: controller.sendRaw,
    );
    final plugins = PocketPluginManager(
      host: host,
      appId: appId,
      sessionId: 'guest-$generation',
      // Only a host-compiled image provider needs room for one bounded
      // 256×256 RGBA IMG entry plus its response metadata. Every other session
      // keeps the standard 256 KiB plugin response ceiling.
      budget: includesAppPrivateImages
          ? const PocketPluginBudget(maxResponseBytes: 512 * 1024)
          : const PocketPluginBudget(),
      // Host policy permits these compiled capabilities. Each platform still
      // asks for OS authorization at the user's explicit action; activation
      // asks none.
      allowedPermissions: config.allowedPermissions,
    );
    _host = host;
    _plugins = plugins;
    registry.registerRequest('runtime.info', (_) => runtimeInfo());
    registry.registerRequest('runtime.performance', (params) async {
      await performance.initialize();
      if (params.containsKey('context')) {
        final context = params['context'];
        if (context != null && context is! String) {
          throw const FormatException('Performance context must be a string');
        }
        performance.setContext(context as String?);
      }
      return performance.snapshot();
    });
    registry.registerRequest('plugins.list', (_) => plugins.manifest());
    registry.registerRequest('updates.status', (_) => status());
    _registerAssetGroupCapabilities(registry);
    if (pocketRemoteCodeEnabled) {
      registry.registerRequest('updates.check', (params) => _check(params));
      registry.registerRequest('updates.apply', (params) => _apply(params));
      registry.registerRequest('updates.rollback', (_) => _rollback());
    }
    for (final provider in providers) {
      plugins.register(provider);
    }
    _memoryLimits = config.memoryLimits.admit(manifest.memoryLimits);
    final optionalCapabilities = package?.hasAssetGroups == true
        ? <String>{
            ...manifest.optionalCapabilities,
            ..._pocketSessionAssetGroupCapabilities,
          }
        : manifest.optionalCapabilities;
    final negotiated = plugins.negotiate(
      required: manifest.requiredCapabilities,
      optional: optionalCapabilities,
      requestedPermissions: manifest.declaredPermissions,
    );
    _negotiatedCapabilities = negotiated;
    final granted = await plugins.activate(negotiated);
    // Disposal can race the asynchronous provider activation. The close path
    // owns the manager captured above; do not continue worker admission or
    // publish any bridge configuration after that lifecycle boundary.
    if (_disposed) return;
    if (!granted.satisfied) {
      throw StateError(
        'Missing capabilities: ${granted.missingRequired.join(', ')}',
      );
    }
    workerProgram = null;
    if (descriptor != null) {
      final worker = Map<String, dynamic>.from(descriptor as Map);
      final bytecodeDescriptor = Map<String, dynamic>.from(
        worker['bytecode'] as Map,
      );
      final relative = bytecodeDescriptor['path'] as String;
      if (relative.startsWith('/') ||
          relative.contains('\\') ||
          relative.split('/').any((p) => p.isEmpty || p == '.' || p == '..')) {
        throw const FormatException('Invalid worker asset path');
      }
      final Uint8List bytes;
      if (package != null) {
        final file = package.source.pathForAsset(relative);
        if (file == null)
          throw const FormatException(
            'Signed package is missing worker bytecode',
          );
        bytes = await File(file).readAsBytes();
      } else {
        final separator = config.metadataAsset.lastIndexOf('/');
        final base = separator < 0
            ? ''
            : config.metadataAsset.substring(0, separator + 1);
        bytes = (await rootBundle.load('$base$relative')).buffer.asUint8List();
      }
      workerProgram = PocketWorkerArtifact.verify(
        appMetadataJson: jsonEncode({'worker': worker}),
        bytecode: bytes,
        actualRuntimeAbi: _metadata['runtimeAbi'] as String,
        expectedBindingGeneration: (_metadata['bindingGeneration'] as num)
            .toInt(),
        expectedTickHz: (worker['tickHz'] as num?)?.toInt() ?? tickHz,
        admittedCapabilities: granted.granted,
        allowedHttpOrigins: config.workerHttpOrigins,
        limits: PocketWorkerLimits(
          // Workers are independent realms, not an escape from the app's
          // approved per-realm heap cap. Keep their smaller default budget,
          // while granting 50ms turn budget & 35ms/50ms window quota for
          // multi-rollout tactical search & 16k-pair resonance indexing.
          heapBytes: memoryLimits.heapLimitBytes == null
              ? 16 * 1024 * 1024
              : memoryLimits.heapLimitBytes!.clamp(64 * 1024, 16 * 1024 * 1024),
          turnBudgetMicros: 50000,
          windowMicros: 50000,
          quotaMicros: 35000,
        ),
      ).program;
    } else if (manifest.requiredCapabilities.contains('runtime.worker')) {
      throw const FormatException(
        'Guest requires runtime.worker but has no worker descriptor',
      );
    }
    if (!_foregroundRequested) await plugins.deactivate(foregroundOnly: true);
  }


  Future<Map<String, dynamic>> _checkWithCancellation(
    Map<String, dynamic> params, {
    PocketCancellationToken? cancellation,
  }) async {
    final updates = _requireUpdates();
    if (_busy || _packageAdmissionInFlight || _download != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }
    _busy = true;
    _candidate = null;
    lastError = null;
    final token = _download = cancellation ?? PocketCancellationToken();
    try {
      _candidate = await updates.prepareFromParams(
        cancellation: token,
        mountedPackage: active,
        rawMode: params['mode'],
        rawScope: params['scope'],
        rawResource: params['resource'],
        onProgress: (progress) {
          _recordTransferProgress(progress, sendToGuest: true);
        },
      );
      stage = 'verified';
      return await status();
    } on PocketCapabilityException catch (error) {
      stage = 'error';
      lastError = '$error';
      rethrow;
    } on PocketPackageException catch (error) {
      stage = 'error';
      lastError = '$error';
      throw PocketCapabilityException(error.code, error.message);
    } catch (error) {
      stage = 'error';
      lastError = '$error';
      rethrow;
    } finally {
      _busy = false;
      _download = null;
      _clearTransferProgress();
    }
  }

  Future<Map<String, dynamic>> _apply([
    Map<String, dynamic> params = const <String, dynamic>{},
  ]) async {
    _requireUpdates();
    if (_busy || _packageAdmissionInFlight || _download != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }
    final next = _candidate;
    if (next == null) {
      throw const PocketCapabilityException(
        'update_not_checked',
        'Check and verify an update first',
      );
    }
    final hasExpectedVersion = params.containsKey('expectedVersion');
    final hasExpectedBuild = params.containsKey('expectedBuild');
    if (hasExpectedVersion != hasExpectedBuild) {
      throw const PocketCapabilityException(
        'invalid_params',
        'expectedVersion and expectedBuild must be provided together',
      );
    }
    if (hasExpectedVersion) {
      final expectedVersion = params['expectedVersion'];
      final expectedBuild = params['expectedBuild'];
      final validBuild =
          expectedBuild is num &&
          expectedBuild.isFinite &&
          expectedBuild >= 0 &&
          expectedBuild == expectedBuild.truncateToDouble();
      if (expectedVersion is! String ||
          expectedVersion.isEmpty ||
          !validBuild) {
        throw const PocketCapabilityException(
          'invalid_params',
          'expectedVersion must be a non-empty string and expectedBuild a non-negative integer',
        );
      }
      final expectedBuildInt = expectedBuild.toInt();
      if (next.version != expectedVersion || next.build != expectedBuildInt) {
        throw const PocketCapabilityException(
          'stale_update',
          'The prepared update changed before apply',
        );
      }
    }
    _busy = true;
    if (!next.needsActivation) {
      _packageAdmissionInFlight = true;
      // A check against the active package is a valid no-op. Re-admit the
      // cached package at the final trust boundary, but do not remount the
      // already healthy guest or emit updates.changed (which would cause an
      // automatic refresh client to check/apply the same package again).
      try {
        await _withAdmittedPackage(next, () {});
        if (!_disposed) {
          _candidate = null;
          stage = 'ready';
          _notifySessionChanged();
        }
        return {'scheduled': false, 'version': next.version};
      } on PocketPackageException catch (error) {
        stage = 'error';
        lastError = '$error';
        throw PocketCapabilityException(error.code, error.message);
      } catch (error) {
        stage = 'error';
        lastError = '$error';
        rethrow;
      } finally {
        _packageAdmissionInFlight = false;
        _busy = false;
      }
    }
    // Allow the old guest to consume its response before disposing its runtime.
    _mountTimer = Timer(const Duration(milliseconds: 150), () => _mount(next));
    return {'scheduled': true, 'version': next.version};
  }

  Future<Map<String, dynamic>> _rollback() async {
    final updates = _requireUpdates();
    if (_busy || _packageAdmissionInFlight || _download != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }
    _busy = true;
    _packageAdmissionInFlight = true;
    try {
      final versions = await updates.listAdmittedVersions();
      final previous = versions.where(
        (version) =>
            version.isPrevious &&
            version.versionId != active?.versionId,
      );
      PocketAdmittedPackage? next;
      if (previous.isNotEmpty) {
        next = previous.first.toPrepared(
          needsActivation: true,
          isRollback: true,
        );
      }
      if (_downloadOnOpen && next == null) {
        throw const PocketCapabilityException(
          'rollback-missing',
          'No verified package is available for rollback',
        );
      }
      // The immutable embedded bundle is always a rollback target. Remove cache
      // pointers only after the embedded guest has started successfully.
      final embeddedFallback = _downloadOnOpen || next != null ? null : active;
      _mountTimer = Timer(
        const Duration(milliseconds: 150),
        () => _mount(
          next,
          resetCache: next == null,
          embeddedRollbackFallback: embeddedFallback,
        ),
      );
      _packageAdmissionInFlight = false;
      return {'scheduled': true, 'version': next?.version ?? 'embedded'};
    } catch (_) {
      _packageAdmissionInFlight = false;
      _busy = false;
      rethrow;
    }
  }


  Future<T> _withAdmittedPackage<T>(
    PocketAdmittedPackage? package,
    FutureOr<T> Function() publish,
  ) {
    if (package == null) return Future<T>.sync(publish);
    if (package.build < _embeddedBuild) {
      return Future<T>.error(
        PocketPackageException(
          'Cached package build ${package.build} is below bootstrap build '
          '$_embeddedBuild',
          code: 'cache-build-floor',
        ),
      );
    }
    final updates = _updates;
    if (updates == null) {
      return Future<T>.error(
        StateError('No update verifier for cached package'),
      );
    }
    return updates.withVerifiedAdmitted(package, publish);
  }

  Future<void> _prepareBeforeGenerationMount(
    PocketAdmittedPackage? package,
    int targetGeneration,
  ) async {
    final hook = beforeGenerationMount;
    if (hook == null) return;
    final payloadHash = package == null
        ? null
        : sha256.convert(package.manifestPayloadBytes).toString();
    await hook(payloadHash, targetGeneration);
  }

  void _logCandidateFailure(
    String event,
    PocketAdmittedPackage? candidate,
    Object error, {
    required int targetGeneration,
    StackTrace? stackTrace,
  }) {
    final version = candidate?.version ?? _embeddedVersion;
    final build = candidate?.build ?? _embeddedBuild;
    final payloadSha256 = candidate == null
        ? 'none'
        : sha256.convert(candidate.manifestPayloadBytes).toString();
    final errorMessage = error
        .toString()
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .trim();
    final boundedError = errorMessage.length <= 512
        ? errorMessage
        : '${errorMessage.substring(0, 512)}…';
    debugPrint(
      '[Pocket][$appId] event=$event candidate=$version build=$build '
      'payloadSha256=$payloadSha256 generation=$targetGeneration '
      'stage=$stage error=$boundedError',
    );
    final diagnostics = config.diagnostics;
    if (diagnostics != null) {
      unawaited(
        diagnostics.recordSessionCrash(
          appId: appId,
          generation: targetGeneration,
          stage: stage,
          event: event,
          error: error,
          stackTrace: stackTrace,
          revision: build,
          version: version,
          payloadSha256: payloadSha256,
        ),
      );
    }
  }

  Future<void> _mount(
    PocketAdmittedPackage? next, {
    bool resetCache = false,
    PocketAdmittedPackage? embeddedRollbackFallback,
    bool restorePreviousOnFailure = true,
  }) {
    final existing = _mountOperation;
    final operation = existing == null
        ? _mountUnlocked(
            next,
            resetCache: resetCache,
            embeddedRollbackFallback: embeddedRollbackFallback,
            restorePreviousOnFailure: restorePreviousOnFailure,
          )
        : existing.then<void>(
            (_) => _mountUnlocked(
              next,
              resetCache: resetCache,
              embeddedRollbackFallback: embeddedRollbackFallback,
              restorePreviousOnFailure: restorePreviousOnFailure,
            ),
            onError: (Object _, StackTrace __) => _mountUnlocked(
              next,
              resetCache: resetCache,
              embeddedRollbackFallback: embeddedRollbackFallback,
              restorePreviousOnFailure: restorePreviousOnFailure,
            ),
          );
    late final Future<void> tracked;
    tracked = operation.then<void>(
      (_) {
        if (identical(_mountOperation, tracked)) _mountOperation = null;
      },
      onError: (Object _, StackTrace __) {
        if (identical(_mountOperation, tracked)) _mountOperation = null;
      },
    );
    _mountOperation = tracked;
    return operation;
  }

  Future<void> _mountUnlocked(
    PocketAdmittedPackage? next, {
    bool resetCache = false,
    PocketAdmittedPackage? embeddedRollbackFallback,
    bool restorePreviousOnFailure = true,
  }) async {
    if (_disposed) return;
    if (_downloadOnOpen && next == null) {
      _failWithoutEmbedded(
        StateError('downloadOnOpen runtime has no verified package to mount'),
      );
      return;
    }
    _healthTimer?.cancel();
    _startupTimer?.cancel();
    _cancelAllAssetGroupTasks();
    final previous = active;
    final targetGeneration = generation + 1;
    var generationAdvanced = false;
    try {
      await _withAdmittedPackage(next, () {});
      // Select and verify the next root catalog before advancing the session
      // generation. The old native runtime remains untouched until the
      // generation-bound facts are ready for the new PocketView instance.
      await _prepareBeforeGenerationMount(next, targetGeneration);
      // Invalidate old callbacks before awaiting plugin teardown or
      // registration.
      generation = targetGeneration;
      generationAdvanced = true;
      _firstFrameReady = false;
      await _configureBridge(next);
      await _withAdmittedPackage(next, () {
        if (_disposed) return;
        active = next;
        _resetCacheOnHealth = resetCache;
        _embeddedRollbackFallback = embeddedRollbackFallback;
        _candidate = null;
        stage = 'loading';
        config.diagnostics?.recordSessionLog(
          appId: appId,
          generation: generation,
          tag: 'session.mount',
          message:
              'Mounted generation $generation (${next?.version ?? _embeddedVersion})',
          revision: next?.build ?? _embeddedBuild,
        );
        _notifySessionChanged();
        _watchStartup();
      });
    } catch (error, stackTrace) {
      _logCandidateFailure(
        'mount-failure',
        next,
        error,
        targetGeneration: targetGeneration,
        stackTrace: stackTrace,
      );
      lastError = '$error';
      if (!restorePreviousOnFailure || (_downloadOnOpen && previous == null)) {
        _failWithoutEmbedded(error);
        return;
      }
      try {
        await _withAdmittedPackage(previous, () {});
        await _configureBridge(previous);
        if (generationAdvanced) {
          await _prepareBeforeGenerationMount(previous, generation);
        }
        await _withAdmittedPackage(previous, () {
          if (_disposed) return;
          active = previous;
          stage = 'loading';
          _notifySessionChanged();
          _watchStartup();
        });
      } catch (restoreError) {
        active = null;
        ready = false;
        _firstFrameReady = false;
        _candidate = null;
        _resetCacheOnHealth = false;
        _embeddedRollbackFallback = null;
        failure = restoreError;
        lastError = '$restoreError';
        _busy = false;
        stage = 'error';
        if (!_disposed) _notifySessionChanged();
      }
    }
  }

  // These references are isolate-local and do not extend session lifetimes.
  static final _startupReaders = <WeakReference<PocketSession>>[];
  static final _startupSessionIds = Expando<int>();
  static int _nextStartupSessionId = 0;

  void _recordStartupEvent(
    String phase,
    PocketAdmittedPackage? package, {
    String? outcome,
  }) {
    final diagnostics = config.diagnostics;
    if (diagnostics == null) return;
    try {
      diagnostics.recordSessionLog(
        appId: appId,
        generation: generation,
        tag: 'session.startupWatchdog',
        message: phase,
        revision: package?.build ?? _embeddedBuild,
        data: {
          'session': _startupSessionIds[this] ??= ++_nextStartupSessionId,
          'versionRef': package?.versionId,
          'timeoutMs': 15000,
          if (outcome != null) 'outcome': outcome,
        },
      );
    } catch (_) {
      // A diagnostic sink must not interrupt the watchdog or package recovery.
    }
  }

  bool _hasOtherPackageReader(PocketAdmittedPackage package) {
    for (final ref in _startupReaders) {
      final other = ref.target;
      final mounted = other?.active;
      if (other != null &&
          !identical(other, this) &&
          !other._disposed &&
          other.ready &&
          other.failure == null &&
          other.appId == appId &&
          mounted != null &&
          mounted.versionId == package.versionId &&
          mounted.source.entryPath == package.source.entryPath) {
        return true;
      }
    }
    return false;
  }

  void _watchStartup() {
    _startupTimer?.cancel();
    final package = active;
    if (package != null && !_disposed) {
      _startupReaders.removeWhere((ref) {
        final owner = ref.target;
        return owner == null || owner._disposed || identical(owner, this);
      });
      _startupReaders.add(WeakReference<PocketSession>(this));
    }
    if (_disposed ||
        !_foreground ||
        !_foregroundRequested ||
        !ready ||
        _firstFrameReady ||
        failure != null) {
      return;
    }

    final expectedGeneration = generation;
    late final Timer timer;
    bool stillWaiting() =>
        identical(_startupTimer, timer) &&
        !_disposed &&
        _foreground &&
        _foregroundRequested &&
        ready &&
        !_firstFrameReady &&
        !_recovering &&
        failure == null &&
        generation == expectedGeneration &&
        identical(active, package);

    timer = Timer(const Duration(seconds: 15), () async {
      if (!stillWaiting()) return;
      _recordStartupEvent('expired', package);
      final error = StateError(
        'Guest did not produce its first frame within 15 seconds',
      );
      if (package != null) {
        String? retainReason =
            _hasOtherPackageReader(package) ? 'other-reader' : null;
        final updates = _updates;
        if (retainReason == null && updates != null) {
          try {
            final good = await updates
                .lastGood(allowActiveFallback: false)
                .timeout(PocketSession._downloadOnOpenCleanupTimeout);
            if (good?.versionId == package.versionId) {
              retainReason = 'verified-last-good';
            }
          } on TimeoutException {
            retainReason = 'last-good-check-timeout';
          } catch (_) {
            // No verified healthy pointer. Keep normal package recovery.
          }
        }
        if (!stillWaiting()) return;
        if (retainReason != null || _hasOtherPackageReader(package)) {
          _recordStartupEvent(
            'session-only-failure',
            package,
            outcome: retainReason ?? 'other-reader',
          );
          _mountTimer?.cancel();
          _mountTimer = null;
          _healthTimer?.cancel();
          _cancelAllAssetGroupTasks();
          _failWithoutEmbedded(error);
          return;
        }
      }
      await onError(error);
    });
    _startupTimer = timer;
    _recordStartupEvent('armed', package);
  }

  Future<void> _onErrorImpl(Object error) async {
    if (_disposed || _recovering || _runtimeInterrupted) return;
    _recovering = true;
    _logCandidateFailure(
      'runtime-recovery',
      active,
      error,
      targetGeneration: generation,
    );
    // An old guest can fail during the response-to-mount delay. Cancel that
    // candidate before scheduling recovery so it cannot overwrite fallback.
    _mountTimer?.cancel();
    _mountTimer = null;
    _healthTimer?.cancel();
    _startupTimer?.cancel();
    _cancelAllAssetGroupTasks();
    if ((_firstFrameReady || generation == _runtimeRetryGeneration) &&
        _isFrameBudgetInterruption(error)) {
      // An interrupted realm needs a fresh runtime. Keep the admitted package
      // and let the host surface offer an explicit retry of that package.
      _runtimeInterrupted = true;
      _firstFrameReady = false;
      _candidate = null;
      failure = error;
      lastError = '$error';
      stage = 'error';
      _busy = false;
      _activeOpenTrace?.markFailure(stage: stage, error: error);
      _recovering = false;
      _notifySessionChanged();
      return;
    }
    _runtimeRetryGeneration = null;
    final embeddedFallback = _downloadOnOpen ? null : _embeddedRollbackFallback;
    _embeddedRollbackFallback = null;
    _resetCacheOnHealth = false;
    lastError = '$error';
    stage = 'error';
    _busy = true;
    try {
      // If disk promotion was already in flight, finish it before determining
      // the previous healthy pointer. This avoids promoting a failed guest late.
      try {
        await _promotion;
      } catch (_) {}
      _promotion = null;
      if (_disposed) return;
      final failed = active;
      if (failed == null) {
        if (embeddedFallback != null) {
          await _mount(embeddedFallback);
        } else {
          _busy = false;
          failure = error;
          _notifySessionChanged();
        }
        return;
      }
      PocketAdmittedPackage? fallback;
      _recordStartupEvent('fallback-started', failed);
      try {
        fallback = _downloadOnOpen
            ? await _verifiedFallback(failed)
            : await _updates!.fallbackForAdmitted(failed);
        if (fallback?.versionId == failed.versionId) {
          fallback = null;
        }
      } catch (_) {
        fallback = null;
      }
      _recordStartupEvent(
        'fallback-finished',
        failed,
        outcome: fallback == null ? 'no-fallback' : 'verified-fallback',
      );
      if (_downloadOnOpen && fallback == null) {
        _failWithoutEmbedded(error);
        return;
      }
      await _mount(
        fallback,
        resetCache: fallback == null,
        // A recovery target failing admission must not restart the guest
        // whose runtime failure caused recovery in the first place.
        restorePreviousOnFailure: !_downloadOnOpen,
      );
    } finally {
      _recovering = false;
    }
  }

  bool _isFrameBudgetInterruption(Object error) {
    if (error is! PocketRuntimeException) return false;
    const prefix = 'Guest: Pocket guest execution interrupted by budget';
    return error.message.startsWith('$prefix (kind=frame,') ||
        error.message.startsWith(
          '$prefix while draining pending jobs (kind=frame,',
        );
  }

  PocketOpenTrace _beginOpenTraceImpl({
    String? requestId,
    String environment = 'prod',
    String accountId = '',
    PocketLaunchKind? launchKind,
    String? hostVersion,
    bool cacheHit = false,
  }) {
    final trace = PocketOpenTrace(
      requestId: requestId,
      environment: environment,
      appId: appId,
      accountId: accountId,
      launchKind: launchKind ?? PocketLaunchKind.coldInstall,
      hostVersion: hostVersion,
      actualBuild: ready ? (active?.build ?? _embeddedBuild) : null,
      cacheHit: cacheHit,
    );
    _activeOpenTrace = trace;
    _launchKindExplicit = launchKind != null;
    return trace;
  }

  void _markInteractiveImpl({
    String source = 'session.interactive',
    DateTime? at,
  }) {
    if (_disposed) return;
    final trace = _activeOpenTrace;
    final alreadyInteractive = trace?.interactiveAt != null;
    trace?.markInteractive(at: at);
    if (!alreadyInteractive) {
      config.diagnostics?.recordSessionLog(
        appId: appId,
        generation: generation,
        tag: 'session.interactive',
        message: 'Session generation $generation interactive ($source)',
        revision: active?.build ?? _embeddedBuild,
        data: _traceLogData(trace),
      );
      if (!_disposed) _notifySessionChanged();
    }
  }

  Map<String, Object?>? _traceLogData(PocketOpenTrace? trace) {
    if (trace == null) return null;
    return <String, Object?>{
      'requestId': trace.requestId,
      'environment': trace.environment,
      'accountId': trace.accountId,
      'launchKind': trace.launchKind.name,
      'cacheHit': trace.cacheHit,
      if (trace.actualBuild != null) 'actualBuild': trace.actualBuild,
      if (trace.timeToFirstFrame != null)
        'timeToFirstFrameMs': trace.timeToFirstFrame!.inMilliseconds,
      if (trace.timeToInteractive != null)
        'timeToInteractiveMs': trace.timeToInteractive!.inMilliseconds,
    };
  }

  void _recordInitFailure(Object error) {
    if (_disposed) return;
    failure ??= error;
    lastError ??= '$error';
    if (stage != 'error') stage = 'error';
    _busy = false;
    _activeOpenTrace?.markFailure(stage: stage, error: error);
    _notifySessionChanged();
  }

  Future<void> _retryInitializeImpl({PocketLaunchPolicy? launchPolicy}) {
    if (_disposed) return Future<void>.error(StateError('Session is closed'));
    if (_runtimeInterrupted) {
      return _runtimeRetry ??= _retryInterruptedRuntime();
    }
    if (ready && failure == null) return Future<void>.value();
    _healthTimer?.cancel();
    _startupTimer?.cancel();
    _mountTimer?.cancel();
    _cancelAllAssetGroupTasks();
    _download?.cancel();
    _download = null;
    _updates?.dispose();
    _updates = null;
    failure = null;
    lastError = null;
    ready = false;
    _firstFrameReady = false;
    _healthyGeneration = null;
    active = null;
    _candidate = null;
    stage = 'initializing';
    _busy = true;
    _initializeFuture = null;
    _activeOpenTrace = null;
    _launchKindExplicit = false;
    // Evict cached metadata/manifest asset futures so a retry after an asset
    // bundle failure reloads fresh data instead of replaying a cached error.
    rootBundle.evict(config.metadataAsset);
    rootBundle.evict(config.manifestAsset);
    _notifySessionChanged();
    return initialize(launchPolicy: launchPolicy ?? _launchPolicy);
  }

  Future<void> _retryInterruptedRuntime() async {
    try {
      try {
        await _promotion;
      } catch (_) {}
      if (_disposed) return;
      await _mount(
        active,
        resetCache: _resetCacheOnHealth,
        embeddedRollbackFallback: _embeddedRollbackFallback,
        restorePreviousOnFailure: false,
      );
      if (_disposed || stage == 'error') return;
      failure = null;
      lastError = null;
      _runtimeRetryGeneration = generation;
      _runtimeInterrupted = false;
      // Mounting leaves the prior failure visible until admission succeeds.
      // Arm the watchdog now that the replacement view can actually start.
      _watchStartup();
      _notifySessionChanged();
    } finally {
      _runtimeInterrupted = false;
      _runtimeRetry = null;
    }
  }
}
