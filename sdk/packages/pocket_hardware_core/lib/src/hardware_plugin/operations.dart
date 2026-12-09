part of '../hardware_plugin.dart';

extension _HardwareCapabilityPluginOps on HardwareCapabilityPlugin {
  Future<Map<String, dynamic>> _startPreview(
    Map<String, dynamic> params,
  ) async {
    final operationEpoch = ++_previewEpoch;
    return _serializeCamera(() async {
      final lens = params['lens'] ?? 'back';
      _validateLens(lens);
      final result = await _native(
        'startCameraPreview',
        params: <String, dynamic>{'lens': lens},
        timeout: requestTimeout,
      );
      final textureId = _intFrom(result['textureId']);
      final width = _intFrom(result['width']);
      final height = _intFrom(result['height']);
      if (textureId == null ||
          textureId < 0 ||
          width == null ||
          width <= 0 ||
          height == null ||
          height <= 0) {
        throw const PocketCapabilityException(
          'hardware_invalid_response',
          'camera preview did not return textureId, width and height',
        );
      }
      if (operationEpoch != _previewEpoch) {
        // A deactivation/stop overtook this native call.  The native manager
        // may have created a session after the stop, so clean it up while the
        // camera operation tail still excludes a newer start.
        await _native('stopCameraPreview', timeout: requestTimeout);
        throw const PocketCapabilityException(
          'plugin_revoked',
          'camera preview request completed after deactivation',
        );
      }
      _stopped = false;
      _registerTexture(textureId);
      return <String, dynamic>{
        ...result,
        'textureId': textureId,
        'surfaceId': textureId,
        'width': width,
        'height': height,
      };
    });
  }

  bool get _isOhosDefaultHardwarePlatform =>
      _isOhosUnsupportedNativeHost &&
      (_platform is _HardwarePlatforms ||
          _platform is MethodChannelHardwarePlatform);

