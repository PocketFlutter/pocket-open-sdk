import 'dart:async';

import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_flutter/pocket_flutter.dart'
    show PocketPackageSource, PocketViewController;

import 'pocket_audio_path_resolver.dart';
import 'pocket_audio_schemas.dart';
import 'pocket_audio_types.dart';

export 'pocket_audio_types.dart';

/// Thin native audio provider. It decodes exact, host-whitelisted Flutter
/// assets or verified local package files and exposes one just_audio controller
/// per bounded audio channel. Cue choice, auto/skip policy and playback
/// transitions stay in JavaScript.
final class PocketAudioPlugin extends PocketPlugin {
  factory PocketAudioPlugin.forPocketViewController(
    PocketViewController controller, {
    Map<String, String> assets = const <String, String>{},
    String? assetPrefix,
    PocketAudioLocalAssetResolver? resolveLocalAssetPath,
    PocketPackageSource? packageSource,
    String? localAssetRoot,
    PocketAudioPlayerFactory? playerFactory,
  }) => PocketAudioPlugin(
    assets: assets,
    assetPrefix: assetPrefix,
    resolveLocalAssetPath:
        resolveLocalAssetPath ??
        (packageSource != null
            ? (asset) =>
                  packageSource.pathForAsset(asset) ??
                  controller.resolveLocalAssetPath(asset)
            : controller.resolveLocalAssetPath),
    packageSource: packageSource,
    localAssetRoot: localAssetRoot,
    playerFactory: playerFactory,
    onActiveChanged: (active) => controller.send(
      method: 'media.audio.activation',
      params: <String, Object?>{'active': active},
    ),
    onPlayback: (fact) =>
        controller.send(method: pocketAudioPlaybackEvent, params: fact),
  );

  PocketAudioPlugin({
    Map<String, String> assets = const <String, String>{},
    String? assetPrefix,
    PocketAudioLocalAssetResolver? resolveLocalAssetPath,
    PocketPackageSource? packageSource,
    String? localAssetRoot,
    PocketAudioPlayerFactory? playerFactory,
    this.onActiveChanged,
    this.onPlayback,
  }) : _assets = PocketAudioPathResolver.validateAssets(assets),
       _assetPrefix = PocketAudioPathResolver.validateAssetPrefix(assetPrefix),
       _resolveLocalAssetPath =
           resolveLocalAssetPath ?? packageSource?.pathForAsset,
       _localAssetRoot = PocketAudioPathResolver.validateLocalAssetRoot(
         localAssetRoot,
       ),
       _playerFactory = playerFactory ?? JustAudioPocketPlayer.new;

  final Map<String, String> _assets;

  /// Optional Flutter bundle directory for consumer-owned relative request
  /// keys. Exact [_assets] entries take precedence over this directory.
  final String? _assetPrefix;
  final PocketAudioLocalAssetResolver? _resolveLocalAssetPath;
  final String? _localAssetRoot;
  final PocketAudioPlayerFactory _playerFactory;

  /// Reports real provider lifecycle transitions to an optional host bridge.
  /// This callback never starts or resumes playback.
  final PocketAudioActiveChanged? onActiveChanged;

  /// Reports just_audio state/completion/error facts for requests tagged with
  /// `playbackId`. Facts are emitted only at native player event boundaries;
  /// the plugin never polls playback position.
  final PocketAudioPlaybackChanged? onPlayback;

  final Map<String, AudioChannelSlot> _channels = <String, AudioChannelSlot>{};
  final Map<String, Future<void>> _channelTails = <String, Future<void>>{};
  bool _active = true;
  bool _disposed = false;
  String? _lastErrorCode;
  String? _lastErrorMessage;
  String? _lastAssetKey;
  String? _lastSourceKind;

  int get activeChannelCount => _channels.length;
  bool get isActive => _active && !_disposed;
  String? get lastErrorCode => _lastErrorCode;
  String? get lastErrorMessage => _lastErrorMessage;
  String? get lastAssetKey => _lastAssetKey;
  String? get lastSourceKind => _lastSourceKind;

  /// Read-only diagnostic summary for host HUDs to distinguish capability,
  /// allowlist, and decoder failures alongside asset key and source kind.
  Map<String, Object?> get diagnosticSummary => <String, Object?>{
    'active': isActive,
    'activeChannels': _channels.length,
    if (_lastErrorCode != null) 'lastErrorCode': _lastErrorCode,
    if (_lastErrorMessage != null) 'lastError': _lastErrorMessage,
    if (_lastAssetKey != null) 'lastAsset': _lastAssetKey,
    if (_lastSourceKind != null) 'lastSourceKind': _lastSourceKind,
  };

