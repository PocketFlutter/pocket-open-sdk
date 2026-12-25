part of '../pocket_model.dart';

class PocketEvent {
  const PocketEvent({
    required this.id,
    required this.method,
    required this.params,
    this.wireByteLength,
  });

  final String id;
  final String method;
  final Map<String, dynamic> params;
  final int? wireByteLength;

  factory PocketEvent.fromJson(
    Map<String, dynamic> json, {
    int? wireByteLength,
  }) {
    final rawParams = json['params'] ?? json['payload'];
    return PocketEvent(
      id: '${json['id'] ?? ''}',
      method: '${json['method'] ?? json['name'] ?? ''}',
      params: rawParams is Map
          ? Map<String, dynamic>.from(rawParams)
          : <String, dynamic>{},
      wireByteLength: wireByteLength,
    );
  }
}

/// A native-owned image resource copied from the PocketJS texture table.
///
/// PAK admission and texture upload stay on the native side. The Flutter
/// renderer receives the already-decoded texture bytes once, then converts
/// them to a ui.Image without depending on a native view or texture handle.
class PocketImageResource {
  const PocketImageResource({
    required this.asset,
    this.revision = 0,
    required this.width,
    required this.height,
    required this.psm,
    required this.linear,
    this.opaque = false,
    required this.pixels,
    this.palette,
  });

  factory PocketImageResource.fromJson(Map<String, dynamic> json) {
    final pixels = _byteList(json['pixels'], field: 'pixels');
    final palette = _byteList(json['palette'], field: 'palette');
    return PocketImageResource(
      asset: '${json['asset'] ?? ''}',
      revision: _integer(json['revision']),
      width: _integer(json['width'] ?? json['w']),
      height: _integer(json['height'] ?? json['h']),
      psm: _integer(json['psm']),
      linear: json['linear'] == true,
      opaque: json['opaque'] == true,
      pixels: pixels!,
      palette: palette,
    );
  }

  final String asset;

  /// Native core texture content revision. A generation-tagged texture handle
  /// can remain unchanged while its pixels are overwritten in place.
  final int revision;
  final int width;
  final int height;
  final int psm;
  final bool linear;

  /// Hint that all pixels have alpha == 255 (`IMG_FLAG_OPAQUE = 4`), allowing
  /// Flutter to skip full-buffer premultiplication and redundant RGBA copies
  /// when `psm == 3`.
  final bool opaque;
  final Uint8List pixels;
  final Uint8List? palette;
}

class PocketVectorResource {
  const PocketVectorResource({
    required this.asset,
    required this.revision,
    required this.bytes,
  });

  factory PocketVectorResource.fromJson(Map<String, dynamic> json) {
    final rawBytes = json['bytes'];
    final Uint8List bytes;
    if (rawBytes is String) {
      bytes = base64Decode(rawBytes);
    } else {
      bytes = _byteList(rawBytes, field: 'bytes')!;
    }
    return PocketVectorResource(
      asset: '${json['asset'] ?? ''}',
      revision: _integer(json['revision']),
      bytes: bytes,
    );
  }

  final String asset;
  final int revision;
  final Uint8List bytes;
}

/// A retained DrawList emitted for the optional PocketJS auxiliary surface.
///
/// Auxiliary coordinates are independent from the primary frame; the host
/// must scale this surface from its own logical viewport rather than reusing
/// the primary frame dimensions.
class PocketSurfaceFrame {
  const PocketSurfaceFrame({
    required this.width,
    required this.height,
    required this.ops,
  });

  factory PocketSurfaceFrame.fromJson(Map<String, dynamic> json) {
    return PocketSurfaceFrame(
      width: _number(json['width'] ?? json['w'], fallback: 0),
      height: _number(json['height'] ?? json['h'], fallback: 0),
      ops: _opsFromJson(json['ops']),
    );
  }

  final double width;
  final double height;
  final List<PocketOp> ops;
}

class PocketFrame {
  const PocketFrame({
    required this.width,
    required this.height,
    required this.ops,
    required this.events,
    this.resources = const <PocketImageResource>[],
    this.releasedResources = const <String>[],
    this.vectorResources = const <PocketVectorResource>[],
    this.releasedVectors = const <String>[],
    this.auxiliary,
    this.sequence,
  });

