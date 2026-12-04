part of '../pocket_system_host.dart';

extension _PocketSystemHostInstances on _PocketSystemHostState {
  PocketCancellationToken _beginMiniAppUpdateOperation() {
    final cancellation = PocketCancellationToken();
    _miniAppUpdateCancellations.add(cancellation);
    return cancellation;
  }

  PocketCancellationToken _cancellationForPlatformRequest(
    Map<String, dynamic> params, {
    required String capability,
    required String appId,
    required int ownerGeneration,
  }) {
    final rawRequestId = params['platformRequestId'];
    if (rawRequestId == null) {
      // Older SystemUI bytecode does not forward the platform request id.
      // Keep its existing operation lifetime, while new bytecode can bind the
      // native transfer to the exact pending RPC that owns it.
      return _beginMiniAppUpdateOperation();
    }
    if (rawRequestId is! String || rawRequestId.isEmpty) {
      throw const PocketCapabilityException(
        'invalid_params',
        'platformRequestId must be a non-empty string',
      );
    }
    final pending = _pendingRequests[rawRequestId];
    if (pending == null ||
        pending.capability != capability ||
        pending.targetAppId != appId ||
        pending.systemGeneration != ownerGeneration ||
        pending.sourceGeneration != pending.source.session.generation ||
        !_isCurrent(pending.source)) {
      throw const PocketCapabilityException(
        'stale_request',
        'The platform request is no longer pending',
      );
    }
    final cancellation = pending.cancellation ??=
        _beginMiniAppUpdateOperation();
    return cancellation;
  }

  void _finishMiniAppUpdateOperation(PocketCancellationToken cancellation) {
    _miniAppUpdateCancellations.remove(cancellation);
    cancellation.cancel();
  }

  Future<_MiniAppBootstrapFacts> _loadMiniAppBootstrapFacts(
    PocketAppConfig config,
  ) async {
    final metadataSource =
        config.bootstrapMetadataJson ??
        await rootBundle.loadString(config.metadataAsset);
    final manifestSource =
        config.bootstrapManifestJson ??
        await rootBundle.loadString(config.manifestAsset);
    final metadata = Map<String, dynamic>.from(
      jsonDecode(metadataSource) as Map,
    );
    final manifest = jsonDecode(manifestSource);
    int? build;
    try {
      build = resolvePocketEmbeddedBuild(
        metadata,
        manifest,
        requireBuild: config.updates?.configured == true,
      );
    } on Object {
      // Unconfigured legacy bundles may not have declared a build number.
    }
    if (build == 0) build = null;
    final manifestVersion = manifest is Map ? manifest['version'] : null;
    final metadataVersion = metadata['version'];
    return _MiniAppBootstrapFacts(
      metadata: metadata,
      manifest: manifest,
      version: metadataVersion is String
          ? metadataVersion
          : manifestVersion is String
          ? manifestVersion
          : null,
      build: build,
    );
  }

  Map<String, Object?> _miniAppUpdateStatus({
    required PocketAppConfig config,
    required _MiniAppBootstrapFacts facts,
    _RuntimeInstance? runtime,
    PocketUpdateInspectionView? inspection,
    Object? error,
  }) {
    final configured = config.updates?.configured == true;
    final installed = inspection?.lastGood ?? inspection?.active;
    final runtimeInfo = runtime?.session.runtimeInfo();
    final storedActive = inspection?.active;
    final staged = inspection?.staged;
    final latestVersion = inspection?.latestVersion ?? staged?.version;
    final latestBuild = inspection?.latestBuild ?? staged?.build;
    final hasSignedLatest = inspection?.latestVersionId != null;
    final installedVersion =
        installed?.version ?? (config.downloadOnOpen ? null : facts.version);
    final installedBuild =
        installed?.build ?? (config.downloadOnOpen ? null : facts.build);
    final stagedDiffersFromInstalled =
        staged != null &&
        (staged.version != installedVersion || staged.build != installedBuild);
    final updateAvailable = hasSignedLatest
        ? inspection!.updateAvailable
        : stagedDiffersFromInstalled;
    final stage = !configured
        ? 'not_configured'
        : error != null
        ? 'error'
        : staged != null
        ? 'ready'
        : 'idle';
    return <String, Object?>{
      'appId': config.appId,
      'configured': configured,
      'running': runtime != null,
      'installedVersion': installedVersion,
      'installedBuild': installedBuild,
      'activeVersion': runtimeInfo?['version'] is String
          ? runtimeInfo!['version']
          : storedActive?.version,
      'activeBuild': runtimeInfo?['build'] is int
          ? runtimeInfo!['build']
          : storedActive?.build,
      'latestVersion': latestVersion,
      'latestBuild': latestBuild,
      'stagedVersion': staged?.version,
      'stagedBuild': staged?.build,
      'updateAvailable': updateAvailable,
      'stage': stage,
      'lastError': error?.toString() ?? runtime?.session.lastError,
    };
  }

