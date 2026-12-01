part of '../hardware_plugin.dart';

const PocketPluginDescriptor _fullDescriptor = PocketPluginDescriptor(
    id: hardwarePluginId,
    version: '1.0.0',
    description:
        'Compiled host camera, photos, BLE, sensors, biometrics, location and weather provider',
    permissions: const <String>{},
    optionalPermissions: HardwarePermissions.all,
    limits: PocketPluginLimits(
      maxConcurrentRequests: 4,
      maxResponseBytes: 512 * 1024,
    ),
    capabilities: <String, PocketPluginCapability>{
      HardwareCapabilities.permissions: PocketPluginCapability(
        name: HardwareCapabilities.permissions,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{},
      ),
      HardwareCapabilities.requestPermission: PocketPluginCapability(
        name: HardwareCapabilities.requestPermission,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{},
        optionalPermissions: HardwarePermissions.all,
      ),
      HardwareCapabilities.cameraPreviewStart: PocketPluginCapability(
        name: HardwareCapabilities.cameraPreviewStart,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.camera},
      ),
      HardwareCapabilities.cameraPreviewStop: PocketPluginCapability(
        name: HardwareCapabilities.cameraPreviewStop,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.camera},
      ),
      HardwareCapabilities.cameraLensSwitch: PocketPluginCapability(
        name: HardwareCapabilities.cameraLensSwitch,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.camera},
      ),
      HardwareCapabilities.cameraFlashToggle: PocketPluginCapability(
        name: HardwareCapabilities.cameraFlashToggle,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.camera},
      ),
      HardwareCapabilities.cameraCapture: PocketPluginCapability(
        name: HardwareCapabilities.cameraCapture,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.camera},
      ),
      HardwareCapabilities.photosList: PocketPluginCapability(
        name: HardwareCapabilities.photosList,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.photos},
      ),
      HardwareCapabilities.photosDelete: PocketPluginCapability(
        name: HardwareCapabilities.photosDelete,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.photos},
      ),
      HardwareCapabilities.bluetoothScan: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothScan,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothScanProgress: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothScanProgress,
        kind: PocketCapabilityKind.stream,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothCancelScan: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothCancelScan,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothFinishScan: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothFinishScan,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothConnect: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothConnect,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothDisconnect: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothDisconnect,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
        schema: PocketPluginCapabilitySchema(
          parameters: _bleDeviceSchema,
          result: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'ok': PocketPluginSchema.boolean(),
              'realBle': PocketPluginSchema.boolean(),
              'deviceId': PocketPluginSchema.string(),
              'disconnected': PocketPluginSchema.boolean(),
              'closeConfirmed': PocketPluginSchema.boolean(),
              'alreadyClosed': PocketPluginSchema.boolean(),
              'pendingConnectCancelled': PocketPluginSchema.boolean(),
            },
            required: <String>{
              'ok',
              'realBle',
              'deviceId',
              'disconnected',
              'closeConfirmed',
              'alreadyClosed',
              'pendingConnectCancelled',
            },
          ),
        ),
      ),
      HardwareCapabilities.bluetoothRead: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothRead,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
        schema: PocketPluginCapabilitySchema(
          parameters: _bleSelectorSchema,
          result: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'ok': PocketPluginSchema.boolean(),
              'realBle': PocketPluginSchema.boolean(),
              'device': PocketPluginSchema.string(),
              'deviceId': PocketPluginSchema.string(),
              'serviceUuid': PocketPluginSchema.string(),
              'characteristicUuid': PocketPluginSchema.string(),
              'value': PocketPluginSchema.array(PocketPluginSchema.integer()),
              'bytesRead': PocketPluginSchema.integer(),
            },
          ),
        ),
      ),
      HardwareCapabilities.bluetoothWrite: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothWrite,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
        schema: PocketPluginCapabilitySchema(
          parameters: _bleWriteSchema,
          result: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'ok': PocketPluginSchema.boolean(),
              'realBle': PocketPluginSchema.boolean(),
              'device': PocketPluginSchema.string(),
              'deviceId': PocketPluginSchema.string(),
              'serviceUuid': PocketPluginSchema.string(),
              'characteristicUuid': PocketPluginSchema.string(),
              'bytesWritten': PocketPluginSchema.integer(),
              'written': PocketPluginSchema.boolean(),
              'withResponse': PocketPluginSchema.boolean(),
            },
          ),
        ),
      ),
      HardwareCapabilities.bluetoothConnectionState: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothConnectionState,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothRegisterSuspendStop: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothRegisterSuspendStop,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.bluetooth},
      ),
      HardwareCapabilities.bluetoothNotifications: PocketPluginCapability(
        name: HardwareCapabilities.bluetoothNotifications,
        kind: PocketCapabilityKind.stream,
        permissions: const <String>{HardwarePermissions.bluetooth},
        schema: PocketPluginCapabilitySchema(
          parameters: _bleSelectorSchema,
          streamItem: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'realBle': PocketPluginSchema.boolean(),
              'device': PocketPluginSchema.string(),
              'deviceId': PocketPluginSchema.string(),
              'serviceUuid': PocketPluginSchema.string(),
              'characteristicUuid': PocketPluginSchema.string(),
              'value': PocketPluginSchema.array(PocketPluginSchema.integer()),
              'timestampMs': PocketPluginSchema.integer(),
            },
          ),
        ),
      ),
      HardwareCapabilities.sensorsRead: PocketPluginCapability(
        name: HardwareCapabilities.sensorsRead,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.sensors},
      ),
      HardwareCapabilities.sensorsWatch: PocketPluginCapability(
        name: HardwareCapabilities.sensorsWatch,
        kind: PocketCapabilityKind.stream,
        permissions: const <String>{HardwarePermissions.sensors},
        schema: PocketPluginCapabilitySchema(
          parameters: _sensorWatchSchema,
          streamItem: PocketPluginSchema.object(
            properties: <String, PocketPluginSchema>{
              'realSensors': PocketPluginSchema.boolean(),
              'sensor': PocketPluginSchema.string(),
              'sensorType': PocketPluginSchema.integer(),
              'values': PocketPluginSchema.array(PocketPluginSchema.number()),
              'x': PocketPluginSchema.number(),
              'y': PocketPluginSchema.number(),
              'z': PocketPluginSchema.number(),
              'timestampNs': PocketPluginSchema.integer(),
              'accelX': PocketPluginSchema.number(),
              'accelY': PocketPluginSchema.number(),
              'accelZ': PocketPluginSchema.number(),
              'gravityX': PocketPluginSchema.number(),
              'gravityY': PocketPluginSchema.number(),
              'gravityZ': PocketPluginSchema.number(),
              'gyroX': PocketPluginSchema.number(),
              'gyroY': PocketPluginSchema.number(),
              'gyroZ': PocketPluginSchema.number(),
              'pitch': PocketPluginSchema.number(),
              'roll': PocketPluginSchema.number(),
              'yaw': PocketPluginSchema.number(),
              'pressureHpa': PocketPluginSchema.number(),
              'relativeAltitudeM': PocketPluginSchema.number(),
              'magneticX': PocketPluginSchema.number(),
              'magneticY': PocketPluginSchema.number(),
              'magneticZ': PocketPluginSchema.number(),
              'timestamp': PocketPluginSchema.string(),
            },
          ),
        ),
      ),
      HardwareCapabilities.biometricAuthenticate: PocketPluginCapability(
        name: HardwareCapabilities.biometricAuthenticate,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.biometrics},
      ),
      HardwareCapabilities.locationCurrent: PocketPluginCapability(
        name: HardwareCapabilities.locationCurrent,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.location},
      ),
      HardwareCapabilities.weatherCurrent: PocketPluginCapability(
        name: HardwareCapabilities.weatherCurrent,
        kind: PocketCapabilityKind.request,
        permissions: const <String>{HardwarePermissions.network},
        optionalPermissions: const <String>{HardwarePermissions.location},
      ),
    },
  );

  /// Builds the exact descriptor for [features] and [pluginId] without
  /// constructing native `MethodChannel` or `EventChannel` bridges at boot.
