import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler_platform_interface/permission_handler_platform_interface.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'ohos_permission_platform.dart';
import 'ohos_runtime_stub.dart'
    if (dart.library.io) 'ohos_runtime_io.dart';
import 'os_permission_denial.dart';

const String pocketPermissionsPluginId = 'flutter.permission_handler';

abstract final class PocketPermissionNames {
  static const String camera = 'camera';
  static const String photos = 'photos';
  static const String photosAddOnly = 'photosAddOnly';
  static const String bluetoothScan = 'bluetoothScan';
  static const String bluetoothConnect = 'bluetoothConnect';
  static const String bluetooth = 'bluetooth';
  static const String location = 'location';
  static const String locationWhenInUse = 'locationWhenInUse';
  static const String microphone = 'microphone';
  static const String notifications = 'notifications';
  static const String sensors = 'sensors';

  /// The names accepted by the SDK hardware policy as aliases. Biometrics and
  /// network intentionally do not appear: they are not runtime permissions
  /// handled by this provider.
  static const String hardwareCamera = 'hardware.camera';
  static const String hardwarePhotos = 'hardware.photos';
  static const String hardwareBluetooth = 'hardware.bluetooth';
  static const String hardwareLocation = 'hardware.location';
  static const String hardwareMicrophone = 'hardware.microphone';
  static const String hardwareSensors = 'hardware.sensors';

  static const Set<String> all = <String>{
    camera,
    photos,
    photosAddOnly,
    bluetoothScan,
    bluetoothConnect,
    bluetooth,
    location,
    locationWhenInUse,
    microphone,
    notifications,
    sensors,
    hardwareCamera,
    hardwarePhotos,
    hardwareBluetooth,
    hardwareLocation,
    hardwareMicrophone,
    hardwareSensors,
  };

  static const Set<String> hardwareAliases = <String>{
    hardwareCamera,
    hardwarePhotos,
    hardwareBluetooth,
    hardwareLocation,
    hardwareMicrophone,
    hardwareSensors,
  };
}

abstract final class PocketPermissionsCapabilities {
  static const String status = 'permissions.status';
  static const String request = 'permissions.request';
  static const String openSettings = 'permissions.openSettings';
  static const String osDenial = 'permissions.osDenial';

  static const Set<String> all = <String>{
    status,
    request,
    openSettings,
    osDenial,
  };
}

/// A narrow seam over permission_handler's platform interface. It keeps tests
/// on the real plugin contract without inventing a fake method channel or a
/// second permission state machine.
final class PocketSystemPermissions {
  PocketSystemPermissions({
    PermissionHandlerPlatform? platform,
    PocketDeviceInfo? deviceInfo,
  }) : _platform =
           platform ??
           (isOhosPermissionHost
               ? OhosPermissionHandlerPlatform(
                   fallback: PermissionHandlerPlatform.instance,
                 )
               : PermissionHandlerPlatform.instance),
       _deviceInfo = deviceInfo ?? const DeviceInfoPlusPocketDeviceInfo();

  final PermissionHandlerPlatform _platform;
  final PocketDeviceInfo _deviceInfo;

  Future<Map<String, dynamic>> status(String policyKey) async {
    if (_isAndroidNotRequiredAlias(policyKey)) {
      return _notRequiredResult(policyKey);
    }
    final targets = await _targets(policyKey);
    final statuses = await Future.wait(
      targets.map(_platform.checkPermissionStatus),
    );
    return _result(policyKey, targets, statuses);
  }

  Future<Map<String, dynamic>> request(String policyKey) async {
    if (_isAndroidNotRequiredAlias(policyKey)) {
      return _notRequiredResult(policyKey);
    }
    final targets = await _targets(policyKey);
    final values = await _platform.requestPermissions(targets);
    final statuses = targets
        .map((target) => values[target] ?? PermissionStatus.denied)
        .toList(growable: false);
    return _result(policyKey, targets, statuses);
  }

  Future<Map<String, dynamic>> openSettings() async {
    final opened = await _platform.openAppSettings();
    return <String, dynamic>{
      'ok': opened,
      'opened': opened,
      'realHardware': true,
    };
  }

