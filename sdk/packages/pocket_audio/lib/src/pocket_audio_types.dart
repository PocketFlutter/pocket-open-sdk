import 'dart:async';

import 'package:just_audio/just_audio.dart';

const String pocketAudioPluginId = 'dart.audio';
const String pocketAudioPlayCapability = 'media.audio.play';
const String pocketAudioStopCapability = 'media.audio.stop';
const String pocketAudioPauseCapability = 'media.audio.pause';
const String pocketAudioResumeCapability = 'media.audio.resume';
const String pocketAudioVolumeCapability = 'media.audio.volume';
const String pocketAudioPlaybackEvent = 'media.audio.playback';
const int pocketAudioMaxChannels = 8;

typedef PocketAudioPlayerFactory = PocketAudioPlayer Function();
typedef PocketAudioActiveChanged = void Function(bool active);
typedef PocketAudioPlaybackChanged = void Function(Map<String, Object?> fact);
typedef PocketAudioLocalAssetResolver = String? Function(String asset);

/// State emitted by the real player's state/error streams, without polling.
final class PocketAudioPlayerState {
  const PocketAudioPlayerState({
    required this.status,
    required this.position,
    this.duration,
    this.error,
  });

  final String status;
  final Duration position;
  final Duration? duration;
  final String? error;
}

/// A narrow injectable surface around just_audio for provider-level tests.
/// Playback, lifecycle and channel policy remain in [PocketAudioPlugin].
abstract interface class PocketAudioPlayer {
  Stream<PocketAudioPlayerState> get stateStream;
  Stream<Object> get errorStream;
  bool get playing;
  Duration get position;
  Duration? get duration;
  String get processingState;
  double get volume;

  Future<void> setAsset(String assetPath);
  Future<Duration?> setFilePath(String filePath);
  Future<void> setLooping(bool loop);
  Future<void> setVolume(double volume);
  Future<void> seek(Duration position);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> dispose();
}

final class AudioChannelSlot {
  AudioChannelSlot(this.player);

  final PocketAudioPlayer player;
  String? assetKey;
  String? sourceKind;
  bool loop = false;
  int generation = 0;
  String? lastError;
  String? playbackId;
  bool acceptPlaybackEvents = false;
  StreamSubscription<PocketAudioPlayerState>? stateSubscription;
  StreamSubscription<Object>? errorSubscription;
}

final class JustAudioPocketPlayer implements PocketAudioPlayer {
  JustAudioPocketPlayer() : _player = AudioPlayer();

  final AudioPlayer _player;
  bool _disposed = false;

  @override
  Stream<PocketAudioPlayerState> get stateStream =>
      _player.playerStateStream.expand((state) {
        final status = switch (state.processingState) {
          ProcessingState.completed => 'completed',
          _ when state.playing => 'playing',
          ProcessingState.ready => 'paused',
          _ => null,
        };
        if (status == null) return const <PocketAudioPlayerState>[];
        return <PocketAudioPlayerState>[
          PocketAudioPlayerState(
            status: status,
            position: _player.position,
            duration: _player.duration,
          ),
        ];
      });

  @override
  Stream<Object> get errorStream => _player.errorStream.cast<Object>();

  @override
  bool get playing => _player.playerState.playing;

  @override
  Duration get position => _player.position;

  @override
  Duration? get duration => _player.duration;

  @override
  String get processingState => _player.playerState.processingState.name;

  @override
  double get volume => _player.volume;

  @override
  Future<void> setAsset(String assetPath) async {
    _ensureOpen();
    await _player.setAsset(assetPath);
  }

  @override
  Future<Duration?> setFilePath(String filePath) {
    _ensureOpen();
    return _player.setFilePath(filePath);
  }

  @override
  Future<void> setLooping(bool loop) async {
    _ensureOpen();
    await _player.setLoopMode(loop ? LoopMode.one : LoopMode.off);
  }

  @override
  Future<void> setVolume(double volume) async {
    _ensureOpen();
    await _player.setVolume(volume);
  }

  @override
  Future<void> seek(Duration position) async {
    _ensureOpen();
    await _player.seek(position);
  }

  @override
  Future<void> play() {
    _ensureOpen();
    return _player.play();
  }

  @override
  Future<void> pause() {
    _ensureOpen();
    return _player.pause();
  }

  @override
  Future<void> stop() {
    _ensureOpen();
    return _player.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _player.dispose();
  }

  void _ensureOpen() {
    if (_disposed) throw StateError('just_audio player is disposed');
  }
}
