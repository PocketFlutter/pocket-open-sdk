part of '../pocket_system_host.dart';

extension _PocketSystemHostOpenPlatform on _PocketSystemHostState {
  static const Set<String> _openPlatformSessionSetFields = <String>{
    'appId',
    'appSessionToken',
    'sessionId',
    'policyEpoch',
    'expiresAt',
    'env',
    'audience',
    'appScopedUserId',
    'catalogPolicyVersion',
    'tenantId',
    'grantedScopes',
  };
  static const Set<String> _openPlatformSessionClearFields = <String>{'appId'};
  static const Set<String> _osPermissionInspectFields = <String>{
    'appId',
    'scope',
    'osPermission',
    'request',
    'env',
    'reason',
  };
  static const Set<String> _osPermissionReportFields = <String>{
    'appId',
    'env',
    'scope',
    'osPermission',
    'denied',
    'permanentlyDenied',
    'hostPlatform',
    'reason',
    'auth',
  };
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
    final env = _optionalString(params, 'env');
    if (env != null && env != widget.platformEnv) {
      throw PocketCapabilityException(
        'open_platform_env_mismatch',
        'Runtime session env "$env" does not match host platformEnv "${widget.platformEnv}"',
      );
    }
    final audience = _optionalString(params, 'audience');
    if (audience != null && audience.startsWith('pocket.runtime:')) {
      final expectedAudience =
          'pocket.runtime:$appId:${env ?? widget.platformEnv}';
      if (audience != expectedAudience) {
        throw PocketCapabilityException(
          'open_platform_audience_mismatch',
          'Runtime session audience "$audience" does not match expected "$expectedAudience"',
        );
      }
    }
    final appScopedUserId = _optionalString(params, 'appScopedUserId');
    final catalogPolicyVersion = _optionalString(
      params,
      'catalogPolicyVersion',
    );
    final tenantId = _optionalString(params, 'tenantId');
    Set<String>? grantedScopes;
    final rawGrantedScopes = params['grantedScopes'];
    if (rawGrantedScopes != null) {
      if (rawGrantedScopes is! List ||
          rawGrantedScopes.any(
            (item) => item is! String || item.trim().isEmpty,
          )) {
        throw const PocketCapabilityException(
          'invalid_request',
          'grantedScopes must be a list of non-empty strings',
        );
      }
      grantedScopes = rawGrantedScopes
          .cast<String>()
          .map((item) => item.trim())
          .toSet();
    }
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
      env: env,
      audience: audience,
      appScopedUserId: appScopedUserId,
      catalogPolicyVersion: catalogPolicyVersion,
      tenantId: tenantId,
      grantedScopes: grantedScopes,
    );
    return <String, Object?>{
      'stored': true,
      'appId': appId,
      if (env != null) 'env': env,
      if (audience != null) 'audience': audience,
      if (appScopedUserId != null) 'appScopedUserId': appScopedUserId,
      if (catalogPolicyVersion != null)
        'catalogPolicyVersion': catalogPolicyVersion,
    };
  }

  Future<Map<String, Object?>> _inspectOSPermission(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    final openPlatform = widget.openPlatform;
    final inspector = openPlatform?.inspectOSPermission;
    if (openPlatform == null || inspector == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Native OS permission inspector is not configured',
      );
    }
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    _ensureOnlyOpenPlatformFields(params, _osPermissionInspectFields);
    final appId = _requiredString(params, 'appId');
    if (appId == widget.systemUI.appId || !_isTrustedApp(appId)) {
      throw PocketCapabilityException(
        'untrusted_app',
        'App ID is not present in the trusted host map: $appId',
      );
    }
    final env = _optionalString(params, 'env') ?? widget.platformEnv;
    if (env != widget.platformEnv) {
      throw PocketCapabilityException(
        'open_platform_env_mismatch',
        'OS permission check env "$env" does not match host platformEnv "${widget.platformEnv}"',
      );
    }
    final scope = _optionalString(params, 'scope');
    final osPermission = _optionalString(params, 'osPermission') ?? scope;
    if (osPermission == null || osPermission.isEmpty) {
      throw const PocketCapabilityException(
        'invalid_request',
        'osPermission or scope is required',
      );
    }
    final rawRequest = params['request'];
    if (rawRequest != null && rawRequest is! bool) {
      throw const PocketCapabilityException(
        'invalid_request',
        'request must be a boolean',
      );
    }
    final rawReason = _optionalString(params, 'reason');
    final rawResult = await inspector(
      osPermission,
      appId: appId,
      scope: scope,
      request: rawRequest == true,
    );
    _ensureOwnerGeneration(ownerGeneration);
    return _normalizeOSPermissionDenialPayload(
      rawResult,
      fallbackAppId: appId,
      fallbackEnv: env,
      fallbackScope: scope ?? osPermission,
      fallbackOsPermission: osPermission,
      fallbackReason: rawReason,
    );
  }

  Future<Map<String, Object?>> _reportOSPermission(
    Map<String, dynamic> params,
    int ownerGeneration,
  ) async {
    final openPlatform = widget.openPlatform;
    final store = _openPlatformSessions;
    if (openPlatform == null || store == null) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Open Platform host transport is not configured',
      );
    }
    await _awaitConfigured();
    _ensureOwnerGeneration(ownerGeneration);
    _ensureOnlyOpenPlatformFields(params, _osPermissionReportFields);
    final appId = _requiredString(params, 'appId');
    if (appId == widget.systemUI.appId || !_isTrustedApp(appId)) {
      throw PocketCapabilityException(
        'untrusted_app',
        'App ID is not present in the trusted host map: $appId',
      );
    }
    final env = _optionalString(params, 'env') ?? widget.platformEnv;
    if (env != widget.platformEnv) {
      throw PocketCapabilityException(
        'open_platform_env_mismatch',
        'OS permission report env "$env" does not match host platformEnv "${widget.platformEnv}"',
      );
    }
    final normalized = _normalizeOSPermissionDenialPayload(
      params,
      fallbackAppId: appId,
      fallbackEnv: env,
    );
    final authMode = _optionalString(params, 'auth') ?? 'user';
    if (authMode != 'user' && authMode != 'session') {
      throw const PocketCapabilityException(
        'invalid_request',
        'auth must be user or session',
      );
    }
    final reportBody = <String, Object?>{
      'appId': appId,
      'env': env,
      'scope': normalized['scope'],
      'osPermission': normalized['osPermission'],
      'denied': normalized['denied'],
      'permanentlyDenied': normalized['permanentlyDenied'],
      'hostPlatform': normalized['hostPlatform'],
      if (normalized['reason'] != null) 'reason': normalized['reason'],
    };
    final plugin = authMode == 'session'
        ? openPlatform.createChildPlugin(
            sessionStore: store,
            isAppAllowed: _isTrustedApp,
          )
        : openPlatform.createSystemUIPlugin();
    try {
      return await plugin.dispatchRequest(
        appId: authMode == 'session' ? appId : widget.systemUI.appId,
        params: <String, dynamic>{
          'method': 'POST',
          'path': '/v1/runtime/os-permissions',
          'auth': authMode,
          'body': reportBody,
        },
      );
    } finally {
      await plugin.dispose();
    }
  }

  Map<String, Object?> _normalizeOSPermissionDenialPayload(
    Map<String, dynamic> raw, {
    required String fallbackAppId,
    required String fallbackEnv,
    String? fallbackScope,
    String? fallbackOsPermission,
    String? fallbackReason,
  }) {
    final scope = _optionalString(raw, 'scope') ?? fallbackScope;
    final osPermission =
        _optionalString(raw, 'osPermission') ?? fallbackOsPermission ?? scope;
    if (scope == null || scope.isEmpty || osPermission == null || osPermission.isEmpty) {
      throw const PocketCapabilityException(
        'invalid_request',
        'OSPermissionDenial payload requires non-empty scope and osPermission',
      );
    }
    final denied = raw['denied'];
    final permanentlyDenied = raw['permanentlyDenied'];
    final hostPlatform = _optionalString(raw, 'hostPlatform');
    if (denied is! bool || permanentlyDenied is! bool || hostPlatform == null) {
      throw const PocketCapabilityException(
        'invalid_request',
        'OSPermissionDenial payload requires bool denied, bool permanentlyDenied, and non-empty hostPlatform',
      );
    }
    final reason = _optionalString(raw, 'reason') ?? fallbackReason;
    final status = _optionalString(raw, 'status');
    final granted = raw['granted'] is bool ? raw['granted'] as bool : !denied;
    return <String, Object?>{
      'appId': fallbackAppId,
      'env': fallbackEnv,
      'scope': scope,
      'osPermission': osPermission,
      'denied': denied,
      'permanentlyDenied': permanentlyDenied,
      'hostPlatform': hostPlatform,
      if (reason != null) 'reason': reason,
      if (status != null) 'status': status,
      'granted': granted,
    };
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
