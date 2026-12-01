part of '../pocket_system_host.dart';

const PocketGuestSecurityPolicy _platformThirdPartyGuestSecurity =
    PocketGuestSecurityPolicy(
      hardenBuiltins: true,
      maxNodes: 20000,
      maxDrawOps: 50000,
    );

const PocketMemoryLimits _defaultPlatformThirdPartyMemoryLimits =
    PocketMemoryLimits(
      heapLimitBytes: 64 * 1024 * 1024,
      maxPakBytes: 64 * 1024 * 1024,
    );

const Set<String> _platformEssentialCapabilities = <String>{
  'text.glyphs.baked',
  'text.layout.native',
  'input.touch',
  'display.viewport.live',
  'runtime.info',
};

const Set<String> _platformForbiddenThirdPartyCapabilities = <String>{
  'runtime.worker',
  'net.http',
};

extension _PocketSystemHostPlatformCatalog on _PocketSystemHostState {
  PocketAppConfig? _trustedApplicationFor(String appId) =>
      _trustedApplications[appId] ?? _platformApplications[appId];

  bool _isTrustedApp(String appId) =>
      _trustedApplications.containsKey(appId) ||
      _platformApplications.containsKey(appId);

  bool _isPlatformAppId(String appId) =>
      appId.startsWith('3p.') || _platformCatalogEntries.containsKey(appId);

