import 'package:flutter/services.dart';
import 'package:permission_handler_platform_interface/permission_handler_platform_interface.dart';

const String pocketOhosPermissionsChannelName =
    'dev.pocketjs/pocket_permissions';

/// HarmonyOS NEXT [PermissionHandlerPlatform] adapter backed by
/// `PocketPermissionsPlugin.ets` (`@ohos.abilityAccessCtrl` +
/// `@ohos.notificationManager`).
///
/// Falls back to [fallback] only when the native `dev.pocketjs/pocket_permissions`
/// channel is unregistered (for example when a consumer supplies a custom
/// `permission_handler_ohos` mock in tests), and never spoofs `granted` on error.
final class OhosPermissionHandlerPlatform extends PermissionHandlerPlatform {
  OhosPermissionHandlerPlatform({
    MethodChannel? channel,
    PermissionHandlerPlatform? fallback,
  }) : _channel =
           channel ?? const MethodChannel(pocketOhosPermissionsChannelName),
       _fallback = fallback;

  final MethodChannel _channel;
  final PermissionHandlerPlatform? _fallback;

  static String? _permissionKey(Permission permission) {
    if (permission == Permission.camera) return 'camera';
    if (permission == Permission.photos) return 'photos';
    if (permission == Permission.photosAddOnly) return 'photosAddOnly';
    if (permission == Permission.bluetooth) return 'bluetooth';
    if (permission == Permission.bluetoothScan) return 'bluetoothScan';
    if (permission == Permission.bluetoothConnect) return 'bluetoothConnect';
    if (permission == Permission.location) return 'location';
    if (permission == Permission.locationWhenInUse) return 'locationWhenInUse';
    if (permission == Permission.microphone) return 'microphone';
    if (permission == Permission.notification) return 'notification';
    if (permission == Permission.sensors) return 'sensors';
    return null;
  }

  static PermissionStatus _parseStatus(Object? raw) {
    return switch (raw) {
      'granted' => PermissionStatus.granted,
      'limited' => PermissionStatus.limited,
      'restricted' => PermissionStatus.restricted,
      'permanentlyDenied' => PermissionStatus.permanentlyDenied,
      'provisional' => PermissionStatus.provisional,
      _ => PermissionStatus.denied,
    };
  }

  @override
  Future<PermissionStatus> checkPermissionStatus(Permission permission) async {
    final key = _permissionKey(permission);
    if (key == null) return PermissionStatus.denied;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'checkPermissionStatus',
        <String, dynamic>{'permission': key},
      );
      if (raw is Map) {
        return _parseStatus(raw['status']);
      }
      if (raw is String) {
        return _parseStatus(raw);
      }
      return PermissionStatus.denied;
    } on MissingPluginException {
      final fallback = _fallback;
      if (fallback != null) {
        try {
          return await fallback.checkPermissionStatus(permission);
        } on MissingPluginException {
          return PermissionStatus.denied;
        } on PlatformException {
          return PermissionStatus.denied;
        }
      }
      return PermissionStatus.denied;
    } on PlatformException {
      return PermissionStatus.denied;
    }
  }

  @override
  Future<Map<Permission, PermissionStatus>> requestPermissions(
    List<Permission> permissions,
  ) async {
    if (permissions.isEmpty) {
      return const <Permission, PermissionStatus>{};
    }
    final keys = <String>[];
    final byKey = <String, List<Permission>>{};
    final results = <Permission, PermissionStatus>{};
    for (final permission in permissions) {
      final key = _permissionKey(permission);
      if (key == null) {
        results[permission] = PermissionStatus.denied;
        continue;
      }
      if (!byKey.containsKey(key)) {
        keys.add(key);
        byKey[key] = <Permission>[];
      }
      byKey[key]!.add(permission);
    }
    if (keys.isEmpty) return results;

    try {
      final raw = await _channel.invokeMethod<Object?>(
        'requestPermissions',
        <String, dynamic>{'permissions': keys},
      );
      final statusesMap = raw is Map && raw['statuses'] is Map
          ? Map<Object?, Object?>.from(raw['statuses'] as Map)
          : (raw is Map ? Map<Object?, Object?>.from(raw) : const <Object?, Object?>{});
      for (final entry in byKey.entries) {
        final parsed = _parseStatus(statusesMap[entry.key]);
        for (final perm in entry.value) {
          results[perm] = parsed;
        }
      }
      return results;
    } on MissingPluginException {
      final fallback = _fallback;
      if (fallback != null) {
        try {
          final fallbackMap = await fallback.requestPermissions(permissions);
          return <Permission, PermissionStatus>{
            for (final perm in permissions)
              perm: fallbackMap[perm] ?? PermissionStatus.denied,
          };
        } on MissingPluginException {
          // Fall through to fail-closed denied map.
        } on PlatformException {
          // Fall through to fail-closed denied map.
        }
      }
      return <Permission, PermissionStatus>{
        for (final perm in permissions) perm: PermissionStatus.denied,
      };
    } on PlatformException {
      return <Permission, PermissionStatus>{
        for (final perm in permissions) perm: PermissionStatus.denied,
      };
    }
  }

  @override
  Future<bool> openAppSettings() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('openAppSettings');
      if (raw is bool) return raw;
      if (raw is Map) return raw['opened'] == true;
      return false;
    } on MissingPluginException {
      final fallback = _fallback;
      if (fallback != null) {
        try {
          return await fallback.openAppSettings();
        } on MissingPluginException {
          return false;
        } on PlatformException {
          return false;
        }
      }
      return false;
    } on PlatformException {
      return false;
    }
  }
}
