part of '../pocket_view.dart';

const Duration _pocketSwapResourceBarrierTimeout = Duration(milliseconds: 32);

extension _PocketViewStateResourcesAndMeshes on _PocketViewState {
  Set<String> _imageAssetsForFrame(PocketFrame frame) {
    final assets = <String>{};
    void collect(List<PocketOp> ops) {
      for (final op in ops) {
        switch (op) {
          case PocketImageOp():
            if (op.asset.isNotEmpty) assets.add(op.asset);
          case PocketTextureTriangleOp():
            if (op.asset.isNotEmpty) assets.add(op.asset);
          default:
            break;
        }
      }
    }

    collect(frame.ops);
    final auxiliary = frame.auxiliary;
    if (auxiliary != null) collect(auxiliary.ops);
    return assets;
  }

  bool _frameUsesMeshImage(String asset) =>
      _activeMeshImageAssets.contains(asset);

  bool _hasUnreadyImageAssets(PocketFrame frame) {
    final released = frame.releasedResources.toSet();
    final resourceRevisions = <String, int>{
      for (final resource in frame.resources)
        if (resource.asset.isNotEmpty) resource.asset: resource.revision,
    };
    for (final asset in _imageAssetsForFrame(frame)) {
      if (released.contains(asset)) return true;
      if (_failedImages.contains(asset)) continue;
      if (!_images.containsKey(asset)) return true;
      final nextRevision = resourceRevisions[asset];
      if (nextRevision != null &&
          nextRevision > (_imageResourceRevisions[asset] ?? -1)) {
        return true;
      }
    }
    return false;
  }

  Future<void> _applyFrameWithSwapBarrier(
    PocketFrame next,
    PocketFrame visual, {
    required bool visualChanged,
  }) async {
    final generation = ++_swapFrameGeneration;
    final currentVisualAssets = _imageAssetsForFrame(_frame);
    final nextVisualAssets = _imageAssetsForFrame(next);
    final deferReleaseAssets = <String>{};
    for (final asset in next.releasedResources) {
      if (asset.isEmpty) continue;
      if (currentVisualAssets.contains(asset) ||
          nextVisualAssets.contains(asset)) {
        deferReleaseAssets.add(asset);
        _deferredReleasedImages.add(asset);
      }
    }
    final pendingSwapLoads = <Future<bool>>[];
    unawaited(
      _requestResources(
        next,
        deferReleaseAssets: deferReleaseAssets,
        pendingSwapLoads: pendingSwapLoads,
      ),
    );
    if (pendingSwapLoads.isNotEmpty) {
      final timeout =
          debugPocketSwapResourceBarrierTimeoutOverride ??
          _pocketSwapResourceBarrierTimeout;
      try {
        await Future.any(<Future<void>>[
          Future.wait(pendingSwapLoads).then((_) {}),
          _disposeSignal.future,
        ]).timeout(timeout);
      } on TimeoutException {
        // Bounded barrier expired: commit the frame so rendering never stalls.
      }
    }
    if (!mounted || _isDisposed || _swapFrameGeneration != generation) {
      return;
    }
    if (_deferredReleasedImages.isNotEmpty) {
      final toRelease = _deferredReleasedImages
          .where(
            (asset) =>
                !deferReleaseAssets.contains(asset) ||
                !nextVisualAssets.contains(asset),
          )
          .toList(growable: false);
      _deferredReleasedImages.clear();
      if (toRelease.isNotEmpty) {
        _releaseImages(toRelease);
      }
    }
    _commitVisualFrame(visual, visualChanged: visualChanged);
    _markSceneNeedsBuild();
  }

