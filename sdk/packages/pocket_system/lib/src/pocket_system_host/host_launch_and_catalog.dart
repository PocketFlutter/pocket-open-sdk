part of '../pocket_system_host.dart';

extension _PocketSystemHostLaunch on _PocketSystemHostState {
  Future<Object?> _handleSystemCapability(
    String trustedSystemAppId,
    int ownerGeneration,
    String capability,
    Map<String, dynamic> params,
  ) async {
    if (_systemUIInstance.session.failure != null) {
      throw const PocketCapabilityException(
        'system_ui_failed',
        'SystemUI owner has failed',
      );
    }
    if (_disposed ||
        trustedSystemAppId != widget.systemUI.appId ||
        _systemUIInstance.session.appId != trustedSystemAppId ||
        _systemUIInstance.instanceId != _systemInstanceId ||
        ownerGeneration != _systemUIGeneration) {
      throw const PocketCapabilityException(
        'system_context_denied',
        'System capability is restricted to the trusted SystemUI instance',
      );
    }
    return await switch (capability) {
      'system.container.close' => _closeContainer(params, ownerGeneration),
      'system.catalog.platformCommit' => _commitPlatformCatalog(
        params,
        ownerGeneration,
      ),
      'system.runtime.configure' => _configure(params, ownerGeneration),
      'system.runtime.create' => _create(params, ownerGeneration),
      'system.runtime.prepareOpen' => _prepareOpen(params, ownerGeneration),
      'system.runtime.renewPermit' => _renewPlatformAppPermit(
        params,
        ownerGeneration,
      ),
      'system.runtime.revoke' => _revokePlatformRelease(
        params,
        ownerGeneration,
      ),
      'system.runtime.appUpdateStatus' => _appUpdateStatus(
        params,
        ownerGeneration,
      ),
      'system.runtime.appUpdatePrepare' => _appUpdatePrepare(
        params,
        ownerGeneration,
      ),
      'system.runtime.awaitFirstFrame' => _awaitFirstFrame(params),
      'system.runtime.setViewport' => _setViewport(params, ownerGeneration),
      'system.runtime.destroy' => _destroy(params),
      'system.runtime.post' => _post(params),
      'system.runtime.respond' => _respond(params),
      'system.storage.get' => _storageGet(params),
      'system.storage.set' => _storageSet(params),
      'system.storage.remove' => _storageRemove(params),
      'system.storage.keys' => _storageKeys(params),
      'system.storage.batch' => _storageBatch(params),
      'system.open.session.set' => _setOpenPlatformSession(
        params,
        ownerGeneration,
      ),
      'system.open.session.clear' => _clearOpenPlatformSession(
        params,
        ownerGeneration,
      ),
      'system.open.osPermission.inspect' => _inspectOSPermission(
        params,
        ownerGeneration,
      ),
      'system.open.osPermission.report' => _reportOSPermission(
        params,
        ownerGeneration,
      ),
      _ => throw const PocketCapabilityException(
        'capability_unavailable',
        'System capability is unavailable',
      ),
    };
  }

  void _deliverContainerClose({PocketSystemLaunchResult? result}) {
    if (_containerCloseDelivered) return;
    _containerCloseDelivered = true;
    widget.onCloseWithResult?.call(result);
    widget.onClose?.call();
  }

