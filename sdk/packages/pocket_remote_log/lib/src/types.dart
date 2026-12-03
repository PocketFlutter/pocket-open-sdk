import 'package:flutter/foundation.dart';
import 'package:pocket_system/pocket_system.dart';

import 'lan_guard.dart';

/// Severity levels accepted by Pocket LAN remote log callbacks.
enum PocketRemoteLogLevel {
  debug('debug'),
  info('info'),
  warn('warn'),
  error('error'),
  crash('crash');

  const PocketRemoteLogLevel(this.wireName);

  final String wireName;

  /// Parses an incoming wire string or object into a [PocketRemoteLogLevel].
  static PocketRemoteLogLevel parse(
    Object? raw, {
    PocketRemoteLogLevel fallback = PocketRemoteLogLevel.info,
  }) {
    if (raw is PocketRemoteLogLevel) return raw;
    if (raw is! String) return fallback;
    switch (raw.trim().toLowerCase()) {
      case 'debug':
      case 'trace':
      case 'verbose':
        return PocketRemoteLogLevel.debug;
      case 'info':
      case 'log':
        return PocketRemoteLogLevel.info;
      case 'warn':
      case 'warning':
        return PocketRemoteLogLevel.warn;
      case 'error':
      case 'err':
        return PocketRemoteLogLevel.error;
      case 'crash':
      case 'fatal':
        return PocketRemoteLogLevel.crash;
      default:
        return fallback;
    }
  }
}

/// One structured remote debug log entry queued for LAN delivery.
@immutable
final class PocketRemoteLogEntry {
  const PocketRemoteLogEntry({
    required this.timestamp,
    required this.level,
    required this.source,
    required this.message,
    this.tag,
    this.appId,
    this.data,
  });

  final DateTime timestamp;
  final PocketRemoteLogLevel level;
  final String source;
  final String message;
  final String? tag;
  final String? appId;
  final Map<String, Object?>? data;

  /// Serializes this entry for Studio's `/_pocket_debug/logs` JSON schema.
  Map<String, Object?> toJson() => <String, Object?>{
    'ts': timestamp.toUtc().toIso8601String(),
    'level': level.wireName,
    'source': source,
    'message': message,
    if (tag != null && tag!.isNotEmpty) 'tag': tag,
    if (appId != null && appId!.isNotEmpty) 'appId': appId,
    if (data != null && data!.isNotEmpty) 'data': data,
  };
}

/// Custom HTTP sender seam primarily intended for unit testing.
typedef PocketRemoteLogSender =
    Future<bool> Function(
      Uri endpoint,
      Map<String, String> headers,
      String jsonBody,
    );

/// Configuration for [PocketRemoteLogClient].
@immutable
final class PocketRemoteLogConfig {
  const PocketRemoteLogConfig({
    this.callbackUrl,
    this.token,
    this.projectId,
    this.deviceName,
    this.deviceId,
    this.allowedHosts = const <String>{},
    this.allowPrivateLanOnly = true,
    this.enabled = true,
    this.maxQueueSize = 500,
    this.batchSize = 20,
    this.flushInterval = const Duration(milliseconds: 300),
    this.requestTimeout = const Duration(seconds: 2),
    this.maxMessageChars = 4096,
  });

  /// Builds a remote log config directly from a loaded [PocketHostConfig].
  ///
  /// Returns an inactive config when the host config carries no `debug`
  /// callback URL (for example public COS or Cloudflare deployments).
  factory PocketRemoteLogConfig.fromHostConfig(
    PocketHostConfig hostConfig, {
    Uri? callbackUrlOverride,
    String? tokenOverride,
    String? projectIdOverride,
    String? deviceName,
    String? deviceId,
    Set<String> extraAllowedHosts = const <String>{},
    bool allowPrivateLanOnly = true,
    bool enabled = true,
    int maxQueueSize = 500,
    int batchSize = 20,
    Duration flushInterval = const Duration(milliseconds: 300),
    Duration requestTimeout = const Duration(seconds: 2),
    int maxMessageChars = 4096,
  }) {
    final debug = hostConfig.debug;
    final callbackUrl = callbackUrlOverride ?? debug?.logCallbackUrl;
    final token = tokenOverride ?? debug?.logToken;
    final projectId =
        projectIdOverride ?? debug?.projectId ?? hostConfig.systemUI.appId;

    final hosts = <String>{
      for (final host
          in hostConfig.systemUI.updates?.debugHttpHosts ?? const <String>[])
        if (host.trim().isNotEmpty) host.trim().toLowerCase(),
      for (final host in extraAllowedHosts)
        if (host.trim().isNotEmpty) host.trim().toLowerCase(),
    };
    final sourceHost = hostConfig.source.host.trim().toLowerCase();
    if (hostConfig.source.scheme == 'http' && isPrivateLanHost(sourceHost)) {
      hosts.add(sourceHost);
    }
    if (callbackUrlOverride != null &&
        callbackUrlOverride.host.trim().isNotEmpty) {
      final overrideHost = callbackUrlOverride.host.trim().toLowerCase();
      if (!allowPrivateLanOnly || isPrivateLanHost(overrideHost)) {
        hosts.add(overrideHost);
      }
    }

    return PocketRemoteLogConfig(
      callbackUrl: callbackUrl,
      token: token,
      projectId: projectId,
      deviceName: deviceName,
      deviceId: deviceId,
      allowedHosts: Set<String>.unmodifiable(hosts),
      allowPrivateLanOnly: allowPrivateLanOnly,
      enabled: enabled && callbackUrl != null,
      maxQueueSize: maxQueueSize,
      batchSize: batchSize,
      flushInterval: flushInterval,
      requestTimeout: requestTimeout,
      maxMessageChars: maxMessageChars,
    );
  }

  final Uri? callbackUrl;
  final String? token;
  final String? projectId;
  final String? deviceName;
  final String? deviceId;
  final Set<String> allowedHosts;
  final bool allowPrivateLanOnly;
  final bool enabled;
  final int maxQueueSize;
  final int batchSize;
  final Duration flushInterval;
  final Duration requestTimeout;
  final int maxMessageChars;
}
