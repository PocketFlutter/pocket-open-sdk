import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

part 'hardware_plugin/platform_and_models.dart';
part 'hardware_plugin/full_descriptor.dart';
part 'hardware_plugin/operations.dart';

/// The compiled-in iOS and Android hardware provider.  A guest can only reach these
/// methods through the signed capability/permission negotiation; no guest
/// package can provide or load native code.
const String hardwarePluginId = 'flutter.hardware';
const String hardwareMethodChannelName = 'com.pocketnexus.host/hardware';
const String hardwareEventsChannelName = 'com.pocketnexus.host/hardware/events';

class HardwareCapabilityPlugin extends PocketPlugin {
  HardwareCapabilityPlugin({
    HardwarePlatform? platform,
    HardwarePermissionHandler? permissionHandler,
    Set<HardwareFeature> features = HardwareFeatures.all,
    this.pluginId = hardwarePluginId,
    this.includeLegacyPermissions = false,
    this.preserveBleConnectionOnSuspend = false,
    HardwareWeatherFetcher? weatherFetcher,
    this.onTextureRegistered,
    this.onTextureReleased,
    this.requestTimeout = const Duration(seconds: 16),
    Set<String>? grantedPermissions,
  }) : features = Set<HardwareFeature>.unmodifiable(features),
       _platform = platform ?? createHardwarePlatform(features),
       _permissionHandler = permissionHandler,
       _weatherFetcher = weatherFetcher ?? _fetchOpenMeteo,
       _grantedPermissions = grantedPermissions;

  final Set<HardwareFeature> features;
  final String pluginId;
  final bool includeLegacyPermissions;
  final bool preserveBleConnectionOnSuspend;
  final HardwarePermissionHandler? _permissionHandler;
  final HardwarePlatform _platform;
  final HardwareWeatherFetcher _weatherFetcher;
  final HardwareTextureCallback? onTextureRegistered;
  final HardwareTextureCallback? onTextureReleased;
  final Duration requestTimeout;
  final Set<String>? _grantedPermissions;
  // The native iOS manager is process-wide, while a host may construct more
  // than one HardwarePlugin (including from different isolates). A secure
  // per-plugin token keeps an old timeout from cancelling a newer plugin's
  // operation when both local epochs happen to start at one.
  final String _sensorOwnerToken = _newSensorOwnerToken();
  int? _textureId;
  bool _stopped = true;
  int _previewEpoch = 0;
  int _sensorOperationEpoch = 0;
  Future<void> _cameraTail = Future<void>.value();
  PocketPluginContext? _activeContext;
  String? _trustedSessionId;
  final Map<String, _HardwareStreamBinding> _activeHardwareStreams =
      <String, _HardwareStreamBinding>{};
  final Set<String> _scanProgressStreams = <String>{};

  void _checkPermission(String permission) {
    if (_grantedPermissions != null &&
        !_grantedPermissions.contains(permission)) {
      throw PocketCapabilityException(
        'permission_denied',
        'permission $permission is not granted',
      );
    }
    if (_activeContext != null &&
        !_activeContext!.grantedPermissions.contains(permission)) {
      throw PocketCapabilityException(
        'permission_denied',
        'permission $permission is not granted',
      );
    }
  }


