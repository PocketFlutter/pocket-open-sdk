part of '../pocket_view.dart';

extension _PocketViewStateVideo on _PocketViewState {
  bool _isVideoVisible(
    PocketVideoOp op, {
    required double width,
    required double height,
  }) {
    if (![
      width,
      height,
      op.x,
      op.y,
      op.width,
      op.height,
    ].every((value) => value.isFinite)) {
      return false;
    }
    if (width <= 0 || height <= 0 || op.width <= 0 || op.height <= 0) {
      return false;
    }
    var visible = Rect.fromLTWH(
      0,
      0,
      width,
      height,
    ).intersect(Rect.fromLTWH(op.x, op.y, op.width, op.height));
    final clip = op.clip;
    if (clip != null) {
      if (![
        clip.x,
        clip.y,
        clip.width,
        clip.height,
      ].every((value) => value.isFinite)) {
        return false;
      }
      visible = visible.intersect(
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      );
    }
    return visible.width > 0 && visible.height > 0;
  }

  bool _isValidVideoId(String id) =>
      id.isNotEmpty && id.length <= _PocketViewState._maxVideoIdLength;

  bool _videoDrawOpInCurrentFrame(String id) {
    bool contains(List<PocketOp> ops) {
      return ops.any((op) => op is PocketVideoOp && op.id == id);
    }

    return contains(_frame.ops) ||
        (_frame.auxiliary != null && contains(_frame.auxiliary!.ops));
  }

  void _trimVideoCommandCaches() {
    while (_videoReleasedIds.length > _PocketViewState._maxVideoRetiredIds) {
      String? stale;
      for (final id in _videoReleasedIds) {
        if (!_videoDrawOpInCurrentFrame(id)) {
          stale = id;
          break;
        }
      }
      if (stale == null) break;
      _videoReleasedIds.remove(stale);
      _dropVideoEpochIfIdle(stale);
    }
    while (_videoDesiredPlayback.length > _PocketViewState._maxVideoPlaybackCommands) {
      String? stale;
      for (final key in _videoDesiredPlayback.keys) {
        if (!_videoKnownIds.contains(key)) {
          stale = key;
          break;
        }
      }
      if (stale == null) break;
      _videoDesiredPlayback.remove(stale);
    }
  }

  bool _admitVideoId(String id, {bool explicitCommand = false}) {
    if (!_isValidVideoId(id)) return false;
    if (_videoKnownIds.contains(id)) return true;
    if (_videoKnownIds.length >= _PocketViewState._maxVideoPlaybackCommands) {
      return false;
    }
    if (_videoReleasedIds.contains(id)) {
      if (!explicitCommand) return false;
      _videoReleasedIds.remove(id);
    }
    _videoKnownIds.add(id);
    return true;
  }

  String? _videoEventId(Map<String, dynamic> params) {
    final raw = params['id'];
    if (raw is! String || !_isValidVideoId(raw)) return null;
    return raw;
  }

  bool _isValidVideoToken(Object? value) =>
      value is String &&
      value.isNotEmpty &&
      value.length <= _PocketViewState._maxVideoTokenLength;

  String? _videoTokenFromParams(Map<String, dynamic> params) {
    final raw = params['token'];
    return _isValidVideoToken(raw) ? raw as String : null;
  }

  bool _videoCommandTokenMatches(String id, Map<String, dynamic> params) {
    final hasCurrentToken = _videoTokens.containsKey(id);
    if (!params.containsKey('token') || params['token'] == null) {
      return !hasCurrentToken;
    }
    final token = params['token'];
    return _isValidVideoToken(token) && _videoTokens[id] == token;
  }

  bool _videoEndLatchMatches(String id, Map<String, String?> latches) =>
      latches.containsKey(id) && latches[id] == _videoTokens[id];

  bool _videoHasEndLatch(String id) =>
      _videoEndedTokens.containsKey(id) || _videoSeekEndTokens.containsKey(id);

  void _dropVideoEpochIfIdle(String id) {
    if (_videoKnownIds.contains(id) ||
        _videoReleasedIds.contains(id) ||
        _loadingVideos.contains(id) ||
        _loadingVideoAssets.containsKey(id) ||
        _videos.containsKey(id)) {
      return;
    }
    _videoEpochs.remove(id);
  }

  void _clearFailedVideo(String id) {
    _failedVideos.removeWhere((key) => key.id == id);
    _videoFailureAssets.remove(id);
  }

