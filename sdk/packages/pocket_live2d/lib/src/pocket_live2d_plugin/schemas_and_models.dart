part of '../pocket_live2d_plugin.dart';

const PocketPluginSchema _identifier = PocketPluginSchema.string();
const PocketPluginSchema _number = PocketPluginSchema.number();
const PocketPluginSchema _integer = PocketPluginSchema.integer();

const PocketPluginSchema _parameterValue = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{'id': _identifier, 'value': _number},
  required: <String>{'id', 'value'},
);

const PocketPluginSchema _parameterDefault = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{'id': _identifier, 'value': _number},
  required: <String>{'id', 'value'},
);

const PocketPluginSchema _parameterMetadata = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'id': _identifier,
    'minimum': _number,
    'maximum': _number,
    'defaultValue': _number,
  },
  required: <String>{'id', 'minimum', 'maximum', 'defaultValue'},
);
const PocketPluginSchema _partMetadata = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'id': _identifier,
    'defaultOpacity': _number,
  },
  required: <String>{'id', 'defaultOpacity'},
);

const PocketPluginSchema _canvas = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'widthPixels': _number,
    'heightPixels': _number,
    'originXPixels': _number,
    'originYPixels': _number,
    'pixelsPerUnit': _number,
  },
  required: <String>{
    'widthPixels',
    'heightPixels',
    'originXPixels',
    'originYPixels',
    'pixelsPerUnit',
  },
);

const PocketPluginSchema _drawable = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'id': _identifier,
    'textureIndex': _integer,
    'drawOrder': _integer,
    'renderOrder': _integer,
    'blendMode': _integer,
    'constantFlags': _integer,
    'dynamicFlags': _integer,
    'opacity': _number,
    // Exactly one mesh representation is present: negotiated PMS1 bytes or
    // the compatible positions/UV/index arrays.
    'meshBytes': const PocketPluginSchema.unknown(),
    'positionsXYPixels': const PocketPluginSchema.unknown(),
    'uvs': const PocketPluginSchema.unknown(),
    'indices': const PocketPluginSchema.unknown(),
    'maskIndices': const PocketPluginSchema.unknown(),
    'multiplyColorRgba': const PocketPluginSchema.unknown(),
    'screenColorRgba': const PocketPluginSchema.unknown(),
  },
  required: <String>{
    'id',
    'textureIndex',
    'drawOrder',
    'renderOrder',
    'blendMode',
    'constantFlags',
    'dynamicFlags',
    'opacity',
    'multiplyColorRgba',
    'screenColorRgba',
  },
);

const PocketPluginSchema _loadParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'id': _identifier,
    'mocAsset': PocketPluginSchema.string(),
    'textures': PocketPluginSchema.array(PocketPluginSchema.string()),
  },
  required: <String>{'id', 'mocAsset', 'textures'},
);

const PocketPluginSchema _loadResult = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'modelId': _identifier,
    'drawableCount': _integer,
    'mocVersion': _integer,
    'nativeBytes': _integer,
    'parameterCount': _integer,
    'parameterDefaults': PocketPluginSchema.array(_parameterDefault),
    'parameterMetadata': PocketPluginSchema.array(_parameterMetadata),
    'parts': PocketPluginSchema.array(_partMetadata),
    'canvas': _canvas,
    'textures': PocketPluginSchema.array(PocketPluginSchema.string()),
  },
  required: <String>{
    'modelId',
    'drawableCount',
    'mocVersion',
    'nativeBytes',
    'parameterCount',
    'parameterDefaults',
    'canvas',
    'textures',
  },
);

const PocketPluginSchema _placement = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'dx': _number,
    'dy': _number,
    'scale': _number,
    'opacity': _number,
  },
  required: <String>{'dx', 'dy', 'scale'},
);

const PocketPluginSchema _updateParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'modelId': _identifier,
    'parameters': PocketPluginSchema.array(_parameterValue),
    'partOpacities': PocketPluginSchema.array(_parameterValue),
    'placement': _placement,
    'cacheStaticTopology': PocketPluginSchema.boolean(),
    'meshFormat': PocketPluginSchema.enumValue(<Object?>['pms1']),
  },
  required: <String>{'modelId', 'parameters', 'partOpacities'},
);

const PocketPluginSchema _updateResult = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'modelId': _identifier,
    'drawables': PocketPluginSchema.array(_drawable),
    'topologyMode': PocketPluginSchema.enumValue(<Object?>[
      'full',
      'cached-v1',
    ]),
  },
  required: <String>{'modelId', 'drawables'},
);

const PocketPluginSchema _releaseParameters = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{'modelId': _identifier},
  required: <String>{'modelId'},
);

const PocketPluginSchema _releaseResult = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'modelId': _identifier,
    'released': PocketPluginSchema.boolean(),
  },
  required: <String>{'modelId', 'released'},
);

const PocketPluginCapabilitySchema _loadSchema = PocketPluginCapabilitySchema(
  parameters: _loadParameters,
  result: _loadResult,
);
const PocketPluginCapabilitySchema _updateSchema = PocketPluginCapabilitySchema(
  parameters: _updateParameters,
  result: _updateResult,
);
const PocketPluginCapabilitySchema _releaseSchema =
    PocketPluginCapabilitySchema(
      parameters: _releaseParameters,
      result: _releaseResult,
    );

/// Thin bridge from PocketJS requests to the official Cubism Core C ABI.
///
/// Asset keys are exact request allowlist entries. Their mapped values are
/// Flutter asset bundle paths, so guest input never becomes a filesystem path.

final class _Live2dModelSlot {
  _Live2dModelSlot({
    required this.model,
    required this.nativeBytes,
    required this.textures,
  });

  final PocketLive2dCoreModel model;
  final int nativeBytes;
  final List<String> textures;
  List<_Live2dDrawableTopology>? topology;
}

final class _Live2dDrawableTopology {
  const _Live2dDrawableTopology({
    required this.id,
    required this.vertexCount,
    required this.indexCount,
    required this.maskCount,
    required this.uvs,
    required this.indices,
  });

  final String id;
  final int vertexCount;
  final int indexCount;
  final int maskCount;
  final List<double> uvs;
  final List<int> indices;
}

final class _Live2dValue {
  const _Live2dValue(this.id, this.value);

  final String id;
  final double value;
}