  /// Canonical host platform label reported in `OSPermissionDenial` payloads.
  String get hostPlatform {
    if (_deviceInfo.isAndroid) return 'android';
    if (_deviceInfo.isIOS) return 'ios';
    if (isOhosPermissionHost) return 'ohos';
    return defaultTargetPlatform.name;
  }

  /// Inspects (or requests when [request] is true) OS permission status and
  /// returns a structured [PocketOSPermissionDenial] payload suitable for
  /// HostBridge transport and `POST /v1/runtime/os-permissions`.
  Future<PocketOSPermissionDenial> inspectDenial(
    String policyKey, {
    bool request = false,
    String? scope,
    String? appId,
    String? env,
    String? reason,
  }) async {
    final effectiveScope =
        scope != null && scope.trim().isNotEmpty ? scope.trim() : policyKey;
    if (_isAndroidNotRequiredAlias(policyKey)) {
      return PocketOSPermissionDenial(
        scope: effectiveScope,
        osPermission: policyKey,
        denied: false,
        permanentlyDenied: false,
        hostPlatform: hostPlatform,
        status: 'notRequired',
        granted: true,
        appId: appId,
        env: env,
        reason: reason,
      );
    }
    final targets = await _targets(policyKey);
    final List<PermissionStatus> statuses;
    if (request) {
      final values = await _platform.requestPermissions(targets);
      statuses = targets
          .map((target) => values[target] ?? PermissionStatus.denied)
          .toList(growable: false);
    } else {
      statuses = await Future.wait(targets.map(_platform.checkPermissionStatus));
    }
    final aggregate = _aggregate(statuses);
    final granted =
        statuses.isNotEmpty &&
        statuses.every((status) => status == PermissionStatus.granted);
    final denied = !granted;
    final permanentlyDenied =
        aggregate == PermissionStatus.permanentlyDenied ||
        aggregate == PermissionStatus.restricted;
    final effectiveReason =
        reason != null && reason.trim().isNotEmpty
            ? reason.trim()
            : (denied ? 'os_permission_${aggregate.name}' : null);
    return PocketOSPermissionDenial(
      scope: effectiveScope,
      osPermission: policyKey,
      denied: denied,
      permanentlyDenied: permanentlyDenied,
      hostPlatform: hostPlatform,
      status: aggregate.name,
      granted: granted,
      appId: appId,
      env: env,
      reason: effectiveReason,
    );
  }

  Future<List<Permission>> _targets(String policyKey) async {
    if (!PocketPermissionNames.all.contains(policyKey)) {
      throw const PocketCapabilityException(
        'invalid_permission',
        'unsupported operating-system permission',
      );
    }
    if (policyKey == PocketPermissionNames.bluetooth ||
        policyKey == PocketPermissionNames.bluetoothScan ||
        policyKey == PocketPermissionNames.bluetoothConnect ||
        policyKey == PocketPermissionNames.hardwareBluetooth) {
      if (_deviceInfo.isIOS || !_deviceInfo.isAndroid) {
        return const <Permission>[Permission.bluetooth];
      }
      final sdk = await _deviceInfo.androidSdkInt;
      if (sdk >= 31) {
        if (policyKey == PocketPermissionNames.bluetoothScan) {
          return const <Permission>[Permission.bluetoothScan];
        }
        if (policyKey == PocketPermissionNames.bluetoothConnect) {
          return const <Permission>[Permission.bluetoothConnect];
        }
        return const <Permission>[
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
        ];
      }
      // Android 11 and below gate BLE discovery through location. This is
      // requested only for an explicit Bluetooth policy key.
      return const <Permission>[Permission.locationWhenInUse];
    }
    return <Permission>[_target(policyKey)];
  }

  bool _isAndroidNotRequiredAlias(String policyKey) {
    if (!_deviceInfo.isAndroid) return false;
    return policyKey == PocketPermissionNames.hardwarePhotos ||
        policyKey == PocketPermissionNames.hardwareSensors;
  }