  void _rememberFailedVideo(String id, String asset) {
    final key = (id: id, asset: asset);
    _failedVideos.remove(key);
    _failedVideos.add(key);
    _videoFailureAssets[id] = asset;
    while (_failedVideos.length > _PocketViewState._maxVideoFailureEntries) {
      final stale = _failedVideos.first;
      _failedVideos.remove(stale);
      if (_videoFailureAssets[stale.id] == stale.asset) {
        _videoFailureAssets.remove(stale.id);
      }
    }
  }

  void _invalidateVideoLoad(String id) {
    if (!_loadingVideos.remove(id)) return;
    final asset = _loadingVideoAssets[id] ?? _videoDiagnostics[id]?.asset ?? '';
    _loadingVideoAssets.remove(id);
    _videoEpochs[id] = _nextVideoEpoch++;
    _emitVideoState(id, asset: asset, state: 'disposed');
  }

  void _releaseVideo(String id, {bool resetDesiredPlayback = false}) {
    final asset =
        _videoAssets[id] ??
        _loadingVideoAssets[id] ??
        _videoDiagnostics[id]?.asset ??
        '';
    _videoEpochs[id] = _nextVideoEpoch++;
    _videoSeeking.remove(id);
    final playbackPump = _videoPlaybackPumps.remove(id);
    _videoPlaybackPumpVideos.remove(id);
    _loadingVideos.remove(id);
    _loadingVideoAssets.remove(id);
    _videoVisibility.remove(id);
    _videoAssets.remove(id);
    if (resetDesiredPlayback) _videoDesiredPlayback.remove(id);
    final video = _videos.remove(id);
    final listener = _videoDiagnosticListeners.remove(id);
    if (video != null && listener != null) video.removeListener(listener);
    _emitVideoState(id, asset: asset, state: 'disposed');
    if (video != null) {
      unawaited(() async {
        if (playbackPump != null) {
          try {
            await playbackPump;
          } catch (_) {}
        }
        await video.dispose();
      }());
    }
  }

  void _releaseVideoPermanently(String id) {
    if (!_videoKnownIds.contains(id)) return;
    _videoReleasedIds.remove(id);
    _videoReleasedIds.add(id);
    _videoKnownIds.remove(id);
    _videoTokens.remove(id);
    _videoLooping.remove(id);
    _videoSeeking.remove(id);
    _videoSeekEndTokens.remove(id);
    _videoEndedTokens.remove(id);
    _clearFailedVideo(id);
    _releaseVideo(id, resetDesiredPlayback: true);
    _trimVideoCommandCaches();
  }

  Future<void> _setVideoLooping(
    String id,
    VideoPlayerController video,
    int epoch,
    bool loop,
  ) async {
    try {
      await video.setLooping(loop);
    } catch (error) {
      if (_videoPlaybackStillCurrent(id, video, epoch) &&
          _videoLooping[id] == loop) {
        _emitVideoState(
          id,
          asset: _videoAssets[id] ?? '',
          state: 'error',
          video: video,
          error: '$error',
        );
      }
    }
  }

