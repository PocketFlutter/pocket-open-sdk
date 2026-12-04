import 'package:flutter/foundation.dart' show immutable;

/// Structured OS-level permission denial inspection & reporting payload
/// matching Pocket Open Platform P2.1 `POST /v1/runtime/os-permissions`
/// (`ReportOSPermissionInput` / `domain.OSPermissionDenial`).
@immutable
final class PocketOSPermissionDenial {
  const PocketOSPermissionDenial({
    required this.scope,
    required this.osPermission,
    required this.denied,
    required this.permanentlyDenied,
    required this.hostPlatform,
    required this.status,
    required this.granted,
    this.appId,
    this.env,
    this.reason,
  });

  final String scope;
  final String osPermission;
  final bool denied;
  final bool permanentlyDenied;
  final String hostPlatform;
  final String status;
  final bool granted;
  final String? appId;
  final String? env;
  final String? reason;

  /// Payload accepted directly by `POST /v1/runtime/os-permissions`.
  Map<String, dynamic> toReportInput() => <String, dynamic>{
    if (appId != null && appId!.isNotEmpty) 'appId': appId,
    if (env != null && env!.isNotEmpty) 'env': env,
    'scope': scope,
    'osPermission': osPermission,
    'denied': denied,
    'permanentlyDenied': permanentlyDenied,
    'hostPlatform': hostPlatform,
    if (reason != null && reason!.isNotEmpty) 'reason': reason,
  };

  /// Full HostBridge capability response payload returned by `permissions.osDenial`
  /// and `system.open.osPermission.inspect`.
  Map<String, dynamic> toBridgePayload() => <String, dynamic>{
    'ok': true,
    ...toReportInput(),
    'status': status,
    'granted': granted,
    'realHardware': true,
  };

  /// Parses and validates an `OSPermissionDenial` bridge payload.
  factory PocketOSPermissionDenial.fromJson(Map<String, dynamic> json) {
    final rawScope = json['scope'];
    final rawOsPermission = json['osPermission'];
    final rawDenied = json['denied'];
    final rawPermanentlyDenied = json['permanentlyDenied'];
    final rawHostPlatform = json['hostPlatform'];
    if (rawScope is! String || rawScope.trim().isEmpty) {
      throw const FormatException('OSPermissionDenial.scope must be a non-empty string');
    }
    if (rawOsPermission is! String || rawOsPermission.trim().isEmpty) {
      throw const FormatException(
        'OSPermissionDenial.osPermission must be a non-empty string',
      );
    }
    if (rawDenied is! bool) {
      throw const FormatException('OSPermissionDenial.denied must be a bool');
    }
    if (rawPermanentlyDenied is! bool) {
      throw const FormatException(
        'OSPermissionDenial.permanentlyDenied must be a bool',
      );
    }
    if (rawHostPlatform is! String || rawHostPlatform.trim().isEmpty) {
      throw const FormatException(
        'OSPermissionDenial.hostPlatform must be a non-empty string',
      );
    }
    final rawStatus = json['status'];
    final status = rawStatus is String && rawStatus.trim().isNotEmpty
        ? rawStatus.trim()
        : (rawPermanentlyDenied
            ? 'permanentlyDenied'
            : (rawDenied ? 'denied' : 'granted'));
    final rawGranted = json['granted'];
    final granted = rawGranted is bool ? rawGranted : !rawDenied;
    final rawAppId = json['appId'];
    final rawEnv = json['env'];
    final rawReason = json['reason'];
    return PocketOSPermissionDenial(
      scope: rawScope.trim(),
      osPermission: rawOsPermission.trim(),
      denied: rawDenied,
      permanentlyDenied: rawPermanentlyDenied,
      hostPlatform: rawHostPlatform.trim(),
      status: status,
      granted: granted,
      appId: rawAppId is String && rawAppId.trim().isNotEmpty ? rawAppId.trim() : null,
      env: rawEnv is String && rawEnv.trim().isNotEmpty ? rawEnv.trim() : null,
      reason: rawReason is String && rawReason.trim().isNotEmpty ? rawReason.trim() : null,
    );
  }
}

/// Alias matching the Open Platform P2.1 `OSPermissionDenial` domain contract.
typedef OSPermissionDenial = PocketOSPermissionDenial;