  /// Builds the exact descriptor for [features] and [pluginId] without
  /// constructing native `MethodChannel` or `EventChannel` bridges at boot.
  static PocketPluginDescriptor descriptorFor({
    Set<HardwareFeature> features = HardwareFeatures.all,
    String pluginId = hardwarePluginId,
    bool includeLegacyPermissions = false,
    bool preserveBleConnectionOnSuspend = false,
  }) {
    bool enabled(String capability) {
      if (capability == HardwareCapabilities.permissions ||
          capability == HardwareCapabilities.requestPermission) {
        return includeLegacyPermissions;
      }
      if (capability == HardwareCapabilities.bluetoothConnectionState ||
          capability == HardwareCapabilities.bluetoothRegisterSuspendStop) {
        return preserveBleConnectionOnSuspend &&
            features.contains(HardwareFeature.bluetooth);
      }
      return features.any(
        (feature) => HardwareFeatures.capabilities(feature).contains(capability),
      );
    }

    Set<String> selectedOpts(Set<String> permissions) =>
        Set<String>.unmodifiable(
          permissions.where(
            (permission) =>
                permission != HardwarePermissions.location ||
                features.contains(HardwareFeature.location),
          ),
        );

    PocketPluginCapability selectedCap(PocketPluginCapability capability) {
      final optionalPermissions = selectedOpts(capability.optionalPermissions);
      if (optionalPermissions.length == capability.optionalPermissions.length) {
        return capability;
      }
      return PocketPluginCapability(
        name: capability.name,
        kind: capability.kind,
        description: capability.description,
        permissions: capability.permissions,
        optionalPermissions: optionalPermissions,
        schema: capability.schema,
      );
    }

    const full = _fullDescriptor;
    final selectedPermissions = <String>{
      if (includeLegacyPermissions) ...selectedOpts(HardwarePermissions.all),
      for (final entry in full.capabilities.entries)
        if (enabled(entry.key) &&
            entry.key != HardwareCapabilities.requestPermission)
          ...?entry.value.permissions,
      for (final entry in full.capabilities.entries)
        if (enabled(entry.key) &&
            entry.key != HardwareCapabilities.requestPermission)
          ...selectedOpts(entry.value.optionalPermissions),
    };
    final capabilities = <String, PocketPluginCapability>{
      for (final entry in full.capabilities.entries)
        if (enabled(entry.key))
          entry.key: entry.key == HardwareCapabilities.requestPermission
              ? PocketPluginCapability(
                  name: entry.key,
                  kind: entry.value.kind,
                  permissions: const {},
                  optionalPermissions: selectedPermissions,
                )
              : selectedCap(entry.value),
    };
    return PocketPluginDescriptor(
      id: pluginId,
      version: full.version,
      description: 'Selected PocketJS hardware capabilities',
      limits: full.limits,
      optionalPermissions: selectedPermissions,
      capabilities: capabilities,
    );
  }

  @override
  PocketPluginDescriptor get descriptor => descriptorFor(
    features: features,
    pluginId: pluginId,
    includeLegacyPermissions: includeLegacyPermissions,
    preserveBleConnectionOnSuspend: preserveBleConnectionOnSuspend,
  );