  Future<void> _loadVideo(PocketVideoOp op) async {
    if (!_videoKnownIds.contains(op.id) || _videoReleasedIds.contains(op.id)) {
      return;
    }
    final previousFailureAsset = _videoFailureAssets[op.id];
    if (previousFailureAsset != null && previousFailureAsset != op.asset) {
      _clearFailedVideo(op.id);
    }
    final resourceKey = _videoResourceKey(op);
    if (_videos.containsKey(op.id) || _failedVideos.contains(resourceKey)) {
      return;
    }
    final loadingAsset = _loadingVideoAssets[op.id];
    if (loadingAsset == op.asset) return;
    if (loadingAsset != null) _invalidateVideoLoad(op.id);
    if (!_loadingVideos.add(op.id)) return;
    _loadingVideoAssets[op.id] = op.asset;
    final packagePath = _resolveExternalPackagePath(op.asset);
    if (packagePath == null &&
        (widget.packageSource?.isDeferredUnmaterializedAsset(op.asset) ??
            false)) {
      _loadingVideos.remove(op.id);
      _loadingVideoAssets.remove(op.id);
      _videoSourceKinds[op.id] = 'file';
      _rememberFailedVideo(op.id, op.asset);
      _emitVideoState(
        op.id,
        asset: op.asset,
        state: 'error',
        sourceKind: 'file',
        error: 'Deferred package video asset "${op.asset}" is not materialized',
      );
      _dropVideoEpochIfIdle(op.id);
      return;
    }
    final sourceKind = packagePath != null ? 'file' : 'asset';
    _videoSourceKinds[op.id] = sourceKind;
    _emitVideoState(
      op.id,
      asset: op.asset,
      state: 'loading',
      sourceKind: sourceKind,
    );
    final epoch = _nextVideoEpoch++;
    _videoEpochs[op.id] = epoch;
    VideoPlayerController? video;
    try {
      if (packagePath != null) {
        final file = File(packagePath);
        if (!await file.exists()) {
          throw FileSystemException(
            'External package video file not found for "${op.asset}"',
            packagePath,
          );
        }
        video = VideoPlayerController.file(file);
      } else {
        video = VideoPlayerController.asset(op.asset);
      }
      await video.initialize();
      await video.setLooping(_videoLooping[op.id] ?? true);
      await video.setVolume(0);
      if (!mounted || (_videoEpochs[op.id] ?? 0) != epoch) {
        await video.dispose();
        return;
      }
      _videos[op.id] = video;
      _videoAssets[op.id] = op.asset;
      _videoDesiredPlayback.putIfAbsent(op.id, () => op.autoplay);
      _failedVideos.remove(resourceKey);
      if (_videoFailureAssets[op.id] == op.asset) {
        _videoFailureAssets.remove(op.id);
      }
      _bindVideoDiagnosticListener(op.id, video, epoch);
      final listener = _videoDiagnosticListeners[op.id]!;
      _emitVideoState(
        op.id,
        asset: op.asset,
        state: 'ready',
        video: video,
        sourceKind: sourceKind,
      );
      await _applyVideoPlayback(op.id, video);
      if (!mounted || (_videoEpochs[op.id] ?? 0) != epoch) {
        if (identical(_videos[op.id], video)) {
          video.removeListener(listener);
          _videoDiagnosticListeners.remove(op.id);
          _videos.remove(op.id);
          _videoAssets.remove(op.id);
          await video.dispose();
        }
        return;
      }
      _markSceneNeedsBuild();
    } catch (error) {
      final current = (_videoEpochs[op.id] ?? 0) == epoch;
      final listener = _videoDiagnosticListeners.remove(op.id);
      if (video != null && listener != null) video.removeListener(listener);
      if (video != null) unawaited(video.dispose());
      if (current) {
        if (identical(_videos[op.id], video)) {
          _videos.remove(op.id);
          _videoAssets.remove(op.id);
        }
        _rememberFailedVideo(op.id, op.asset);
        _emitVideoState(
          op.id,
          asset: op.asset,
          state: 'error',
          sourceKind: sourceKind,
          error: '$error',
        );
      }
    } finally {
      if ((_videoEpochs[op.id] ?? 0) == epoch) {
        _loadingVideos.remove(op.id);
        _loadingVideoAssets.remove(op.id);
      }
      _dropVideoEpochIfIdle(op.id);
    }
  }

  ({String id, String asset}) _videoResourceKey(PocketVideoOp op) =>
      (id: op.id, asset: op.asset);

  bool _videoShouldPlay(String id) {
    return _effectiveActive &&
        (_videoVisibility[id] ?? false) &&
        _videoDesiredPlayback[id] == true &&
        !_videoHasEndLatch(id);
  }

  bool _videoNeedsPlaybackSync(String id, VideoPlayerController video) {
    return video.value.isInitialized &&
        video.value.isPlaying != _videoShouldPlay(id);
  }

  bool _videoPlaybackStillCurrent(
    String id,
    VideoPlayerController video,
    int epoch,
  ) {
    final currentEpoch = _videoEpochs[id];
    return !_isDisposed &&
        mounted &&
        currentEpoch != null &&
        currentEpoch == epoch &&
        identical(_videos[id], video);
  }