  @override
  PocketPluginDescriptor get descriptor => pocketAudioPluginDescriptor;

  @override
  void register(PocketPluginContext context) {
    context.registerRequest(pocketAudioPlayCapability, play);
    context.registerRequest(pocketAudioStopCapability, stop);
    context.registerRequest(pocketAudioPauseCapability, pause);
    context.registerRequest(pocketAudioResumeCapability, resume);
    context.registerRequest(pocketAudioVolumeCapability, setVolume);
  }

  /// Starts or replaces the asset on [channel]. `play()` is intentionally not
  /// awaited: just_audio's Future completes only on end/pause/stop, so awaiting
  /// it would hold the Pocket RPC open for the whole track.
  Future<Object?> play(Map<String, dynamic> params) async {
    final channel = parseAudioChannel(params['channel']);
    final assetKey = params['asset'];
    final resolved = PocketAudioPathResolver.resolve(
      assetKey,
      assets: _assets,
      assetPrefix: _assetPrefix,
      resolveLocalAssetPath: _resolveLocalAssetPath,
      localAssetRoot: _localAssetRoot,
    );
    if (assetKey is! String || resolved == null) {
      _recordDiagnostic(
        errorCode: 'audio_asset_denied',
        errorMessage:
            'asset is not present in the host audio allowlist, asset prefix, or local package',
        assetKey: assetKey is String ? assetKey : null,
        sourceKind: null,
      );
      throw const PocketCapabilityException(
        'audio_asset_denied',
        'asset is not present in the host audio allowlist or asset prefix',
      );
    }
    final loop = params['loop'];
    final paused = params['paused'];
    final restart = params['restart'] ?? false;
    final playbackId = parseAudioPlaybackId(
      params['playbackId'],
      present: params.containsKey('playbackId'),
    );
    final volume = parseAudioVolume(params['volume']);
    if (loop is! bool || paused is! bool || restart is! bool) {
      throw const PocketCapabilityException(
        'invalid_request',
        'loop, paused and restart must be booleans',
      );
    }

    return _serialize(channel, () async {
      _ensureActive();
      var slot = _channels[channel];
      if (slot == null) {
        if (_channels.length >= pocketAudioMaxChannels) {
          _recordDiagnostic(
            errorCode: 'audio_channel_limit',
            errorMessage: 'audio channel limit reached',
            assetKey: assetKey,
            sourceKind: resolved.sourceKind,
          );
          throw const PocketCapabilityException(
            'audio_channel_limit',
            'audio channel limit reached',
          );
        }
        slot = _createChannel(channel);
      }
      final generation = ++slot.generation;
      final previousPlaybackId = slot.playbackId;
      slot.playbackId = null;
      slot.acceptPlaybackEvents = false;
      slot.lastError = null;
      await _cancelPlaybackEvents(slot);

      try {
        await slot.player.setVolume(volume);
        if (!_active || _disposed) {
          throw const PocketCapabilityException(
            'plugin_inactive',
            'audio plugin became inactive before playback',
          );
        }
        final replayingTaggedVoice =
            playbackId != null && playbackId != previousPlaybackId;
        final reusesSource =
            slot.assetKey == assetKey &&
            slot.sourceKind == resolved.sourceKind &&
            (!replayingTaggedVoice || restart);
        if (!reusesSource) {
          if (slot.assetKey != null) await slot.player.stop();
          slot.assetKey = null;
          slot.sourceKind = null;
          slot.loop = loop;
          await slot.player.setLooping(loop);
          if (resolved.sourceKind == 'file') {
            await slot.player.setFilePath(resolved.path);
          } else {
            await slot.player.setAsset(resolved.path);
          }
          slot.assetKey = assetKey;
          slot.sourceKind = resolved.sourceKind;
        } else if (slot.loop != loop) {
          slot.loop = loop;
          await slot.player.setLooping(loop);
        }
        if (restart && reusesSource) await slot.player.seek(Duration.zero);
        if (!_active || _disposed) {
          await slot.player.pause();
          throw const PocketCapabilityException(
            'plugin_inactive',
            'audio plugin became inactive before playback',
          );
        }
        slot.playbackId = playbackId;
        slot.acceptPlaybackEvents = playbackId != null;
        if (playbackId != null) {
          _listenPlaybackEvents(channel, slot, generation);
        }
        if (paused) {
          await slot.player.pause();
        } else {
          _startPlayback(channel, slot, generation);
        }
        _recordDiagnostic(
          errorCode: null,
          errorMessage: null,
          assetKey: assetKey,
          sourceKind: resolved.sourceKind,
        );
        return _snapshot(channel, slot);
      } on PocketCapabilityException catch (error) {
        _recordDiagnostic(
          errorCode: error.code,
          errorMessage: error.message,
          assetKey: assetKey,
          sourceKind: resolved.sourceKind,
        );
        rethrow;
      } catch (error, stackTrace) {
        slot.playbackId = null;
        slot.acceptPlaybackEvents = false;
        _captureError(channel, slot, generation, error, stackTrace);
        _recordDiagnostic(
          errorCode: 'audio_play_failed',
          errorMessage: '$error',
          assetKey: assetKey,
          sourceKind: resolved.sourceKind,
        );
        throw PocketCapabilityException(
          'audio_play_failed',
          'Could not load or start audio asset: $error',
        );
      }
    });
  }