  @override
  void register(PocketPluginContext context) {
    _activeContext = context;
    _trustedSessionId = _sessionIdentity(context);
    void registerRequest(String name, PocketCapabilityRequest handler) {
      if (context.plugin.capabilities.containsKey(name)) {
        context.registerRequest(name, handler);
      }
    }

    void registerStream(String name, PocketCapabilityStream handler) {
      if (context.plugin.capabilities.containsKey(name)) {
        context.registerStream(name, handler);
      }
    }

    registerRequest(
      HardwareCapabilities.permissions,
      (_) => _permissionSnapshot(),
    );
    registerRequest(HardwareCapabilities.requestPermission, (params) {
      final permission = _string(params, 'permission');
      _validatePermission(permission);
      _checkPermission(permission);
      return _systemPermission(permission, request: true);
    });
    registerRequest(HardwareCapabilities.cameraPreviewStart, (params) {
      _checkPermission(HardwarePermissions.camera);
      return _startPreview(params);
    });
    registerRequest(HardwareCapabilities.cameraPreviewStop, (_) {
      _checkPermission(HardwarePermissions.camera);
      return _stopPreview();
    });
    registerRequest(HardwareCapabilities.cameraLensSwitch, (params) {
      _checkPermission(HardwarePermissions.camera);
      return _switchCameraLens(params);
    });
    registerRequest(HardwareCapabilities.cameraFlashToggle, (params) {
      _checkPermission(HardwarePermissions.camera);
      final mode = params['flash'];
      if (mode != null) _validateFlash(mode);
      return _native(
        'toggleCameraFlash',
        params: <String, dynamic>{if (mode != null) 'flash': mode},
      );
    });
    registerRequest(HardwareCapabilities.cameraCapture, (params) {
      _checkPermission(HardwarePermissions.camera);
      return _native('capturePhoto', params: params);
    });
    registerRequest(HardwareCapabilities.photosList, (_) {
      _checkPermission(HardwarePermissions.photos);
      return _native('listSavedPhotos');
    });
    registerRequest(HardwareCapabilities.photosDelete, (params) {
      _checkPermission(HardwarePermissions.photos);
      final path = _string(params, 'filePath');
      if (path.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'filePath must not be empty',
        );
      }
      return _native(
        'deleteSavedPhoto',
        params: <String, dynamic>{'filePath': path},
      );
    });
    registerRequest(HardwareCapabilities.bluetoothScan, (params) {
      _checkPermission(HardwarePermissions.bluetooth);
      final timeoutMs = _boundedInt(
        params['timeoutMs'],
        field: 'timeoutMs',
        fallback: 1600,
        min: 250,
        max: 30000,
      );
      final suppliedToken = params['scanToken'];
      final progressNames = params['progressDeviceNames'];
      String? progressStreamId;
      if (progressNames != null) {
        if (progressNames is! List ||
            progressNames.isEmpty ||
            progressNames.length > 16 ||
            progressNames.any(
              (value) => value is! String || value.isEmpty || value.length > 64,
            )) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'Invalid scan progress names',
          );
        }
        final token = _bluetoothScanToken(suppliedToken);
        progressStreamId = '$pluginId:$_trustedSessionId:$token';
        if (!_scanProgressStreams.contains(progressStreamId)) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'Scan progress stream is not active',
          );
        }
      }
      return _native(
        'startBleScan',
        params: <String, dynamic>{
          'timeoutMs': timeoutMs,
          if (suppliedToken != null)
            'scanToken': _bluetoothScanToken(suppliedToken),
          if (progressStreamId != null) ...<String, dynamic>{
            'progressStreamId': progressStreamId,
            'progressDeviceNames': progressNames,
          },
          ..._trustedSessionArguments(),
        },
        timeout: Duration(milliseconds: timeoutMs + 3000),
      );
    });
    registerStream(HardwareCapabilities.bluetoothScanProgress, (remote) {
      _checkPermission(HardwarePermissions.bluetooth);
      return _openHardwareStream(
        remote,
        kind: 'ble.scanProgress',
        params: const <String, dynamic>{},
        eventOnly: true,
      );
    });
    for (final (capability, nativeMethod) in const [
      (HardwareCapabilities.bluetoothCancelScan, 'cancelBleScan'),
      (HardwareCapabilities.bluetoothFinishScan, 'finishBleScan'),
    ]) {
      registerRequest(capability, (params) {
        _checkPermission(HardwarePermissions.bluetooth);
        if (params.length != 1) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'scanToken must be the only parameter',
          );
        }
        return _native(
          nativeMethod,
          params: <String, dynamic>{
            'scanToken': _bluetoothScanToken(params['scanToken']),
            ..._trustedSessionArguments(),
          },
        );
      });
    }
    registerRequest(HardwareCapabilities.bluetoothConnect, (params) {
      _checkPermission(HardwarePermissions.bluetooth);
      final deviceId = _string(params, 'deviceId');
      if (deviceId.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'deviceId must not be empty',
        );
      }
      return _native(
        'connectBleDevice',
        params: <String, dynamic>{
          'deviceId': deviceId,
          ..._trustedSessionArguments(),
        },
        timeout: const Duration(seconds: 15),
      );
    });
    registerRequest(HardwareCapabilities.bluetoothDisconnect, (params) {
      _checkPermission(HardwarePermissions.bluetooth);
      final deviceId = _string(params, 'deviceId');
      if (deviceId.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'deviceId must not be empty',
        );
      }
      return _native(
        'disconnectBleDevice',
        params: <String, dynamic>{
          'deviceId': deviceId,
          ..._trustedSessionArguments(),
        },
        timeout: const Duration(seconds: 14),
      );
    });
    registerRequest(HardwareCapabilities.bluetoothRead, (params) {
      _checkPermission(HardwarePermissions.bluetooth);
      return _native(
        'readBleCharacteristic',
        params: _bleRequestArguments(params, includeWithResponse: false),
        timeout: const Duration(seconds: 10),
      );
    });
    registerRequest(HardwareCapabilities.bluetoothWrite, (params) {
      _checkPermission(HardwarePermissions.bluetooth);
      return _native(
        'writeBleCharacteristic',
        params: _bleRequestArguments(params, requireValue: true),
        timeout: const Duration(seconds: 10),
      );
    });
    if (preserveBleConnectionOnSuspend) {
      registerRequest(HardwareCapabilities.bluetoothConnectionState, (params) {
        _checkPermission(HardwarePermissions.bluetooth);
        return _native(
          'getBleConnectionState',
          params: {
            'deviceId': _string(params, 'deviceId'),
            ..._trustedSessionArguments(),
          },
          timeout: const Duration(seconds: 2),
        );
      });
      registerRequest(HardwareCapabilities.bluetoothRegisterSuspendStop, (
        params,
      ) {
        _checkPermission(HardwarePermissions.bluetooth);
        final frames = params['frames'];
        final writeWithResponse = params['writeWithResponse'];
        if (writeWithResponse is! bool ||
            frames is! List ||
            frames.isEmpty ||
            frames.length > 2 ||
            frames.any(
              (frame) =>
                  frame is! List ||
                  frame.isEmpty ||
                  frame.length > 32 ||
                  frame.any((byte) => byte is! int || byte < 0 || byte > 255),
            )) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'Invalid bounded Bluetooth suspend STOP recipe',
          );
        }
        return _native(
          'registerBleSuspendStop',
          params: {
            ..._bleRequestArguments(params, includeWithResponse: false),
            'writeWithResponse': writeWithResponse,
            'frames': frames,
          },
          timeout: const Duration(seconds: 2),
        );
      });
    }
    registerStream(HardwareCapabilities.bluetoothNotifications, (remote) {
      _checkPermission(HardwarePermissions.bluetooth);
      return _openHardwareStream(
        remote,
        kind: 'ble.notifications',
        params: _bleRequestArguments(remote.params, includeWithResponse: false),
      );
    });
    registerRequest(HardwareCapabilities.sensorsRead, (_) {
      _checkPermission(HardwarePermissions.sensors);
      final operation = _nextSensorOperation();
      return _native(
        'readSensors',
        params: <String, dynamic>{
          ...operation.toNativeArguments(),
          ..._trustedSessionArguments(),
          'timeoutMs': requestTimeout.inMilliseconds,
        },
        timeout: requestTimeout,
        onTimeout: () => _cancelSensorOperation(operation),
      );
    });
    registerStream(HardwareCapabilities.sensorsWatch, (remote) {
      _checkPermission(HardwarePermissions.sensors);
      return _openHardwareStream(
        remote,
        kind: 'sensors',
        params: <String, dynamic>{
          'samplingHz': _boundedInt(
            remote.params['samplingHz'],
            field: 'samplingHz',
            fallback: 10,
            min: 1,
            max: 60,
          ),
        },
      );
    });
    registerRequest(HardwareCapabilities.biometricAuthenticate, (params) {
      _checkPermission(HardwarePermissions.biometrics);
      final reason = params['reason'] == null
          ? 'Authenticate to continue'
          : _string(params, 'reason');
      if (reason.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'biometric reason must not be empty',
        );
      }
      return _native(
        'authenticateBiometrics',
        params: <String, dynamic>{
          'reason': reason,
          ..._trustedSessionArguments(),
        },
        timeout: const Duration(seconds: 30),
      );
    });
    registerRequest(HardwareCapabilities.locationCurrent, (_) {
      _checkPermission(HardwarePermissions.location);
      return _native(
        'getCurrentLocation',
        params: _trustedSessionArguments(),
        timeout: const Duration(seconds: 30),
      );
    });
    registerRequest(HardwareCapabilities.weatherCurrent, (params) {
      _checkPermission(HardwarePermissions.network);
      return _weather(params);
    });
  }

  @override
  FutureOr<void> activate(PocketPluginContext context) {
    _activeContext = context;
    _trustedSessionId = _sessionIdentity(context);
  }

  @override
  bool get closeStreamsGracefullyOnSuspend => preserveBleConnectionOnSuspend;

  @override
  Future<void> suspend(PocketPluginContext context) =>
      _tearDownHardware(preserveBleConnection: preserveBleConnectionOnSuspend);

  @override
  Future<void> deactivate(PocketPluginContext context) => _tearDownHardware();

  @override
  Future<void> dispose() => _tearDownHardware();

  Future<void> _tearDownHardware({bool preserveBleConnection = false}) async {
    await _stopAllHardwareStreams();
    _activeContext = null;
    await _stopPreviewBestEffort();
    if (preserveBleConnection) {
      try {
        final reply = await _native(
          'suspendBleSession',
          params: _trustedSessionArguments(),
          timeout: requestTimeout,
        );
        if (reply['suspended'] == true) {
          // Keep the trusted ID for disposal while the plugin is inactive.
          _stopped = true;
          return;
        }
      } catch (_) {
        // An unsupported or failed suspend must fail closed.
      }
    }
    await _disposeNativeSessionBestEffort();
    _trustedSessionId = null;
    _stopped = true;
  }

}