  Future<void> _applyVideoPlayback(String id, VideoPlayerController video) {
    if (_isDisposed || !video.value.isInitialized) {
      return Future<void>.value();
    }
    final running = _videoPlaybackPumps[id];
    if (running != null && identical(_videoPlaybackPumpVideos[id], video)) {
      return running;
    }
    final result = _drainVideoPlayback(id, video);
    final operation = result.then<void>((_) {});
    _videoPlaybackPumps[id] = operation;
    _videoPlaybackPumpVideos[id] = video;
    unawaited(
      result.then<void>((converged) {
        if (identical(_videoPlaybackPumps[id], operation)) {
          _videoPlaybackPumps.remove(id);
          _videoPlaybackPumpVideos.remove(id);
          if (converged && _videoNeedsPlaybackSync(id, video)) {
            unawaited(_applyVideoPlayback(id, video));
          }
        }
      }),
    );
    return operation;
  }

  Future<bool> _drainVideoPlayback(
    String id,
    VideoPlayerController video,
  ) async {
    final epoch = _videoEpochs[id];
    if (epoch == null) return false;
    try {
      while (_videoPlaybackStillCurrent(id, video, epoch)) {
        final shouldPlay = _videoShouldPlay(id);
        if (video.value.isPlaying == shouldPlay) return true;
        if (shouldPlay) {
          await video.play();
        } else {
          await video.pause();
        }
      }
    } catch (error) {
      if (_videoPlaybackStillCurrent(id, video, epoch)) {
        _emitVideoState(
          id,
          asset: _videoAssets[id] ?? _videoDiagnostics[id]?.asset ?? '',
          state: 'error',
          video: video,
          error: '$error',
        );
      }
      return false;
    }
    return true;
  }

  double? _finiteTextInputNumber(Object? value) {
    if (value is! num || !value.isFinite) return null;
    return value.toDouble();
  }

  void _configureVideo(String id, Map<String, dynamic> params) {
    if (!params.containsKey('token') || params['loop'] is! bool) return;
    final rawToken = params['token'];
    if (rawToken != null && !_isValidVideoToken(rawToken)) return;
    if (!_admitVideoId(id, explicitCommand: true)) return;

    final previousToken = _videoTokens[id];
    final hadPreviousToken = _videoTokens.containsKey(id);
    final nextToken = rawToken as String?;
    final tokenChanged =
        hadPreviousToken != (nextToken != null) || previousToken != nextToken;
    final nextLoop = params['loop'] as bool;
    final loopChanged = (_videoLooping[id] ?? true) != nextLoop;
    if (!tokenChanged && !loopChanged) return;

    if (nextToken == null) {
      _videoTokens.remove(id);
    } else {
      _videoTokens[id] = nextToken;
    }
    _videoLooping[id] = nextLoop;
    final video = _videos[id];
    final epoch = _videoEpochs[id];
    if (tokenChanged && video != null && epoch != null) {
      _bindVideoDiagnosticListener(id, video, epoch);
    }
    if (loopChanged &&
        video != null &&
        epoch != null &&
        video.value.isInitialized) {
      unawaited(_setVideoLooping(id, video, epoch, nextLoop));
    }
  }

  void _handleVideoEvents(List<PocketEvent> events) {
    for (final event in events) {
      if (event.method == 'video.configure') {
        final id = _videoEventId(event.params);
        if (id != null) _configureVideo(id, event.params);
      } else if (event.method == 'video.release') {
        final id = _videoEventId(event.params);
        if (id != null && _videoCommandTokenMatches(id, event.params)) {
          if (!_videoKnownIds.contains(id) && _videoDrawOpInCurrentFrame(id)) {
            _admitVideoId(id);
          }
          _releaseVideoPermanently(id);
        }
      } else if (event.method == 'video.play' ||
          event.method == 'video.pause') {
        final id = _videoEventId(event.params);
        if (id != null &&
            _videoCommandTokenMatches(id, event.params) &&
            _admitVideoId(id, explicitCommand: true)) {
          if (event.method == 'video.play') {
            final restart = event.params['restart'] == true;
            final blockedByEnd =
                _videoEndLatchMatches(id, _videoEndedTokens) ||
                _videoEndLatchMatches(id, _videoSeekEndTokens);
            if (blockedByEnd && !restart) continue;
            _videoEndedTokens.remove(id);
            _videoSeekEndTokens.remove(id);
          }
          _videoDesiredPlayback[id] = event.method == 'video.play';
          _trimVideoCommandCaches();
        }
      }
    }
  }
}

final class _PocketVideoRequest {
  const _PocketVideoRequest({required this.op, required this.visible});

  final PocketVideoOp op;
  final bool visible;
}
