part of '../pocket_model.dart';

List<PocketOp> _binaryOps(
  _PocketBinaryReader reader,
  int count,
  int flags,
  int version,
) {
  if (count == 0) return const <PocketOp>[];
  // Every PFB1 op has at least a 33-byte header before kind-specific fields.
  if (count * 33 > reader.remaining) {
    throw const FormatException(
      'Pocket binary frame truncated while reading ops',
    );
  }
  final result = List<PocketOp>.filled(count, _dummyOp, growable: false);
  PocketClip? lastClip;
  for (var index = 0; index < count; index++) {
    final type = reader.u8();
    final x = reader.f32();
    final y = reader.f32();
    final width = reader.f32();
    final height = reader.f32();
    final cx = reader.f32();
    final cy = reader.f32();
    final cw = reader.f32();
    final ch = reader.f32();
    final PocketClip clip;
    if (lastClip != null &&
        lastClip.x == cx &&
        lastClip.y == cy &&
        lastClip.width == cw &&
        lastClip.height == ch) {
      clip = lastClip;
    } else {
      clip = PocketClip(x: cx, y: cy, width: cw, height: ch);
      lastClip = clip;
    }
    switch (type) {
      case 0:
        result[index] = PocketRectOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: reader.u32(),
          clip: clip,
        );
      case 1:
        result[index] = PocketRoundedOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: reader.u32(),
          radius: reader.f32(),
          borderWidth: 0,
          clip: clip,
        );
      case 15:
        if (version < 3) {
          throw const FormatException(
            'Rounded rectangle rings require Pocket frame version 3',
          );
        }
        final color = reader.u32();
        final radius = reader.f32();
        final borderWidth = reader.f32();
        if (!radius.isFinite ||
            radius < 0 ||
            !borderWidth.isFinite ||
            borderWidth <= 0) {
          throw const FormatException(
            'Invalid rounded rectangle ring geometry',
          );
        }
        result[index] = PocketRoundedOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: color,
          radius: radius,
          borderWidth: borderWidth,
          clip: clip,
        );
      case 16:
        if (version < 4) {
          throw const FormatException(
            'Native arcs require Pocket frame version 4',
          );
        }
        final color = reader.u32();
        final radius = reader.f32();
        final strokeWidth = reader.f32();
        final startAngle = reader.f32();
        final sweepAngle = reader.f32();
        if (!radius.isFinite ||
            radius < 0 ||
            !strokeWidth.isFinite ||
            strokeWidth <= 0 ||
            !startAngle.isFinite ||
            !sweepAngle.isFinite ||
            sweepAngle == 0 ||
            sweepAngle.abs() > 360) {
          throw const FormatException('Invalid native arc geometry');
        }
        result[index] = PocketArcOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: color,
          radius: radius,
          strokeWidth: strokeWidth,
          startAngle: startAngle,
          sweepAngle: sweepAngle,
          clip: clip,
        );
      case 17:
        if (version < 5) {
          throw const FormatException(
            'Rounded gradients require Pocket frame version 5',
          );
        }
        final fromColor = reader.u32();
        final toColor = reader.u32();
        final direction = reader.u32();
        final radius = reader.f32();
        final hasVia = reader.u8();
        if (hasVia > 1) {
          throw const FormatException(
            'Invalid rounded gradient middle stop flag',
          );
        }
        final viaColor = hasVia == 1 ? reader.u32() : null;
        final viaPosition = hasVia == 1 ? reader.f32() : null;
        if (width <= 0 ||
            height <= 0 ||
            !radius.isFinite ||
            radius <= 0 ||
            direction > 3 ||
            (viaPosition != null && (viaPosition <= 0 || viaPosition >= 1))) {
          throw const FormatException(
            'Invalid rounded gradient geometry or stops',
          );
        }
        result[index] = PocketRoundedGradientOp(
          x: x,
          y: y,
          width: width,
          height: height,
          radius: radius,
          fromColor: fromColor,
          toColor: toColor,
          direction: direction,
          viaColor: viaColor,
          viaPosition: viaPosition,
          clip: clip,
        );
      case 2:
        result[index] = PocketGradientOp(
          x: x,
          y: y,
          width: width,
          height: height,
          fromColor: reader.u32(),
          toColor: reader.u32(),
          direction: reader.u32(),
          clip: clip,
        );
      case 3:
        final packedPts = Float32List(6);
        for (var i = 0; i < 6; i++) {
          packedPts[i] = reader.f32();
        }
        final packedCols = Int32List(3);
        packedCols[0] = reader.u32();
        packedCols[1] = reader.u32();
        packedCols[2] = reader.u32();
        result[index] = PocketTriangleOp._packed(
          x: x,
          y: y,
          width: width,
          height: height,
          packedPoints: packedPts,
          packedColors: packedCols,
          clip: clip,
        );
      case 4 || 14:
        if (type == 14 && version < 2) {
          throw const FormatException(
            'Repeated texture triangles require Pocket frame version 2',
          );
        }
        final asset = reader.assetString('texture triangle asset');
        final color = reader.u32();
        final geom = Float32List(12);
        for (var i = 0; i < 12; i++) {
          geom[i] = reader.f32();
        }
        result[index] = PocketTextureTriangleOp._packed(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: asset,
          color: color,
          packedGeometry: geom,
          repeatTexture: type == 14,
          clip: clip,
        );
      case 5:
        final text = reader.string('text');
        final size = reader.f32();
        final color = reader.u32();
        final fontSlot = reader.u8() == 0 ? null : reader.u8();
        final align = flags & 1 == 0 ? 0 : reader.u8();
        if (align > 2) throw const FormatException('Invalid text alignment');
        result[index] = PocketTextOp(
          x: x,
          y: y,
          width: width,
          height: height,
          text: text,
          size: size,
          color: color,
          fontSlot: fontSlot,
          align: align,
          clip: clip,
        );
      case 18:
        if (version < 6) {
          throw const FormatException(
            'Extended text runs require Pocket frame version 6',
          );
        }
        final text = reader.string('text');
        final size = reader.f32();
        final color = reader.u32();
        final fontSlot = reader.u8() == 0 ? null : reader.u8();
        final align = flags & 1 == 0 ? 0 : reader.u8();
        if (align > 2) throw const FormatException('Invalid text alignment');
        final extFlags = reader.u8();
        if (extFlags & ~0x03 != 0) {
          throw FormatException('Invalid extended text flags: $extFlags');
        }
        final tracking = (extFlags & 0x01) != 0 ? reader.f32() : 0.0;
        final affine = (extFlags & 0x02) == 0
            ? null
            : List<double>.unmodifiable(<double>[
                reader.f32(),
                reader.f32(),
                reader.f32(),
                reader.f32(),
              ]);
        result[index] = PocketTextOp(
          x: x,
          y: y,
          width: width,
          height: height,
          text: text,
          size: size,
          color: color,
          fontSlot: fontSlot,
          align: align,
          tracking: tracking,
          affine: affine,
          clip: clip,
        );
      case 6:
        final asset = reader.assetString('image asset');
        final uv = reader.u8() == 0
            ? null
            : <double>[reader.f32(), reader.f32(), reader.f32(), reader.f32()];
        final tint = reader.u8() == 0 ? null : reader.u32();
        result[index] = PocketImageOp(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: asset,
          uv: uv,
          tint: tint,
          clip: clip,
        );
      case 7:
        final id = reader.string('surface id');
        if (flags & 2 == 0) {
          throw const FormatException(
            'Pocket host surfaces require typed descriptors; rebuild the native SDK',
          );
        }
        final kind = reader.string('surface kind');
        final parameters = PocketBinaryCodec.decodeMessage(
          reader.bytes('surface parameters', copy: false),
        );
        final surfaceHandle = flags & 1 == 0 ? 0 : (reader.u32().toSigned(32));
        final focused = flags & 1 != 0 && reader.u8() != 0;
        result[index] = PocketHostSurfaceOp(
          x: x,
          y: y,
          width: width,
          height: height,
          clip: clip,
          id: id,
          surfaceHandle: surfaceHandle,
          focused: focused,
          kind: kind,
          parameters: parameters,
        );
      case 8:
        final id = reader.string('video id');
        final asset = reader.assetString('video asset');
        final fit = switch (reader.u8()) {
          1 => 'contain',
          2 => 'fill',
          _ => 'cover',
        };
        final autoplay = reader.u8() != 0;
        result[index] = PocketVideoOp(
          x: x,
          y: y,
          width: width,
          height: height,
          id: id,
          asset: asset,
          autoplay: autoplay,
          fit: fit,
          clip: clip,
        );
      case 9:
        if (version < 2) {
          throw const FormatException('Mesh effects require PFB1 version 2');
        }
        final blend = reader.u32();
        final tints = <double>[
          reader.f32(),
          reader.f32(),
          reader.f32(),
          reader.f32(),
          reader.f32(),
          reader.f32(),
        ];
        if (blend > 3 || tints.any((value) => value < 0 || value > 1)) {
          throw const FormatException('Invalid mesh layer parameters');
        }
        result[index] = PocketMeshLayerBeginOp(
          x: x,
          y: y,
          width: width,
          height: height,
          blend: blend,
          multiplyRgb: tints.sublist(0, 3),
          screenRgb: tints.sublist(3, 6),
          clip: clip,
        );
      case 10:
        if (version < 2) {
          throw const FormatException('Mesh effects require PFB1 version 2');
        }
        final inverted = reader.u8();
        if (inverted > 1) {
          throw const FormatException('Invalid mesh mask inversion flag');
        }
        result[index] = PocketMeshMaskBeginOp(
          x: x,
          y: y,
          width: width,
          height: height,
          inverted: inverted != 0,
          clip: clip,
        );
      case 11:
        if (version < 2) {
          throw const FormatException('Mesh effects require PFB1 version 2');
        }
        result[index] = PocketMeshLayerRestoreOp(
          x: x,
          y: y,
          width: width,
          height: height,
          clip: clip,
        );
      case 19:
        if (version < 7) {
          throw const FormatException('Vector ops require PFB1 version 7');
        }
        final asset = reader.assetString('vector asset');
        final fitCode = reader.u8();
        final fit = switch (fitCode) {
          0 => 'contain',
          1 => 'cover',
          2 => 'fill',
          _ => throw FormatException('Unknown Pocket vector fit code: $fitCode'),
        };
        final tint = reader.u8() == 0 ? null : reader.u32();
        result[index] = PocketVectorOp(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: asset,
          fit: fit,
          tint: tint,
          clip: clip,
        );
      default:
        throw FormatException('Unknown Pocket binary operation type: $type');
    }
  }
  return UnmodifiableListView<PocketOp>(result);
}

