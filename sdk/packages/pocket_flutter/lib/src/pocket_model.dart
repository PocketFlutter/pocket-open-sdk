import 'dart:collection' show UnmodifiableListView;
import 'dart:convert';
import 'dart:typed_data';

import 'pocket_binary_codec.dart';

part 'pocket_model/ops.dart';
part 'pocket_model/frame_and_resources.dart';
part 'pocket_model/binary_reader.dart';


class PocketClip {
  const PocketClip({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  factory PocketClip.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Pocket clip must be an object');
    }
    final json = Map<String, dynamic>.from(value);
    return PocketClip(
      x: _number(json['x']),
      y: _number(json['y']),
      width: _number(json['w'] ?? json['width']),
      height: _number(json['h'] ?? json['height']),
    );
  }

  final double x;
  final double y;
  final double width;
  final double height;
}

/// One drawing command emitted by the PocketJS guest.
sealed class PocketOp {
  const PocketOp({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.clip,
  });

  final double x;
  final double y;
  final double width;
  final double height;
  final PocketClip? clip;

  factory PocketOp.fromJson(Map<String, dynamic> json) {
    final type = json['type'];
    final x = _number(json['x']);
    final y = _number(json['y']);
    final width = _number(json['w'] ?? json['width']);
    final height = _number(json['h'] ?? json['height']);
    final clip = json['clip'] == null
        ? null
        : PocketClip.fromJson(json['clip']);
    switch (type) {
      case 'rect':
        return PocketRectOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: _color(json['color']),
          clip: clip,
        );
      case 'rounded':
        return PocketRoundedOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: _color(json['color']),
          radius: _number(json['radius']),
          borderWidth: _number(json['borderWidth'] ?? json['border_width']),
          clip: clip,
        );
      case 'arc':
        final radius = _number(json['radius']);
        final strokeWidth = _number(
          json['strokeWidth'] ?? json['borderWidth'] ?? json['border_width'],
        );
        final startAngle = _number(json['startAngle'] ?? json['start_angle']);
        final sweepAngle = _number(json['sweepAngle'] ?? json['sweep_angle']);
        if (radius < 0 ||
            strokeWidth <= 0 ||
            sweepAngle == 0 ||
            sweepAngle.abs() > 360) {
          throw const FormatException('Invalid arc geometry');
        }
        return PocketArcOp(
          x: x,
          y: y,
          width: width,
          height: height,
          color: _color(json['color']),
          radius: radius,
          strokeWidth: strokeWidth,
          startAngle: startAngle,
          sweepAngle: sweepAngle,
          clip: clip,
        );
      case 'gradient':
        return PocketGradientOp(
          x: x,
          y: y,
          width: width,
          height: height,
          fromColor: _color(
            json['fromColor'] ??
                json['from_color'] ??
                json['from'] ??
                json['color'],
          ),
          toColor: _color(
            json['toColor'] ?? json['to_color'] ?? json['to'] ?? json['color'],
          ),
          direction: _integer(json['direction'] ?? json['dir']),
          clip: clip,
        );
      case 'roundedGradient':
        final rawX = _requiredFiniteNumber(json['x'], 'x');
        final rawY = _requiredFiniteNumber(json['y'], 'y');
        final rawWidth = _requiredFiniteNumber(
          json['w'] ?? json['width'],
          'width',
        );
        final rawHeight = _requiredFiniteNumber(
          json['h'] ?? json['height'],
          'height',
        );
        final radius = _requiredFiniteNumber(json['radius'], 'radius');
        final rawDirection = json['direction'] ?? json['dir'];
        final rawViaColor = json['viaColor'] ?? json['via_color'];
        final rawViaPosition = json['viaPosition'] ?? json['via_position'];
        if (rawWidth <= 0 || rawHeight <= 0 || radius <= 0) {
          throw const FormatException('Invalid rounded gradient geometry');
        }
        if (rawDirection is! num ||
            !rawDirection.isFinite ||
            rawDirection.toInt().toDouble() != rawDirection.toDouble() ||
            rawDirection < 0 ||
            rawDirection > 3) {
          throw const FormatException('Invalid rounded gradient direction');
        }
        if ((rawViaColor == null) != (rawViaPosition == null)) {
          throw const FormatException(
            'Rounded gradient middle stop is incomplete',
          );
        }
        int? viaColor;
        double? viaPosition;
        if (rawViaColor != null) {
          if (rawViaColor is! num ||
              !rawViaColor.isFinite ||
              rawViaColor.toDouble() != rawViaColor.toInt().toDouble() ||
              rawViaPosition is! num ||
              !rawViaPosition.isFinite ||
              rawViaPosition <= 0 ||
              rawViaPosition >= 1) {
            throw const FormatException('Invalid rounded gradient middle stop');
          }
          viaColor = _color(rawViaColor);
          viaPosition = rawViaPosition.toDouble();
        }
        return PocketRoundedGradientOp(
          x: rawX,
          y: rawY,
          width: rawWidth,
          height: rawHeight,
          radius: radius,
          fromColor: _color(
            json['fromColor'] ?? json['from_color'] ?? json['from'],
          ),
          toColor: _color(json['toColor'] ?? json['to_color'] ?? json['to']),
          direction: rawDirection.toInt(),
          viaColor: viaColor,
          viaPosition: viaPosition,
          clip: clip,
        );
      case 'triangle':
        return PocketTriangleOp(
          x: x,
          y: y,
          width: width,
          height: height,
          points: _points(json['points']),
          colors: _colors(json['colors']),
          clip: clip,
        );
      case 'textureTriangle':
        final repeatTexture = json['repeatTexture'];
        if (repeatTexture != null && repeatTexture is! bool) {
          throw const FormatException('Invalid texture triangle repeat flag');
        }
        return PocketTextureTriangleOp(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: '${json['asset'] ?? ''}',
          color: _color(json['color']),
          points: _points(json['points']),
          uvs: _numbers(json['uvs']),
          repeatTexture: repeatTexture as bool? ?? false,
          clip: clip,
        );
      case 'meshLayerBegin':
        final blend = _integer(json['color']);
        final tints = _numbers(json['uvs']);
        if (blend < 0 ||
            blend > 3 ||
            tints.any((value) => value < 0 || value > 1)) {
          throw const FormatException('Invalid mesh layer parameters');
        }
        return PocketMeshLayerBeginOp(
          x: x,
          y: y,
          width: width,
          height: height,
          blend: blend,
          multiplyRgb: tints.sublist(0, 3),
          screenRgb: tints.sublist(3, 6),
          clip: clip,
        );
      case 'meshMaskBegin':
        final inverted = _integer(json['color']);
        if (inverted < 0 || inverted > 1) {
          throw const FormatException('Invalid mesh mask inversion flag');
        }
        return PocketMeshMaskBeginOp(
          x: x,
          y: y,
          width: width,
          height: height,
          inverted: inverted != 0,
          clip: clip,
        );
      case 'meshLayerRestore':
        return PocketMeshLayerRestoreOp(
          x: x,
          y: y,
          width: width,
          height: height,
          clip: clip,
        );
      case 'text':
        final fontSlot = _fontSlot(json['fontSlot']);
        final rawAlign = json['align'];
        if (rawAlign != null &&
            (rawAlign is! int || rawAlign < 0 || rawAlign > 2)) {
          throw const FormatException('Invalid text alignment');
        }
        final rawTracking = json['tracking'];
        if (rawTracking != null &&
            (rawTracking is! num || !rawTracking.isFinite)) {
          throw const FormatException('Invalid text tracking');
        }
        final rawAffine =
            json['affine'] ?? json['textAffine'] ?? json['text_affine'];
        return PocketTextOp(
          x: x,
          y: y,
          width: width,
          height: height,
          text: '${json['text'] ?? ''}',
          size: _number(json['size'], fallback: _fontSlotSize(fontSlot)),
          color: _color(json['color']),
          fontSlot: fontSlot,
          align: (rawAlign as num?)?.toInt() ?? 0,
          tracking: (rawTracking as num?)?.toDouble() ?? 0.0,
          affine: _optionalNumbers(
            rawAffine,
            expected: 4,
            fieldLabel: 'Pocket text affine',
          ),
          clip: clip,
        );
      case 'image':
        return PocketImageOp(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: '${json['asset'] ?? ''}',
          uv: _optionalNumbers(json['uv'], expected: 4),
          // The native TEX_QUAD adapter's public schema uses `color` for the
          // per-image ARGB modulation word. Keep one canonical field here so
          // the bridge does not accumulate speculative aliases.
          tint: json['color'] == null ? null : _color(json['color']),
          clip: clip,
        );
      case 'vector':
        final rawTint = json['tint'] ?? json['color'];
        return PocketVectorOp(
          x: x,
          y: y,
          width: width,
          height: height,
          asset: '${json['asset'] ?? ''}',
          fit: '${json['fit'] ?? 'contain'}',
          tint: rawTint == null ? null : _color(rawTint),
          clip: clip,
        );
      case 'hostSurface':
        final descriptor = jsonDecode('${json['asset'] ?? '{}'}');
        if (descriptor is! Map || descriptor['parameters'] is! Map) {
          throw const FormatException('Invalid host surface descriptor');
        }
        return PocketHostSurfaceOp(
          x: x,
          y: y,
          width: width,
          height: height,
          clip: clip,
          id: '${json['id'] ?? ''}',
          surfaceHandle: (json['surfaceHandle'] as num?)?.toInt() ?? 0,
          focused: json['focused'] == true,
          kind: '${descriptor['kind']}',
          parameters: Map<String, dynamic>.from(
            descriptor['parameters'] as Map,
          ),
        );
      case 'video':
        return PocketVideoOp(
          x: x,
          y: y,
          width: width,
          height: height,
          id: '${json['id'] ?? 'video'}',
          asset: '${json['asset'] ?? ''}',
          autoplay: json['autoplay'] != false,
          fit: '${json['fit'] ?? 'cover'}',
          clip: clip,
        );
      default:
        throw FormatException('Unknown PocketJS operation: $type');
    }
  }
}