  Future<void> _requestResources(
    PocketFrame frame, {
    bool waitForInitialImages = false,
    PocketStartupStage? startupStage,
    Set<String>? deferReleaseAssets,
    List<Future<bool>>? pendingSwapLoads,
  }) async {
    final defer = deferReleaseAssets ?? const <String>{};
    final immediateReleases = defer.isEmpty
        ? frame.releasedResources
        : frame.releasedResources
              .where((asset) => !defer.contains(asset))
              .toList(growable: false);
    if (immediateReleases.isNotEmpty) _markSceneNeedsBuild();
    _releaseImages(immediateReleases);
    _vectorCache.release(frame.releasedVectors);
    for (final vec in frame.vectorResources) {
      try {
        _vectorCache.upsert(vec.asset, vec.revision, vec.bytes);
      } catch (_) {
        // Isolate corrupt dynamic PVEC payloads so remaining images/videos sync normally.
        _vectorCache.release(<String>[vec.asset]);
      }
    }
    if (frame.releasedVectors.isNotEmpty || frame.vectorResources.isNotEmpty) {
      _markSceneNeedsBuild();
    }
    // Prefer native texture-table resources. This keeps package parsing and
    // texture admission in Rust while still allowing the old PAK fallback
    // below when an older host does not send resources.
    final imageAssets = (waitForInitialImages || pendingSwapLoads != null)
        ? _imageAssetsForFrame(frame)
        : const <String>{};
    final meshImageAssets = <String>{};
    final resourceAssets = frame.resources
        .map((resource) => resource.asset)
        .where((asset) => asset.isNotEmpty)
        .toSet();
    final initialLoads = <Future<bool>>[];
    final initialAssets = <String>{};
    final initialAssetNames = <String>[];
    final videoRequests = <String, _PocketVideoRequest>{};
    final requestedPackageImages = <String>{};
    void collectResources(List<PocketOp> ops, double width, double height) {
      for (final op in ops) {
        // LOD is opted into by repeated-texture geometry. Clamp-mapped meshes
        // such as nine-slice UI keep their original source pixels.
        if (op is PocketTextureTriangleOp &&
            op.repeatTexture &&
            op.asset.isNotEmpty) {
          meshImageAssets.add(op.asset);
        }
        final imageAsset = switch (op) {
          PocketImageOp image => image.asset,
          PocketTextureTriangleOp texture => texture.asset,
          _ => null,
        };
        if (imageAsset != null &&
            imageAsset.isNotEmpty &&
            !resourceAssets.contains(imageAsset)) {
          requestedPackageImages.add(imageAsset);
        }
        if (op is PocketVideoOp) {
          final request = _PocketVideoRequest(
            op: op,
            visible: _isVideoVisible(op, width: width, height: height),
          );
          final previous = videoRequests[op.id];
          if (previous == null || (!previous.visible && request.visible)) {
            videoRequests[op.id] = request;
          }
        }
      }
    }

    collectResources(frame.ops, frame.width, frame.height);
    final auxiliary = frame.auxiliary;
    if (auxiliary != null) {
      collectResources(auxiliary.ops, auxiliary.width, auxiliary.height);
    }
    _activeMeshImageAssets
      ..clear()
      ..addAll(meshImageAssets);
    _pruneMeshImageLevels(meshImageAssets);
    for (final asset in requestedPackageImages) {
      final forceReload = defer.contains(asset);
      final needsSwapWait =
          pendingSwapLoads != null &&
          imageAssets.contains(asset) &&
          (forceReload ||
              (!_images.containsKey(asset) && !_failedImages.contains(asset)));
      final load = _loadImage(
        asset,
        reportError: !waitForInitialImages,
        prepareMeshImageLevels: meshImageAssets.contains(asset),
        forceReload: forceReload,
      );
      if (needsSwapWait) {
        pendingSwapLoads.add(load);
      }
      if (waitForInitialImages &&
          imageAssets.contains(asset) &&
          initialAssets.add(asset)) {
        initialLoads.add(load);
        initialAssetNames.add(asset);
      }
    }
    for (final resource in frame.resources) {
      final forceReload = defer.contains(resource.asset);
      final needsSwapWait =
          pendingSwapLoads != null &&
          imageAssets.contains(resource.asset) &&
          (forceReload ||
              !_images.containsKey(resource.asset) ||
              resource.revision >
                  (_imageResourceRevisions[resource.asset] ?? -1));
      final load = _loadImageResource(
        resource,
        reportError: !waitForInitialImages,
        prepareMeshImageLevels: meshImageAssets.contains(resource.asset),
        forceReload: forceReload,
      );
      if (needsSwapWait) {
        pendingSwapLoads.add(load);
      }
      if (waitForInitialImages &&
          imageAssets.contains(resource.asset) &&
          initialAssets.add(resource.asset)) {
        initialLoads.add(load);
        initialAssetNames.add(resource.asset);
      }
    }

    // Admission is independent of visibility. Events were folded by the
    // caller first, so an offscreen registration's pause/play intent is
    // already present when its first visible DrawOp reaches this scan.
    _videoFrameIds
      ..clear()
      ..addAll(videoRequests.keys.where(_isValidVideoId));
    for (final id in _videoFrameIds) {
      _admitVideoId(id);
    }
    _trimVideoCommandCaches();

    // A texture is owned by the current DrawList, not by the lifetime of the
    // whole PocketView. Retire both loaded and in-flight videos that no
    // longer occur in either surface. The epoch prevents a late initialize()
    // from re-inserting a controller after this point.
    final activeVideoIds = <String>{
      ..._videos.keys,
      ..._loadingVideos,
      ..._loadingVideoAssets.keys,
    };
    for (final id in activeVideoIds) {
      if (!videoRequests.containsKey(id)) {
        // DrawOp disappearance is temporary resource eviction. Keep the JS
        // registration's desired playback intent for a later reappearance;
        // only video.release clears that intent permanently.
        _releaseVideo(id);
      }
    }

    for (final entry in videoRequests.entries) {
      final id = entry.key;
      final request = entry.value;
      final op = request.op;
      _videoVisibility[id] = request.visible;

      // A permanent JS release blocks autoplay until a new registration sends
      // an explicit play/pause command. The DrawOp can remain in one retained
      // frame after that release, so absence alone cannot distinguish a new
      // registration from the old one.
      if (!_videoKnownIds.contains(id) || _videoReleasedIds.contains(id)) {
        continue;
      }

      final loadedAsset = _videoAssets[id] ?? _loadingVideoAssets[id];
      if (loadedAsset != null && loadedAsset != op.asset) {
        // A resource identity is (id, asset), but the JS playback intent is
        // keyed by id. Preserve an explicit video.pause/video.play command
        // across an asset replacement; a registry that already emitted
        // video.pause must not be forced back to the new op's autoplay value.
        _releaseVideo(id);
        _videoVisibility[id] = request.visible;
      }

      final video = _videos[id];
      if (!request.visible) {
        if (video != null && _videoNeedsPlaybackSync(id, video)) {
          unawaited(_applyVideoPlayback(id, video));
        } else if (_loadingVideos.contains(id)) {
          // Do not finish an invisible first load. The platform create cannot
          // be synchronously cancelled, so invalidate its epoch and dispose
          // the controller when initialize() eventually returns.
          _invalidateVideoLoad(id);
        }
        continue;
      }

      if (video != null) {
        // Playback is synchronized only on a state transition. This keeps a
        // static DrawList from issuing play() on every engine frame.
        if (_videoNeedsPlaybackSync(id, video)) {
          unawaited(_applyVideoPlayback(id, video));
        }
      } else {
        _loadVideo(op);
      }
    }

    if (waitForInitialImages && initialLoads.isNotEmpty) {
      final total = initialLoads.length;
      var decoded = 0;
      if (startupStage != null) {
        _setStartupResourceProgress(startupStage, decoded, total);
      }
      final countedLoads = initialLoads
          .map(
            (load) => load.then((succeeded) {
              // Failed or superseded decodes remain uncounted. The existing
              // Future.wait barrier still owns whether startup can continue.
              if (succeeded) {
                decoded++;
                if (startupStage != null) {
                  _setStartupResourceProgress(startupStage, decoded, total);
                }
              }
              return succeeded;
            }),
          )
          .toList(growable: false);
      try {
        final results =
            await Future.any(<Future<List<bool>>>[
              Future.wait(countedLoads),
              _disposeSignal.future.then((_) => const <bool>[]),
            ]).timeout(
              debugPocketFirstFrameResourceTimeoutOverride ??
                  _PocketViewState._firstFrameResourceTimeout,
            );
        if (!mounted || _isDisposed) return;
        final failedAssets = <String>[];
        for (var index = 0; index < results.length; index++) {
          final assetName = initialAssetNames[index];
          if (!results[index] &&
              !(widget.packageSource?.isDeferredUnmaterializedAsset(
                    assetName,
                  ) ??
                  false)) {
            failedAssets.add(assetName);
          }
        }
        if (failedAssets.isNotEmpty) {
          throw StateError(
            'Initial Pocket image resources failed: '
            '${failedAssets.join(', ')}',
          );
        }
      } on TimeoutException {
        _releaseImages(initialAssets);
        throw TimeoutException(
          'Initial Pocket image resources did not decode within '
          '${(debugPocketFirstFrameResourceTimeoutOverride ?? _PocketViewState._firstFrameResourceTimeout).inMilliseconds}ms',
        );
      } catch (_) {
        _releaseImages(initialAssets);
        rethrow;
      }
    }
  }