final class _PocketBinaryReader {
  _PocketBinaryReader(this.data) : view = ByteData.sublistView(data);

  final Uint8List data;
  // One bounded view per frame, rather than one view per scalar read.
  final ByteData view;
  var offset = 0;

  int _lastAssetStart = -1;
  int _lastAssetLength = -1;
  String _lastAssetString = '';

  int get remaining => data.length - offset;

  void _require(int length, String field) {
    if (length < 0 || length > remaining) {
      throw FormatException(
        'Pocket binary frame truncated while reading $field',
      );
    }
  }

  int u8() {
    _require(1, 'u8');
    return data[offset++];
  }

  int u16() {
    _require(2, 'u16');
    final value = view.getUint16(offset, Endian.little);
    offset += 2;
    return value;
  }

  int u32() {
    _require(4, 'u32');
    final value = view.getUint32(offset, Endian.little);
    offset += 4;
    return value;
  }

  int u64() {
    _require(8, 'u64');
    final value = view.getUint64(offset, Endian.little);
    offset += 8;
    return value;
  }

  double f32() {
    _require(4, 'f32');
    final value = view.getFloat32(offset, Endian.little);
    offset += 4;
    if (!value.isFinite)
      throw const FormatException('Pocket binary float is not finite');
    return value;
  }

