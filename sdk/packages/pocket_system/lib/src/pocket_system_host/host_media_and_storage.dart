part of '../pocket_system_host.dart';

extension _PocketSystemHostMedia on _PocketSystemHostState {
  Future<Object?> _forwardPlatformRequest(
    _RuntimeInstance source,
    int ownerGeneration,
    String capability,
    Map<String, dynamic> params,
  ) {
    if (!_isCurrent(source) ||
        source.closing ||
        ownerGeneration != _systemUIGeneration ||
        (!source.isSystemUI && source.ownerGeneration != _systemUIGeneration) ||
        (source.isSystemUI && source.session.generation != ownerGeneration)) {
      return Future<Object?>.error(
        const PocketCapabilityException(
          'stale_instance',
          'Platform request source is no longer active',
        ),
      );
    }
    if (!source.isSystemUI) {
      try {
        _ensureActivePlatformInstancePermit(source);
      } on PocketCapabilityException catch (error) {
        return Future<Object?>.error(error);
      }
    }
    if (_pendingRequests.length >= _maxPendingPlatformRequests) {
      return Future<Object?>.error(
        const PocketCapabilityException(
          'request_limit',
          'System host has too many pending platform requests',
        ),
      );
    }
    if (!source.isSystemUI &&
        source.announcedGeneration != source.session.generation &&
        !_announceChildGeneration(source, source.session.generation)) {
      return Future<Object?>.error(
        const PocketCapabilityException(
          'system_ui_unavailable',
          'SystemUI did not accept the runtime generation update',
        ),
      );
    }
    if (_systemUIInstance.startupError != null ||
        _systemUIInstance.session.failure != null ||
        !_systemUIInstance.session.controller.isReady) {
      return Future<Object?>.error(
        const PocketCapabilityException(
          'system_ui_unavailable',
          'SystemUI is not ready to handle platform requests',
        ),
      );
    }

    final requestId = 'system-rpc-${++_nextRequestId}';
    final completer = Completer<Object?>();
    unawaited(completer.future.catchError((Object _) => null));
    late final _PendingPlatformRequest pending;
    // Cold opens can download a signed package before awaiting the first frame.
    // Other platform requests retain their existing short deadline.
    final timeout = switch (capability) {
      'platform.apps.open' => const Duration(seconds: 210),
      'platform.apps.prewarm' => const Duration(seconds: 75),
      'platform.apps.update.prepare' =>
        widget.platformUpdateRequestTimeoutForTesting ??
            const Duration(seconds: 180),
      'platform.apps.update.status' =>
        widget.platformUpdateRequestTimeoutForTesting ??
            const Duration(seconds: 60),
      _ => _platformRequestTimeout,
    };
    final timer = Timer(timeout, () {
      final current = _pendingRequests[requestId];
      if (identical(current, pending)) {
        _finishPendingError(
          pending,
          const PocketCapabilityException(
            'request_timeout',
            'SystemUI did not answer the platform request in time',
          ),
        );
      }
    });
    pending = _PendingPlatformRequest(
      requestId: requestId,
      capability: capability,
      targetAppId: params['appId'] is String ? params['appId'] as String : null,
      source: source,
      sourceGeneration: source.session.generation,
      systemGeneration: _systemUIInstance.session.generation,
      completer: completer,
      timer: timer,
    );
    _pendingRequests[requestId] = pending;
    final accepted = _systemUIInstance.session.controller.send(
      method: 'system.request',
      params: <String, dynamic>{
        'requestId': requestId,
        'sourceAppId': source.session.appId,
        'sourceInstanceId': source.instanceId,
        'sourceGeneration': source.session.generation,
        'capability': capability,
        'params': Map<String, dynamic>.from(params),
      },
    );
    if (!accepted) {
      _finishPendingError(
        pending,
        const PocketCapabilityException(
          'system_ui_unavailable',
          'SystemUI did not accept the platform request',
        ),
      );
    }
    return completer.future;
  }