  Future<Map<String, dynamic>> _switchCameraLens(
    Map<String, dynamic> params,
  ) async {
    final lens = params['lens'];
    if (lens != null) _validateLens(lens);
    if (_isOhosDefaultHardwarePlatform) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Camera capability is unavailable on HarmonyOS (ohos)',
      );
    }
    if (_stopped) {
      return <String, dynamic>{'stopped': true, 'lens': lens ?? 'back'};
    }
    final epoch = ++_previewEpoch;
    return _serializeCamera(() async {
      if (_stopped || epoch != _previewEpoch) {
        return <String, dynamic>{'stopped': true, 'lens': lens ?? 'back'};
      }
      final result = await _native(
        'switchCameraLens',
        params: <String, dynamic>{if (lens != null) 'lens': lens},
        timeout: requestTimeout,
      );
      final surfaceId = _intFrom(result['surfaceId'] ?? result['textureId']);
      if (_stopped || epoch != _previewEpoch) {
        if (surfaceId != null && onTextureReleased != null) {
          onTextureReleased?.call(surfaceId);
        }
        await _native('stopCameraPreview', timeout: requestTimeout);
        return <String, dynamic>{'stopped': true, 'lens': lens ?? 'back'};
      }
      if (surfaceId != null) {
        _registerTexture(surfaceId);
      }
      return result;
    });
  }

  Future<Map<String, dynamic>> _stopPreview() async {
    ++_previewEpoch;
    return _serializeCamera(() async {
      try {
        final result = await _native(
          'stopCameraPreview',
          timeout: requestTimeout,
        );
        _releaseTexture();
        _stopped = true;
        return result;
      } catch (_) {
        // If the native process has already gone away, its texture cannot be
        // used by the new guest either.  Remove the renderer surface locally.
        _releaseTexture();
        _stopped = true;
        rethrow;
      }
    });
  }

  Future<void> _stopPreviewBestEffort() async {
    ++_previewEpoch;
    if (_textureId == null && _stopped) return;
    try {
      await _stopPreview();
    } catch (_) {
      // Deactivation must not mask a guest cutover.  The native implementation
      // is idempotent, and the texture callback has already been revoked.
    }
  }

  Future<void> _disposeNativeSessionBestEffort() async {
    try {
      await _native(
        'disposeSession',
        params: <String, dynamic>{
          ..._trustedSessionArguments(),
          'sensorOwnerToken': _sensorOwnerToken,
        },
        timeout: requestTimeout,
      );
    } catch (_) {
      // The provider can already be gone during a host cutover.  The native
      // side still receives this call whenever its channel is alive, while a
      // failed cleanup must not prevent the next guest from mounting.
    }
  }

  String _sessionIdentity(PocketPluginContext context) =>
      '${context.appId}:${context.sessionId}${pluginId == hardwarePluginId ? '' : ':$pluginId'}';


  Map<String, dynamic> _trustedSessionArguments() {
    final sessionId = _trustedSessionId;
    if (sessionId == null || sessionId.isEmpty) {
      throw const PocketCapabilityException(
        'plugin_revoked',
        'hardware plugin has no active trusted session',
      );
    }
    return <String, dynamic>{'sessionId': sessionId};
  }

  Map<String, dynamic> _bleRequestArguments(
    Map<String, dynamic> params, {
    bool requireValue = false,
    bool includeWithResponse = true,
  }) {
    final deviceId = _string(params, 'deviceId');
    final serviceUuid = _string(params, 'serviceUuid');
    final characteristicUuid = _string(params, 'characteristicUuid');
    if (deviceId.trim().isEmpty ||
        serviceUuid.trim().isEmpty ||
        characteristicUuid.trim().isEmpty) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'deviceId, serviceUuid, and characteristicUuid must not be empty',
      );
    }
    final result = <String, dynamic>{
      'deviceId': deviceId,
      'serviceUuid': serviceUuid,
      'characteristicUuid': characteristicUuid,
      ..._trustedSessionArguments(),
    };
    if (includeWithResponse) {
      final withResponse = params['withResponse'];
      if (withResponse != null && withResponse is! bool) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'withResponse must be a boolean',
        );
      }
      result['withResponse'] = withResponse ?? true;
    }
    if (requireValue) {
      final value = params['value'];
      if (value is! List || value.any((item) => item is! num || item is bool)) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'value must be an array of bytes',
        );
      }
      final bytes = <int>[];
      for (final item in value) {
        final number = (item as num);
        if (!number.isFinite || number % 1 != 0 || number < 0 || number > 255) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'value bytes must be integers between 0 and 255',
          );
        }
        bytes.add(number.toInt());
      }
      if (bytes.length > 512) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'value must not exceed 512 bytes',
        );
      }
      result['value'] = bytes;
    }
    return result;
  }

  Stream<Object?> _openHardwareStream(
    PocketHostStreamContext remote, {
    required String kind,
    required Map<String, dynamic> params,
    bool eventOnly = false,
  }) {
    if (_isOhosDefaultHardwarePlatform) {
      return Stream<Object?>.error(
        PocketCapabilityException(
          'capability_unavailable',
          'Hardware stream "$kind" is unavailable on HarmonyOS (ohos)',
        ),
      );
    }
    final streamingPlatform = _platform is HardwareStreamingPlatform
        ? _platform as HardwareStreamingPlatform
        : null;
    if (streamingPlatform == null) {
      return Stream<Object?>.error(
        const PocketCapabilityException(
          'hardware_streaming_unsupported',
          'native hardware event streaming is unavailable',
        ),
      );
    }
    final guestStreamId = remote.streamId;
    final trustedSessionId = _trustedSessionId;
    if (trustedSessionId == null || trustedSessionId.isEmpty) {
      return Stream<Object?>.error(
        const PocketCapabilityException(
          'plugin_revoked',
          'hardware plugin has no active trusted session',
        ),
      );
    }
    // Native stream ids are never guest-controlled bare ids. Prefixing with
    // both the provider and trusted host session prevents a stale stream from
    // one guest/session from colliding with a later stream on the process-wide
    // EventChannel. The guest still sees only its own original stream id via
    // PocketHost's stream bridge.
    final streamId = '$pluginId:$trustedSessionId:$guestStreamId';
    final existing = _activeHardwareStreams[streamId];
    if (existing != null) {
      return Stream<Object?>.error(
        const PocketCapabilityException(
          'hardware_stream_exists',
          'hardware stream id is already active',
        ),
      );
    }

    late final _HardwareStreamBinding binding;
    final controller = StreamController<Object?>(sync: true);
    var cleaned = false;
    Future<void> stop({bool closeController = true}) async {
      if (cleaned) return;
      cleaned = true;
      _activeHardwareStreams.remove(streamId);
      _scanProgressStreams.remove(streamId);
      await binding.eventsSubscription?.cancel();
      binding.eventsSubscription = null;
      try {
        if (!eventOnly)
          await streamingPlatform.stopHardwareStream(<String, dynamic>{
            'streamId': streamId,
            'kind': kind,
            ..._trustedSessionArguments(),
          });
      } catch (_) {
        // The stream is already being torn down. Native cleanup is best effort
        // after a revoked MethodChannel or an already-disconnected device.
      }
      if (closeController && !controller.isClosed) {
        await controller.close();
      }
    }

    binding = _HardwareStreamBinding(streamId, controller, stop);
    _activeHardwareStreams[streamId] = binding;
    controller.onListen = () {
      if (cleaned || _activeContext == null || _activeContext!.isRevoked) {
        controller.addError(
          const PocketCapabilityException(
            'plugin_revoked',
            'hardware plugin is revoked',
          ),
        );
        unawaited(stop());
        return;
      }
      // Subscribe before asking native to start. Native may emit its first
      // sample immediately after start; the platform implementation also
      // bounds packets while the EventChannel sink is attaching.
      binding.eventsSubscription = streamingPlatform.hardwareEvents.listen(
        (event) {
          if (cleaned || event is! Map) return;
          final packet = Map<String, dynamic>.from(event);
          if ('${packet['streamId'] ?? ''}' != streamId) return;
          final errorValue = packet['error'];
          if (errorValue != null) {
            final errorMap = errorValue is Map
                ? Map<String, dynamic>.from(errorValue)
                : <String, dynamic>{'message': '$errorValue'};
            controller.addError(
              PocketCapabilityException(
                '${errorMap['code'] ?? 'hardware_stream_error'}',
                '${errorMap['message'] ?? 'hardware stream failed'}',
              ),
            );
            unawaited(stop());
            return;
          }
          if (packet['done'] == true) {
            unawaited(stop());
            return;
          }
          if (packet.containsKey('data') && !controller.isClosed) {
            controller.add(packet['data']);
          }
        },
        onError: (Object error, StackTrace stack) {
          if (cleaned || controller.isClosed) return;
          controller.addError(_asStreamException(error), stack);
          unawaited(stop());
        },
        onDone: () {
          if (cleaned) return;
          unawaited(stop());
        },
      );
      if (eventOnly) {
        _scanProgressStreams.add(streamId);
        scheduleMicrotask(() {
          if (!cleaned) controller.add(<String, dynamic>{'ready': true});
        });
        return;
      }
      final startArguments = <String, dynamic>{
        ...params,
        'kind': kind,
        'streamId': streamId,
        ..._trustedSessionArguments(),
      };
      binding.startFuture = streamingPlatform
          .startHardwareStream(startArguments)
          .then(
            (response) {
              if (response['ok'] == false && !controller.isClosed) {
                controller.addError(
                  PocketCapabilityException(
                    '${response['errorCode'] ?? response['code'] ?? 'hardware_stream_error'}',
                    '${response['error'] ?? response['message'] ?? 'hardware stream failed'}',
                  ),
                );
                unawaited(stop());
              }
            },
            onError: (Object error, StackTrace stack) {
              if (!controller.isClosed) {
                controller.addError(_asStreamException(error), stack);
              }
              unawaited(stop());
            },
          );
    };
    controller.onCancel = () => stop();
    return controller.stream;
  }

  Object _asStreamException(Object error) {
    if (error is HardwarePlatformException) {
      return PocketCapabilityException(error.code, error.message);
    }
    if (error is MissingPluginException) {
      return PocketCapabilityException(
        'capability_unavailable',
        error.message ?? 'hardware event stream is unavailable on this platform',
      );
    }
    return error;
  }

  Future<void> _stopAllHardwareStreams() async {
    final active = _activeHardwareStreams.values.toList(growable: false);
    for (final binding in active) {
      await binding.stop();
    }
  }

  Future<T> _serializeCamera<T>(Future<T> Function() operation) {
    final completion = Completer<T>();
    final previous = _cameraTail;
    final run = previous.then<void>((_) async {
      try {
        completion.complete(await operation());
      } catch (error, stack) {
        completion.completeError(error, stack);
      }
    });
    _cameraTail = run.then<void>((_) {}, onError: (_, __) {});
    return completion.future;
  }

  void _registerTexture(int textureId) {
    final previous = _textureId;
    _textureId = textureId;
    if (previous != null && previous != textureId) {
      onTextureReleased?.call(previous);
    }
    if (previous != textureId) {
      onTextureRegistered?.call(textureId);
    }
  }

  void _releaseTexture() {
    final textureId = _textureId;
    _textureId = null;
    if (textureId != null) onTextureReleased?.call(textureId);
  }

  _SensorOperationIdentity _nextSensorOperation() =>
      _SensorOperationIdentity(_sensorOwnerToken, ++_sensorOperationEpoch);

  Future<void> _cancelSensorOperation(
    _SensorOperationIdentity operation,
  ) async {
    try {
      await _platform
          .invoke('cancelSensorOperation', operation.toNativeArguments())
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Best-effort native cleanup when the caller times out early.
    }
  }

  Future<Map<String, dynamic>> _native(
    String method, {
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration? timeout,
    FutureOr<void> Function()? onTimeout,
  }) async {
    try {
      final result = await _platform
          .invoke(method, params)
          .timeout(timeout ?? requestTimeout);
      final ok = result['ok'];
      if (ok == false) {
        throw PocketCapabilityException(
          '${result['errorCode'] ?? result['code'] ?? 'hardware_error'}',
          '${result['error'] ?? result['message'] ?? 'hardware request failed'}',
        );
      }
      return result;
    } on PocketCapabilityException {
      rethrow;
    } on HardwarePlatformException catch (error) {
      throw PocketCapabilityException(error.code, error.message);
    } on TimeoutException {
      if (onTimeout != null) {
        unawaited(Future<void>.sync(onTimeout).catchError((_) {}));
      }
      throw const PocketCapabilityException(
        'hardware_timeout',
        'hardware request timed out',
      );
    } on Object catch (error) {
      throw PocketCapabilityException('hardware_provider_error', '$error');
    }
  }

  Future<Map<String, dynamic>> _weather(Map<String, dynamic> params) async {
    _checkPermission(HardwarePermissions.network);
    final suppliedLatitude = params['latitude'];
    final suppliedLongitude = params['longitude'];
    if ((suppliedLatitude == null) != (suppliedLongitude == null)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'latitude and longitude must be supplied together',
      );
    }

    late final double latitude;
    late final double longitude;
    var realGps = false;
    if (suppliedLatitude == null || suppliedLongitude == null) {
      if (!features.contains(HardwareFeature.location)) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'latitude and longitude are required when the location provider is not selected',
        );
      }
      _checkPermission(HardwarePermissions.location);
      final location = await _native(
        'getCurrentLocation',
        params: <String, dynamic>{
          ..._trustedSessionArguments(),
          if (params['accuracy'] != null) 'accuracy': params['accuracy'],
        },
        timeout: const Duration(seconds: 30),
      );
      latitude = _finiteNumber(location['latitude'], 'latitude');
      longitude = _finiteNumber(location['longitude'], 'longitude');
      realGps = location['realGps'] == true;
    } else {
      latitude = _finiteNumber(suppliedLatitude, 'latitude');
      longitude = _finiteNumber(suppliedLongitude, 'longitude');
    }
    if (latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'coordinates are outside the valid range',
      );
    }
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', <
      String,
      String
    >{
      'latitude': '$latitude',
      'longitude': '$longitude',
      'current':
          'temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,surface_pressure,wind_speed_10m,wind_direction_10m',
      'hourly': 'temperature_2m',
      'daily':
          'weather_code,temperature_2m_max,temperature_2m_min,uv_index_max,precipitation_probability_max',
      'forecast_days': '7',
      'timezone': 'auto',
    });
    final response = await _invokeWeather(uri);
    return <String, dynamic>{
      'ok': true,
      'provider': pluginId,
      'source': 'open-meteo',
      'realGps': realGps,
      'realNetwork': true,
      'latitude': latitude,
      'longitude': longitude,
      ...response,
    };
  }

  Future<Map<String, dynamic>> _invokeWeather(Uri uri) async {
    try {
      return await _weatherFetcher(uri).timeout(const Duration(seconds: 20));
    } on PocketCapabilityException {
      rethrow;
    } on TimeoutException {
      throw const PocketCapabilityException(
        'hardware_weather_timeout',
        'weather request timed out',
      );
    } on Object catch (error) {
      throw PocketCapabilityException(
        'hardware_weather_network',
        'weather request failed: $error',
      );
    }
  }


  Future<Map<String, dynamic>> _permissionSnapshot() async {
    final permissions = <String, dynamic>{};
    for (final permission in descriptor.optionalPermissions) {
      final value = await _systemPermission(permission, request: false);
      permissions[_nativePermission(permission)] = value;
    }
    return <String, dynamic>{'ok': true, 'permissions': permissions};
  }

  Future<Map<String, dynamic>> _systemPermission(
    String permission, {
    required bool request,
  }) async {
    // These policy grants do not correspond to an OS permission dialog.
    // Biometric capability and enrollment are checked by authenticateBiometrics.
    if (permission == HardwarePermissions.biometrics ||
        permission == HardwarePermissions.network) {
      return <String, dynamic>{
        'ok': true,
        'permission': _nativePermission(permission),
        'status': 'notRequired',
        'granted': true,
        'runtimePermissionRequired': false,
      };
    }
    final handler = _permissionHandler;
    if (handler == null) {
      throw const PocketCapabilityException(
        'permissions_unconfigured',
        'Register pocket_permissions to request operating-system permissions',
      );
    }
    final result = await handler(permission, request: request);
    return <String, dynamic>{
      ...result,
      'permission': _nativePermission(permission),
    };
  }

}