  factory PocketFrame.empty({double width = 360, double height = 640}) {
    return PocketFrame(
      width: width,
      height: height,
      ops: const <PocketOp>[],
      events: const <PocketEvent>[],
      resources: const <PocketImageResource>[],
      releasedResources: const <String>[],
      vectorResources: const <PocketVectorResource>[],
      releasedVectors: const <String>[],
      auxiliary: null,
      sequence: null,
    );
  }

  factory PocketFrame.fromJson(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('Pocket frame must be a JSON object');
    }
    final json = Map<String, dynamic>.from(decoded);
    final rawOps = json['ops'];
    final rawEvents = json['events'];
    final rawResources = json['resources'];
    final rawReleasedResources = json['releasedResources'];
    final rawVectorResources = json['vectorResources'];
    final rawReleasedVectors = json['releasedVectors'];
    final rawAuxiliary = json['auxiliary'];
    // Native JSON frames historically called this field `frame`; newer
    // transports use the protocol-neutral `sequence`. Accept both so a
    // frame decoded from the legacy ABI can seed the v2 delta baseline.
    final sequence = _optionalSequence(json['sequence'] ?? json['frame']);
    return PocketFrame(
      width: _number(json['width'], fallback: 360),
      height: _number(json['height'], fallback: 640),
      ops: _opsFromJson(rawOps),
      events: rawEvents is List
          ? rawEvents
                .whereType<Map>()
                .map(
                  (event) =>
                      PocketEvent.fromJson(Map<String, dynamic>.from(event)),
                )
                .toList(growable: false)
          : const <PocketEvent>[],
      resources: rawResources is List
          ? rawResources
                .whereType<Map>()
                .map(
                  (resource) => PocketImageResource.fromJson(
                    Map<String, dynamic>.from(resource),
                  ),
                )
                .toList(growable: false)
          : const <PocketImageResource>[],
      releasedResources: rawReleasedResources is List
          ? rawReleasedResources.whereType<String>().toList(growable: false)
          : const <String>[],
      vectorResources: rawVectorResources is List
          ? rawVectorResources
                .whereType<Map>()
                .map(
                  (resource) => PocketVectorResource.fromJson(
                    Map<String, dynamic>.from(resource),
                  ),
                )
                .toList(growable: false)
          : const <PocketVectorResource>[],
      releasedVectors: rawReleasedVectors is List
          ? rawReleasedVectors.whereType<String>().toList(growable: false)
          : const <String>[],
      auxiliary: rawAuxiliary is Map
          ? PocketSurfaceFrame.fromJson(Map<String, dynamic>.from(rawAuxiliary))
          : null,
      sequence: sequence,
    );
  }

  /// Decodes the compact native frame ABI (PFB1). The format is deliberately
  /// typed: draw geometry and image pixels never pass through JSON maps or
  /// decimal byte arrays. Events and host surface parameters use binary TLV
  /// objects, including their open-ended fields.
  factory PocketFrame.fromBinary(Uint8List source) {
    final reader = _PocketBinaryReader(source);
    if (reader.u32() != 0x31424650) {
      throw const FormatException('Invalid Pocket binary frame magic');
    }
    final version = reader.u16();
    final flags = reader.u16();
    if (flags & ~3 != 0) {
      throw FormatException('Unsupported Pocket binary frame flags: $flags');
    }
    if (version < 1 || version > 7) {
      throw FormatException(
        'Unsupported Pocket binary frame version: $version',
      );
    }
    final sequence = reader.u64();
    final width = reader.f32();
    final height = reader.f32();
    final ops = _binaryOps(reader, reader.count('ops'), flags, version);
    final eventCount = reader.count('events');
    final List<PocketEvent> events;
    if (eventCount == 0) {
      events = const <PocketEvent>[];
    } else {
      final list = <PocketEvent>[];
      for (var index = 0; index < eventCount; index++) {
        final payload = reader.bytes('event', copy: false);
        list.add(PocketBinaryCodec.decodeEvent(payload));
      }
      events = UnmodifiableListView<PocketEvent>(list);
    }
    final resourceCount = reader.count('resources');
    final List<PocketImageResource> resources;
    if (resourceCount == 0) {
      resources = const <PocketImageResource>[];
    } else {
      final list = <PocketImageResource>[];
      for (var index = 0; index < resourceCount; index++) {
        final asset = reader.string('resource asset');
        final revision = reader.u64();
        final resourceWidth = reader.u32();
        final resourceHeight = reader.u32();
        final psm = reader.u32();
        final rawFlags = reader.u8();
        final linear = (rawFlags & 1) != 0;
        final opaque = (rawFlags & 4) != 0;
        final pixels = reader.bytes('resource pixels');
        final palette = reader.u8() == 0
            ? null
            : reader.bytes('resource palette');
        list.add(
          PocketImageResource(
            asset: asset,
            revision: revision,
            width: resourceWidth,
            height: resourceHeight,
            psm: psm,
            linear: linear,
            opaque: opaque,
            pixels: pixels,
            palette: palette,
          ),
        );
      }
      resources = UnmodifiableListView<PocketImageResource>(list);
    }
    final releasedCount = reader.count('released resources');
    final List<String> releasedResources;
    if (releasedCount == 0) {
      releasedResources = const <String>[];
    } else {
      final list = <String>[];
      for (var index = 0; index < releasedCount; index++) {
        list.add(reader.string('released resource'));
      }
      releasedResources = UnmodifiableListView<String>(list);
    }
    PocketSurfaceFrame? auxiliary;
    if (reader.u8() != 0) {
      auxiliary = PocketSurfaceFrame(
        width: reader.f32(),
        height: reader.f32(),
        ops: _binaryOps(reader, reader.count('auxiliary ops'), flags, version),
      );
    }
    final List<PocketVectorResource> vectorResources;
    final List<String> releasedVectors;
    if (version >= 7) {
      final vectorCount = reader.count('vector resources');
      if (vectorCount == 0) {
        vectorResources = const <PocketVectorResource>[];
      } else {
        final list = <PocketVectorResource>[];
        for (var index = 0; index < vectorCount; index++) {
          final asset = reader.string('vector asset');
          final revision = reader.u64();
          final bytes = reader.bytes('vector bytes');
          list.add(
            PocketVectorResource(
              asset: asset,
              revision: revision,
              bytes: bytes,
            ),
          );
        }
        vectorResources = UnmodifiableListView<PocketVectorResource>(list);
      }
      final releasedVectorCount = reader.count('released vectors');
      if (releasedVectorCount == 0) {
        releasedVectors = const <String>[];
      } else {
        final list = <String>[];
        for (var index = 0; index < releasedVectorCount; index++) {
          list.add(reader.string('released vector'));
        }
        releasedVectors = UnmodifiableListView<String>(list);
      }
    } else {
      vectorResources = const <PocketVectorResource>[];
      releasedVectors = const <String>[];
    }
    reader.finish();
    return PocketFrame(
      width: width,
      height: height,
      ops: ops,
      events: events,
      resources: resources,
      releasedResources: releasedResources,
      vectorResources: vectorResources,
      releasedVectors: releasedVectors,
      auxiliary: auxiliary,
      sequence: sequence,
    );
  }

  final double width;
  final double height;
  final List<PocketOp> ops;
  final List<PocketEvent> events;
  final List<PocketImageResource> resources;
  final List<String> releasedResources;
  final List<PocketVectorResource> vectorResources;
  final List<String> releasedVectors;
  final PocketSurfaceFrame? auxiliary;

  /// Native frame sequence used to validate incremental DrawList deltas.
  ///
  /// Source-only/injected runtimes may omit the field, so it remains nullable
  /// for source compatibility with callers that construct [PocketFrame]
  /// directly. Native PFB1 frames always carry a sequence.
  final int? sequence;
}

const PocketOp _dummyOp = PocketMeshLayerRestoreOp(
  x: 0,
  y: 0,
  width: 0,
  height: 0,
);