  Future<Map<String, Object?>> _closeContainer(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    if (widget.onClose == null && widget.onCloseWithResult == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Host container close is not configured',
      );
    }
    PocketSystemLaunchResult? parsedResult;
    if (params['result'] case final Map<Object?, Object?> raw) {
      parsedResult = PocketSystemLaunchResult(
        appId: raw['appId'] is String
            ? raw['appId'] as String
            : (widget.initialLaunch?.appId ?? ''),
        cancelled: raw['cancelled'] == true,
        value: raw['value'],
        reason: raw['reason'] is String ? raw['reason'] as String : null,
      );
    }
    _deliverContainerClose(result: parsedResult);
    return const <String, Object?>{'closed': true};
  }

  bool _requestLaunchApp(PocketSystemLaunchRequest request) {
    request.validate(
      systemUIAppId: widget.systemUI.appId,
      applications: widget.catalogLoader == null ? _trustedApplications : null,
    );
    if (_disposed ||
        !_isCurrent(_systemUIInstance) ||
        _systemUIInstance.session.failure != null ||
        !_systemUIInstance.session.controller.isReady) {
      return false;
    }
    return _systemUIInstance.session.controller.send(
      method: 'system.host.launch',
      params: request.toEventParams(),
    );
  }

  Future<void> _prewarmInitialLaunchPackage(
    PocketAppConfig targetConfig,
  ) async {
    final cancellation = _beginMiniAppUpdateOperation();
    PocketUpdateCoordinator? ownedCoordinator;
    try {
      final facts = await _loadMiniAppBootstrapFacts(targetConfig);
      if (_disposed || cancellation.isCancelled) return;
      ownedCoordinator = await createPocketUpdateCoordinatorFromSpec(appId: targetConfig.appId, updateConfig: targetConfig.updates,
        metadata: facts.metadata,
        manifest: facts.manifest,
      );
      if (_disposed || cancellation.isCancelled || ownedCoordinator == null) {
        return;
      }
      final inspection = await ownedCoordinator.inspectLatest(
        checkLatest: false,
        cancellation: cancellation,
      );
      if (!_disposed &&
          !cancellation.isCancelled &&
          (!widget.cacheFirst ||
              (inspection.lastGood == null && inspection.staged == null))) {
        await ownedCoordinator.prepare(cancellation: cancellation);
      }
    } on Object {
      // Warmup is best-effort and must never surface an unhandled async error.
    } finally {
      ownedCoordinator?.dispose();
      _finishMiniAppUpdateOperation(cancellation);
    }
  }

  Future<Object?> _configure(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    final systemAppId = _requiredString(params, 'systemUI');
    if (systemAppId != widget.systemUI.appId) {
      throw const PocketCapabilityException(
        'system_ui_mismatch',
        'Configured SystemUI does not match the trusted host package',
      );
    }
    await _ensureCatalogForGeneration(ownerGeneration);
    _ensureOwnerGeneration(ownerGeneration);
    await _hydratePersistedPlatformCatalog();
    _ensureOwnerGeneration(ownerGeneration);
    final grants = _parseGrants(params['grants']);
    final signature = jsonEncode(<Object?>[
      for (final grant
          in grants.entries.toList()..sort((a, b) => a.key.compareTo(b.key)))
        <Object?>[grant.key, grant.value.toList()..sort()],
    ]);

    final configured = _configurationSignature;
    if (configured != null) {
      if (configured != signature) {
        throw const PocketCapabilityException(
          'registration_conflict',
          'System storage grants are already configured differently',
        );
      }
      if (ownerGeneration == 0 && widget.initialLaunch != null) {
        _systemUIInstance.session.setInitialEvents(
          const <Map<String, dynamic>>[],
        );
      }
      return _configuredSystemHandshake();
    }
    final inFlight = _configurationFutureGeneration == ownerGeneration
        ? _configurationFuture
        : null;
    if (inFlight != null) {
      await inFlight;
      _ensureOwnerGeneration(ownerGeneration);
      if (_configurationSignature != signature) {
        throw const PocketCapabilityException(
          'registration_conflict',
          'System storage grants are already configured differently',
        );
      }
      if (ownerGeneration == 0 && widget.initialLaunch != null) {
        _systemUIInstance.session.setInitialEvents(
          const <Map<String, dynamic>>[],
        );
      }
      return _configuredSystemHandshake();
    }

    final future = _configureStorage(grants, signature, ownerGeneration);
    _configurationFuture = future;
    _configurationFutureGeneration = ownerGeneration;
    try {
      await future;
      _ensureOwnerGeneration(ownerGeneration);
    } finally {
      if (identical(_configurationFuture, future)) {
        _configurationFuture = null;
        _configurationFutureGeneration = null;
      }
    }
    if (ownerGeneration == 0 && widget.initialLaunch != null) {
      _systemUIInstance.session.setInitialEvents(
        const <Map<String, dynamic>>[],
      );
    }
    return _configuredSystemHandshake();
  }

  Future<void> _prepareSystemUIGeneration(
    String? rootPayloadSha256,
    int targetGeneration,
  ) async {
    final loader = widget.catalogLoader;
    if (loader == null) return;
    if (rootPayloadSha256 == null || rootPayloadSha256.isEmpty) {
      if (targetGeneration == 0) {
        // Embedded root startup has no signed payload identity. The document
        // already supplied the initial approved registry; later generations
        // must not silently reuse it.
        _pendingCatalog = null;
        _catalogReady = true;
        return;
      }
      throw const PocketCapabilityException(
        'catalog_unavailable',
        'A signed root payload is required before refreshing the app catalog',
      );
    }

    PocketSystemHostCatalog? catalog;
    try {
      catalog = await loader(rootPayloadSha256);
    } catch (error) {
      if (error is PocketCapabilityException) rethrow;
      throw PocketCapabilityException(
        'catalog_unavailable',
        'Unable to load the signed app catalog: $error',
      );
    }
    if (catalog == null ||
        catalog.rootPayloadSha256?.toLowerCase() !=
            rootPayloadSha256.toLowerCase()) {
      throw const PocketCapabilityException(
        'catalog_unavailable',
        'The app catalog does not match the mounted signed root payload',
      );
    }
    _validateCatalog(catalog);
    _pendingCatalog = _PendingSystemHostCatalog(
      generation: targetGeneration,
      catalog: catalog,
    );
    // Keep the old root visible while a later generation is being prepared.
    // Generation 0 has no mounted view yet, so it stays gated until commit.
    if (targetGeneration == 0) _catalogReady = false;
  }

  void _validateCatalog(PocketSystemHostCatalog catalog) {
    if (catalog.systemUI.appId != widget.systemUI.appId) {
      throw const PocketCapabilityException(
        'system_ui_mismatch',
        'The refreshed app catalog selects a different SystemUI package',
      );
    }
    try {
      _validateHostConfiguration(catalog.systemUI, catalog.applications);
    } on Object catch (error) {
      throw PocketCapabilityException(
        'catalog_unavailable',
        'The signed app catalog is invalid: $error',
      );
    }
  }

  void _commitPendingCatalog(int generation) {
    final pending = _pendingCatalog;
    if (pending == null || pending.generation != generation) return;
    final catalog = pending.catalog;
    final mountedHash = _systemUIInstance.session.mountedPayloadSha256;
    if (catalog.rootPayloadSha256 == null ||
        mountedHash == null ||
        catalog.rootPayloadSha256!.toLowerCase() != mountedHash.toLowerCase()) {
      // The session's active package is the final native fact. If it differs
      // from the package that was selected before mount publication, do not
      // expose either registry; the configure gate will remain closed.
      _pendingCatalog = null;
      _catalogGeneration = null;
      _catalogReady = false;
      _trustedApplications.clear();
      _openPlatformSessions?.clear();
      _surfaceAppIds.clear();
      _surfaceHandles.clear();
      return;
    }
    final nextApplications = Map<String, PocketAppConfig>.unmodifiable(
      catalog.applications,
    );
    final nextSurfaceAppIds = <int, String>{};
    final nextSurfaceHandles = <String, int>{};
    for (final entry in catalog.systemUI.compositorSurfaces.entries) {
      nextSurfaceAppIds[entry.value] = entry.key;
      nextSurfaceHandles[entry.key] = entry.value;
    }
    // Apply the new map immediately before the generation-keyed
    // PocketGuestSession rebuild. Its fresh PocketView will therefore call
    // native configureCompositor with this verified map before JS evaluates.
    _systemUIInstance.config = _systemUIInstance.config.copyWith(
      compositorSurfaces: Map<String, int>.unmodifiable(nextSurfaceHandles),
    );
    _trustedApplications
      ..clear()
      ..addAll(nextApplications);
    _surfaceAppIds
      ..clear()
      ..addAll(nextSurfaceAppIds);
    _surfaceHandles
      ..clear()
      ..addAll(nextSurfaceHandles);
    _catalogGeneration = generation;
    _catalogReady = true;
    _pendingCatalog = null;
  }

  Future<void> _ensureCatalogForGeneration(int ownerGeneration) async {
    _ensureOwnerGeneration(ownerGeneration);
    if (_catalogGeneration == ownerGeneration) return;

    final inFlight = _catalogFutureGeneration == ownerGeneration
        ? _catalogFuture
        : null;
    if (inFlight != null) {
      await inFlight;
      _ensureOwnerGeneration(ownerGeneration);
      return;
    }

    // Explicit PocketSystemHost consumers own a static native registry. The
    // dynamic single-host bootstrap supplies a loader and therefore takes the
    // signed-root/catalog path below. Keeping this branch preserves the old
    // public constructor without creating a second update state machine.
    final loader = widget.catalogLoader;
    if (loader == null) {
      _catalogGeneration = ownerGeneration;
      return;
    }

    final rootPayloadSha256 = _systemUIInstance.session.mountedPayloadSha256;
    if (rootPayloadSha256 == null || rootPayloadSha256.isEmpty) {
      if (ownerGeneration == 0) {
        // A host may intentionally run its embedded root while the first
        // signed package is still absent. The bootstrap catalog is already
        // verified in this case; later signed generations must carry a hash
        // and cannot reuse this fallback.
        _catalogGeneration = ownerGeneration;
        return;
      }
      throw const PocketCapabilityException(
        'catalog_unavailable',
        'A signed root payload is required before refreshing the app catalog',
      );
    }

    final future = _refreshCatalog(ownerGeneration, rootPayloadSha256, loader);
    _catalogFuture = future;
    _catalogFutureGeneration = ownerGeneration;
    try {
      await future;
      _ensureOwnerGeneration(ownerGeneration);
    } finally {
      if (identical(_catalogFuture, future)) {
        _catalogFuture = null;
        _catalogFutureGeneration = null;
      }
    }
  }

  Future<void> _refreshCatalog(
    int ownerGeneration,
    String rootPayloadSha256,
    PocketSystemHostCatalogLoader loader,
  ) async {
    PocketSystemHostCatalog? catalog;
    try {
      catalog = await loader(rootPayloadSha256);
    } catch (error) {
      if (error is PocketCapabilityException) rethrow;
      throw PocketCapabilityException(
        'catalog_unavailable',
        'Unable to load the signed app catalog: $error',
      );
    }
    _ensureOwnerGeneration(ownerGeneration);
    if (catalog == null ||
        catalog.rootPayloadSha256?.toLowerCase() !=
            rootPayloadSha256.toLowerCase()) {
      throw const PocketCapabilityException(
        'catalog_unavailable',
        'The app catalog does not match the mounted signed root payload',
      );
    }
    _validateCatalog(catalog);
    _pendingCatalog = _PendingSystemHostCatalog(
      generation: ownerGeneration,
      catalog: catalog,
    );
    _commitPendingCatalog(ownerGeneration);
  }

  Map<String, Set<String>> _parseGrants(Object? rawGrants) {
    if (rawGrants is! List) {
      throw const PocketCapabilityException(
        'invalid_grants',
        'grants must be an array',
      );
    }
    final result = <String, Set<String>>{};
    for (final raw in rawGrants) {
      if (raw is! Map) {
        throw const PocketCapabilityException(
          'invalid_grants',
          'each storage grant must be an object',
        );
      }
      final grant = Map<String, dynamic>.from(raw);
      final appId = _requiredString(grant, 'appId');
      if (appId != widget.systemUI.appId && !_isTrustedApp(appId)) {
        throw PocketCapabilityException(
          'untrusted_app',
          'Storage grant references an app outside the trusted host map: $appId',
        );
      }
      if (result.containsKey(appId)) {
        throw PocketCapabilityException(
          'duplicate_grant',
          'Storage grant is repeated for $appId',
        );
      }
      final rawNamespaces = grant['sharedNamespaces'] ?? const <Object?>[];
      if (rawNamespaces is! List ||
          rawNamespaces.any((value) => value is! String)) {
        throw const PocketCapabilityException(
          'invalid_grants',
          'sharedNamespaces must be an array of strings',
        );
      }
      final namespaces = rawNamespaces.cast<String>();
      for (final namespace in namespaces) {
        if (!_storageNamespacePattern.hasMatch(namespace)) {
          throw PocketCapabilityException(
            'invalid_namespace',
            'Invalid shared storage namespace: $namespace',
          );
        }
      }
      result[appId] = Set<String>.unmodifiable(namespaces);
    }
    return result;
  }

  List<Map<String, dynamic>> _parseInitialEvents(Object? rawEvents) {
    if (rawEvents == null) return const <Map<String, dynamic>>[];
    if (rawEvents is! List || rawEvents.length > 16) {
      throw const PocketCapabilityException(
        'invalid_event',
        'initialEvents must be an array of at most 16 host events',
      );
    }
    final result = <Map<String, dynamic>>[];
    for (final raw in rawEvents) {
      if (raw is! Map) {
        throw const PocketCapabilityException(
          'invalid_event',
          'each initialEvent must be an object',
        );
      }
      final entry = Map<String, dynamic>.from(raw);
      final rawMethod = entry['method'] ?? entry['event'] ?? entry['name'];
      if (rawMethod is! String || rawMethod.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_event',
          'initialEvent method must be a non-empty string',
        );
      }
      final rawParams =
          entry['params'] ?? entry['payload'] ?? const <String, dynamic>{};
      if (rawParams is! Map) {
        throw const PocketCapabilityException(
          'invalid_event',
          'initialEvent params must be an object',
        );
      }
      result.add(<String, dynamic>{
        'method': rawMethod,
        'params': Map<String, dynamic>.from(rawParams),
      });
    }
    return List<Map<String, dynamic>>.unmodifiable(result);
  }

  Future<void> _configureStorage(
    Map<String, Set<String>> grants,
    String signature,
    int ownerGeneration,
  ) async {
    final data = await _getPlatformData();
    if (_disposed || ownerGeneration != _systemUIGeneration) {
      throw const PocketCapabilityException(
        'host_closed',
        'System host closed',
      );
    }
    data.registerApp(
      widget.systemUI.appId,
      sharedNamespaces: grants[widget.systemUI.appId] ?? const <String>{},
    );
    for (final appId in <String>{
      ..._trustedApplications.keys,
      ..._platformApplications.keys,
    }) {
      final platformEntry = _platformCatalogEntries[appId];
      data.registerApp(
        appId,
        sharedNamespaces: grants[appId] ?? const <String>{},
        quotaBytes: platformEntry?.storageQuotaBytes,
      );
    }
    _configurationSignature = signature;
  }

  Future<Map<String, Object?>> _create(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    final appId = _requiredString(params, 'appId');
    final prepareForOpen = params['prepareForOpen'] == true;
    final cacheFirst = params['cacheFirst'] == true;
    final initialEvents = _parseInitialEvents(params['initialEvents']);
    final admittedPermit = await _admitPlatformAppLaunch(
      appId,
      params,
      ownerGeneration,
    );
    final trustedConfig = _trustedApplicationFor(appId);
    if (trustedConfig == null) {
      throw PocketCapabilityException(
        'untrusted_app',
        'App ID is not present in the trusted host map: $appId',
      );
    }
    var admittedConfig = trustedConfig;
    if (params.containsKey('memory')) {
      try {
        final memory = trustedConfig.memoryLimits.admit(
          PocketMemoryLimits.fromJson(params['memory']),
        );
        admittedConfig = trustedConfig.copyWith(memoryLimits: memory);
      } on FormatException catch (error) {
        throw PocketCapabilityException('memory_limit_denied', error.message);
      }
    }
    if (_applications.length + 1 >= widget.maxInstances) {
      throw const PocketCapabilityException(
        'instance_limit',
        'System host reached its configured live instance limit',
      );
    }
    if (_disposed) {
      throw const PocketCapabilityException(
        'host_closed',
        'System host closed',
      );
    }

    final instanceId = 'pocket-app-${++_nextInstanceId}';
    final instance = _RuntimeInstance(
      instanceId: instanceId,
      appId: appId,
      config: admittedConfig,
      isSystemUI: false,
      ownerGeneration: ownerGeneration,
    );
    if (params['viewport'] case final Map<Object?, Object?> rawViewport) {
      _applySimulatedViewport(instance, Map<String, dynamic>.from(rawViewport));
    }
    final recordedConfig = widget.recordings != null
        ? widget.recordings!.attach(admittedConfig)
        : _recordings != null && admittedConfig.recordingFactory == null
        ? _recordings.attach(admittedConfig)
        : admittedConfig;
    final capturedConfig = recordedConfig.diagnostics != null
        ? recordedConfig
        : (widget.diagnostics ?? _diagnostics)?.attach(recordedConfig) ??
              recordedConfig;
    final openPlatformConfig = widget.openPlatform;
    final childConfig = _attachDefaultAudioConfig(
      _attachRuntimeDepsConfig(
        capturedConfig.withPlugins(<PocketPluginFactory>[
          ...capturedConfig.pluginFactories,
          if (openPlatformConfig != null)
            (_) => openPlatformConfig.createChildPlugin(
              sessionStore: _openPlatformSessions,
              isAppAllowed: (targetAppId) => _isOpenPlatformAppAllowed(
                instance,
                ownerGeneration,
                appId,
                targetAppId,
                openPlatformConfig.capability,
              ),
            ),
          (_) => _PlatformProxyPlugin(this, instance, ownerGeneration),
          (captureController) => _PlatformImagesPlugin(
            this,
            instance,
            ownerGeneration,
            instance.session.generation,
            captureController,
          ),
        ]),
        isSystemUI: false,
      ),
    );
    instance.config = childConfig;
    instance.session = PocketSession(config: childConfig)
      ..setInitialEvents(initialEvents);
    _watchBackGestureRegistration(instance);
    instance.observedGeneration = instance.session.generation;
    instance.announcedGeneration = instance.session.generation;
    instance.changeListener = () => _instanceChanged(instance);
    instance.session.addListener(instance.changeListener);
    instance.firstFrame = Completer<void>();
    unawaited(instance.firstFrame!.future.catchError((Object _) {}));
    instance.firstVisibleFrame = Completer<void>();
    unawaited(instance.firstVisibleFrame!.future.catchError((Object _) {}));
    _applications[instanceId] = instance;
    _publishFacts();

    try {
      await instance.session.setForeground(false);
      await instance.session.initialize(
        prepareForOpen: prepareForOpen,
        cacheFirst: cacheFirst,
      );
      await _ensurePostMountPermitValid(
        instance,
        admittedPermit,
        ownerGeneration,
      );
      _verifyMountedPlatformPackage(instance);
      _bindAdmittedLaunchPermit(instance, admittedPermit);
      if (!_isCurrent(instance) ||
          ownerGeneration != _systemUIGeneration ||
          instance.ownerGeneration != _systemUIGeneration) {
        throw const PocketCapabilityException(
          'stale_instance',
          'Runtime instance was removed during startup',
        );
      }
      if (instance.session.failure case final error?) {
        throw PocketCapabilityException(
          _runtimeFailureCode(error, fallback: 'startup_failed'),
          '$error',
        );
      }
      if (mounted) _setHostState(() {});
      if (!_isCurrent(instance) ||
          instance.session.generation != instance.observedGeneration) {
        throw const PocketCapabilityException(
          'stale_instance',
          'Runtime instance changed generation during startup',
        );
      }
      return <String, Object?>{
        'instanceId': instanceId,
        'appId': appId,
        'generation': instance.session.generation,
        if (prepareForOpen) 'preparedForOpen': true,
        if (!instance.session.memoryLimits.isEmpty)
          'memory': instance.session.memoryLimits.toJson(),
      };
    } on Object catch (error) {
      await _closeInstance(
        instance,
        removeFromTree: identical(_applications[instance.instanceId], instance),
      );
      if (error is PocketCapabilityException) rethrow;
      throw PocketCapabilityException(
        _runtimeFailureCode(error, fallback: 'startup_failed'),
        '$error',
      );
    }
  }

  Future<Map<String, Object?>> _appUpdateStatus(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    final appId = _requiredString(params, 'appId');
    final config = _trustedApplicationFor(appId);
    if (config == null) {
      throw const PocketCapabilityException(
        'app_not_installed',
        'target app is not installed',
      );
    }
    final checkLatest = params['checkLatest'] == true;
    final runtime = _applications.values
        .where((candidate) => candidate.appId == appId && !candidate.closing)
        .firstOrNull;
    final facts = await _loadMiniAppBootstrapFacts(config);
    _ensureOwnerGeneration(ownerGeneration);
    final configured = config.updates?.configured == true;
    if (!configured) {
      return _miniAppUpdateStatus(
        config: config,
        facts: facts,
        runtime: runtime,
      );
    }
    final cancellation = _cancellationForPlatformRequest(
      params,
      capability: 'platform.apps.update.status',
      appId: appId,
      ownerGeneration: ownerGeneration,
    );
    PocketUpdateCoordinator? ownedCoordinator;
    Object? error;
    PocketUpdateInspectionView? inspection;
    try {
      if (runtime != null) {
        inspection = await runtime.session.inspectUpdate(
          checkLatest: checkLatest,
          cancellation: cancellation,
        );
      } else {
        ownedCoordinator = await createPocketUpdateCoordinatorFromSpec(appId: config.appId, updateConfig: config.updates,
          metadata: facts.metadata,
          manifest: facts.manifest,
        );
        inspection = await ownedCoordinator?.inspectLatest(
          checkLatest: checkLatest,
          cancellation: cancellation,
        );
      }
    } on Object catch (cause) {
      error = cause;
    } finally {
      ownedCoordinator?.dispose();
      _finishMiniAppUpdateOperation(cancellation);
    }
    _ensureOwnerGeneration(ownerGeneration);
    return _miniAppUpdateStatus(
      config: config,
      facts: facts,
      runtime: runtime,
      inspection: inspection,
      error: error,
    );
  }

  Future<Map<String, Object?>> _appUpdatePrepare(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    final appId = _requiredString(params, 'appId');
    final config = _trustedApplicationFor(appId);
    if (config == null) {
      throw const PocketCapabilityException(
        'app_not_installed',
        'target app is not installed',
      );
    }
    final runtime = _applications.values
        .where((candidate) => candidate.appId == appId && !candidate.closing)
        .firstOrNull;
    final facts = await _loadMiniAppBootstrapFacts(config);
    _ensureOwnerGeneration(ownerGeneration);
    if (config.updates?.configured != true) {
      return _miniAppUpdateStatus(
        config: config,
        facts: facts,
        runtime: runtime,
      );
    }
    final cancellation = _cancellationForPlatformRequest(
      params,
      capability: 'platform.apps.update.prepare',
      appId: appId,
      ownerGeneration: ownerGeneration,
    );
    PocketUpdateCoordinator? ownedCoordinator;
    Object? error;
    PocketUpdateInspectionView? inspection;
    try {
      if (runtime != null) {
        await runtime.session.prepareUpdate(cancellation: cancellation);
        inspection = await runtime.session.inspectUpdate(
          cancellation: cancellation,
        );
      } else {
        ownedCoordinator = await createPocketUpdateCoordinatorFromSpec(appId: config.appId, updateConfig: config.updates,
          metadata: facts.metadata,
          manifest: facts.manifest,
        );
        if (ownedCoordinator == null) {
          throw StateError(
            'configured app updates did not create a coordinator',
          );
        }
        await ownedCoordinator.prepare(cancellation: cancellation);
        inspection = await ownedCoordinator.inspectLatest(
          checkLatest: false,
          cancellation: cancellation,
        );
      }
    } on Object catch (cause) {
      error = cause;
    } finally {
      ownedCoordinator?.dispose();
      _finishMiniAppUpdateOperation(cancellation);
    }
    _ensureOwnerGeneration(ownerGeneration);
    return _miniAppUpdateStatus(
      config: config,
      facts: facts,
      runtime: runtime,
      inspection: inspection,
      error: error,
    );
  }
}