String _bluetoothScanToken(Object? value) {
    if (value is! String || !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'scanToken is invalid',
      );
    }
    return value;
  }


Future<Map<String, dynamic>> _fetchOpenMeteo(Uri uri) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(uri);
      final response = await request.close();
      final body = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw PocketCapabilityException(
          'hardware_weather_http',
          'weather service returned HTTP ${response.statusCode}',
        );
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const PocketCapabilityException(
          'hardware_weather_invalid_response',
          'weather service returned a non-object response',
        );
      }
      return Map<String, dynamic>.from(decoded);
    } on PocketCapabilityException {
      rethrow;
    } on FormatException {
      throw const PocketCapabilityException(
        'hardware_weather_invalid_response',
        'weather service returned invalid JSON',
      );
    } finally {
      client.close(force: true);
    }
  }

String _string(Map<String, dynamic> params, String key) {
    final value = params[key];
    if (value is! String) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$key must be a string',
      );
    }
    return value;
  }

int _boundedInt(
    Object? value, {
    required String field,
    required int fallback,
    required int min,
    required int max,
  }) {
    if (value == null) return fallback;
    if (value is! num || !value.isFinite || value % 1 != 0) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$field must be an integer',
      );
    }
    final result = value.toInt();
    if (result < min || result > max) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$field must be between $min and $max',
      );
    }
    return result;
  }

