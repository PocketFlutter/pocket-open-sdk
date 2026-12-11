part of '../pocket_view.dart';

extension _PocketViewStateVideoDiagnostics on _PocketViewState {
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
    String? sourceKind,
    String? error,
    String? token,
  }) {
    final factToken = token ?? _videoTokens[id];
    final resolvedSourceKind =
        sourceKind ??
        _videoSourceKinds[id] ??
        _videoDiagnostics[id]?.sourceKind;
    final value = video?.value;
    final playing = state == 'ended'
        ? false
        : value?.isPlaying ?? state == 'playing';
    final diagnostic = _PocketVideoDiagnostic(
      id: id,
      token: factToken,
      asset: asset,
      sourceKind: resolvedSourceKind,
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
    final sourceKind = _videoSourceKinds[id] ?? prior?.sourceKind;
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
      return _PocketVideoDiagnostic(
        id: id,
        token: _videoTokens[id],
        asset: _videoAssets[id] ?? prior?.asset ?? '',
        sourceKind: sourceKind,
        state: state,
        playing: state == 'ended' ? false : value.isPlaying,
        visible: _videoVisibility[id] ?? false,
        active: _effectiveActive,
        error: value.errorDescription,
        positionMs: value.isInitialized ? value.position.inMilliseconds : null,
        durationMs: value.isInitialized ? value.duration.inMilliseconds : null,
      ).toJson();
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
      sourceKind: sourceKind,
      state: state,
      playing: false,
      visible: _videoVisibility[id] ?? false,
      active: _effectiveActive,
      error: state == 'error' ? prior?.error : null,
      positionMs: null,
      durationMs: null,
    ).toJson();
  }

  List<Map<String, dynamic>> _currentVideoDiagnosticsSnapshot() {
    final ids = <String>{
      ..._videoDiagnostics.keys,
      ..._loadingVideos,
      ..._videos.keys,
    };
    final items = ids
        .map(_videoSnapshotItem)
        .toList(growable: false);
    items.sort((left, right) => '${left['id']}'.compareTo('${right['id']}'));
    return items;
  }

  String? _currentLastVideoErrorSummary() {
    _PocketVideoDiagnostic? latestError;
    for (final diagnostic in _videoDiagnostics.values) {
      if (diagnostic.state == 'error' ||
          (diagnostic.error != null && diagnostic.error!.isNotEmpty)) {
        latestError = diagnostic;
      }
    }
    if (latestError == null) return null;
    final detail = latestError.error ?? 'unknown';
    return 'video=${latestError.id}:${latestError.state}:$detail';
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
    this.sourceKind,
    this.error,
  });

  final String id;
  final String? token;
  final String asset;
  final String? sourceKind;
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
      sourceKind == other.sourceKind &&
      state == other.state &&
      playing == other.playing &&
      visible == other.visible &&
      active == other.active &&
      error == other.error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    if (token != null) 'token': token,
    'asset': asset,
    if (sourceKind != null) 'sourceKind': sourceKind,
    'state': state,
    'playing': playing,
    'visible': visible,
    'active': active,
    'positionMs': positionMs,
    'durationMs': durationMs,
    if (error != null && error!.isNotEmpty) 'error': error,
  };
}
