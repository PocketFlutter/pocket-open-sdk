part of '../hardware_plugin.dart';

enum HardwareFeature {
  camera,
  bluetooth,
  sensors,
  location,
  biometrics,
  weather,
}

abstract final class HardwareFeatures {
  static const all = <HardwareFeature>{
    HardwareFeature.camera,
    HardwareFeature.bluetooth,
    HardwareFeature.sensors,
    HardwareFeature.location,
    HardwareFeature.biometrics,
    HardwareFeature.weather,
  };

  static Set<String> capabilities(HardwareFeature feature) => switch (feature) {
    HardwareFeature.camera => <String>{
      HardwareCapabilities.cameraPreviewStart,
      HardwareCapabilities.cameraPreviewStop,
      HardwareCapabilities.cameraLensSwitch,
      HardwareCapabilities.cameraFlashToggle,
      HardwareCapabilities.cameraCapture,
      HardwareCapabilities.photosList,
      HardwareCapabilities.photosDelete,
    },
    HardwareFeature.bluetooth => <String>{
      HardwareCapabilities.bluetoothScan,
      HardwareCapabilities.bluetoothScanProgress,
      HardwareCapabilities.bluetoothCancelScan,
      HardwareCapabilities.bluetoothFinishScan,
      HardwareCapabilities.bluetoothConnect,
      HardwareCapabilities.bluetoothDisconnect,
      HardwareCapabilities.bluetoothRead,
      HardwareCapabilities.bluetoothWrite,
      HardwareCapabilities.bluetoothNotifications,
    },
    HardwareFeature.sensors => <String>{
      HardwareCapabilities.sensorsRead,
      HardwareCapabilities.sensorsWatch,
    },
    HardwareFeature.location => <String>{HardwareCapabilities.locationCurrent},
    HardwareFeature.biometrics => <String>{
      HardwareCapabilities.biometricAuthenticate,
    },
    HardwareFeature.weather => <String>{HardwareCapabilities.weatherCurrent},
  };
}

/// Routes only to native packages selected by the trusted consumer.
HardwarePlatform createHardwarePlatform(Set<HardwareFeature> features) =>
    _HardwarePlatforms(features);

final class _HardwarePlatforms
    implements HardwarePlatform, HardwareStreamingPlatform {
  _HardwarePlatforms(Set<HardwareFeature> features)
    : _platforms = <HardwareFeature, MethodChannelHardwarePlatform>{
        for (final feature in features)
          if (feature != HardwareFeature.weather)
            feature: MethodChannelHardwarePlatform(
              channel: MethodChannel(
                '$hardwareMethodChannelName/${feature.name}',
              ),
              events: EventChannel(
                '$hardwareMethodChannelName/${feature.name}/events',
              ),
            ),
      };

  final Map<HardwareFeature, MethodChannelHardwarePlatform> _platforms;
  Stream<Object?>? _events;

  HardwareFeature _feature(String method, Map<String, dynamic> arguments) {
    if (method == 'startHardwareStream' || method == 'stopHardwareStream') {
      return switch (arguments['kind']) {
        'sensors' => HardwareFeature.sensors,
        'ble.notifications' => HardwareFeature.bluetooth,
        _ => throw const HardwarePlatformException(
          'invalid_argument',
          'hardware stream kind must be sensors or ble.notifications',
        ),
      };
    }
    if (method.contains('Ble')) return HardwareFeature.bluetooth;
    if (method.contains('Sensor')) return HardwareFeature.sensors;
    if (method == 'getCurrentLocation') return HardwareFeature.location;
    if (method == 'authenticateBiometrics') return HardwareFeature.biometrics;
    return HardwareFeature.camera;
  }

  MethodChannelHardwarePlatform _platform(
    String method,
    Map<String, dynamic> arguments,
  ) {
    final feature = _feature(method, arguments);
    final value = _platforms[feature];
    if (value == null) {
      throw HardwarePlatformException(
        'hardware_unsupported',
        '${feature.name} provider was not selected',
      );
    }
    return value;
  }

  @override
  Future<Map<String, dynamic>> invoke(
    String method, [
    Map<String, dynamic> arguments = const {},
  ]) async {
    if (method == 'disposeSession') {
      await Future.wait(
        _platforms.values.map((platform) => platform.invoke(method, arguments)),
      );
      return <String, dynamic>{'ok': true};
    }
    return _platform(method, arguments).invoke(method, arguments);
  }

  @override
  Future<Map<String, dynamic>> startHardwareStream(
    Map<String, dynamic> arguments,
  ) => _platform(
    'startHardwareStream',
    arguments,
  ).startHardwareStream(arguments);

  @override
  Future<Map<String, dynamic>> stopHardwareStream(
    Map<String, dynamic> arguments,
  ) => _platform('stopHardwareStream', arguments).stopHardwareStream(arguments);

  @override
  Stream<Object?> get hardwareEvents => _events ??= _mergedEvents();

  Stream<Object?> _mergedEvents() {
    final subscriptions = <StreamSubscription<Object?>>[];
    late final StreamController<Object?> controller;
    controller = StreamController<Object?>.broadcast(
      onListen: () {
        for (final entry in _platforms.entries) {
          if (entry.key != HardwareFeature.bluetooth &&
              entry.key != HardwareFeature.sensors)
            continue;
          subscriptions.add(
            entry.value.hardwareEvents.listen(
              controller.add,
              onError: controller.addError,
            ),
          );
        }
      },
      onCancel: () {
        for (final subscription in subscriptions) {
          unawaited(subscription.cancel());
        }
        subscriptions.clear();
      },
    );
    return controller.stream;
  }
}