  /// Retire native textures before admitting resources from the same frame.
  ///
  /// Native texture keys include a generation. The complete key can therefore
  /// be reused after a release, but an in-flight decode for the previous
  /// generation must not be allowed to write the old pixels into that slot.
  void _releaseImages(Iterable<String> assets) {
    for (final asset in assets.toSet()) {
      if (asset.isEmpty) continue;
      _imageEpochs[asset] = (_imageEpochs[asset] ?? 0) + 1;
      _images.remove(asset)?.dispose();
      _imageLinear.remove(asset);
      _clearMeshImageLevels(asset);
      _failedImages.remove(asset);
      _imageResourceRevisions.remove(asset);
      // A release explicitly retires an in-flight decode. The old Future's
      // epoch check keeps it from removing a newer load's marker in finally.
      _loadingImages.remove(asset);
      _loadingImageRevisions.remove(asset);
    }
  }

  void _clearMeshImageLevels(String asset) {
    for (final image in _meshImageLevels.remove(asset) ?? const <ui.Image>[]) {
      image.dispose();
    }
    // A running resize cannot be cancelled, but removing its ticket allows a
    // replacement source to start immediately. The old resize checks its
    // image epoch before publishing and disposes its own late result.
    _loadingMeshImageLevels.remove(asset);
  }