  static Map<String, dynamic> _notRequiredResult(String policyKey) =>
      <String, dynamic>{
        'ok': true,
        'permission': policyKey,
        'status': 'notRequired',
        'runtimePermissionRequired': false,
        // App-private photos and Android sensor reads are not OS grants. A
        // true value here means the policy is satisfied, not that a sensor
        // or photo is present on the device.
        'granted': true,
        'realHardware': true,
      };

  Map<String, dynamic> _result(
    String policyKey,
    List<Permission> targets,
    List<PermissionStatus> values,
  ) {
    final value = _aggregate(values);
    final granted = values.isNotEmpty &&
        values.every((status) => status == PermissionStatus.granted);
    return <String, dynamic>{
      // `ok` reports that permission_handler completed. A user denial is a
      // valid status result and is represented by `granted: false`.
      'ok': true,
      'permission': policyKey,
      'status': value.name,
      'granted': granted,
      if (values.any((status) => status == PermissionStatus.limited))
        'limited': true,
      if (targets.length > 1)
        'platformPermissions': List<String>.unmodifiable(
          targets.map((target) => target.value.toString()),
        ),
      'realHardware': true,
    };
  }

  static PermissionStatus _aggregate(List<PermissionStatus> values) {
    if (values.isEmpty) return PermissionStatus.denied;
    if (values.every((value) => value == PermissionStatus.granted)) {
      return PermissionStatus.granted;
    }
    if (values.any((value) => value == PermissionStatus.permanentlyDenied)) {
      return PermissionStatus.permanentlyDenied;
    }
    if (values.any((value) => value == PermissionStatus.restricted)) {
      return PermissionStatus.restricted;
    }
    if (values.any((value) => value == PermissionStatus.denied)) {
      return PermissionStatus.denied;
    }
    if (values.any((value) => value == PermissionStatus.limited)) {
      return PermissionStatus.limited;
    }
    return values.first;
  }

  static Permission _target(String policyKey) {
    return switch (policyKey) {
      PocketPermissionNames.camera || PocketPermissionNames.hardwareCamera =>
        Permission.camera,
      PocketPermissionNames.photos => Permission.photos,
      PocketPermissionNames.photosAddOnly ||
      PocketPermissionNames.hardwarePhotos => Permission.photosAddOnly,
      PocketPermissionNames.bluetoothScan => Permission.bluetoothScan,
      PocketPermissionNames.bluetoothConnect => Permission.bluetoothConnect,
      PocketPermissionNames.bluetooth || PocketPermissionNames.hardwareBluetooth =>
        Permission.bluetooth,
      PocketPermissionNames.location ||
      PocketPermissionNames.locationWhenInUse ||
      PocketPermissionNames.hardwareLocation => Permission.locationWhenInUse,
      PocketPermissionNames.microphone ||
      PocketPermissionNames.hardwareMicrophone => Permission.microphone,
      PocketPermissionNames.notifications => Permission.notification,
      PocketPermissionNames.sensors || PocketPermissionNames.hardwareSensors =>
        Permission.sensors,
      _ => throw const PocketCapabilityException(
        'invalid_permission',
        'unsupported operating-system permission',
      ),
    };
  }
}

abstract interface class PocketDeviceInfo {
  bool get isAndroid;
  bool get isIOS;
  Future<int> get androidSdkInt;
}

/// Reads only the Android SDK fact needed to choose permission_handler's BLE
/// permission set. It does not retain permission state or request permissions.
final class DeviceInfoPlusPocketDeviceInfo implements PocketDeviceInfo {
  const DeviceInfoPlusPocketDeviceInfo({DeviceInfoPlugin? plugin})
    : _plugin = plugin;

  final DeviceInfoPlugin? _plugin;

  @override
  bool get isAndroid => defaultTargetPlatform == TargetPlatform.android;

  @override
  bool get isIOS => defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<int> get androidSdkInt async {
    if (!isAndroid) return 0;
    final info = await (_plugin ?? DeviceInfoPlugin()).androidInfo;
    return info.version.sdkInt;
  }
}

