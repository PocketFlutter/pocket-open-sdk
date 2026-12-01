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
    // Active admissions are never evicted: doing so would allow a retained
    // DrawOp to fall back to autoplay after its command history is dropped.
    while (_videoReleasedIds.length > _PocketViewState._maxVideoRetiredIds) {
      // A tombstone that is still painted is an old retained surface, not
      // disposable history. Pin it until its DrawOp leaves the current frame;
      // otherwise a burst of unrelated releases could make that old surface
      // eligible for autoplay again on the next scan.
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
      // This should normally track _videoKnownIds exactly. Keep a defensive
      // bound for malformed/legacy state without evicting an active id's
      // admission record.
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
    if (_videoKnownIds.length >= _PocketViewState._maxVideoPlaybackCommands) return false;
    if (_videoReleasedIds.contains(id)) {
      // A tombstone is a permanent-release boundary. Only an explicit
      // playback command is evidence of a new registration; an old DrawOp
      // must not revive the released surface by itself.
      if (!explicitCommand) return false;
      _videoReleasedIds.remove(id);
    }
    // Never evict an older admitted id to make room for a new one. Once the
    // bound is reached, an unrecognized id fails closed until an active id is
    // permanently released.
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
    // Use a view-global ticket instead of an id-local counter. If a retired
    // tombstone and its epoch are both bounded out while an old initialize()
    // is still pending, a newly admitted id must not be able to reuse the
    // stale epoch (ABA).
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
      // video_player starts its position timer after an in-flight play Future
      // completes. Await the stale pump before disposing so a late completion
      // cannot create a timer on an already-disposed controller.
      unawaited(() async {
        if (playbackPump != null) {
          try {
            await playbackPump;
          } catch (_) {
            // The stale pump owns its diagnostic error boundary; teardown is
            // still required even when the platform command failed.
          }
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

  void _bindVideoDiagnosticListener(
    String id,
    VideoPlayerController video,
    int epoch,
  ) {
    final previous = _videoDiagnosticListeners.remove(id);
    if (previous != null) video.removeListener(previous);
    final token = _videoTokens[id];
    final listener = () => _onVideoValueChanged(id, video, epoch, token);
    _videoDiagnosticListeners[id] = listener;
    video.addListener(listener);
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
      // A source change is an explicit retry boundary. Do not carry a failed
      // (id, oldAsset) cache entry back when the guest swaps sources.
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
    _emitVideoState(op.id, asset: op.asset, state: 'loading');
    final epoch = _nextVideoEpoch++;
    _videoEpochs[op.id] = epoch;
    VideoPlayerController? video;
    try {
      // video_player renders through Flutter's Texture widget by default; no
      // AndroidView/UiKitView is requested by this POC.
      final packagePath = widget.packageSource?.pathForAsset(op.asset);
      video = packagePath == null
          ? VideoPlayerController.asset(op.asset)
          : VideoPlayerController.file(File(packagePath));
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
      _emitVideoState(op.id, asset: op.asset, state: 'ready', video: video);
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
      // `video_player` leaves its creating completer pending when a platform
      // create call fails before a player id exists. Awaiting dispose in that
      // branch would therefore suppress the local error forever. There is no
      // native resource to synchronously release in that case; let the plugin
      // finish any available cancellation without blocking diagnostics.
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

  void _onVideoValueChanged(
    String id,
    VideoPlayerController video,
    int epoch,
    String? token,
  ) {
    if (!identical(_videos[id], video) ||
        _videoEpochs[id] != epoch ||
        _videoTokens[id] != token) {
      return;
    }
    final value = video.value;
    final seekEndSuppressed =
        value.isCompleted &&
        !(_videoLooping[id] ?? true) &&
        ((_videoSeeking[id] ?? 0) > 0 ||
            (_videoHasEndLatch(id) &&
                !_videoEndLatchMatches(id, _videoEndedTokens)));
    final completedWithoutSeek =
        value.isCompleted &&
        value.position.inMilliseconds == value.duration.inMilliseconds &&
        !(_videoLooping[id] ?? true) &&
        (_videoSeeking[id] ?? 0) == 0 &&
        !_videoHasEndLatch(id);
    if (completedWithoutSeek) {
      _videoDesiredPlayback[id] = false;
      _videoEndedTokens[id] = token;
      if (value.isPlaying) unawaited(_applyVideoPlayback(id, video));
    }
    final state = value.hasError
        ? 'error'
        : completedWithoutSeek || _videoEndLatchMatches(id, _videoEndedTokens)
        ? 'ended'
        : value.isPlaying
        ? 'playing'
        : seekEndSuppressed
        ? 'paused'
        : value.isInitialized
        ? (_videoDiagnostics[id]?.state == 'ready' ? 'ready' : 'paused')
        : 'loading';
    _emitVideoState(
      id,
      asset: _videoAssets[id] ?? _videoDiagnostics[id]?.asset ?? '',
      state: state,
      video: video,
      error: value.errorDescription,
      token: token,
    );
  }

  void _emitVideoState(
    String id, {
    required String asset,
    required String state,
    VideoPlayerController? video,
    String? error,
    String? token,
  }) {
    final factToken = token ?? _videoTokens[id];
    final value = video?.value;
    final playing = state == 'ended'
        ? false
        : value?.isPlaying ?? state == 'playing';
    final diagnostic = _PocketVideoDiagnostic(
      id: id,
      token: factToken,
      asset: asset,
      state: state,
      playing: playing,
      visible: _videoVisibility[id] ?? false,
      active: _effectiveActive,
      error: error,
      positionMs: value?.isInitialized == true
          ? value!.position.inMilliseconds
          : null,
      durationMs: value?.isInitialized == true
          ? value!.duration.inMilliseconds
          : null,
    );
    final previous = _videoDiagnostics[id];
    if (previous != null && previous.sameState(diagnostic)) return;
    _videoDiagnostics[id] = diagnostic;
    while (_videoDiagnostics.length > _PocketViewState._maxVideoDiagnostics) {
      String? stale;
      for (final key in _videoDiagnostics.keys) {
        if (!_videos.containsKey(key) && !_loadingVideos.contains(key)) {
          stale = key;
          break;
        }
      }
      // Live entries are reconstructed from the controller by snapshot, so
      // the diagnostic history itself can still enforce a hard bound when a
      // host mounts more than the retained history window at once.
      _videoDiagnostics.remove(stale ?? _videoDiagnostics.keys.first);
    }
    if (!mounted || _runtime == null) return;
    _controller.send(
      method: 'video.state',
      params: {
        ...diagnostic.toJson(),
        'controllers': _videos.length,
        'loading': _loadingVideos.length,
      },
    );
  }

  Map<String, dynamic> _videoSnapshotItem(String id) {
    final video = _videos[id];
    final prior = _videoDiagnostics[id];
    if (video != null) {
      final value = video.value;
      final completesNow =
          value.isCompleted &&
          value.position.inMilliseconds == value.duration.inMilliseconds &&
          !(_videoLooping[id] ?? true) &&
          (_videoSeeking[id] ?? 0) == 0 &&
          !_videoHasEndLatch(id);
      final seekEndSuppressed =
          value.isCompleted &&
          !(_videoLooping[id] ?? true) &&
          ((_videoSeeking[id] ?? 0) > 0 ||
              (_videoHasEndLatch(id) &&
                  !_videoEndLatchMatches(id, _videoEndedTokens)));
      if (completesNow) {
        _videoEndedTokens[id] = _videoTokens[id];
        _videoDesiredPlayback[id] = false;
        if (value.isPlaying) unawaited(_applyVideoPlayback(id, video));
      }
      final state = value.hasError
          ? 'error'
          : completesNow || _videoEndLatchMatches(id, _videoEndedTokens)
          ? 'ended'
          : value.isPlaying
          ? 'playing'
          : seekEndSuppressed
          ? 'paused'
          : prior?.state == 'ready'
          ? 'ready'
          : 'paused';
      final item = _PocketVideoDiagnostic(
        id: id,
        token: _videoTokens[id],
        asset: _videoAssets[id] ?? prior?.asset ?? '',
        state: state,
        playing: state == 'ended' ? false : value.isPlaying,
        visible: _videoVisibility[id] ?? false,
        active: _effectiveActive,
        error: value.errorDescription,
        positionMs: value.isInitialized ? value.position.inMilliseconds : null,
        durationMs: value.isInitialized ? value.duration.inMilliseconds : null,
      ).toJson();
      return item;
    }
    final state = _loadingVideos.contains(id)
        ? 'loading'
        : prior?.state == 'error'
        ? 'error'
        : 'disposed';
    return _PocketVideoDiagnostic(
      id: id,
      token: _videoTokens[id],
      asset: _loadingVideoAssets[id] ?? prior?.asset ?? '',
      state: state,
      playing: false,
      visible: _videoVisibility[id] ?? false,
      active: _effectiveActive,
      error: state == 'error' ? prior?.error : null,
      positionMs: null,
      durationMs: null,
    ).toJson();
  }

  void _sendVideoSnapshot({
    String? requestId,
    String? requestedVideoId,
    String? requestToken,
    String? requestError,
  }) {
    final ids = <String>{
      ..._videoDiagnostics.keys,
      ..._loadingVideos,
      ..._videos.keys,
    };
    if (requestedVideoId != null) ids.add(requestedVideoId);
    final items = ids
        .map((id) {
          final item = _videoSnapshotItem(id);
          if (id == requestedVideoId && requestError != null) {
            // Request-local errors must not become persistent decoder diagnostics.
            item['error'] = requestError;
          }
          return item;
        })
        .toList(growable: false);
    items.sort((left, right) => '${left['id']}'.compareTo('${right['id']}'));
    _controller.send(
      method: 'video.snapshot',
      params: {
        if (requestId != null) 'requestId': requestId,
        if (requestedVideoId != null) 'id': requestedVideoId,
        if (requestToken != null) 'token': requestToken,
        'controllers': _videos.length,
        'loading': _loadingVideos.length,
        'items': items,
      },
    );
  }

  String? _videoRequestId(Map<String, dynamic> params) {
    final value = params['requestId'];
    return value is String &&
            value.isNotEmpty &&
            value.length <= _PocketViewState._maxVideoRequestIdLength
        ? value
        : null;
  }

  int? _videoSeekPosition(Object? value) {
    if (value is! num ||
        !value.isFinite ||
        value < 0 ||
        value > 9007199254740991 ||
        value.toDouble() != value.toDouble().truncateToDouble()) {
      return null;
    }
    return value.toInt();
  }

  Future<void> _seekVideoRequest({
    required String id,
    required String requestId,
    required Map<String, dynamic> requestParams,
    required Object? rawPositionMs,
  }) async {
    final video = _videos[id];
    final epoch = _videoEpochs[id];
    final positionMs = _videoSeekPosition(rawPositionMs);
    final requestToken = _videoTokenFromParams(requestParams);
    if (!_videoCommandTokenMatches(id, requestParams)) {
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError: 'Video token is stale.',
      );
      return;
    }
    if (positionMs == null) {
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError: 'Video seek position must be a non-negative integer.',
      );
      return;
    }
    if (video == null ||
        epoch == null ||
        !_videoPlaybackStillCurrent(id, video, epoch) ||
        !video.value.isInitialized) {
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError: 'Video is not initialized.',
      );
      return;
    }
    if (video.value.hasError) {
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError:
            video.value.errorDescription ??
            'Video controller is in an error state.',
      );
      return;
    }
    if (positionMs > video.value.duration.inMilliseconds) {
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError: 'Video seek position exceeds the current duration.',
      );
      return;
    }

    try {
      _videoSeeking[id] = (_videoSeeking[id] ?? 0) + 1;
      _videoEndedTokens.remove(id);
      _videoSeekEndTokens.remove(id);
      final pump = _videoPlaybackPumps[id];
      if (pump != null && identical(_videoPlaybackPumpVideos[id], video)) {
        await pump;
      }
      if (!_videoPlaybackStillCurrent(id, video, epoch) ||
          _videoTokens[id] != requestToken) {
        return;
      }
      if (!video.value.isInitialized || video.value.hasError) {
        _sendVideoSnapshot(
          requestId: requestId,
          requestedVideoId: id,
          requestToken: requestToken,
          requestError:
              video.value.errorDescription ?? 'Video is not initialized.',
        );
        return;
      }
      if (positionMs > video.value.duration.inMilliseconds) {
        _sendVideoSnapshot(
          requestId: requestId,
          requestedVideoId: id,
          requestToken: requestToken,
          requestError: 'Video seek position exceeds the current duration.',
        );
        return;
      }
      await video.seekTo(Duration(milliseconds: positionMs));
      if (!_videoPlaybackStillCurrent(id, video, epoch) ||
          _videoTokens[id] != requestToken) {
        return;
      }
      if (video.value.hasError) {
        _sendVideoSnapshot(
          requestId: requestId,
          requestedVideoId: id,
          requestToken: requestToken,
          requestError:
              video.value.errorDescription ?? 'Native video seek failed.',
        );
        return;
      }
      final atEnd = positionMs == video.value.duration.inMilliseconds;
      if (atEnd && !(_videoLooping[id] ?? true)) {
        _videoDesiredPlayback[id] = false;
        _videoSeekEndTokens[id] = requestToken;
        if (video.value.isPlaying) await video.pause();
      } else {
        _videoSeekEndTokens.remove(id);
      }
      if (!_videoPlaybackStillCurrent(id, video, epoch) ||
          _videoTokens[id] != requestToken) {
        return;
      }
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
      );
    } catch (error) {
      if (!_videoPlaybackStillCurrent(id, video, epoch)) return;
      _sendVideoSnapshot(
        requestId: requestId,
        requestedVideoId: id,
        requestToken: requestToken,
        requestError: '$error',
      );
    } finally {
      if (_videoEpochs[id] == epoch) {
        final remaining = (_videoSeeking[id] ?? 1) - 1;
        if (remaining <= 0) {
          _videoSeeking.remove(id);
        } else {
          _videoSeeking[id] = remaining;
        }
      }
    }
  }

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
          // A command can already be complete when a second JS event arrives
          // in the same batch. Reconcile once after cleanup so a no-op
          // play/pause cannot hide the latest intent. A failed command returns
          // false and is not retried in a microtask loop.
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
        // The canonical visibility/activity/desired state may have changed
        // while the platform Future was in flight. The loop serializes the
        // next command after the previous one completes, so a late play can
        // never race a compensating pause on the same controller.
      }
    } catch (error) {
      // A release, asset replacement, or PocketView disposal owns teardown of
      // the stale controller. Do not report its expected late platform error.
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
      // Rebind the callback without replacing the controller. Any existing
      // end latch remains attached to its original generation until an
      // explicit new play or seek clears it.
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
          // A first registration may release its DrawOp in the same frame.
          // Treat the current DrawOp as the narrow admission proof for that
          // release, while still rejecting an arbitrary raw release id.
          if (!_videoKnownIds.contains(id) && _videoDrawOpInCurrentFrame(id)) {
            _admitVideoId(id);
          }
          _releaseVideoPermanently(id);
        }
      } else if (event.method == 'video.play' ||
          event.method == 'video.pause') {
        final id = _videoEventId(event.params);
        // A command is a legal registration boundary even when its DrawOp is
        // currently culled. Tombstoned ids can only be revived explicitly;
        // a late DrawOp alone remains rejected.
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

final class _PocketVideoDiagnostic {
  const _PocketVideoDiagnostic({
    required this.id,
    required this.token,
    required this.asset,
    required this.state,
    required this.playing,
    required this.visible,
    required this.active,
    required this.positionMs,
    required this.durationMs,
    this.error,
  });

  final String id;
  final String? token;
  final String asset;
  final String state;
  final bool playing;
  final bool visible;
  final bool active;
  final int? positionMs;
  final int? durationMs;
  final String? error;

  bool sameState(_PocketVideoDiagnostic other) =>
      id == other.id &&
      token == other.token &&
      asset == other.asset &&
      state == other.state &&
      playing == other.playing &&
      visible == other.visible &&
      active == other.active &&
      error == other.error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    if (token != null) 'token': token,
    'asset': asset,
    'state': state,
    'playing': playing,
    'visible': visible,
    'active': active,
    'positionMs': positionMs,
    'durationMs': durationMs,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}

final class _PocketVideoRequest {
  const _PocketVideoRequest({required this.op, required this.visible});

  final PocketVideoOp op;
  final bool visible;
}