  void _pruneMeshImageLevels(Set<String> activeMeshAssets) {
    final inactive = <String>{
      ..._meshImageLevels.keys,
      ..._loadingMeshImageLevels.keys,
    }..removeAll(activeMeshAssets);
    for (final asset in inactive) {
      _clearMeshImageLevels(asset);
    }
  }

  Future<void> _ensureMeshImageLevels(
    String asset,
    ui.Image source,
    int epoch,
  ) async {
    if (!_PocketViewState._meshImageLevelsEnabled ||
        !mounted ||
        _isDisposed ||
        !identical(_images[asset], source) ||
        (_imageEpochs[asset] ?? 0) != epoch ||
        source.width < _PocketViewState._minMeshImageSourceDimension ||
        source.height < _PocketViewState._minMeshImageSourceDimension ||
        _meshImageLevels.containsKey(asset)) {
      return;
    }
    if (!_frameUsesMeshImage(asset)) return;
    final pending = _loadingMeshImageLevels[asset];
    if (pending != null) {
      await pending;
      return;
    }

    late final Future<void> build;
    build = _buildMeshImageLevels(
      asset,
      source,
      epoch,
      () => identical(_loadingMeshImageLevels[asset], build),
    );
    _loadingMeshImageLevels[asset] = build;
    try {
      await build;
    } finally {
      if (identical(_loadingMeshImageLevels[asset], build)) {
        _loadingMeshImageLevels.remove(asset);
      }
    }
  }

