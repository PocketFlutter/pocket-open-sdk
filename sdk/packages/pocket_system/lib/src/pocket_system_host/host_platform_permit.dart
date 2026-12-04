part of '../pocket_system_host.dart';

extension _PocketSystemHostPlatformPermit on _PocketSystemHostState {
  DateTime _platformNow() => (widget.platformClockForTesting ?? DateTime.now)();

  Map<String, Object?> _configuredSystemHandshake() => <String, Object?>{
    'systemInstanceId': _systemInstanceId,
    'generation': _systemUIInstance.session.generation,
    'sessionNonce': _platformSessionNonce,
    'platformEnv': widget.platformEnv,
    'platformChannel': widget.platformChannel,
    if (widget.openPlatform != null)
      'openPlatformCapability': widget.openPlatform!.capability,
  };

  bool _entryMatchesHostPolicy(PocketPlatformCatalogEntry entry) =>
      entry.env == widget.platformEnv &&
      entry.channel == widget.platformChannel;

  void _validatePlatformCatalogNamespaceConflicts(
    PocketPlatformCatalog catalog,
  ) {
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

  void _validatePlatformCatalogConflicts(PocketPlatformCatalog catalog) {
    _validatePlatformCatalogNamespaceConflicts(catalog);
    for (final entry in catalog.applications) {
      if (!_entryMatchesHostPolicy(entry)) {
        throw PocketCapabilityException(
          'platform_catalog_conflict',
          'Platform catalog entry "${entry.appId}" env "${entry.env}" or channel "${entry.channel}" does not match host policy (${widget.platformEnv}/${widget.platformChannel})',
        );
      }
    }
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
    if (!_entryMatchesHostPolicy(entry)) {
      _openPlatformSessions?.clear(appId);
      _platformApplications.remove(appId);
      _platformCatalogEntries.remove(appId);
      throw PocketCapabilityException(
        'launch_permit_invalid',
        'Platform catalog entry "${entry.appId}" does not match host env/channel policy',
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
        expectedSessionNonce: _platformSessionNonce,
        expectedEnv: widget.platformEnv,
        expectedChannel: widget.platformChannel,
        now: _platformNow(),
      );
      _ensureOwnerGeneration(ownerGeneration);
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

  Future<void> _ensurePostMountPermitValid(
    _RuntimeInstance instance,
    PocketLaunchPermit? admittedPermit,
    int ownerGeneration,
  ) async {
    if (!_isPlatformAppId(instance.appId)) return;
    _ensureOwnerGeneration(ownerGeneration);
    if (admittedPermit == null) {
      throw const PocketCapabilityException(
        'launch_permit_required',
        'Third-party app launch requires a signed launchPermit',
      );
    }
    if (admittedPermit.sessionNonce != _platformSessionNonce ||
        admittedPermit.env != widget.platformEnv ||
        admittedPermit.channel != widget.platformChannel) {
      throw const PocketCapabilityException(
        'launch_permit_invalid',
        'Launch permit session challenge or host policy changed during startup',
      );
    }
    if (!admittedPermit.isValidAt(_platformNow())) {
      throw const PocketCapabilityException(
        'launch_permit_expired',
        'Launch permit expired before runtime preparation completed',
      );
    }
    final entry = _platformCatalogEntries[instance.appId];
    if (entry == null) {
      throw PocketCapabilityException(
        'untrusted_app',
        'Third-party app ID is not present in the committed platform catalog: ${instance.appId}',
      );
    }
    if (!_entryMatchesHostPolicy(entry) ||
        entry.releaseId != admittedPermit.releaseId ||
        entry.packageDigest.toLowerCase() !=
            admittedPermit.packageDigest.toLowerCase()) {
      throw const PocketCapabilityException(
        'launch_permit_invalid',
        'Platform catalog entry changed during runtime preparation',
      );
    }
    final policy = _requirePlatformTrustPolicy();
    final store = await _getPlatformCatalogStore();
    _ensureOwnerGeneration(ownerGeneration);
    final revokedTokens = await store.revokedReleases();
    _ensureOwnerGeneration(ownerGeneration);
    if (_isEntryRevoked(entry, revokedTokens) ||
        policy.revokedPackages.contains(entry.packageDigest.toLowerCase())) {
      _openPlatformSessions?.clear(instance.appId);
      _platformApplications.remove(instance.appId);
      throw const PocketCapabilityException(
        'release_revoked',
        'Release has been revoked',
      );
    }
  }

  void _bindAdmittedLaunchPermit(
    _RuntimeInstance instance,
    PocketLaunchPermit? permit,
  ) {
    instance.launchPermitExpiryTimer?.cancel();
    instance.launchPermitExpiryTimer = null;
    instance.admittedLaunchPermit = permit;
    if (permit == null || instance.isSystemUI || !_isCurrent(instance)) {
      return;
    }
    final expiryUtcMs = (permit.notAfter + 1) * 1000;
    final nowUtcMs = _platformNow().toUtc().millisecondsSinceEpoch;
    final delayMs = math.max(1, expiryUtcMs - nowUtcMs);
    instance.launchPermitExpiryTimer = Timer(
      Duration(milliseconds: delayMs),
      () {
        _evictIfPlatformPermitExpired(instance);
      },
    );
  }

  Future<Map<String, Object?>> _renewPlatformAppPermit(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    final appId = _requiredString(params, 'appId');
    final requestedInstanceId = _optionalString(params, 'instanceId');
    if (!_isPlatformAppId(appId)) {
      throw const PocketCapabilityException(
        'invalid_request',
        'system.runtime.renewPermit requires a third-party 3p.* appId',
      );
    }
    final verified = await _admitPlatformAppLaunch(
      appId,
      params,
      ownerGeneration,
    );
    _ensureOwnerGeneration(ownerGeneration);
    final instance = _applications.values
        .where(
          (candidate) =>
              _isCurrent(candidate) &&
              candidate.appId == appId &&
              (requestedInstanceId == null ||
                  candidate.instanceId == requestedInstanceId),
        )
        .firstOrNull;
    if (instance == null) {
      throw const PocketCapabilityException(
        'instance_not_found',
        'Runtime instance does not exist',
      );
    }
    _verifyMountedPlatformPackage(instance);
    _bindAdmittedLaunchPermit(instance, verified!);
    return <String, Object?>{
      'renewed': true,
      'appId': appId,
      'instanceId': instance.instanceId,
      'notAfter': verified.notAfter,
    };
  }

  bool _isInstancePermitInvalidOrExpired(_RuntimeInstance instance) {
    if (instance.isSystemUI || !_isPlatformAppId(instance.appId)) {
      return false;
    }
    final permit = instance.admittedLaunchPermit;
    if (permit == null) return true;
    if (permit.sessionNonce != _platformSessionNonce ||
        permit.env != widget.platformEnv ||
        permit.channel != widget.platformChannel) {
      return true;
    }
    return !permit.isValidAt(_platformNow());
  }

  bool _evictIfPlatformPermitExpired(_RuntimeInstance instance) {
    if (instance.isSystemUI ||
        !_isCurrent(instance) ||
        !_isInstancePermitInvalidOrExpired(instance)) {
      return false;
    }
    final permit = instance.admittedLaunchPermit;
    final policyInvalid =
        permit != null &&
        (permit.sessionNonce != _platformSessionNonce ||
            permit.env != widget.platformEnv ||
            permit.channel != widget.platformChannel);
    final code = policyInvalid ? 'launch_permit_invalid' : 'launch_permit_expired';
    final message = policyInvalid
        ? 'Launch permit no longer matches active host session challenge or policy'
        : 'Launch permit has expired';

    instance.launchPermitExpiryTimer?.cancel();
    instance.launchPermitExpiryTimer = null;
    _openPlatformSessions?.clear(instance.appId);

    final failure = PocketCapabilityException(code, message);
    for (final pending in _pendingRequests.values.toList(growable: false)) {
      if (pending.source.instanceId == instance.instanceId ||
          pending.targetAppId == instance.appId) {
        _finishPendingError(pending, failure);
      }
    }

    if (instance.reportedFailureGeneration != instance.session.generation) {
      instance.reportedFailureGeneration = instance.session.generation;
      if (_isCurrent(_systemUIInstance) &&
          _systemUIInstance.session.controller.isReady) {
        _systemUIInstance.session.controller.send(
          method: 'system.runtime.failed',
          params: <String, dynamic>{
            'instanceId': instance.instanceId,
            'appId': instance.appId,
            'error': <String, Object?>{'code': code, 'message': message},
          },
        );
      }
    }

    unawaited(
      _closeInstance(
        instance,
        removeFromTree: true,
      ).catchError((Object _) {}),
    );
    return true;
  }

  void _ensureActivePlatformInstancePermit(_RuntimeInstance instance) {
    if (instance.isSystemUI || !_isPlatformAppId(instance.appId)) return;
    final permit = instance.admittedLaunchPermit;
    if (!_evictIfPlatformPermitExpired(instance)) return;
    final policyInvalid =
        permit != null &&
        (permit.sessionNonce != _platformSessionNonce ||
            permit.env != widget.platformEnv ||
            permit.channel != widget.platformChannel);
    throw PocketCapabilityException(
      policyInvalid ? 'launch_permit_invalid' : 'launch_permit_expired',
      policyInvalid
          ? 'Launch permit no longer matches active host session challenge or policy'
          : 'Launch permit has expired',
    );
  }

  void _evictExpiredPlatformInstances() {
    if (_disposed || _applications.isEmpty) return;
    for (final instance in _applications.values.toList(growable: false)) {
      _evictIfPlatformPermitExpired(instance);
    }
  }

  void _emitHostLifecycleToSystemUI(String stateName) {
    if (_disposed ||
        !_isCurrent(_systemUIInstance) ||
        !_systemUIInstance.firstFrameReady ||
        _systemUIInstance.session.failure != null ||
        !_systemUIInstance.session.controller.isReady) {
      return;
    }
    _systemUIInstance.session.controller.send(
      method: 'system.host.lifecycle',
      params: <String, dynamic>{
        'state': stateName,
        'resumed': _lifecycleResumed && _hostActive,
        'generation': _systemUIInstance.session.generation,
      },
    );
  }
}