  void _ensureImageGeneration(
    _RuntimeInstance source, {
    required int ownerGeneration,
    required int sessionGeneration,
    required String appId,
  }) {
    if (!_isCurrent(source) ||
        source.closing ||
        source.isSystemUI ||
        source.appId != appId ||
        source.session.appId != appId ||
        source.ownerGeneration != ownerGeneration ||
        ownerGeneration != _systemUIGeneration ||
        source.session.generation != sessionGeneration) {
      throw const PocketCapabilityException(
        'stale_instance',
        'Image request belongs to an expired child runtime generation',
      );
    }
    _ensureActivePlatformInstancePermit(source);
  }

  Future<Map<String, Object?>> _captureGuestImage(
    _RuntimeInstance source, {
    required int ownerGeneration,
    required int sessionGeneration,
    required PocketViewController captureController,
    required String appId,
    required Map<String, dynamic> params,
  }) async {
    _ensureOnlyImageFields(params, const <String>{
      'maxWidth',
      'maxHeight',
      'maxPixels',
    });
    final maxWidth = _imageLimit(
      params,
      'maxWidth',
      maximum: _maxPlatformImageWidth,
    );
    final maxHeight = _imageLimit(
      params,
      'maxHeight',
      maximum: _maxPlatformImageHeight,
    );
    final maxPixels = _imageLimit(
      params,
      'maxPixels',
      maximum: _maxPlatformImagePixels,
    );
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );

    late final PocketViewCapture? capture;
    try {
      capture = await captureController.captureScene(
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxPixels: maxPixels,
      );
    } on UnsupportedError catch (error) {
      throw PocketCapabilityException(
        'unsupported_scene',
        'Guest surface contains unsupported capture content: ${error.message}',
      );
    } on StateError catch (error) {
      final busy = error.message.toString().contains('already in progress');
      throw PocketCapabilityException(
        busy ? 'capture_busy' : 'capture_unavailable',
        busy
            ? 'A guest scene capture is already in progress'
            : 'Guest scene capture is not available: ${error.message}',
      );
    }
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    if (capture == null) {
      throw const PocketCapabilityException(
        'capture_unavailable',
        'Guest surface is not currently available for capture',
      );
    }