  Future<void> _buildMeshImageLevels(
    String asset,
    ui.Image source,
    int epoch,
    bool Function() isPendingBuild,
  ) async {
    final levels = <ui.Image>[];
    var extraPixels = 0;
    var installed = false;
    bool isCurrent() =>
        mounted &&
        !_isDisposed &&
        isPendingBuild() &&
        _frameUsesMeshImage(asset) &&
        identical(_images[asset], source) &&
        (_imageEpochs[asset] ?? 0) == epoch;

    try {
      final maxExtraPixels = source.width * source.height ~/ 3;
      for (final divisor in _PocketViewState._meshImageLevelDivisors) {
        final width = source.width ~/ divisor;
        final height = source.height ~/ divisor;
        if (width < _PocketViewState._minMeshImageLevelDimension ||
            height < _PocketViewState._minMeshImageLevelDimension) {
          continue;
        }
        final pixels = width * height;
        if (extraPixels + pixels > maxExtraPixels) break;
        final level = await _downsampleMeshImage(source, width, height);
        if (!isCurrent()) {
          level.dispose();
          break;
        }
        levels.add(level);
        extraPixels += pixels;
      }
      if (levels.isNotEmpty && isCurrent()) {
        for (final previous in _meshImageLevels[asset] ?? const <ui.Image>[]) {
          previous.dispose();
        }
        _meshImageLevels[asset] = List<ui.Image>.unmodifiable(levels);
        installed = true;
        _markSceneNeedsBuild();
      }
    } catch (error) {
      if (isCurrent()) {
        // An empty entry records the single attempted build for this source;
        // the original image remains valid and the failure is not retried
        // every frame. Release/revision replacement clears this entry.
        _meshImageLevels[asset] = const <ui.Image>[];
        if (mounted) {
          try {
            widget.onError?.call(error);
          } catch (_) {
            // A reporting callback failure must not invalidate the original
            // image or escape as a resource decode failure.
          }
        }
      }
    } finally {
      if (!installed) {
        for (final level in levels) {
          level.dispose();
        }
      }
    }
  }

