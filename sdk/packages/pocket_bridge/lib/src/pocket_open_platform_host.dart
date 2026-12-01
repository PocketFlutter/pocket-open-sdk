import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart' show immutable;

import 'pocket_host.dart';
import 'pocket_open_platform_plugin.dart';

/// Bounded, TTL-aware in-memory vault for child app Open Platform session
/// tokens.
///
/// Entries are evicted in least-recently-used order when [maxEntries] is
/// reached. Expired entries are lazily removed on [containsApp] and
/// [tokenFor], so [length] reflects the number of currently stored entries
/// prior to lazy expiration.
final class PocketOpenPlatformSessionStore {
  PocketOpenPlatformSessionStore({
    this.maxEntries = 64,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (maxEntries <= 0 || maxEntries > maxEntriesLimit) {
      throw ArgumentError.value(
        maxEntries,
        'maxEntries',
        'must be in 1..$maxEntriesLimit',
      );
    }
  }

  static const int maxAppSessionTokenBytes = 4096;
  static const int maxSessionIdLength = 256;
  static const int maxEntriesLimit = 1024;

  static final RegExp _bearerTokenRe = RegExp(r'^[\x21-\x7e]+$');
  static final RegExp _controlCharRe = RegExp(r'[\x00-\x1f\x7f]');

  final int maxEntries;
  final DateTime Function() _clock;
  final LinkedHashMap<String, _CachedOpenPlatformSession> _entries =
      LinkedHashMap<String, _CachedOpenPlatformSession>();

  /// Number of entries currently stored in the vault (expired entries are
  /// lazily evicted on [containsApp] and [tokenFor]).
  int get length => _entries.length;

  /// Whether [appId] currently has a non-expired session token in the vault.
  bool containsApp(String appId) {
    final entry = _entries[appId];
    if (entry == null) return false;
    if (_isExpired(entry)) {
      _entries.remove(appId);
      return false;
    }
    return true;
  }

  /// Stores or replaces the Open Platform session token for [appId].
  void setSession({
    required String appId,
    required String appSessionToken,
    String? sessionId,
    int? policyEpoch,
    DateTime? expiresAt,
  }) {
    if (appId.trim().isEmpty || appId != appId.trim()) {
      throw const PocketCapabilityException(
        'invalid_request',
        'appId must be a trimmed non-empty string',
      );
    }
    if (appSessionToken.isEmpty ||
        appSessionToken.length > maxAppSessionTokenBytes ||
        !_bearerTokenRe.hasMatch(appSessionToken)) {
      throw const PocketCapabilityException(
        'invalid_request',
        'appSessionToken must be a printable ASCII token within '
            '$maxAppSessionTokenBytes bytes',
      );
    }
    if (sessionId != null) {
      if (sessionId.trim().isEmpty ||
          sessionId != sessionId.trim() ||
          sessionId.length > maxSessionIdLength ||
          _controlCharRe.hasMatch(sessionId)) {
        throw const PocketCapabilityException(
          'invalid_request',
          'sessionId must be a trimmed non-empty string within '
              '$maxSessionIdLength characters without control characters',
        );
      }
    }
    if (policyEpoch != null && policyEpoch < 0) {
      throw const PocketCapabilityException(
        'invalid_request',
        'policyEpoch must be a non-negative integer',
      );
    }
    DateTime? expiresAtUtc;
    if (expiresAt != null) {
      expiresAtUtc = expiresAt.toUtc();
      if (!expiresAtUtc.isAfter(_clock().toUtc())) {
        _entries.remove(appId);
        throw const PocketCapabilityException(
          'session_expired',
          'App session token is already expired',
        );
      }
    }
    _entries.remove(appId);
    if (_entries.length >= maxEntries) {
      _entries.removeWhere((_, entry) => _isExpired(entry));
    }
    while (_entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _entries[appId] = _CachedOpenPlatformSession(
      token: appSessionToken,
      sessionId: sessionId,
      policyEpoch: policyEpoch,
      expiresAtUtc: expiresAtUtc,
    );
  }

  /// Returns the cached session token for [appId], or `null` if absent or
  /// expired. Accessing a live entry promotes it to most-recently-used.
  String? tokenFor(String appId) {
    final entry = _entries[appId];
    if (entry == null) return null;
    if (_isExpired(entry)) {
      _entries.remove(appId);
      return null;
    }
    _entries.remove(appId);
    _entries[appId] = entry;
    return entry.token;
  }

  /// Removes the entry for [appId], or all entries when [appId] is omitted.
  /// Returns the number of entries removed.
  int clear([String? appId]) {
    if (appId != null) {
      return _entries.remove(appId) != null ? 1 : 0;
    }
    final count = _entries.length;
    _entries.clear();
    return count;
  }

  bool _isExpired(_CachedOpenPlatformSession entry) {
    final expiresAtUtc = entry.expiresAtUtc;
    if (expiresAtUtc == null) return false;
    return !expiresAtUtc.isAfter(_clock().toUtc());
  }
}

final class _CachedOpenPlatformSession {
  const _CachedOpenPlatformSession({
    required this.token,
    this.sessionId,
    this.policyEpoch,
    this.expiresAtUtc,
  });

  final String token;
  final String? sessionId;
  final int? policyEpoch;
  final DateTime? expiresAtUtc;
}

/// Host-level Open Platform transport configuration for `PocketSystemHost`.
///
/// Produces a privileged [PocketOpenPlatformTransportPlugin] for SystemUI and
/// strictly session-scoped plugins for child applications.
///
/// Because [PocketSystemHost.didUpdateWidget] requires [openPlatform] to remain
/// equal across rebuilds, retain this configuration instance (or pass stable
/// top-level/static/tear-off callbacks) rather than allocating fresh closures
/// during `build`.
@immutable
final class PocketOpenPlatformHostConfig {
  PocketOpenPlatformHostConfig({
    required this.baseUrl,
    this.allowInsecureLoopbackHttp = false,
    this.capability = 'platform.open.request',
    this.getUserToken,
    this.getAppSessionToken,
    this.getDeveloperToken,
    this.allowDeveloperAuth = false,
    this.getMcpToken,
    this.getMcpAudience,
    this.allowMcpAuth = false,
    this.httpClient,
    this.timeout = const Duration(seconds: 15),
    this.maxRequestBodyBytes = 256 * 1024,
    this.maxResponseBodyBytes = 224 * 1024,
    this.maxCachedAppSessions = 64,
  }) {
    if (maxCachedAppSessions <= 0 ||
        maxCachedAppSessions > PocketOpenPlatformSessionStore.maxEntriesLimit) {
      throw ArgumentError.value(
        maxCachedAppSessions,
        'maxCachedAppSessions',
        'must be in 1..${PocketOpenPlatformSessionStore.maxEntriesLimit}',
      );
    }
    // Validate transport invariants eagerly; PocketOpenPlatformTransportPlugin
    // does not allocate an HttpClient until the first request.
    createSystemUIPlugin();
  }

  final Uri baseUrl;
  final bool allowInsecureLoopbackHttp;
  final String capability;
  final FutureOr<String?> Function()? getUserToken;
  final FutureOr<String?> Function(String appId)? getAppSessionToken;
  final FutureOr<String?> Function()? getDeveloperToken;
  final bool allowDeveloperAuth;
  final FutureOr<String?> Function()? getMcpToken;
  final FutureOr<String?> Function()? getMcpAudience;
  final bool allowMcpAuth;
  final HttpClient? httpClient;
  final Duration timeout;
  final int maxRequestBodyBytes;
  final int maxResponseBodyBytes;
  final int maxCachedAppSessions;

  /// Creates the transport plugin attached to SystemUI.
  ///
  /// Enables `auth: 'user'` only when [getUserToken] is provided and never
  /// binds child app session credentials.
  PocketOpenPlatformTransportPlugin createSystemUIPlugin() =>
      PocketOpenPlatformTransportPlugin(
        baseUrl: baseUrl,
        allowInsecureLoopbackHttp: allowInsecureLoopbackHttp,
        capability: capability,
        getAppSessionToken: null,
        getUserToken: getUserToken,
        allowUserAuth: getUserToken != null,
        getDeveloperToken: getDeveloperToken,
        allowDeveloperAuth: allowDeveloperAuth,
        getMcpToken: getMcpToken,
        getMcpAudience: getMcpAudience,
        allowMcpAuth: allowMcpAuth,
        httpClient: httpClient,
        timeout: timeout,
        maxRequestBodyBytes: maxRequestBodyBytes,
        maxResponseBodyBytes: maxResponseBodyBytes,
      );

  /// Creates the session-scoped transport plugin attached to a child runtime.
  ///
  /// User, developer, and MCP auth are unconditionally disabled.
  PocketOpenPlatformTransportPlugin createChildPlugin({
    PocketOpenPlatformSessionStore? sessionStore,
    bool Function(String appId)? isAppAllowed,
  }) => PocketOpenPlatformTransportPlugin(
    baseUrl: baseUrl,
    allowInsecureLoopbackHttp: allowInsecureLoopbackHttp,
    capability: capability,
    getAppSessionToken: (appId) {
      if (isAppAllowed != null && !isAppAllowed(appId)) {
        return null;
      }
      final cached = sessionStore?.tokenFor(appId);
      if (cached != null) return cached;
      return getAppSessionToken?.call(appId);
    },
    getUserToken: null,
    allowUserAuth: false,
    getDeveloperToken: null,
    allowDeveloperAuth: false,
    getMcpToken: null,
    getMcpAudience: null,
    allowMcpAuth: false,
    httpClient: httpClient,
    timeout: timeout,
    maxRequestBodyBytes: maxRequestBodyBytes,
    maxResponseBodyBytes: maxResponseBodyBytes,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PocketOpenPlatformHostConfig &&
          other.baseUrl == baseUrl &&
          other.allowInsecureLoopbackHttp == allowInsecureLoopbackHttp &&
          other.capability == capability &&
          other.getUserToken == getUserToken &&
          other.getAppSessionToken == getAppSessionToken &&
          other.getDeveloperToken == getDeveloperToken &&
          other.allowDeveloperAuth == allowDeveloperAuth &&
          other.getMcpToken == getMcpToken &&
          other.getMcpAudience == getMcpAudience &&
          other.allowMcpAuth == allowMcpAuth &&
          other.httpClient == httpClient &&
          other.timeout == timeout &&
          other.maxRequestBodyBytes == maxRequestBodyBytes &&
          other.maxResponseBodyBytes == maxResponseBodyBytes &&
          other.maxCachedAppSessions == maxCachedAppSessions;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    baseUrl,
    allowInsecureLoopbackHttp,
    capability,
    getUserToken,
    getAppSessionToken,
    getDeveloperToken,
    allowDeveloperAuth,
    getMcpToken,
    getMcpAudience,
    allowMcpAuth,
    httpClient,
    timeout,
    maxRequestBodyBytes,
    maxResponseBodyBytes,
    maxCachedAppSessions,
  ]);
}