double _finiteNumber(Object? value, String field) {
    if (value is! num || !value.isFinite) {
      throw PocketCapabilityException(
        'hardware_invalid_response',
        '$field is not a finite number',
      );
    }
    return value.toDouble();
  }

int? _intFrom(Object? value) =>
      value is num && value.isFinite ? value.toInt() : null;

void _validateLens(Object? value) {
    if (value != 'front' && value != 'back') {
      throw const PocketCapabilityException(
        'invalid_argument',
        'lens must be front or back',
      );
    }
  }

void _validateFlash(Object? value) {
    if (value != 'on' && value != 'off' && value != 'auto') {
      throw const PocketCapabilityException(
        'invalid_argument',
        'flash must be on, off or auto',
      );
    }
  }


void _validatePermission(String value) {
    if (!HardwarePermissions.all.contains(value)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'unsupported hardware permission',
      );
    }
  }

String _nativePermission(String permission) => switch (permission) {
    HardwarePermissions.camera => 'camera',
    HardwarePermissions.photos => 'photos',
    HardwarePermissions.bluetooth => 'bluetooth',
    HardwarePermissions.sensors => 'sensors',
    HardwarePermissions.biometrics => 'biometrics',
    HardwarePermissions.location => 'location',
    HardwarePermissions.microphone => 'microphone',
    HardwarePermissions.network => 'network',
    _ => permission,
  };