  Future<Object?> stop(Map<String, dynamic> params) async {
    final channel = parseAudioChannel(params['channel']);
    return _serialize(channel, () async {
      _ensureNotDisposed();
      await _releaseChannel(channel);
      return _snapshot(channel, null);
    });
  }

  Future<Object?> pause(Map<String, dynamic> params) async {
    final channel = parseAudioChannel(params['channel']);
    return _serialize(channel, () async {
      _ensureActive();
      final slot = _channels[channel];
      if (slot != null) await slot.player.pause();
      return _snapshot(channel, slot);
    });
  }

  Future<Object?> resume(Map<String, dynamic> params) async {
    final channel = parseAudioChannel(params['channel']);
    return _serialize(channel, () async {
      _ensureActive();
      final slot = _channels[channel];
      if (slot != null) {
        slot.lastError = null;
        final generation = ++slot.generation;
        if (slot.stateSubscription != null || slot.errorSubscription != null) {
          await _cancelPlaybackEvents(slot);
        }
        if (slot.playbackId != null) {
          _listenPlaybackEvents(channel, slot, generation);
        }
        _startPlayback(channel, slot, generation);
      }
      return _snapshot(channel, slot);
    });
  }

  Future<Object?> setVolume(Map<String, dynamic> params) async {
    final channel = parseAudioChannel(params['channel']);
    final volume = parseAudioVolume(params['volume']);
    return _serialize(channel, () async {
      _ensureActive();
      final slot = _channels[channel];
      if (slot != null) {
        try {
          await slot.player.setVolume(volume);
        } catch (error, stackTrace) {
          _captureError(channel, slot, slot.generation, error, stackTrace);
          _recordDiagnostic(
            errorCode: 'audio_volume_failed',
            errorMessage: '$error',
            assetKey: slot.assetKey,
            sourceKind: slot.sourceKind,
          );
          throw PocketCapabilityException(
            'audio_volume_failed',
            'Could not set audio volume: $error',
          );
        }
      }
      return _snapshot(channel, slot);
    });
  }

  /// Returns a local read-only snapshot of an existing channel.
  Map<String, Object?> snapshotChannel(String channel) {
    final parsedChannel = parseAudioChannel(channel);
    _ensureNotDisposed();
    return _snapshot(parsedChannel, _channels[parsedChannel]);
  }