abstract final class HardwarePermissions {
  static const String camera = 'hardware.camera';
  static const String photos = 'hardware.photos';
  static const String bluetooth = 'hardware.bluetooth';
  static const String sensors = 'hardware.sensors';
  static const String biometrics = 'hardware.biometrics';
  static const String location = 'hardware.location';
  static const String microphone = 'hardware.microphone';
  static const String network = 'hardware.network';

  static const Set<String> all = <String>{
    camera,
    photos,
    bluetooth,
    sensors,
    biometrics,
    location,
    microphone,
    network,
  };
}

abstract final class HardwareCapabilities {
  static const String permissions = 'hardware.permissions';
  static const String requestPermission = 'hardware.permissions.request';
  static const String cameraPreviewStart = 'hardware.camera.preview.start';
  static const String cameraPreviewStop = 'hardware.camera.preview.stop';
  static const String cameraLensSwitch = 'hardware.camera.lens.switch';
  static const String cameraFlashToggle = 'hardware.camera.flash.toggle';
  static const String cameraCapture = 'hardware.camera.capture';
  static const String photosList = 'hardware.photos.list';
  static const String photosDelete = 'hardware.photos.delete';
  static const String bluetoothScan = 'hardware.bluetooth.scan';
  static const String bluetoothScanProgress = 'hardware.bluetooth.scanProgress';
  static const String bluetoothCancelScan = 'hardware.bluetooth.cancelScan';
  static const String bluetoothFinishScan = 'hardware.bluetooth.finishScan';
  static const String bluetoothConnect = 'hardware.bluetooth.connect';
  static const String bluetoothDisconnect = 'hardware.bluetooth.disconnect';
  static const String bluetoothRead = 'hardware.bluetooth.read';
  static const String bluetoothWrite = 'hardware.bluetooth.write';
  static const String bluetoothConnectionState =
      'hardware.bluetooth.connectionState';
  static const String bluetoothRegisterSuspendStop =
      'hardware.bluetooth.registerSuspendStop';
  static const String bluetoothNotifications =
      'hardware.bluetooth.notifications';
  static const String sensorsRead = 'hardware.sensors.read';
  static const String sensorsWatch = 'hardware.sensors.watch';
  static const String biometricAuthenticate =
      'hardware.biometrics.authenticate';
  static const String locationCurrent = 'hardware.location.current';
  static const String weatherCurrent = 'hardware.weather.current';

  static const Set<String> all = <String>{
    permissions,
    requestPermission,
    cameraPreviewStart,
    cameraPreviewStop,
    cameraLensSwitch,
    cameraFlashToggle,
    cameraCapture,
    photosList,
    photosDelete,
    bluetoothScan,
    bluetoothScanProgress,
    bluetoothCancelScan,
    bluetoothFinishScan,
    bluetoothConnect,
    bluetoothDisconnect,
    bluetoothRead,
    bluetoothWrite,
    bluetoothConnectionState,
    bluetoothRegisterSuspendStop,
    bluetoothNotifications,
    sensorsRead,
    sensorsWatch,
    biometricAuthenticate,
    locationCurrent,
    weatherCurrent,
  };
}

typedef HardwareTextureCallback = void Function(int textureId);

/// Small platform boundary used by the provider and by unit tests.  The
/// production implementation is a Flutter method channel; tests can provide
/// a deterministic implementation without claiming that hardware succeeded.
abstract interface class HardwarePlatform {
  Future<Map<String, dynamic>> invoke(
    String method, [
    Map<String, dynamic> arguments = const <String, dynamic>{},
  ]);
}

/// Optional extension implemented by a platform boundary that can deliver
/// long-lived native hardware events. Existing [HardwarePlatform] fakes remain
/// valid and simply report streaming as unavailable when this interface is not
/// implemented.
abstract interface class HardwareStreamingPlatform {
  /// One process-local broadcast source for all native hardware streams.
  /// Events are maps containing `streamId` and one of `data`, `error`, or
  /// `done`; consumers must route only their own stream id.
  Stream<Object?> get hardwareEvents;

  Future<Map<String, dynamic>> startHardwareStream(
    Map<String, dynamic> arguments,
  );

  /// Receives kind, streamId and the trusted sessionId, just like start.
  Future<Map<String, dynamic>> stopHardwareStream(
    Map<String, dynamic> arguments,
  );
}