  PocketTrustPolicy _requirePlatformTrustPolicy() {
    final trustProvider = widget.platformTrust;
    if (trustProvider == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Platform trust policy is not configured on PocketSystemHost',
      );
    }
    return trustProvider();
  }

  Future<PocketPlatformCatalogStore> _getPlatformCatalogStore() async {
    final injected = widget.platformCatalogStore;
    if (injected != null) return injected;
    final resolved = _resolvedPlatformCatalogStore;
    if (resolved != null) return resolved;
    final inFlight = _platformCatalogStoreFuture;
    if (inFlight != null) return inFlight;
    final future = () async {
      final supportDirectory = await getApplicationSupportDirectory();
      if (_disposed) {
        throw const PocketCapabilityException(
          'host_closed',
          'System host closed',
        );
      }
      final store = PocketPlatformCatalogStore(
        Directory('${supportDirectory.path}/pocket-platform-catalog'),
      );
      _resolvedPlatformCatalogStore = store;
      return store;
    }();
    _platformCatalogStoreFuture = future;
    return future;
  }

  PocketAppConfig _buildPlatformAppConfig(
    PocketPlatformCatalogEntry entry,
    PocketTrustPolicy policy,
  ) {
    final matchingKeys = policy.releaseKeys
        .where((key) => key.keyId == entry.releaseKeyId)
        .toList(growable: false);
    if (matchingKeys.length != 1) {
      throw PocketCapabilityException(
        'platform_catalog_key_unknown',
        'Platform catalog entry ${entry.appId} references unknown releaseKeyId ${entry.releaseKeyId}',
      );
    }
    final releaseKey = matchingKeys.single;
    final baseUri = Uri.tryParse(entry.packageBaseUrl);
    if (baseUri == null ||
        !baseUri.hasScheme ||
        baseUri.host.isEmpty ||
        (baseUri.scheme != 'https' && baseUri.scheme != 'http')) {
      throw PocketCapabilityException(
        'platform_catalog_uri',
        'Platform catalog entry ${entry.appId} has invalid packageBaseUrl: ${entry.packageBaseUrl}',
      );
    }
    final debugHosts = <String>{
      ...?widget.systemUI.updates?.debugHttpHosts,
      if (widget.platformCatalogBaseUrlAllowHttp) baseUri.host,
    };
    if (baseUri.scheme == 'http' &&
        !widget.platformCatalogBaseUrlAllowHttp &&
        !debugHosts.contains(baseUri.host) &&
        baseUri.host != '127.0.0.1' &&
        baseUri.host != 'localhost' &&
        baseUri.host != '10.0.2.2') {
      throw PocketCapabilityException(
        'platform_catalog_uri',
        'Platform catalog entry ${entry.appId} requires https packageBaseUrl',
      );
    }
    final hostVersion =
        (widget.systemUI.updates?.hostVersion.isNotEmpty ?? false)
        ? widget.systemUI.updates!.hostVersion
        : '0.1.0';
    final updates = PocketUpdateConfig(
      baseUrl: entry.packageBaseUrl,
      hostVersion: hostVersion,
      packageVersion: entry.channel,
      keyId: entry.releaseKeyId,
      publicKey: base64Encode(releaseKey.publicKey),
      debugHttpHosts: debugHosts.toList(growable: false),
    );
    final ceiling = Set<String>.unmodifiable(
      <String>{
        ...entry.capabilityCeiling,
        ..._platformEssentialCapabilities,
      }..removeAll(_platformForbiddenThirdPartyCapabilities),
    );
    final memoryLimits = widget.systemUI.memoryLimits.isEmpty
        ? _defaultPlatformThirdPartyMemoryLimits
        : widget.systemUI.memoryLimits;
    final config = PocketAppConfig.remote(
      appId: entry.appId,
      updates: updates,
      runtimeAbi: entry.abi,
      minBuild: math.max(entry.minBuild, entry.buildNo),
      capabilityCeiling: ceiling,
      guestSecurity: _platformThirdPartyGuestSecurity,
      disallowWorker: true,
      memoryLimits: memoryLimits,
    );
    final openPlatform = widget.openPlatform;
    if (openPlatform != null && ceiling.contains(openPlatform.capability)) {
      return config.copyWith(
        additionalCapabilities: <String>{openPlatform.capability},
      );
    }
    return config;
  }

  bool _isEntryRevoked(
    PocketPlatformCatalogEntry entry,
    Set<String> revokedTokens,
  ) =>
      revokedTokens.contains(entry.releaseId) ||
      revokedTokens.contains(entry.appId) ||
      revokedTokens.contains(entry.packageDigest.toLowerCase()) ||
      revokedTokens.contains(entry.packageDigest);

  void _syncSystemUICompositorSurfaces() {
    final surfaces = Map<String, int>.unmodifiable(_surfaceHandles);
    _systemUIInstance.config = _systemUIInstance.config.copyWith(
      compositorSurfaces: surfaces,
    );
    if (mounted) _setHostState(() {});
  }

  Future<void> _hydratePersistedPlatformCatalog() async {
    if (_disposed || widget.platformTrust == null) return;
    final store = await _getPlatformCatalogStore();
    if (_disposed) return;
    final persistedEpoch = await store.currentEpoch();
    final persistedCatalog = await store.current();
    final revokedTokens = await store.revokedReleases();
    if (_disposed) return;
    if (persistedEpoch > _platformCatalogEpoch) {
      _platformCatalogEpoch = persistedEpoch;
    }
    if (persistedCatalog == null ||
        _platformCatalogEntries.isNotEmpty ||
        persistedCatalog.epoch < _platformCatalogEpoch) {
      return;
    }
    final policy = _requirePlatformTrustPolicy();
    var addedSurfaces = false;
    for (final entry in persistedCatalog.applications) {
      if (_isEntryRevoked(entry, revokedTokens) ||
          policy.revokedPackages.contains(entry.packageDigest.toLowerCase()) ||
          entry.appId == widget.systemUI.appId ||
          _trustedApplications.containsKey(entry.appId) ||
          !entry.appId.startsWith('3p.')) {
        continue;
      }
      _platformApplications[entry.appId] = _buildPlatformAppConfig(
        entry,
        policy,
      );
      _platformCatalogEntries[entry.appId] = entry;
      if (!_surfaceHandles.containsKey(entry.appId)) {
        final handle = _allocateCompositorHandle();
        if (handle >= 2) {
          _surfaceHandles[entry.appId] = handle;
          _surfaceAppIds[handle] = entry.appId;
          addedSurfaces = true;
        }
      }
    }
    if (addedSurfaces) {
      _syncSystemUICompositorSurfaces();
    }
  }

  Future<void> _clearPlatformPackageActivation(
    String appId, {
    String? namespace,
  }) async {
    try {
      final supportDirectory = await getApplicationSupportDirectory();
      final resolvedNamespace =
          namespace ??
          _platformApplications[appId]?.updates?.namespace ??
          'default';
      final packageRoot = Directory(
        '${supportDirectory.path}/pocket-packages/$appId/$resolvedNamespace',
      );
      final packageStore = PocketPackageStore(
        packageRoot,
        archiveExtractor: extractPocketNativeArchive,
      ).scoped(appId);
      await packageStore.clearActivation();
    } on Object {
      // Best-effort disk pointer cleanup on revocation.
    }
  }

  void _validatePlatformCatalogConflicts(PocketPlatformCatalog catalog) {
    for (final entry in catalog.applications) {
      if (entry.appId == widget.systemUI.appId ||
          _trustedApplications.containsKey(entry.appId) ||
          !entry.appId.startsWith('3p.')) {
        throw PocketCapabilityException(
          'platform_catalog_conflict',
          'Platform catalog entry "${entry.appId}" conflicts with 1p or SystemUI namespace',
        );
      }
    }
  }

  int _allocateCompositorHandle() {
    final used = _surfaceHandles.values.toSet();
    for (var handle = 2; handle <= 63; handle++) {
      if (!used.contains(handle)) return handle;
    }
    return 0;
  }

  Future<Map<String, Object?>> _commitPlatformCatalog(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) {
    final task = _platformCatalogCommitQueue
        .catchError((Object _) {})
        .then((_) => _runCommitPlatformCatalog(params, ownerGeneration));
    _platformCatalogCommitQueue = task.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    return task;
  }

  Future<Map<String, Object?>> _runCommitPlatformCatalog(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    final policy = _requirePlatformTrustPolicy();
    final envelopeBase64 = _requiredString(params, 'envelope');
    final Uint8List envelopeBytes;
    try {
      envelopeBytes = Uint8List.fromList(base64.decode(envelopeBase64));
    } on FormatException catch (error) {
      throw PocketCapabilityException(
        'platform_catalog_encoding',
        'Invalid base64 platform catalog envelope: $error',
      );
    }

    // Also inspect raw payload appIds before full parsing so any conflict with
    // SystemUI or 1p appIds reports platform_catalog_conflict deterministically.
    try {
      final rawEnvelope = jsonDecode(utf8.decode(envelopeBytes));
      if (rawEnvelope is Map && rawEnvelope['payload'] is String) {
        final rawPayload = jsonDecode(
          utf8.decode(base64.decode(rawEnvelope['payload'] as String)),
        );
        if (rawPayload is Map && rawPayload['applications'] is List) {
          for (final item in rawPayload['applications'] as List) {
            if (item is Map && item['appId'] is String) {
              final rawAppId = item['appId'] as String;
              if (rawAppId == widget.systemUI.appId ||
                  _trustedApplications.containsKey(rawAppId) ||
                  !rawAppId.startsWith('3p.')) {
                throw PocketCapabilityException(
                  'platform_catalog_conflict',
                  'Platform catalog entry "$rawAppId" conflicts with 1p or SystemUI namespace',
                );
              }
            }
          }
        }
      }
    } on PocketCapabilityException {
      rethrow;
    } on Object {
      // Delegate structural/encoding errors to PocketSignedPlatformCatalog.fromBytes.
    }

    final PocketSignedPlatformCatalog signed;
    try {
      signed = PocketSignedPlatformCatalog.fromBytes(envelopeBytes);
    } on PocketTrustException catch (error) {
      throw PocketCapabilityException(error.code, error.message);
    }
    _validatePlatformCatalogConflicts(signed.catalog);

    final store = await _getPlatformCatalogStore();
    _ensureOwnerGeneration(ownerGeneration);
    final PocketPlatformCatalog verified;
    try {
      verified = await store.install(signed, policy);
    } on PocketTrustException catch (error) {
      throw PocketCapabilityException(error.code, error.message);
    }
    _ensureOwnerGeneration(ownerGeneration);
    _validatePlatformCatalogConflicts(verified);

    final revokedInStore = await store.revokedReleases();
    _ensureOwnerGeneration(ownerGeneration);

    final previousPlatformApps = Map<String, PocketAppConfig>.from(
      _platformApplications,
    );
    final previousEntries = Map<String, PocketPlatformCatalogEntry>.from(
      _platformCatalogEntries,
    );
    final skippedRevokedAppIds = <String>{};
    final nextApps = <String, PocketAppConfig>{};
    final nextEntries = <String, PocketPlatformCatalogEntry>{};
    for (final entry in verified.applications) {
      if (_isEntryRevoked(entry, revokedInStore)) {
        skippedRevokedAppIds.add(entry.appId);
        continue;
      }
      nextApps[entry.appId] = _buildPlatformAppConfig(entry, policy);
      nextEntries[entry.appId] = entry;
    }

    _platformApplications
      ..clear()
      ..addAll(nextApps);
    _platformCatalogEntries
      ..clear()
      ..addAll(nextEntries);
    _platformCatalogEpoch = verified.epoch;
    final openPlatformCapability = widget.openPlatform?.capability;
    final clearedSessionAppIds = <String>{
      ...previousPlatformApps.keys.toSet().difference(nextApps.keys.toSet()),
      ...skippedRevokedAppIds,
    };
    for (final entry in nextEntries.entries) {
      final appId = entry.key;
      final prevEntry = previousEntries[appId];
      if (prevEntry == null) continue;
      final prevConfig = previousPlatformApps[appId];
      final nextConfig = nextApps[appId];
      final prevHasOpenPlatform =
          openPlatformCapability != null &&
          (prevConfig?.capabilityCeiling?.contains(openPlatformCapability) ??
              false);
      final nextHasOpenPlatform =
          openPlatformCapability != null &&
          (nextConfig?.capabilityCeiling?.contains(openPlatformCapability) ??
              false);
      if (prevEntry.releaseId != entry.value.releaseId ||
          prevEntry.packageDigest.toLowerCase() !=
              entry.value.packageDigest.toLowerCase() ||
          prevHasOpenPlatform != nextHasOpenPlatform) {
        clearedSessionAppIds.add(appId);
      }
    }
    for (final removedId in clearedSessionAppIds) {
      _openPlatformSessions?.clear(removedId);
    }

    final removedAppIds = <String>{
      for (final id in <String>{
        ...previousPlatformApps.keys,
        ...previousEntries.keys,
        ...skippedRevokedAppIds,
        ..._surfaceHandles.keys,
        for (final instance in _applications.values)
          if (!instance.closing &&
              instance.instanceId != _systemUIInstance.instanceId)
            instance.appId,
      })
        if (!nextApps.containsKey(id) &&
            id != widget.systemUI.appId &&
            !_trustedApplications.containsKey(id) &&
            id.startsWith('3p.'))
          id,
    };

    if (removedAppIds.isNotEmpty) {
      const revokedError = PocketCapabilityException(
        'release_revoked',
        'Release has been revoked',
      );
      const removedError = PocketCapabilityException(
        'untrusted_app',
        'Third-party app removed from platform catalog',
      );
      for (final pending in _pendingRequests.values.toList(growable: false)) {
        if ((pending.targetAppId != null &&
                removedAppIds.contains(pending.targetAppId)) ||
            removedAppIds.contains(pending.source.appId)) {
          final matchedId =
              pending.targetAppId != null &&
                  removedAppIds.contains(pending.targetAppId)
              ? pending.targetAppId!
              : pending.source.appId;
          _finishPendingError(
            pending,
            skippedRevokedAppIds.contains(matchedId)
                ? revokedError
                : removedError,
          );
        }
      }
    }

    final closedInstanceIds = <String>[];
    if (removedAppIds.isNotEmpty) {
      final matchingInstances = _applications.values
          .where(
            (instance) =>
                !instance.closing &&
                instance.instanceId != _systemUIInstance.instanceId &&
                removedAppIds.contains(instance.appId),
          )
          .toList(growable: false);
      for (final instance in matchingInstances) {
        closedInstanceIds.add(instance.instanceId);
        await _closeInstance(instance, removeFromTree: true);
      }
      _ensureOwnerGeneration(ownerGeneration);
    }

    for (final removedId in removedAppIds) {
      if (removedId == widget.systemUI.appId ||
          _trustedApplications.containsKey(removedId)) {
        continue;
      }
      final removedHandle = _surfaceHandles.remove(removedId);
      if (removedHandle != null && _surfaceAppIds[removedHandle] == removedId) {
        _surfaceAppIds.remove(removedHandle);
      }
    }

    for (final appId in nextApps.keys) {
      if (!_surfaceHandles.containsKey(appId)) {
        final handle = _allocateCompositorHandle();
        if (handle >= 2) {
          _surfaceHandles[appId] = handle;
          _surfaceAppIds[handle] = appId;
        }
      }
    }
    _syncSystemUICompositorSurfaces();

    final data = await _getPlatformData();
    _ensureOwnerGeneration(ownerGeneration);
    for (final entry in nextEntries.values) {
      data.registerApp(entry.appId, quotaBytes: entry.storageQuotaBytes);
    }

    final appIds = nextApps.keys.toList(growable: false);
    final compositorSurfaces = <String, int>{
      for (final id in appIds)
        if (_surfaceHandles[id] != null) id: _surfaceHandles[id]!,
    };
    return <String, Object?>{
      'epoch': verified.epoch,
      'appIds': appIds,
      'removedAppIds': removedAppIds.toList(growable: false),
      'closedInstanceIds': closedInstanceIds,
      'compositorSurfaces': compositorSurfaces,
    };
  }

  Future<Map<String, Object?>> _revokePlatformRelease(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    _ensureOwnerGeneration(ownerGeneration);
    final appId = _optionalString(params, 'appId');
    final releaseId = _optionalString(params, 'releaseId');
    final packageDigest = _optionalString(params, 'packageDigest');
    final permitDenial = params['permitDenial'] == true;
    if (appId == null && releaseId == null && packageDigest == null) {
      throw const PocketCapabilityException(
        'invalid_request',
        'system.runtime.revoke requires appId, releaseId, or packageDigest',
      );
    }
    final store = await _getPlatformCatalogStore();
    _ensureOwnerGeneration(ownerGeneration);
    await _hydratePersistedPlatformCatalog();
    _ensureOwnerGeneration(ownerGeneration);

    final normalizedDigest = packageDigest?.toLowerCase();
    final matchingEntries = <PocketPlatformCatalogEntry>[
      for (final entry in _platformCatalogEntries.values)
        if ((appId != null && entry.appId == appId) ||
            (releaseId != null && entry.releaseId == releaseId) ||
            (normalizedDigest != null &&
                entry.packageDigest.toLowerCase() == normalizedDigest))
          entry,
    ];

    final persistAppId = appId != null && !(permitDenial && releaseId != null);
    final tokensToPersist = <String>{
      if (releaseId != null) releaseId,
      if (persistAppId) appId,
      if (normalizedDigest != null) normalizedDigest,
      if (persistAppId && releaseId == null && normalizedDigest == null)
        for (final entry in matchingEntries) ...<String>[
          entry.releaseId,
          entry.packageDigest.toLowerCase(),
        ],
    };

    for (final token in tokensToPersist) {
      try {
        await store.revokeRelease(token);
      } on PocketTrustException catch (error) {
        throw PocketCapabilityException(error.code, error.message);
      }
    }
    _ensureOwnerGeneration(ownerGeneration);

    final revokedAppIds = <String>{
      if (appId != null) appId,
      for (final entry in matchingEntries) entry.appId,
    };

    final namespacesByAppId = <String, String?>{};
    for (final revokedAppId in revokedAppIds) {
      _openPlatformSessions?.clear(revokedAppId);
      final existingConfig = _platformApplications.remove(revokedAppId);
      namespacesByAppId[revokedAppId] = existingConfig?.updates?.namespace;
    }
    for (final entry in namespacesByAppId.entries) {
      await _clearPlatformPackageActivation(
        entry.key,
        namespace: entry.value,
      );
    }
    _ensureOwnerGeneration(ownerGeneration);

    const revokedError = PocketCapabilityException(
      'release_revoked',
      'Release has been revoked',
    );
    for (final pending in _pendingRequests.values.toList(growable: false)) {
      if ((pending.targetAppId != null &&
              revokedAppIds.contains(pending.targetAppId)) ||
          revokedAppIds.contains(pending.source.appId)) {
        _finishPendingError(pending, revokedError);
      }
    }

    final affectedAppIds = <String>{
      for (final id in revokedAppIds)
        if (id != widget.systemUI.appId &&
            !_trustedApplications.containsKey(id) &&
            _isPlatformAppId(id))
          id,
    };
    final matchingInstances = _applications.values
        .where(
          (instance) =>
              !instance.closing &&
              instance.instanceId != _systemUIInstance.instanceId &&
              affectedAppIds.contains(instance.appId),
        )
        .toList(growable: false);

    final closedInstanceIds = <String>[];
    for (final instance in matchingInstances) {
      closedInstanceIds.add(instance.instanceId);
      await _closeInstance(instance, removeFromTree: true);
    }
    _ensureOwnerGeneration(ownerGeneration);

    final revokedTokens = <String>[
      if (releaseId != null) releaseId,
      for (final entry in matchingEntries)
        if (entry.releaseId != releaseId) entry.releaseId,
      for (final id in revokedAppIds) id,
      if (normalizedDigest != null) normalizedDigest,
    ];
    final uniqueRevokedTokens = <String>[];
    final seenTokens = <String>{};
    for (final token in revokedTokens) {
      if (seenTokens.add(token)) uniqueRevokedTokens.add(token);
    }

    if (_isCurrent(_systemUIInstance) &&
        _systemUIInstance.session.controller.isReady) {
      _systemUIInstance.session.controller.send(
        method: 'platform.revoked',
        params: <String, dynamic>{
          if (appId != null) 'appId': appId,
          'appIds': affectedAppIds.toList(growable: false),
          if (permitDenial && appId != null && affectedAppIds.contains(appId))
            'permitDenialAppId': appId,
          if (releaseId != null) 'releaseId': releaseId,
          if (normalizedDigest != null) 'packageDigest': normalizedDigest,
          'revoked': uniqueRevokedTokens,
          'instanceIds': closedInstanceIds,
        },
      );
    }

    return <String, Object?>{
      'revoked': uniqueRevokedTokens,
      'closedInstanceIds': closedInstanceIds,
    };
  }

  Future<PocketLaunchPermit?> _admitPlatformAppLaunch(
    String appId,
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    if (!_isPlatformAppId(appId)) return null;
    final policy = _requirePlatformTrustPolicy();
    await _hydratePersistedPlatformCatalog();
    _ensureOwnerGeneration(ownerGeneration);
    final store = await _getPlatformCatalogStore();
    _ensureOwnerGeneration(ownerGeneration);
    final revokedTokens = await store.revokedReleases();
    _ensureOwnerGeneration(ownerGeneration);
    final entry = _platformCatalogEntries[appId];
    if (entry == null) {
      if (revokedTokens.contains(appId)) {
        throw const PocketCapabilityException(
          'release_revoked',
          'Release has been revoked',
        );
      }
      throw PocketCapabilityException(
        'untrusted_app',
        'Third-party app ID is not present in the committed platform catalog: $appId',
      );
    }
    if (_isEntryRevoked(entry, revokedTokens) ||
        policy.revokedPackages.contains(entry.packageDigest.toLowerCase())) {
      _openPlatformSessions?.clear(appId);
      _platformApplications.remove(appId);
      throw const PocketCapabilityException(
        'release_revoked',
        'Release has been revoked',
      );
    }
    final rawPermit = params['launchPermit'];
    if (rawPermit is! String || rawPermit.trim().isEmpty) {
      throw const PocketCapabilityException(
        'launch_permit_required',
        'Third-party app launch requires a signed launchPermit',
      );
    }
    final Uint8List permitBytes;
    try {
      permitBytes = Uint8List.fromList(base64.decode(rawPermit));
    } on FormatException catch (error) {
      throw PocketCapabilityException(
        'launch_permit_invalid',
        'Invalid base64 launchPermit: $error',
      );
    }
    final PocketSignedLaunchPermit signedPermit;
    try {
      signedPermit = PocketSignedLaunchPermit.fromBytes(permitBytes);
      final minPolicyEpoch = math.max(policy.epoch, _platformCatalogEpoch);
      final verified = await signedPermit.verify(
        policy: policy,
        expectedAppId: appId,
        expectedPackageDigest: entry.packageDigest,
        minPolicyEpoch: minPolicyEpoch,
      );
      if (verified.releaseId != entry.releaseId) {
        throw const PocketCapabilityException(
          'launch_permit_invalid',
          'Launch permit releaseId does not match platform catalog entry',
        );
      }
      if (verified.env != entry.env || verified.channel != entry.channel) {
        throw const PocketCapabilityException(
          'launch_permit_invalid',
          'Launch permit env or channel does not match platform catalog entry',
        );
      }
      if (revokedTokens.contains(verified.releaseId) ||
          revokedTokens.contains(verified.appId) ||
          revokedTokens.contains(verified.packageDigest.toLowerCase()) ||
          policy.revokedPackages.contains(
            verified.packageDigest.toLowerCase(),
          )) {
        _openPlatformSessions?.clear(appId);
        _platformApplications.remove(appId);
        throw const PocketCapabilityException(
          'release_revoked',
          'Release has been revoked',
        );
      }
      return verified;
    } on PocketTrustException catch (error) {
      if (error.code == 'release_revoked') {
        _openPlatformSessions?.clear(appId);
        _platformApplications.remove(appId);
      }
      throw PocketCapabilityException(error.code, error.message);
    }
  }

  void _verifyMountedPlatformPackage(_RuntimeInstance instance) {
    if (!_isPlatformAppId(instance.appId)) return;
    final entry = _platformCatalogEntries[instance.appId];
    if (entry == null) {
      throw PocketCapabilityException(
        'untrusted_app',
        'Third-party app ID is not present in the committed platform catalog: ${instance.appId}',
      );
    }
    final active = instance.session.active;
    if (active == null) {
      throw const PocketCapabilityException(
        'launch_permit_digest_mismatch',
        'Mounted package is missing for admitted third-party platform app',
      );
    }
    final mountedDigest =
        (instance.session.mountedPayloadSha256 ??
                crypto.sha256.convert(active.manifestPayloadBytes).toString())
            .toLowerCase();
    if (mountedDigest != entry.packageDigest.toLowerCase()) {
      throw const PocketCapabilityException(
        'launch_permit_digest_mismatch',
        'Mounted package digest does not match admitted platform catalog and launch permit digest',
      );
    }
    if (active.build != entry.buildNo) {
      throw PocketCapabilityException(
        'launch_permit_invalid',
        'Mounted package build ${active.build} does not match catalog entry buildNo ${entry.buildNo}',
      );
    }
    final manifest = active.guestManifest;
    if (instance.config.disallowWorker &&
        (active.worker != null ||
            manifest.declaredCapabilities.contains('runtime.worker') ||
            manifest.declaredCapabilities.contains('net.http'))) {
      throw const PocketCapabilityException(
        'third_party_worker_disabled',
        'Third-party apps cannot declare worker or network capabilities',
      );
    }
  }
}