  Future<ui.Image> _downsampleMeshImage(
    ui.Image source,
    int width,
    int height,
  ) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      source,
      Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  }

  Future<bool> _loadImageResource(
    PocketImageResource resource, {
    bool reportError = true,
    bool prepareMeshImageLevels = false,
    bool forceReload = false,
  }) async {
    final asset = resource.asset;
    final revision = resource.revision;
    if (asset.isEmpty) return false;
    final loadedRevision = _imageResourceRevisions[asset];
    if (!forceReload &&
        _images.containsKey(asset) &&
        loadedRevision == revision) {
      if (prepareMeshImageLevels) {
        await _ensureMeshImageLevels(
          asset,
          _images[asset]!,
          _imageEpochs[asset] ?? 0,
        );
      }
      return true;
    }
    if (!forceReload && loadedRevision != null && revision < loadedRevision) {
      // Frames are ordered, but do not let a late older resource overwrite a
      // newer in-place texture update if a host queues work asynchronously.
      if (prepareMeshImageLevels && _images.containsKey(asset)) {
        await _ensureMeshImageLevels(
          asset,
          _images[asset]!,
          _imageEpochs[asset] ?? 0,
        );
      }
      return _images.containsKey(asset);
    }
    if (_loadingImages.contains(asset)) {
      if (_loadingImageRevisions[asset] == revision) return false;
      // A newer revision supersedes an in-flight decode for the same asset.
      // Advance the epoch before starting the replacement so the old Future
      // cannot install stale pixels or clear the new loading marker.
      _imageEpochs[asset] = (_imageEpochs[asset] ?? 0) + 1;
      _loadingImages.remove(asset);
      _loadingImageRevisions.remove(asset);
    } else if (_images.containsKey(asset)) {
      // A new native revision replaces the source image. Advancing the same
      // resource epoch retires any mip generation still reading old pixels.
      _imageEpochs[asset] = (_imageEpochs[asset] ?? 0) + 1;
    }
    _loadingImages.add(asset);
    _loadingImageRevisions[asset] = revision;
    final epoch = _imageEpochs[asset] ?? 0;
    final decoder = widget.imageResourceDecoder;
    final decoding = decoder == null
        ? PocketPakImages.decodeResource(resource)
        : null;
    if (decoder == null && decoding == null) {
      if (_imageEpochs[asset] == epoch) {
        _loadingImages.remove(asset);
        _loadingImageRevisions.remove(asset);
      }
      return false;
    }
    try {
      final decoded = await (decoder == null ? decoding! : decoder(resource));
      if (!mounted || (_imageEpochs[asset] ?? 0) != epoch) {
        decoded.dispose();
        return false;
      }
      _clearMeshImageLevels(asset);
      _images.remove(asset)?.dispose();
      _images[asset] = decoded;
      _imageLinear[asset] = resource.linear;
      _imageResourceRevisions[asset] = revision;
      _failedImages.remove(asset);
      _markSceneNeedsBuild();
      if (prepareMeshImageLevels || _frameUsesMeshImage(asset)) {
        await _ensureMeshImageLevels(asset, decoded, epoch);
      }
      return true;
    } catch (error) {
      if ((_imageEpochs[asset] ?? 0) == epoch) {
        _failedImages.add(asset);
        if (mounted && reportError) widget.onError?.call(error);
      }
      return false;
    } finally {
      if ((_imageEpochs[asset] ?? 0) == epoch) {
        _loadingImages.remove(asset);
        _loadingImageRevisions.remove(asset);
      }
    }
  }

  Set<String> _packageAssetAliases(String asset) {
    if (asset.isEmpty) return const <String>{};
    return <String>{
      asset,
      if (!asset.startsWith('assets/')) 'assets/$asset',
      if (asset.startsWith('assets/')) asset.substring('assets/'.length),
    };
  }

  void _didUpdatePackageSource(
    PocketPackageSource? oldSource,
    PocketPackageSource? nextSource,
  ) {
    if (nextSource == null) return;
    final oldPaths = oldSource?.assetPaths ?? const <String, String>{};
    final nextPaths = nextSource.assetPaths;
    if (mapEquals(oldPaths, nextPaths) &&
        setEquals(
          oldSource?.deferredAssets ?? const <String>{},
          nextSource.deferredAssets,
        )) {
      return;
    }
    final refreshedAliases = <String>{};
    final replacedAliases = <String>{};
    for (final entry in nextPaths.entries) {
      final previousPath = oldPaths[entry.key];
      if (previousPath != entry.value) {
        final aliases = _packageAssetAliases(entry.key);
        refreshedAliases.addAll(aliases);
        if (previousPath != null) {
          replacedAliases.addAll(aliases);
        }
      }
    }
    if (refreshedAliases.isEmpty) return;
    if (replacedAliases.isNotEmpty) {
      _releaseImages(replacedAliases);
    }
    _failedImages.removeAll(refreshedAliases);
    _failedVideos.removeWhere((item) => refreshedAliases.contains(item.asset));
    _videoFailureAssets.removeWhere(
      (_, asset) => refreshedAliases.contains(asset),
    );
    if (_started && !_isDisposed && mounted) {
      unawaited(_requestResources(_frame));
      _markSceneNeedsBuild();
      _wakeTicker();
    }
  }

  String? _resolveExternalPackagePath(String asset) {
    final source = widget.packageSource;
    if (source == null || asset.isEmpty) return null;
    for (final candidate in _packageAssetAliases(asset)) {
      final path = source.pathForAsset(candidate);
      if (path != null) return path;
    }
    return null;
  }

  List<String> _resolveBundledAssetKeys(String asset) {
    final keys = <String>[];
    void addKey(String candidate) {
      if (candidate.isNotEmpty && !keys.contains(candidate)) {
        keys.add(candidate);
      }
    }

    final pakAsset = widget.pakAsset;
    if (pakAsset != null) {
      final normalized = pakAsset.replaceAll('\\', '/');
      final slash = normalized.lastIndexOf('/');
      if (slash > 0) {
        final dir = normalized.substring(0, slash);
        final rel = asset.startsWith('assets/')
            ? asset.substring('assets/'.length)
            : asset;
        addKey('$dir/$rel');
        addKey('$dir/$asset');
      }
    }
    addKey(asset);
    if (!asset.startsWith('assets/')) {
      addKey('assets/$asset');
    } else {
      addKey(asset.substring('assets/'.length));
    }
    return keys;
  }

  Future<bool> _loadImage(
    String asset, {
    bool reportError = true,
    bool prepareMeshImageLevels = false,
    bool forceReload = false,
  }) async {
    if (asset.isEmpty || (!forceReload && _failedImages.contains(asset))) {
      return false;
    }
    if (!forceReload) {
      final cached = _images[asset];
      if (cached != null) {
        if (prepareMeshImageLevels) {
          await _ensureMeshImageLevels(asset, cached, _imageEpochs[asset] ?? 0);
        }
        return true;
      }
      if (!_loadingImages.add(asset)) return _images.containsKey(asset);
    } else {
      _failedImages.remove(asset);
      _imageEpochs[asset] = (_imageEpochs[asset] ?? 0) + 1;
      _loadingImages.add(asset);
    }
    final epoch = _imageEpochs[asset] ?? 0;
    ui.Codec? codec;
    try {
      final ui.Image decoded;
      final packagePath = _resolveExternalPackagePath(asset);
      if (packagePath == null &&
          (widget.packageSource?.isDeferredUnmaterializedAsset(asset) ??
              false)) {
        if ((_imageEpochs[asset] ?? 0) == epoch) {
          _failedImages.add(asset);
        }
        return false;
      }
      final Uint8List imageBytes;
      if (packagePath != null) {
        imageBytes = await File(packagePath).readAsBytes();
      } else {
        ByteData? loaded;
        Object? lastError;
        for (final candidate in _resolveBundledAssetKeys(asset)) {
          try {
            loaded = await rootBundle.load(candidate);
            break;
          } catch (error) {
            lastError = error;
          }
        }
        if (loaded == null) {
          if (lastError != null) {
            throw lastError;
          }
          throw FlutterError('Unable to load Pocket image asset "$asset".');
        }
        imageBytes = Uint8List.fromList(
          loaded.buffer.asUint8List(
            loaded.offsetInBytes,
            loaded.lengthInBytes,
          ),
        );
      }
      codec = await ui.instantiateImageCodec(imageBytes);
      decoded = await codec.getNextFrame().then((frame) => frame.image);
      if (!mounted || (_imageEpochs[asset] ?? 0) != epoch) {
        decoded.dispose();
        return false;
      }
      _clearMeshImageLevels(asset);
      _images.remove(asset)?.dispose();
      _images[asset] = decoded;
      _markSceneNeedsBuild();
      if (prepareMeshImageLevels || _frameUsesMeshImage(asset)) {
        await _ensureMeshImageLevels(asset, decoded, epoch);
      }
      return true;
    } catch (error) {
      if ((_imageEpochs[asset] ?? 0) == epoch) {
        _failedImages.add(asset);
        if (mounted && reportError) widget.onError?.call(error);
      }
      return false;
    } finally {
      codec?.dispose();
      if ((_imageEpochs[asset] ?? 0) == epoch) {
        _loadingImages.remove(asset);
      }
    }
  }
}