/// Pocket plugin exposing [PocketSystemPermissions] through the existing
/// capability admission and lifecycle machinery.
final class PocketPermissionsPlugin extends PocketPlugin {
  PocketPermissionsPlugin({
    Iterable<String> allowedPermissions = const <String>[],
  PocketSystemPermissions? service,
    PermissionHandlerPlatform? platform,
    PocketDeviceInfo? deviceInfo,
  }) : _allowedPermissions = _normalizeAllowed(allowedPermissions),
       service = service ??
           PocketSystemPermissions(platform: platform, deviceInfo: deviceInfo);

  final Set<String> _allowedPermissions;
  final PocketSystemPermissions service;
  PocketPluginContext? _context;
  bool _disposed = false;

  Set<String> get allowedPermissions =>
      Set<String>.unmodifiable(_allowedPermissions);

  static PocketPluginDescriptor descriptorFor({
    Iterable<String> allowedPermissions = const <String>[],
  }) {
    final normalized = _normalizeAllowed(allowedPermissions);
    return PocketPluginDescriptor(
      id: pocketPermissionsPluginId,
      version: '0.1.0',
      description: 'Real operating-system permissions via permission_handler',
      optionalPermissions: normalized,
      capabilities: <String, PocketPluginCapability>{
        PocketPermissionsCapabilities.status: PocketPluginCapability(
          name: PocketPermissionsCapabilities.status,
          kind: PocketCapabilityKind.request,
          optionalPermissions: normalized,
          schema: _permissionCapabilitySchema,
        ),
        PocketPermissionsCapabilities.request: PocketPluginCapability(
          name: PocketPermissionsCapabilities.request,
          kind: PocketCapabilityKind.request,
          optionalPermissions: normalized,
          schema: _permissionCapabilitySchema,
        ),
        PocketPermissionsCapabilities.openSettings: PocketPluginCapability(
          name: PocketPermissionsCapabilities.openSettings,
          kind: PocketCapabilityKind.request,
          optionalPermissions: normalized,
        ),
        PocketPermissionsCapabilities.osDenial: PocketPluginCapability(
          name: PocketPermissionsCapabilities.osDenial,
          kind: PocketCapabilityKind.request,
          optionalPermissions: normalized,
          schema: _osDenialCapabilitySchema,
        ),
      },
    );
  }

  @override
  PocketPluginDescriptor get descriptor =>
      descriptorFor(allowedPermissions: _allowedPermissions);