final class HardwarePlatformException implements Exception {
  const HardwarePlatformException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HardwarePlatformException($code): $message';
}

final class MethodChannelHardwarePlatform
    implements HardwarePlatform, HardwareStreamingPlatform {
  MethodChannelHardwarePlatform({MethodChannel? channel, EventChannel? events})
    : channel = channel ?? const MethodChannel(hardwareMethodChannelName),
      events = events ?? const EventChannel(hardwareEventsChannelName),
      _defaultPlatform = channel == null && events == null
          ? _HardwarePlatforms(HardwareFeatures.all)
          : null;

  static final Map<String, Stream<Object?>> _sharedHardwareEvents =
      <String, Stream<Object?>>{};

  final MethodChannel channel;
  final EventChannel events;
  final _HardwarePlatforms? _defaultPlatform;

  @override
  Stream<Object?> get hardwareEvents =>
      _defaultPlatform?.hardwareEvents ??
      _sharedHardwareEvents.putIfAbsent(
        events.name,
        () => events.receiveBroadcastStream(),
      );

  @override
  Future<Map<String, dynamic>> startHardwareStream(
    Map<String, dynamic> arguments,
  ) => invoke('startHardwareStream', arguments);

  @override
  Future<Map<String, dynamic>> stopHardwareStream(
    Map<String, dynamic> arguments,
  ) => invoke('stopHardwareStream', arguments);

  @override
  Future<Map<String, dynamic>> invoke(
    String method, [
    Map<String, dynamic> arguments = const <String, dynamic>{},
  ]) async {
    if (_defaultPlatform case final platform?) {
      return platform.invoke(method, arguments);
    }
    if (_isOhosUnsupportedNativeHost) {
      if (method == 'disposeSession') {
        return <String, dynamic>{'ok': true, 'disposed': false};
      }
      throw HardwarePlatformException(
        'capability_unavailable',
        'Hardware capability "$method" is unavailable on HarmonyOS (ohos)',
      );
    }
    try {
      final value = await channel.invokeMethod<Object?>(method, arguments);
      if (value is! Map) {
        throw const HardwarePlatformException(
          'hardware_invalid_response',
          'native hardware provider returned a non-object response',
        );
      }
      return Map<String, dynamic>.from(value);
    } on HardwarePlatformException {
      rethrow;
    } on MissingPluginException catch (error) {
      throw HardwarePlatformException(
        'capability_unavailable',
        error.message ?? 'hardware provider is unavailable on this platform',
      );
    } on PlatformException catch (error) {
      throw HardwarePlatformException(
        error.code.isEmpty ? 'hardware_platform_error' : error.code,
        error.message ?? 'native hardware provider failed',
      );
    }
  }
}

bool get _isOhosUnsupportedNativeHost =>
    !kIsWeb && Platform.operatingSystem == 'ohos';

typedef HardwarePermissionHandler =
    Future<Map<String, dynamic>> Function(
      String permission, {
      required bool request,
    });

typedef HardwareWeatherFetcher = Future<Map<String, dynamic>> Function(Uri uri);

String _newSensorOwnerToken() {
  final random = math.Random.secure();
  return List<int>.generate(
    16,
    (_) => random.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

final class _SensorOperationIdentity {
  const _SensorOperationIdentity(this.ownerToken, this.operationId);

  final String ownerToken;
  final int operationId;

  Map<String, dynamic> toNativeArguments() => <String, dynamic>{
    'ownerToken': ownerToken,
    'operationId': operationId,
  };
}

final class _HardwareStreamBinding {
  _HardwareStreamBinding(this.streamId, this.controller, this._stop);

  final String streamId;
  final StreamController<Object?> controller;
  final Future<void> Function() _stop;
  StreamSubscription<Object?>? eventsSubscription;
  Future<void>? startFuture;

  Future<void> stop() => _stop();
}

const PocketPluginSchema _bleSelectorSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'deviceId': PocketPluginSchema.string(),
    'serviceUuid': PocketPluginSchema.string(),
    'characteristicUuid': PocketPluginSchema.string(),
  },
  required: <String>{'deviceId', 'serviceUuid', 'characteristicUuid'},
);

const PocketPluginSchema _bleDeviceSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'deviceId': PocketPluginSchema.string(),
  },
  required: <String>{'deviceId'},
);

const PocketPluginSchema _bleWriteSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'deviceId': PocketPluginSchema.string(),
    'serviceUuid': PocketPluginSchema.string(),
    'characteristicUuid': PocketPluginSchema.string(),
    'value': PocketPluginSchema.array(PocketPluginSchema.integer()),
    'withResponse': PocketPluginSchema.boolean(),
  },
  required: <String>{'deviceId', 'serviceUuid', 'characteristicUuid', 'value'},
);

const PocketPluginSchema _sensorWatchSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'samplingHz': PocketPluginSchema.integer(),
  },
);

/// The network side of weather remains a host-owned service.  It consumes a
/// real location (or explicit caller coordinates) and never supplies seeded or
/// simulated values when platform/network support is missing.