    final store = await _getImageStore();
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final stored = await store.put(appId, capture.pngBytes);
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    if (stored.width != capture.width || stored.height != capture.height) {
      throw const PocketCapabilityException(
        'image_store_corrupt',
        'Captured PNG dimensions did not match the PocketView readback',
      );
    }
    return <String, Object?>{
      'id': stored.id,
      'width': stored.width,
      'height': stored.height,
    };
  }

  Future<Map<String, Object?>> _readGuestImage(
    _RuntimeInstance source, {
    required int ownerGeneration,
    required int sessionGeneration,
    required String appId,
    required Map<String, dynamic> params,
  }) async {
    _ensureOnlyImageFields(params, const <String>{'id'});
    final id = _requiredString(params, 'id');
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final store = await _getImageStore();
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final stored = await store.read(appId, id);
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    if (stored == null) {
      throw const PocketCapabilityException(
        'image_not_found',
        'Image ID is not present in this app image store',
      );
    }
    final imageEntry = await _decodePocketImageEntry(stored);
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    return <String, Object?>{
      'id': stored.id,
      'width': stored.width,
      'height': stored.height,
      'textureWidth': imageEntry.width,
      'textureHeight': imageEntry.height,
      'img': imageEntry.bytes,
    };
  }

  Future<List<Map<String, Object?>>> _listGuestImages(
    _RuntimeInstance source, {
    required int ownerGeneration,
    required int sessionGeneration,
    required String appId,
    required Map<String, dynamic> params,
  }) async {
    _ensureOnlyImageFields(params, const <String>{});
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final store = await _getImageStore();
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final images = await store.list(appId);
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    return images;
  }

  Future<Map<String, Object?>> _removeGuestImage(
    _RuntimeInstance source, {
    required int ownerGeneration,
    required int sessionGeneration,
    required String appId,
    required Map<String, dynamic> params,
  }) async {
    _ensureOnlyImageFields(params, const <String>{'id'});
    final id = _requiredString(params, 'id');
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final store = await _getImageStore();
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    final removed = await store.remove(appId, id);
    _ensureImageGeneration(
      source,
      ownerGeneration: ownerGeneration,
      sessionGeneration: sessionGeneration,
      appId: appId,
    );
    return <String, Object?>{'removed': removed};
  }

  Future<_PocketImageEntryData> _decodePocketImageEntry(
    PocketStoredImage stored,
  ) async {
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(stored.pngBytes);
      image = (await codec.getNextFrame()).image;
      if (image.width != stored.width || image.height != stored.height) {
        throw const PocketCapabilityException(
          'image_store_corrupt',
          'Stored PNG dimensions changed during decode',
        );
      }
      final data = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      if (data == null ||
          data.lengthInBytes != stored.width * stored.height * 4) {
        throw const PocketCapabilityException(
          'image_decode_failed',
          'Flutter did not return a complete RGBA image',
        );
      }
      final textureWidth = _nextPowerOfTwo(stored.width);
      final textureHeight = _nextPowerOfTwo(stored.height);
      if (textureWidth > _maxPlatformImageWidth ||
          textureHeight > _maxPlatformImageHeight) {
        throw const PocketCapabilityException(
          'image_dimensions_unsupported',
          'Captured image exceeds the dynamic texture dimensions',
        );
      }
      final rgba = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final entry = Uint8List(8 + textureWidth * textureHeight * 4);
      final header = ByteData.sublistView(entry);
      header.setUint16(0, textureWidth, Endian.little);
      header.setUint16(2, textureHeight, Endian.little);
      entry[4] = 3; // PSM_8888
      entry[5] = 2; // IMG_FLAG_LINEAR
      for (var row = 0; row < stored.height; row++) {
        final sourceStart = row * stored.width * 4;
        final targetStart = 8 + row * textureWidth * 4;
        entry.setRange(
          targetStart,
          targetStart + stored.width * 4,
          rgba,
          sourceStart,
        );
      }
      return _PocketImageEntryData(
        bytes: entry,
        width: textureWidth,
        height: textureHeight,
      );
    } on PocketCapabilityException {
      rethrow;
    } on Object catch (error) {
      throw PocketCapabilityException(
        'image_decode_failed',
        'Unable to decode stored PNG: $error',
      );
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  void _finishPendingError(_PendingPlatformRequest pending, Object error) {
    if (!identical(_pendingRequests[pending.requestId], pending)) return;
    _pendingRequests.remove(pending.requestId);
    pending.timer.cancel();
    final cancellation = pending.cancellation;
    if (cancellation != null) {
      _finishMiniAppUpdateOperation(cancellation);
    }
    if (!pending.completer.isCompleted) pending.completer.completeError(error);
  }

  void _invalidatePendingFor(String instanceId, int generation, Object error) {
    for (final pending in _pendingRequests.values.toList(growable: false)) {
      if (pending.source.instanceId == instanceId &&
          pending.sourceGeneration == generation) {
        _finishPendingError(pending, error);
      }
    }
  }

  Future<Object?> _storageGet(Map<String, dynamic> params) async {
    final appId = _trustedStorageAppId(params);
    final key = _requiredString(params, 'key');
    final namespace = _optionalString(params, 'namespace');
    return (await _configuredPlatformData()).read(
      appId,
      key,
      namespace: namespace,
    );
  }

  Future<Object?> _storageSet(Map<String, dynamic> params) async {
    final appId = _trustedStorageAppId(params);
    final key = _requiredString(params, 'key');
    final namespace = _optionalString(params, 'namespace');
    await (await _configuredPlatformData()).write(
      appId,
      key,
      params['value'],
      namespace: namespace,
    );
    return null;
  }

  Future<Object?> _storageRemove(Map<String, dynamic> params) async {
    final appId = _trustedStorageAppId(params);
    final key = _requiredString(params, 'key');
    final namespace = _optionalString(params, 'namespace');
    await (await _configuredPlatformData()).remove(
      appId,
      key,
      namespace: namespace,
    );
    return null;
  }

  Future<Object?> _storageKeys(Map<String, dynamic> params) async {
    final appId = _trustedStorageAppId(params);
    final namespace = _optionalString(params, 'namespace');
    return (await _configuredPlatformData()).keys(appId, namespace: namespace);
  }

  Future<Object?> _storageBatch(Map<String, dynamic> params) async {
    final appId = _trustedStorageAppId(params);
    final operations = params['operations'];
    if (operations is! List) {
      throw const PocketCapabilityException(
        'invalid_storage_batch',
        'Storage batch operations must be an array',
      );
    }
    final namespace = _optionalString(params, 'namespace');
    await (await _configuredPlatformData()).batch(
      appId,
      List<Object?>.from(operations),
      namespace: namespace,
    );
    return null;
  }

  String _trustedStorageAppId(Map<String, dynamic> params) {
    final appId = _requiredString(params, 'appId');
    if (appId != widget.systemUI.appId && !_isTrustedApp(appId)) {
      throw const PocketCapabilityException(
        'untrusted_app',
        'Storage target is outside the trusted host app map',
      );
    }
    if (_isPlatformAppId(appId)) {
      for (final instance in _applications.values.toList(growable: false)) {
        if (_isCurrent(instance) && instance.appId == appId) {
          _ensureActivePlatformInstancePermit(instance);
        }
      }
    }
    return appId;
  }

  Future<PocketPlatformData> _configuredPlatformData() async {
    await _awaitConfigured();
    final data = await _getPlatformData();
    if (_configurationSignature == null) {
      throw const PocketCapabilityException(
        'not_configured',
        'System storage scopes are not configured',
      );
    }
    return data;
  }

  Future<PocketPlatformData> _getPlatformData() {
    final ready = _platformData;
    if (ready != null) return Future<PocketPlatformData>.value(ready);
    final pending = _platformDataFuture;
    if (pending != null) return pending;
    final future = _openPlatformData();
    _platformDataFuture = future;
    return future;
  }

  Future<PocketImageStore> _getImageStore() {
    final ready = _imageStore;
    if (ready != null) return Future<PocketImageStore>.value(ready);
    final pending = _imageStoreFuture;
    if (pending != null) return pending;
    final future = _openImageStore();
    _imageStoreFuture = future;
    return future;
  }

  Future<PocketImageStore> _openImageStore() async {
    late final Directory supportDirectory;
    try {
      supportDirectory = await getApplicationSupportDirectory();
    } on Exception catch (error) {
      if (_disposed) {
        throw const PocketCapabilityException(
          'host_closed',
          'System host closed',
        );
      }
      throw PocketCapabilityException(
        'image_store_unavailable',
        'Unable to locate app-private image storage: $error',
      );
    }
    if (_disposed) {
      throw const PocketCapabilityException(
        'host_closed',
        'System host closed',
      );
    }
    final store = PocketImageStore(
      directory: Directory('${supportDirectory.path}/pocket-images'),
    );
    if (_disposed) {
      await store.close();
      throw const PocketCapabilityException(
        'host_closed',
        'System host closed',
      );
    }
    _imageStore = store;
    return store;
  }

  Future<PocketPlatformData> _openPlatformData() async {
    final supportDirectory = await getApplicationSupportDirectory();
    if (_disposed) {
      throw const PocketCapabilityException(
        'host_closed',
        'System host closed',
      );
    }
    final data = await PocketPlatformData.openShared(
      directory: Directory('${supportDirectory.path}/pocket-platform-data'),
    );
    try {
      if (_disposed) {
        await data.close();
        throw const PocketCapabilityException(
          'host_closed',
          'System host closed',
        );
      }
      _platformData = data;
      return data;
    } catch (_) {
      await data.close();
      rethrow;
    }
  }
}