  int count(String field) {
    final value = u32();
    if (value > 1 << 20)
      throw FormatException('Pocket binary $field count is too large');
    return value;
  }

  Uint8List bytes(String field, {bool copy = true}) {
    final length = u32();
    _require(length, field);
    final slice = Uint8List.sublistView(data, offset, offset + length);
    offset += length;
    return copy ? Uint8List.fromList(slice) : slice;
  }

  String string(String field) {
    final length = u32();
    _require(length, field);
    if (length == 0) return '';
    final start = offset;
    final end = start + length;
    offset = end;
    return _decodeStringSlice(start, end);
  }

  /// Fast-path decoder for repeated asset keys (e.g. hundreds of mesh triangles
  /// or glyph quads referencing the exact same texture name).
  String assetString(String field) {
    final length = u32();
    _require(length, field);
    if (length == 0) return '';
    final start = offset;
    final end = start + length;
    offset = end;
    if (length == _lastAssetLength && _lastAssetStart >= 0) {
      var same = true;
      final prev = _lastAssetStart;
      for (var i = 0; i < length; i++) {
        if (data[start + i] != data[prev + i]) {
          same = false;
          break;
        }
      }
      if (same) return _lastAssetString;
    }
    final decoded = _decodeStringSlice(start, end);
    _lastAssetStart = start;
    _lastAssetLength = length;
    _lastAssetString = decoded;
    return decoded;
  }