  @override
  void register(PocketPluginContext context) {
    _context = context;
    context.registerRequest(PocketPermissionsCapabilities.status, (params) {
      final policyKey = _permissionParam(params);
      _admit(policyKey);
      return service.status(policyKey);
    });
    context.registerRequest(PocketPermissionsCapabilities.request, (params) {
      final policyKey = _permissionParam(params);
      _admit(policyKey);
      return service.request(policyKey);
    });
    context.registerRequest(PocketPermissionsCapabilities.openSettings, (params) {
      if (params.isNotEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'permissions.openSettings does not accept parameters',
        );
      }
      _admitSettings();
      return service.openSettings();
    });
    context.registerRequest(PocketPermissionsCapabilities.osDenial, (
      params,
    ) async {
      final parsed = _osDenialParams(params);
      _admit(parsed.policyKey);
      final denial = await service.inspectDenial(
        parsed.policyKey,
        request: parsed.request,
        scope: parsed.scope,
        appId: parsed.appId ?? context.appId,
        env: parsed.env,
        reason: parsed.reason,
      );
      return denial.toBridgePayload();
    });
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _context = null;
  }

  void _admit(String permission) {
    if (_disposed) {
      throw const PocketCapabilityException(
        'plugin_disposed',
        'permission plugin is disposed',
      );
    }
    if (!_allowedPermissions.contains(permission)) {
      throw const PocketCapabilityException(
        'permission_denied',
        'permission is outside the trusted host allowlist',
      );
    }
    final context = _context;
    if (context != null && !context.grantedPermissions.contains(permission)) {
      throw const PocketCapabilityException(
        'permission_denied',
        'permission was not requested and granted by the guest manifest',
      );
    }
  }

  void _admitSettings() {
    if (_disposed) {
      throw const PocketCapabilityException(
        'plugin_disposed',
        'permission plugin is disposed',
      );
    }
    final context = _context;
    if (_allowedPermissions.isEmpty ||
        (context != null &&
            _allowedPermissions
                .intersection(context.grantedPermissions)
                .isEmpty)) {
      throw const PocketCapabilityException(
        'permission_denied',
        'no trusted permission is available for app settings',
      );
    }
  }

  String _permissionParam(Map<String, dynamic> params) {
    if (params.length != 1 || params['policyKey'] is! String) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'policyKey must be the only string parameter',
      );
    }
    final value = params['policyKey'] as String;
    if (!PocketPermissionNames.all.contains(value)) {
      throw const PocketCapabilityException(
        'invalid_permission',
        'unsupported operating-system permission',
      );
    }
    return value;
  }

  ({
    String policyKey,
    bool request,
    String? scope,
    String? appId,
    String? env,
    String? reason,
  })
  _osDenialParams(Map<String, dynamic> params) {
    const allowedKeys = <String>{
      'policyKey',
      'request',
      'scope',
      'appId',
      'env',
      'reason',
    };
    if (params.keys.any((key) => !allowedKeys.contains(key))) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'permissions.osDenial received unsupported parameters',
      );
    }
    final rawPolicyKey = params['policyKey'];
    if (rawPolicyKey is! String || !PocketPermissionNames.all.contains(rawPolicyKey)) {
      throw const PocketCapabilityException(
        'invalid_permission',
        'unsupported operating-system permission',
      );
    }
    final rawRequest = params['request'];
    if (rawRequest != null && rawRequest is! bool) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'request must be a bool',
      );
    }
    final rawScope = params['scope'];
    if (rawScope != null && (rawScope is! String || rawScope.trim().isEmpty)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'scope must be a non-empty string',
      );
    }
    final rawAppId = params['appId'];
    if (rawAppId != null && (rawAppId is! String || rawAppId.trim().isEmpty)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'appId must be a non-empty string',
      );
    }
    final rawEnv = params['env'];
    if (rawEnv != null && (rawEnv != 'preview' && rawEnv != 'prod')) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'env must be preview or prod',
      );
    }
    final rawReason = params['reason'];
    if (rawReason != null && (rawReason is! String || rawReason.trim().isEmpty)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'reason must be a non-empty string',
      );
    }
    return (
      policyKey: rawPolicyKey,
      request: rawRequest == true,
      scope: (rawScope as String?)?.trim(),
      appId: (rawAppId as String?)?.trim(),
      env: rawEnv as String?,
      reason: (rawReason as String?)?.trim(),
    );
  }

  static Set<String> _normalizeAllowed(Iterable<String> permissions) {
    final values = permissions.toSet();
    if (!values.every(PocketPermissionNames.all.contains)) {
      throw ArgumentError.value(
        permissions,
        'allowedPermissions',
        'contains an unsupported permission or a non-runtime permission',
      );
    }
    return Set<String>.unmodifiable(values);
  }
}

const PocketPluginSchema _permissionRequestSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'policyKey': PocketPluginSchema.string(),
  },
  required: <String>{'policyKey'},
);

const PocketPluginCapabilitySchema _permissionCapabilitySchema =
    PocketPluginCapabilitySchema(parameters: _permissionRequestSchema);

const PocketPluginSchema _osDenialRequestSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'policyKey': PocketPluginSchema.string(),
    'request': PocketPluginSchema.boolean(),
    'scope': PocketPluginSchema.string(),
    'appId': PocketPluginSchema.string(),
    'env': PocketPluginSchema.string(),
    'reason': PocketPluginSchema.string(),
  },
  required: <String>{'policyKey'},
);

const PocketPluginCapabilitySchema _osDenialCapabilitySchema =
    PocketPluginCapabilitySchema(parameters: _osDenialRequestSchema);
