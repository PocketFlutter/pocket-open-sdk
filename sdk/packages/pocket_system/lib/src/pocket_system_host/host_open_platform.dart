part of '../pocket_system_host.dart';

extension _PocketSystemHostOpenPlatform on _PocketSystemHostState {
  static const Set<String> _openPlatformSessionSetFields = <String>{
    'appId',
    'appSessionToken',
    'sessionId',
    'policyEpoch',
    'expiresAt',
  };
  static const Set<String> _openPlatformSessionClearFields = <String>{'appId'};
  static final RegExp _strictRfc3339Re = RegExp(
    r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})$',
    caseSensitive: false,
  );

  void _ensureOnlyOpenPlatformFields(
    Map<String, dynamic> params,
    Set<String> allowed,
  ) {
    final unexpected = params.keys.where((key) => !allowed.contains(key));
    if (unexpected.isNotEmpty) {
      throw PocketCapabilityException(
        'invalid_request',
        'Unsupported Open Platform session request fields: ${unexpected.join(', ')}',
      );
    }
  }

  Future<Map<String, Object?>> _setOpenPlatformSession(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    final store = _openPlatformSessions;
    if (widget.openPlatform == null || store == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Open Platform host transport is not configured',
      );
    }
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    _ensureOnlyOpenPlatformFields(params, _openPlatformSessionSetFields);
    final appId = _requiredString(params, 'appId');
    if (appId != appId.trim()) {
      throw const PocketCapabilityException(
        'invalid_request',
        'appId must be a trimmed non-empty string',
      );
    }
    if (appId == widget.systemUI.appId || !_isTrustedApp(appId)) {
      throw PocketCapabilityException(
        'untrusted_app',
        'App ID is not present in the trusted host map: $appId',
      );
    }
    if (_isPlatformAppId(appId)) {
      final entry = _platformCatalogEntries[appId];
      final trustProvider = widget.platformTrust;
      if (entry == null ||
          (trustProvider != null &&
              trustProvider().revokedPackages.contains(
                entry.packageDigest.toLowerCase(),
              ))) {
        store.clear(appId);
        _platformApplications.remove(appId);
        throw const PocketCapabilityException(
          'release_revoked',
          'Release has been revoked',
        );
      }
    }
    final appSessionToken = _requiredString(params, 'appSessionToken');
    final sessionId = _optionalString(params, 'sessionId');
    final rawPolicyEpoch = params['policyEpoch'];
    final int? policyEpoch;
    if (rawPolicyEpoch == null) {
      policyEpoch = null;
    } else if (rawPolicyEpoch is num &&
        rawPolicyEpoch.isFinite &&
        rawPolicyEpoch >= 0 &&
        rawPolicyEpoch == rawPolicyEpoch.truncateToDouble()) {
      policyEpoch = rawPolicyEpoch.toInt();
    } else {
      throw const PocketCapabilityException(
        'invalid_request',
        'policyEpoch must be a non-negative integer',
      );
    }
    final rawExpiresAt = _optionalString(params, 'expiresAt');
    final DateTime? expiresAt;
    if (rawExpiresAt == null) {
      expiresAt = null;
    } else {
      final trimmedExpiresAt = rawExpiresAt.trim();
      if (trimmedExpiresAt != rawExpiresAt ||
          !_strictRfc3339Re.hasMatch(trimmedExpiresAt)) {
        throw const PocketCapabilityException(
          'invalid_request',
          'expiresAt must be an RFC-3339 timestamp with explicit timezone offset',
        );
      }
      expiresAt = DateTime.tryParse(trimmedExpiresAt);
      if (expiresAt == null) {
        throw const PocketCapabilityException(
          'invalid_request',
          'expiresAt must be a valid RFC-3339 timestamp',
        );
      }
    }
    store.setSession(
      appId: appId,
      appSessionToken: appSessionToken,
      sessionId: sessionId,
      policyEpoch: policyEpoch,
      expiresAt: expiresAt,
    );
    return <String, Object?>{'stored': true, 'appId': appId};
  }

  Future<Map<String, Object?>> _clearOpenPlatformSession(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    final store = _openPlatformSessions;
    if (widget.openPlatform == null || store == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Open Platform host transport is not configured',
      );
    }
    _ensureOwnerGeneration(ownerGeneration);
    _ensureOnlyOpenPlatformFields(params, _openPlatformSessionClearFields);
    final appId = _optionalString(params, 'appId');
    if (appId != null && appId != appId.trim()) {
      throw const PocketCapabilityException(
        'invalid_request',
        'appId must be a trimmed non-empty string',
      );
    }
    final count = store.clear(appId);
    return <String, Object?>{'cleared': true, 'count': count};
  }

  bool _isOpenPlatformAppAllowed(
    _RuntimeInstance instance,
    int ownerGeneration,
    String appId,
    String targetAppId,
    String openPlatformCapability,
  ) {
    if (!_isCurrent(instance) ||
        _systemUIInstance.session.failure != null ||
        ownerGeneration != _systemUIGeneration ||
        instance.ownerGeneration != _systemUIGeneration ||
        targetAppId != appId ||
        !_isTrustedApp(targetAppId)) {
      return false;
    }
    if (_evictIfPlatformPermitExpired(instance)) {
      return false;
    }
    if (_isPlatformAppId(targetAppId)) {
      final appConfig = _platformApplications[targetAppId];
      final entry = _platformCatalogEntries[targetAppId];
      if (appConfig == null || entry == null) return false;
      if (!(appConfig.capabilityCeiling?.contains(openPlatformCapability) ??
          false)) {
        return false;
      }
      final trustProvider = widget.platformTrust;
      if (trustProvider != null &&
          trustProvider().revokedPackages.contains(
            entry.packageDigest.toLowerCase(),
          )) {
        _openPlatformSessions?.clear(targetAppId);
        return false;
      }
    }
    return true;
  }
}