  String _decodeStringSlice(int start, int end) {
    for (var i = start; i < end; i++) {
      if (data[i] >= 0x80) {
        return utf8.decode(Uint8List.sublistView(data, start, end));
      }
    }
    return String.fromCharCodes(data, start, end);
  }

  void finish() {
    if (offset != data.length) {
      throw const FormatException('Pocket binary frame has trailing bytes');
    }
  }
}

List<PocketOp> _opsFromJson(Object? rawOps) {
  if (rawOps is! List) return const <PocketOp>[];
  return rawOps
      .whereType<Map>()
      .map((op) => PocketOp.fromJson(Map<String, dynamic>.from(op)))
      .toList(growable: false);
}

Uint8List? _byteList(Object? value, {required String field}) {
  if (value == null && field == 'palette') return null;
  if (value is! List) {
    throw FormatException('Pocket image resource $field must be a list');
  }
  final bytes = <int>[];
  for (final entry in value) {
    if (entry is! num || !entry.isFinite) {
      throw FormatException(
        'Pocket image resource $field entries must be finite numbers',
      );
    }
    bytes.add(entry.toInt() & 0xff);
  }
  return Uint8List.fromList(bytes);
}

double _number(Object? value, {double fallback = 0}) {
  if (value is num && value.isFinite) return value.toDouble();
  return fallback;
}

double _requiredFiniteNumber(Object? value, String field) {
  if (value is! num || !value.isFinite) {
    throw FormatException('Pocket rounded gradient $field must be finite');
  }
  return value.toDouble();
}

int _color(Object? value) {
  if (value is int) return value & 0xffffffff;
  if (value is num) return value.toInt() & 0xffffffff;
  if (value is String) {
    final text = value.replaceFirst('#', '');
    final parsed = int.tryParse(text, radix: 16);
    if (parsed != null) {
      return text.length <= 6 ? (0xff000000 | parsed) : parsed;
    }
  }
  return 0xff000000;
}

int? _optionalSequence(Object? value) {
  if (value == null) return null;
  if (value is! num ||
      !value.isFinite ||
      value < 0 ||
      value.toDouble() != value.toInt().toDouble()) {
    throw const FormatException('Pocket frame sequence must be a uint64');
  }
  return value.toInt();
}

int _integer(Object? value) {
  if (value is num && value.isFinite) return value.toInt();
  return 0;
}

List<PocketPoint> _points(Object? value) {
  if (value is! List) {
    throw const FormatException('Pocket triangle points must be a list');
  }
  final points = value.map(PocketPoint.fromJson).toList(growable: false);
  if (points.length != 3) {
    throw const FormatException('Pocket triangle must have three points');
  }
  return points;
}

List<int> _colors(Object? value) {
  if (value is! List || value.length != 3) {
    throw const FormatException('Pocket triangle must have three colors');
  }
  return value.map(_color).toList(growable: false);
}

List<double> _numbers(Object? value) {
  if (value is! List || value.length != 6) {
    throw const FormatException('Pocket texture triangle must have six UVs');
  }
  final numbers = value.map((item) => _number(item, fallback: double.nan));
  final result = numbers.toList(growable: false);
  if (result.any((number) => !number.isFinite)) {
    throw const FormatException('Pocket texture triangle UVs must be finite');
  }
  return result;
}

List<double>? _optionalNumbers(
  Object? value, {
  required int expected,
  String fieldLabel = 'Pocket image UVs',
}) {
  if (value == null) return null;
  if (value is! List || value.length != expected) {
    throw FormatException('$fieldLabel must have $expected values');
  }
  final numbers = value.map((item) => _number(item, fallback: double.nan));
  final result = List<double>.unmodifiable(numbers);
  if (result.any((number) => !number.isFinite)) {
    throw FormatException('$fieldLabel must be finite');
  }
  return result;
}

int? _fontSlot(Object? value) {
  if (value is num && value.isFinite) {
    final slot = value.toInt();
    if (slot >= 0 && slot <= 255) return slot;
  }
  return null;
}

double _fontSlotSize(int? slot) {
  if (slot == null) return 16;
  return switch (slot) {
    >= 0 && <= 6 => const <double>[12, 14, 16, 18, 20, 24, 36][slot],
    >= 7 && <= 13 => const <double>[12, 14, 16, 18, 20, 24, 36][slot - 7],
    14 || 15 => 54,
    >= 16 && <= 18 => const <double>[12, 14, 16][slot - 16],
    19 || 20 => 10,
    _ => 16,
  };
}

/// Generic native compositor projection. It carries no page or widget schema.
/// The retained engine supplies geometry/order/clip; JS supplies parameters.
