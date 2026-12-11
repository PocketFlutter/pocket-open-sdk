import 'package:pocket_bridge/pocket_bridge.dart';

import 'pocket_audio_types.dart';

const PocketPluginSchema _playParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'channel': PocketPluginSchema.string(),
    'asset': PocketPluginSchema.string(),
    'loop': PocketPluginSchema.boolean(),
    'volume': PocketPluginSchema.number(),
    'paused': PocketPluginSchema.boolean(),
    'playbackId': PocketPluginSchema.string(),
    'restart': PocketPluginSchema.boolean(),
  },
  required: <String>{'channel', 'asset', 'loop', 'volume', 'paused'},
);

const PocketPluginSchema _channelParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'channel': PocketPluginSchema.string(),
  },
  required: <String>{'channel'},
);

const PocketPluginSchema _volumeParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'channel': PocketPluginSchema.string(),
    'volume': PocketPluginSchema.number(),
  },
  required: <String>{'channel', 'volume'},
);

const PocketPluginSchema _resultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'accepted': PocketPluginSchema.boolean(),
    'channel': PocketPluginSchema.string(),
    'playerPresent': PocketPluginSchema.boolean(),
    'processingState': PocketPluginSchema.string(),
    'playing': PocketPluginSchema.boolean(),
    'positionMs': PocketPluginSchema.integer(),
    'durationMs': PocketPluginSchema.integer(),
    'volume': PocketPluginSchema.number(),
    'asset': PocketPluginSchema.string(),
    'sourceKind': PocketPluginSchema.string(),
    'loop': PocketPluginSchema.boolean(),
    'error': PocketPluginSchema.string(),
  },
  required: <String>{
    'accepted',
    'channel',
    'playerPresent',
    'processingState',
    'playing',
    'positionMs',
  },
);

const PocketPluginCapabilitySchema _playSchema = PocketPluginCapabilitySchema(
  parameters: _playParameters,
  result: _resultSchema,
);
const PocketPluginCapabilitySchema _channelSchema =
    PocketPluginCapabilitySchema(
      parameters: _channelParameters,
      result: _resultSchema,
    );
const PocketPluginCapabilitySchema _volumeSchema = PocketPluginCapabilitySchema(
  parameters: _volumeParameters,
  result: _resultSchema,
);

const PocketPluginDescriptor pocketAudioPluginDescriptor = PocketPluginDescriptor(
  id: pocketAudioPluginId,
  version: '0.1.0',
  description: 'Whitelisted asset playback for PocketJS audio requests',
  limits: PocketPluginLimits(maxConcurrentRequests: pocketAudioMaxChannels),
  capabilities: <String, PocketPluginCapability>{
    pocketAudioPlayCapability: PocketPluginCapability(
      name: pocketAudioPlayCapability,
      kind: PocketCapabilityKind.request,
      description: 'Load and play one whitelisted asset on a channel',
      schema: _playSchema,
    ),
    pocketAudioStopCapability: PocketPluginCapability(
      name: pocketAudioStopCapability,
      kind: PocketCapabilityKind.request,
      description: 'Stop and release one audio channel',
      schema: _channelSchema,
    ),
    pocketAudioPauseCapability: PocketPluginCapability(
      name: pocketAudioPauseCapability,
      kind: PocketCapabilityKind.request,
      description: 'Pause one audio channel',
      schema: _channelSchema,
    ),
    pocketAudioResumeCapability: PocketPluginCapability(
      name: pocketAudioResumeCapability,
      kind: PocketCapabilityKind.request,
      description: 'Resume one audio channel on explicit request',
      schema: _channelSchema,
    ),
    pocketAudioVolumeCapability: PocketPluginCapability(
      name: pocketAudioVolumeCapability,
      kind: PocketCapabilityKind.request,
      description: 'Set one audio channel volume',
      schema: _volumeSchema,
    ),
  },
);

String parseAudioChannel(Object? value) {
  if (value is! String ||
      value.length > 64 ||
      (value != '__pocket_vn_voice' &&
          !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(value))) {
    throw const PocketCapabilityException(
      'invalid_request',
      'channel must be a short non-empty identifier',
    );
  }
  return value;
}

String? parseAudioPlaybackId(Object? value, {required bool present}) {
  if (!present) return null;
  if (value is! String ||
      value.length > 128 ||
      !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]*$').hasMatch(value)) {
    throw const PocketCapabilityException(
      'invalid_request',
      'playbackId must be a short non-empty identifier',
    );
  }
  return value;
}

double parseAudioVolume(Object? value) {
  if (value is! num || !value.isFinite || value < 0 || value > 1) {
    throw const PocketCapabilityException(
      'invalid_request',
      'volume must be a finite number from zero to one',
    );
  }
  return value.toDouble();
}

Map<String, Object?> buildAudioChannelSnapshot(
  String channel,
  AudioChannelSlot? slot,
) => <String, Object?>{
  'accepted': true,
  'channel': channel,
  'playerPresent': slot != null,
  'processingState': slot?.player.processingState ?? 'idle',
  'playing': slot?.player.playing ?? false,
  'positionMs': slot?.player.position.inMilliseconds ?? 0,
  if (slot?.player.duration case final duration?)
    'durationMs': duration.inMilliseconds < 0 ? 0 : duration.inMilliseconds,
  if (slot != null) 'volume': slot.player.volume,
  if (slot?.assetKey case final assetKey?) 'asset': assetKey,
  if (slot?.sourceKind case final sourceKind?) 'sourceKind': sourceKind,
  if (slot != null) 'loop': slot.loop,
  if (slot?.lastError case final error?) 'error': error,
};