  Future<Map<String, Object?>> _prepareOpen(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    final instanceId = _requiredString(params, 'instanceId');
    final cacheFirst = params['cacheFirst'] == true;
    final hasInitialEvents = params.containsKey('initialEvents');
    final initialEvents = hasInitialEvents
        ? _parseInitialEvents(params['initialEvents'])
        : const <Map<String, dynamic>>[];
    final rawGeneration = params['generation'];
    if (rawGeneration is! num ||
        !rawGeneration.isFinite ||
        rawGeneration != rawGeneration.toInt()) {
      throw const PocketCapabilityException(
        'invalid_generation',
        'generation must be an integer',
      );
    }
    final instance = _applications[instanceId];
    final generation = rawGeneration.toInt();
    if (instance == null || instance.closing) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    if (!_isCurrent(instance) || instance.ownerGeneration != ownerGeneration) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Runtime instance belongs to a stale SystemUI generation',
      );
    }
    if (instance.session.generation != generation) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Requested preparation belongs to a stale runtime generation',
      );
    }
    if (instance.compositorVisible ||
        instance.compositorFocused ||
        instance.session.foreground) {
      throw const PocketCapabilityException(
        'runtime_busy',
        'Only a hidden runtime can be prepared before presentation',
      );
    }
    final admittedPermit = await _admitPlatformAppLaunch(
      instance.appId,
      params,
      ownerGeneration,
    );
    if (hasInitialEvents) {
      instance.session.setInitialEvents(initialEvents);
    }

    late final Map<String, Object?> result;
    try {
      result = await instance.session.prepareForOpen(
        cacheFirst: cacheFirst,
        canMount: () =>
            _isCurrent(instance) &&
            _systemUIGeneration == ownerGeneration &&
            instance.ownerGeneration == ownerGeneration &&
            instance.session.generation == generation &&
            !instance.compositorVisible &&
            !instance.compositorFocused &&
            !instance.session.foreground &&
            (!_isPlatformAppId(instance.appId) ||
                (admittedPermit != null &&
                    admittedPermit.sessionNonce == _platformSessionNonce &&
                    admittedPermit.env == widget.platformEnv &&
                    admittedPermit.channel == widget.platformChannel &&
                    admittedPermit.isValidAt(_platformNow()))),
      );
    } catch (_) {
      // A hidden prewarm may not have produced a frame yet, so the normal
      // generation listener intentionally suppresses its event. If a failed
      // mount still advanced the generation and restored the old package,
      // force the fact through the same protocol so JS can retry with the
      // current generation instead of being stranded on a stale one.
      final nextGeneration = instance.session.generation;
      if (nextGeneration != generation && !instance.hasEverProducedFrame) {
        instance.announcedGeneration = generation;
        _announceChildGeneration(instance, nextGeneration);
      }
      rethrow;
    }
    _ensureOwnerGeneration(ownerGeneration);
    if (!_isCurrent(instance) || instance.closing) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Runtime instance was removed during preparation',
      );
    }
    await _ensurePostMountPermitValid(
      instance,
      admittedPermit,
      ownerGeneration,
    );
    _verifyMountedPlatformPackage(instance);
    _bindAdmittedLaunchPermit(instance, admittedPermit);
    final nextGeneration = instance.session.generation;
    return <String, Object?>{
      'instanceId': instanceId,
      'appId': instance.appId,
      'previousGeneration': generation,
      'generation': nextGeneration,
      'updated': result['updated'] == true,
      'configured': result['configured'] == true,
    };
  }

  Future<Object?> _awaitFirstFrame(Map<String, dynamic> params) async {
    final instanceId = _requiredString(params, 'instanceId');
    final rawGeneration = params['generation'];
    if (rawGeneration is! num ||
        !rawGeneration.isFinite ||
        rawGeneration != rawGeneration.toInt()) {
      throw const PocketCapabilityException(
        'invalid_generation',
        'generation must be an integer',
      );
    }
    final instance = _applications[instanceId];
    final generation = rawGeneration.toInt();
    if (instance == null || instance.closing) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    if (instance.session.generation != generation) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Requested first frame belongs to a stale runtime generation',
      );
    }
    _ensureActivePlatformInstancePermit(instance);
    if (instance.session.failure case final Object error) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    if (!instance.isFirstVisibleFrameReady) {
      // A resident child can leave and re-enter the compositor within the
      // same generation. A completed waiter belongs to its earlier clip.
      if (instance.firstVisibleFrame?.isCompleted == true) {
        instance.firstVisibleFrame = null;
      }
      final waiter = instance.firstVisibleFrame ??= Completer<void>();
      unawaited(waiter.future.catchError((Object _) {}));
      try {
        await waiter.future.timeout(_platformRequestTimeout);
      } on TimeoutException {
        throw const PocketCapabilityException(
          'first_frame_timeout',
          'Visible child did not produce its first Pocket frame in time',
        );
      }
    }
    _ensureActivePlatformInstancePermit(instance);
    if (instance.session.failure case final Object error) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
    if (!_isCurrent(instance) ||
        instance.session.generation != generation ||
        !instance.isFirstVisibleFrameReady) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Runtime changed before its first frame was ready',
      );
    }
    return <String, Object?>{'ready': true, 'generation': generation};
  }

  Future<Object?> _destroy(Map<String, dynamic> params) async {
    final instanceId = _requiredString(params, 'instanceId');
    if (instanceId == _systemInstanceId) {
      throw const PocketCapabilityException(
        'system_instance_protected',
        'The resident SystemUI instance cannot be destroyed',
      );
    }
    final instance = _applications[instanceId];
    if (instance == null) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    await _closeInstance(instance, removeFromTree: true);
    return <String, Object?>{'destroyed': true};
  }

  void _applySimulatedViewport(
    _RuntimeInstance instance,
    Map<String, dynamic> spec,
  ) {
    if (spec['reset'] == true) {
      instance.simulatedDisplay.value = null;
      return;
    }
    final rawWidth = spec['width'];
    final rawHeight = spec['height'];
    if (rawWidth is! num ||
        rawHeight is! num ||
        !rawWidth.isFinite ||
        !rawHeight.isFinite ||
        rawWidth < 1 ||
        rawWidth > 8192 ||
        rawHeight < 1 ||
        rawHeight > 8192) {
      throw const PocketCapabilityException(
        'invalid_viewport',
        'viewport width and height must be finite numbers in [1, 8192]',
      );
    }
    EdgeInsets? safeArea;
    if (spec['safeArea'] case final Map<Object?, Object?> rawSafe) {
      double edge(String key) {
        final v = rawSafe[key];
        if (v == null) return 0.0;
        if (v is! num || !v.isFinite || v < 0) {
          throw PocketCapabilityException(
            'invalid_viewport',
            'safeArea.$key must be a non-negative finite number',
          );
        }
        return v.toDouble();
      }
      safeArea = EdgeInsets.only(
        top: edge('top'),
        right: edge('right'),
        bottom: edge('bottom'),
        left: edge('left'),
      );
    }
    List<PocketDisplayRegion>? regions;
    if (spec['reservedRegions'] case final List<Object?> rawRegions) {
      final parsed = <PocketDisplayRegion>[];
      for (final item in rawRegions) {
        final region = PocketDisplayRegion.fromDynamic(item);
        if (region == null) {
          throw const PocketCapabilityException(
            'invalid_viewport',
            'each reservedRegions entry must be a valid display region',
          );
        }
        parsed.add(region);
      }
      regions = List<PocketDisplayRegion>.unmodifiable(parsed);
    }
    instance.simulatedDisplay.value = PocketSimulatedDisplay(
      viewport: Size(rawWidth.toDouble(), rawHeight.toDouble()),
      safeArea: safeArea,
      reservedRegions: regions,
    );
  }

  Future<Map<String, Object?>> _setViewport(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    final instanceId = _requiredString(params, 'instanceId');
    if (instanceId == _systemInstanceId) {
      throw const PocketCapabilityException(
        'system_instance_protected',
        'The resident SystemUI instance viewport is owned by the host window',
      );
    }
    final instance = _applications[instanceId];
    if (instance == null || instance.closing || !_isCurrent(instance)) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    _ensureActivePlatformInstancePermit(instance);
    _applySimulatedViewport(instance, params);
    if (mounted) _setHostState(() {});
    return const <String, Object?>{'updated': true};
  }

  Future<void> _closeInstance(
    _RuntimeInstance instance, {
    required bool removeFromTree,
    bool waitForUnmount = false,
  }) {
    final closing = instance.closeFuture;
    if (closing != null) return closing;
    final future = _closeInstanceImpl(
      instance,
      removeFromTree: removeFromTree,
      waitForUnmount: waitForUnmount,
    );
    instance.closeFuture = future;
    return future;
  }

  Future<void> _closeInstanceImpl(
    _RuntimeInstance instance, {
    required bool removeFromTree,
    required bool waitForUnmount,
  }) async {
    if (instance.closing) return;
    instance.closing = true;
    instance.launchPermitExpiryTimer?.cancel();
    instance.launchPermitExpiryTimer = null;
    instance.admittedLaunchPermit = null;
    final firstFrame = instance.firstFrame;
    if (firstFrame != null && !firstFrame.isCompleted) {
      firstFrame.completeError(
        const PocketCapabilityException(
          'instance_destroyed',
          'Runtime destroyed',
        ),
      );
    }
    final firstVisibleFrame = instance.firstVisibleFrame;
    if (firstVisibleFrame != null && !firstVisibleFrame.isCompleted) {
      firstVisibleFrame.completeError(
        const PocketCapabilityException(
          'instance_destroyed',
          'Runtime destroyed',
        ),
      );
    }
    _invalidatePendingFor(
      instance.instanceId,
      instance.session.generation,
      const PocketCapabilityException(
        'stale_instance',
        'Runtime was destroyed',
      ),
    );
    await instance.session.setForeground(false).catchError((Object _) {});
    if (removeFromTree && _applications.containsKey(instance.instanceId)) {
      _applications.remove(instance.instanceId);
      instance.compositorVisible = false;
      instance.compositorFocused = false;
      instance.session.removeListener(instance.changeListener);
      _publishFacts();
      if (mounted) _setHostState(() {});
    }
    if ((removeFromTree || waitForUnmount) && mounted) {
      await WidgetsBinding.instance.endOfFrame;
    }
    instance.simulatedDisplay.dispose();
    await instance.session.close().catchError((Object _) {});
  }

  /// Releases the runtime instances owned by the current SystemUI realm.
  ///
  /// Generation changes and terminal owner failure both invalidate this set.
  /// The JS owner retires its policy state; this clears the matching native
  /// sessions and their resident compositor slots.
  void _retireOwnedChildren() {
    if (_applications.isEmpty) {
      return;
    }
    final children = _applications.values.toList(growable: false);
    _applications.clear();
    for (final instance in children) {
      instance.launchPermitExpiryTimer?.cancel();
      instance.launchPermitExpiryTimer = null;
      instance.admittedLaunchPermit = null;
      instance.compositorVisible = false;
      instance.compositorFocused = false;
      instance.session.removeListener(instance.changeListener);
      unawaited(
        _closeInstance(
          instance,
          removeFromTree: false,
          waitForUnmount: true,
        ).catchError((Object _) {}),
      );
    }
    _publishFacts();
    if (mounted) _setHostState(() {});
  }

  Future<Object?> _post(Map<String, dynamic> params) async {
    final instanceId = _requiredString(params, 'instanceId');
    final event = _requiredString(params, 'event');
    final target = _instanceFor(instanceId);
    if (target == null || target.closing) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    _ensureActivePlatformInstancePermit(target);
    final rawParams = params['params'] ?? const <String, dynamic>{};
    if (rawParams is! Map) {
      throw const PocketCapabilityException(
        'invalid_event',
        'Event params must be an object',
      );
    }
    // A session generation advances before Flutter replaces the keyed
    // PocketView. Until the new view has loaded and called onReady, the
    // controller may still be attached to the retired runtime (or be between
    // detach and attach). Returning accepted:false keeps lifecycle/launch
    // messages in the JS-owned queue instead of accepting them into a stale
    // controller queue that will be cleared by the remount. The resident
    // SystemUI bootstrap retains its original ordering contract.
    if (!target.isSystemUI &&
        (target.observedGeneration != target.session.generation ||
            !target.firstFrameReady)) {
      return <String, Object?>{'accepted': false};
    }
    if (target.isSystemUI) {
      if (!target.session.controller.isReady) {
        return <String, Object?>{'accepted': false};
      }
      final deliveryGeneration = target.session.generation;
      final eventParams = Map<String, dynamic>.from(rawParams);
      // SystemUI self-posts (such as `platform.result`) originate inside a
      // `system.runtime.post` RPC whose response travels on the same controller.
      // Defer delivery past the RPC response microtask so JS deletes the call
      // record before `platform.result` listeners observe `hasRetainedRuntime`.
      unawaited(
        Future<void>.microtask(() {
          return Future<void>.microtask(() {
            if (_disposed ||
                !_isCurrent(target) ||
                target.closing ||
                target.session.generation != deliveryGeneration ||
                !target.session.controller.isReady) {
              return;
            }
            target.session.controller.send(
              method: event,
              params: eventParams,
            );
          });
        }),
      );
      return <String, Object?>{'accepted': true};
    }
    final accepted = target.session.controller.send(
      method: event,
      params: Map<String, dynamic>.from(rawParams),
    );
    return <String, Object?>{'accepted': accepted};
  }

  Future<Object?> _respond(Map<String, dynamic> params) async {
    final requestId = _requiredString(params, 'requestId');
    final ok = params['ok'];
    if (ok is! bool) {
      throw const PocketCapabilityException(
        'invalid_response',
        'ok must be a boolean',
      );
    }
    final pending = _pendingRequests[requestId];
    if (pending == null) {
      throw const PocketCapabilityException(
        'stale_request',
        'The platform request is no longer pending',
      );
    }
    if (!_isCurrent(pending.source) ||
        pending.source.session.generation != pending.sourceGeneration ||
        pending.systemGeneration != _systemUIInstance.session.generation) {
      _finishPendingError(
        pending,
        const PocketCapabilityException(
          'stale_request',
          'The platform request belongs to an expired runtime generation',
        ),
      );
      throw const PocketCapabilityException(
        'stale_request',
        'The platform request belongs to an expired runtime generation',
      );
    }
    if (ok) {
      _pendingRequests.remove(requestId);
      pending.timer.cancel();
      final cancellation = pending.cancellation;
      if (cancellation != null) {
        _finishMiniAppUpdateOperation(cancellation);
      }
      pending.completer.complete(params['value']);
    } else {
      final error = _readRemoteError(params['error']);
      _finishPendingError(pending, error);
    }
    return <String, Object?>{'accepted': true};
  }

  Future<void> _awaitConfigured() async {
    if (_configurationSignature != null) return;
    final configuring = _configurationFuture;
    if (configuring != null &&
        _configurationFutureGeneration == _systemUIGeneration) {
      await configuring;
    }
    if (_configurationSignature == null) {
      throw const PocketCapabilityException(
        'not_configured',
        'SystemUI must configure trusted app storage before using runtimes',
      );
    }
  }

  void _ensureOwnerGeneration(int ownerGeneration) {
    if (_disposed || ownerGeneration != _systemUIGeneration) {
      throw const PocketCapabilityException(
        'stale_system_ui',
        'SystemUI request belongs to an expired owner generation',
      );
    }
  }

  void _onFirstFrame(_RuntimeInstance instance) {
    if (!_isCurrent(instance) || instance.closing) return;
    instance.firstFrameReady = true;
    instance.hasEverProducedFrame = true;
    instance.startupError = null;
    if (instance.firstFrame case final ready? when !ready.isCompleted) {
      ready.complete();
    }
    _checkFirstVisibleFrame(instance);
    if (instance.isSystemUI) {
      _flushOccludedStateIfReady();
    }
    _publishFacts();
  }

  void _checkFirstVisibleFrame(_RuntimeInstance instance) {
    if (instance.isFirstVisibleFrameReady) {
      final waiter = instance.firstVisibleFrame;
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  void _instanceChanged(_RuntimeInstance instance) {
    if (instance.isSystemUI) {
      _systemUIChanged();
      return;
    }
    if (!_isCurrent(instance)) return;
    final oldGeneration = instance.observedGeneration;
    final nextGeneration = instance.session.generation;
    if (oldGeneration != nextGeneration) {
      _invalidatePendingFor(
        instance.instanceId,
        oldGeneration,
        const PocketCapabilityException(
          'stale_request',
          'Platform request source changed runtime generation',
        ),
      );
      instance.observedGeneration = nextGeneration;
      instance.firstFrameReady = false;
      final oldFrame = instance.firstFrame;
      if (oldFrame != null && !oldFrame.isCompleted) {
        oldFrame.completeError(
          const PocketCapabilityException(
            'stale_instance',
            'Runtime generation changed before its first frame',
          ),
        );
      }
      instance.firstFrame = Completer<void>();
      unawaited(instance.firstFrame!.future.catchError((Object _) {}));
      final oldVisibleFrame = instance.firstVisibleFrame;
      if (oldVisibleFrame != null && !oldVisibleFrame.isCompleted) {
        oldVisibleFrame.completeError(
          const PocketCapabilityException(
            'stale_instance',
            'Runtime generation changed before its first visible frame',
          ),
        );
      }
      instance.firstVisibleFrame = Completer<void>();
      unawaited(instance.firstVisibleFrame!.future.catchError((Object _) {}));
      if (instance.hasEverProducedFrame) {
        _announceChildGeneration(instance, nextGeneration);
      } else {
        instance.announcedGeneration = nextGeneration;
      }
    }
    final failure = instance.session.failure;
    if (failure != null) {
      // A runtime can produce an Offstage first frame before its compositor
      // slot becomes visible, or reload into a new generation after an earlier
      // frame. Completing both waiters on failure must not depend on
      // hasEverProducedFrame. The attached error handlers keep these
      // diagnostic completions from becoming unhandled Future errors.
      final visible = instance.firstVisibleFrame;
      if (visible != null && !visible.isCompleted) {
        visible.completeError(failure);
      }
      final ready = instance.firstFrame;
      if (ready != null && !ready.isCompleted) {
        ready.completeError(failure);
      }
      if (!instance.hasEverProducedFrame) {
        // Initial startup failure before any frame is surfaced through
        // awaitFirstFrame rather than system.runtime.failed.
      } else if (instance.reportedFailureGeneration != nextGeneration) {
        instance.reportedFailureGeneration = nextGeneration;
        _systemUIInstance.session.controller.send(
          method: 'system.runtime.failed',
          params: <String, dynamic>{
            'instanceId': instance.instanceId,
            'appId': instance.appId,
            'error': <String, Object?>{
              'code': _runtimeFailureCode(failure),
              'message': '$failure',
            },
          },
        );
      }
    }
    _publishFacts(sessionChanged: true);
    if (mounted) _setHostState(() {});
  }

  void _systemUIChangedImpl() {
    if (_disposed) return;
    final generation = _systemUIInstance.session.generation;
    if (generation != _systemUIGeneration) {
      _systemUIGeneration = generation;
      _platformSessionNonce = PocketLaunchPermit.generateSessionNonce();
      _configurationSignature = null;
      _openPlatformSessions?.clear();
      final prepared = _pendingCatalog?.generation == generation;
      if (prepared) {
        // The mount hook verified the descriptor before the new generation
        // was published. Commit its child registry only at this official
        // generation notification, after the old root has stopped producing
        // requests.
        _commitPendingCatalog(generation);
      } else if (widget.catalogLoader != null) {
        _catalogGeneration = null;
        _catalogReady = false;
        // Do not let a previous root generation's child IDs or compositor
        // handles survive while the signed catalog for the new root is being
        // selected at the next `runtime.configure` boundary.
        _trustedApplications.clear();
        _surfaceAppIds.clear();
        _surfaceHandles.clear();
      }
      _systemUIInstance.observedGeneration = generation;
      _systemUIInstance.firstFrameReady = false;
      final oldFrame = _systemUIInstance.firstFrame;
      if (oldFrame != null && !oldFrame.isCompleted) {
        oldFrame.completeError(
          const PocketCapabilityException(
            'stale_instance',
            'SystemUI generation changed before its first frame',
          ),
        );
      }
      _systemUIInstance.firstFrame = Completer<void>();
      unawaited(_systemUIInstance.firstFrame!.future.catchError((Object _) {}));
      for (final pending in _pendingRequests.values.toList(growable: false)) {
        _finishPendingError(
          pending,
          const PocketCapabilityException(
            'stale_request',
            'SystemUI changed runtime generation',
          ),
        );
      }
      _retireOwnedChildren();
    }
    if (_pendingCatalog?.generation == generation) {
      _commitPendingCatalog(generation);
    } else if (generation == _systemUIGeneration &&
        widget.catalogLoader != null &&
        _catalogReady &&
        _catalogGeneration == null) {
      // Generation 0 with an embedded root has no pending signed catalog, but
      // its initial host document is already the approved registry.
      _catalogGeneration = generation;
    }
    final failure = _systemUIInstance.session.failure;
    final firstFrame = _systemUIInstance.firstFrame;
    if (failure != null &&
        !_systemUIInstance.firstFrameReady &&
        firstFrame != null &&
        !firstFrame.isCompleted) {
      firstFrame.completeError(failure);
    }
    if (failure != null) {
      _openPlatformSessions?.clear();
      for (final pending in _pendingRequests.values.toList(growable: false)) {
        _finishPendingError(
          pending,
          const PocketCapabilityException(
            'system_ui_failed',
            'SystemUI failed while handling platform requests',
          ),
        );
      }
      _retireOwnedChildren();
    }
    _publishFacts(sessionChanged: true);
    if (mounted) _setHostState(() {});
  }

  bool _announceChildGeneration(_RuntimeInstance instance, int generation) {
    if (!_isCurrent(instance) || instance.isSystemUI) return false;
    final previousGeneration = instance.announcedGeneration;
    if (previousGeneration == generation) return true;
    final accepted = _systemUIInstance.session.controller.send(
      method: 'system.runtime.generation',
      params: <String, dynamic>{
        'instanceId': instance.instanceId,
        'appId': instance.appId,
        'previousGeneration': previousGeneration,
        'generation': generation,
      },
    );
    if (accepted) instance.announcedGeneration = generation;
    return accepted;
  }

  void _applyForeground(_RuntimeInstance instance) {
    final shouldBeForeground =
        _lifecycleResumed &&
        _hostActive &&
        (instance.isSystemUI ||
            (instance.compositorVisible && instance.compositorFocused));
    if (shouldBeForeground && _evictIfPlatformPermitExpired(instance)) {
      return;
    }
    if (instance.closing || instance.session.foreground == shouldBeForeground) {
      return;
    }
    unawaited(
      instance.session.setForeground(shouldBeForeground).catchError((Object _) {
        // Session state remains the source of truth; a JS present command can
        // retry the foreground transition without native stack recovery.
      }),
    );
  }

  bool _isCurrent(_RuntimeInstance instance) =>
      !_disposed &&
      (instance.isSystemUI
          ? identical(_systemUIInstance, instance)
          : identical(_applications[instance.instanceId], instance)) &&
      !instance.closing;

  void _publishFacts({bool sessionChanged = false}) {
    if (_disposed) return;
    final all = <_RuntimeInstance>[_systemUIInstance, ..._applications.values];
    _controller._publish(<PocketSystemInstanceSnapshot>[
      for (final instance in all)
        PocketSystemInstanceSnapshot(
          instanceId: instance.instanceId,
          appId: instance.appId,
          session: instance.session,
          firstFrame: instance.firstFrame?.future,
          generation: instance.session.generation,
          isSystemUI: instance.isSystemUI,
          ready: instance.session.ready,
          firstFrameReady: instance.firstFrameReady,
          foreground: instance.session.foreground,
          // SystemUI owns the compositor root for the lifetime of the host;
          // its presentation remains true while child surfaces are layered
          // above it. A child is presented only when its visible slot is
          // non-empty. Foreground/focus carry the separate interaction state.
          isPresented: instance.isSystemUI || instance.compositorVisible,
          compositorFocused: instance.compositorFocused,
        ),
    ], sessionChanged: sessionChanged);
  }
}