  @override
  Future<void> deactivate(PocketPluginContext context) async {
    if (_disposed || !_active) return;
    _active = false;
    Object? firstError;
    StackTrace? firstStack;
    try {
      onActiveChanged?.call(false);
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    final channels = _channels.keys.toList(growable: false);
    for (final channel in channels) {
      try {
        await _serialize(channel, () async {
          final slot = _channels[channel];
          if (slot != null) await slot.player.pause();
        });
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }
    if (firstError != null) Error.throwWithStackTrace(firstError, firstStack!);
  }

  @override
  Future<void> activate(PocketPluginContext context) async {
    if (_disposed || _active) return;
    _active = true;
    onActiveChanged?.call(true);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    Object? firstError;
    StackTrace? firstStack;
    final channels = <String>{
      ..._channels.keys,
      ..._channelTails.keys,
    }.toList();
    for (final channel in channels) {
      try {
        await _serialize(channel, () => _releaseChannel(channel));
      } catch (error, stackTrace) {
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }
    if (firstError != null) Error.throwWithStackTrace(firstError, firstStack!);
  }

  void _recordDiagnostic({
    required String? errorCode,
    required String? errorMessage,
    required String? assetKey,
    required String? sourceKind,
  }) {
    _lastErrorCode = errorCode;
    _lastErrorMessage = errorMessage;
    _lastAssetKey = assetKey;
    _lastSourceKind = sourceKind;
  }

  AudioChannelSlot _createChannel(String channel) {
    final slot = AudioChannelSlot(_playerFactory());
    _channels[channel] = slot;
    return slot;
  }

  void _listenPlaybackEvents(
    String channel,
    AudioChannelSlot slot,
    int generation,
  ) {
    slot.stateSubscription = slot.player.stateStream.listen(
      (state) => _capturePlayerState(channel, slot, generation, state),
      onError: (Object error, StackTrace stackTrace) =>
          _captureError(channel, slot, generation, error, stackTrace),
    );
    slot.errorSubscription = slot.player.errorStream.listen(
      (error) =>
          _captureError(channel, slot, generation, error, StackTrace.current),
    );
  }

  Future<void> _cancelPlaybackEvents(AudioChannelSlot slot) async {
    final stateSubscription = slot.stateSubscription;
    final errorSubscription = slot.errorSubscription;
    slot.stateSubscription = null;
    slot.errorSubscription = null;
    await stateSubscription?.cancel();
    await errorSubscription?.cancel();
  }

  void _startPlayback(String channel, AudioChannelSlot slot, int generation) {
    final playback = slot.player.play();
    unawaited(
      playback.then<void>(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          _captureError(channel, slot, generation, error, stackTrace);
        },
      ),
    );
  }

  void _captureError(
    String channel,
    AudioChannelSlot slot,
    int generation,
    Object error,
    StackTrace _,
  ) {
    if (!identical(_channels[channel], slot) ||
        slot.generation != generation ||
        _disposed) {
      return;
    }
    slot.lastError = error.toString();
    _lastErrorCode = 'audio_play_failed';
    _lastErrorMessage = slot.lastError;
    _lastAssetKey = slot.assetKey;
    _lastSourceKind = slot.sourceKind;
    final playbackId = slot.playbackId;
    if (slot.acceptPlaybackEvents && playbackId != null) {
      slot.playbackId = null;
      slot.acceptPlaybackEvents = false;
      _emitPlayback(
        channel,
        playbackId,
        status: 'error',
        position: slot.player.position,
        duration: slot.player.duration,
        error: error.toString(),
      );
    }
  }

  void _capturePlayerState(
    String channel,
    AudioChannelSlot slot,
    int generation,
    PocketAudioPlayerState state,
  ) {
    final playbackId = slot.playbackId;
    if (!identical(_channels[channel], slot) ||
        slot.generation != generation ||
        _disposed ||
        !slot.acceptPlaybackEvents ||
        playbackId == null) {
      return;
    }
    if (state.status == 'completed' || state.status == 'error') {
      slot.playbackId = null;
      slot.acceptPlaybackEvents = false;
    }
    _emitPlayback(
      channel,
      playbackId,
      status: state.status,
      position: state.position,
      duration: state.duration,
      error: state.error,
    );
  }

  void _emitPlayback(
    String channel,
    String playbackId, {
    required String status,
    required Duration position,
    Duration? duration,
    String? error,
  }) {
    onPlayback?.call(<String, Object?>{
      'channel': channel,
      'playbackId': playbackId,
      'status': status,
      'positionMs': position.inMilliseconds < 0 ? 0 : position.inMilliseconds,
      if (duration != null)
        'durationMs': duration.inMilliseconds < 0 ? 0 : duration.inMilliseconds,
      if (error != null) 'error': error,
    });
  }

  Future<void> _releaseChannel(String channel) async {
    final slot = _channels.remove(channel);
    if (slot == null) return;
    slot.generation++;
    slot.playbackId = null;
    slot.acceptPlaybackEvents = false;
    Object? firstError;
    StackTrace? firstStack;
    try {
      await _cancelPlaybackEvents(slot);
    } catch (error, stackTrace) {
      firstError = error;
      firstStack = stackTrace;
    }
    try {
      await slot.player.stop();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    try {
      await slot.player.dispose();
    } catch (error, stackTrace) {
      firstError ??= error;
      firstStack ??= stackTrace;
    }
    if (firstError != null) Error.throwWithStackTrace(firstError, firstStack!);
  }

  Map<String, Object?> _snapshot(String channel, AudioChannelSlot? slot) =>
      buildAudioChannelSnapshot(channel, slot);

  Future<T> _serialize<T>(String channel, Future<T> Function() operation) {
    final previous = _channelTails[channel] ?? Future<void>.value();
    final done = Completer<void>();
    final tail = done.future;
    _channelTails[channel] = tail;
    return (() async {
      try {
        await previous;
        return await operation();
      } finally {
        done.complete();
        if (identical(_channelTails[channel], tail)) {
          _channelTails.remove(channel);
        }
      }
    })();
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw const PocketCapabilityException(
        'plugin_disposed',
        'audio plugin is disposed',
      );
    }
  }

  void _ensureActive() {
    _ensureNotDisposed();
    if (!_active) {
      throw const PocketCapabilityException(
        'plugin_inactive',
        'audio plugin is inactive',
      );
    }
  }

}
