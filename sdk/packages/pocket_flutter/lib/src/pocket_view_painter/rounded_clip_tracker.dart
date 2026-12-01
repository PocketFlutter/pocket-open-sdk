part of '../pocket_view.dart';

final class _PocketRoundedClipTracker {
  _PocketRoundedClipTracker({
    required this.viewportRect,
    List<PocketRoundedClipScope> initialScopes =
        const <PocketRoundedClipScope>[],
  }) : _stack = List<PocketRoundedClipScope>.of(initialScopes);

  final Rect viewportRect;
  final List<PocketRoundedClipScope> _stack;
  PocketRoundedClipScope? _deferredScope;
  int _deferredPairIndex = -1;

  List<PocketRoundedClipScope> snapshot() => _stack.isEmpty
      ? const <PocketRoundedClipScope>[]
      : List<PocketRoundedClipScope>.unmodifiable(_stack);

  List<RRect> beforeOp(
    List<PocketOp> ops,
    int index, {
    Rect? targetBoundsOverride,
  }) {
    final op = ops[index];
    if (op is PocketMeshLayerRestoreOp) {
      return const <RRect>[];
    }
    final opClipRect = _pocketEffectiveOpClipRect(op, viewportRect);
    while (_stack.isNotEmpty &&
        !_pocketRectContainedIn(opClipRect, _stack.last.scissorBounds)) {
      _stack.removeLast();
    }
    if (_stack.isEmpty) return const <RRect>[];

    final rawTarget =
        targetBoundsOverride ?? Rect.fromLTWH(op.x, op.y, op.width, op.height);
    final visibleTarget = rawTarget.intersect(opClipRect);
    if (visibleTarget.isEmpty) return const <RRect>[];

    List<RRect>? needed;
    for (var i = 0; i < _stack.length; i++) {
      final candidate = _stack[i].rrect;
      if (_pocketRRectStrictlyContainsRect(candidate, visibleTarget)) {
        continue;
      }
      (needed ??= <RRect>[]).add(candidate);
    }
    if (needed == null || needed.length <= 1) {
      return needed ?? const <RRect>[];
    }
    final pruned = <RRect>[];
    for (var i = 0; i < needed.length; i++) {
      final current = needed[i];
      var shadowed = false;
      for (var j = i + 1; j < needed.length; j++) {
        if (_pocketCircularRRectContains(current, needed[j])) {
          shadowed = true;
          break;
        }
      }
      if (!shadowed) pruned.add(current);
    }
    return pruned;
  }

  void afterOp(List<PocketOp> ops, int index) {
    if (_deferredPairIndex == index) {
      final pending = _deferredScope;
      _deferredScope = null;
      _deferredPairIndex = -1;
      if (pending != null) {
        _stack.add(pending);
      }
      return;
    }
    final op = ops[index];
    if (op is! PocketRoundedOp && op is! PocketRoundedGradientOp) {
      return;
    }
    final outerRect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
    if (outerRect.width <= 0 || outerRect.height <= 0) return;
    final opClipRect = _pocketEffectiveOpClipRect(op, viewportRect);
    final scissorBounds = outerRect.intersect(opClipRect);
    if (scissorBounds.isEmpty ||
        _pocketRectContainedIn(opClipRect, scissorBounds)) {
      return;
    }

    if (op is PocketRoundedOp) {
      final outerRadius = op.radius
          .clamp(0.0, outerRect.shortestSide * 0.5)
          .toDouble();
      if (outerRadius <= 0) return;

      if (op.borderWidth > 0) {
        final bw = op.borderWidth
            .clamp(0.0, outerRect.shortestSide * 0.5)
            .toDouble();
        final innerRect = outerRect.deflate(bw);
        final innerRadius = (outerRadius - bw)
            .clamp(0.0, innerRect.shortestSide * 0.5)
            .toDouble();
        if (innerRect.width > 0 && innerRect.height > 0 && innerRadius > 0) {
          _stack.add(
            PocketRoundedClipScope(
              scissorBounds: scissorBounds,
              rrect: RRect.fromRectAndRadius(
                innerRect,
                Radius.circular(innerRadius),
              ),
            ),
          );
        }
        return;
      }

      if (_isPocketBorderFillPairStart(ops, index)) {
        final next = ops[index + 1];
        final nextRect = Rect.fromLTWH(next.x, next.y, next.width, next.height);
        final pairedRadius = switch (next) {
          PocketRoundedOp(:final radius) => radius,
          PocketRoundedGradientOp(:final radius) => radius,
          _ => 0.0,
        };
        final clampedInnerRadius = pairedRadius
            .clamp(0.0, nextRect.shortestSide * 0.5)
            .toDouble();
        _deferredPairIndex = index + 1;
        _deferredScope = PocketRoundedClipScope(
          scissorBounds: scissorBounds,
          rrect: RRect.fromRectAndRadius(
            nextRect,
            Radius.circular(clampedInnerRadius),
          ),
        );
        return;
      }

      _stack.add(
        PocketRoundedClipScope(
          scissorBounds: scissorBounds,
          rrect: RRect.fromRectAndRadius(
            outerRect,
            Radius.circular(outerRadius),
          ),
        ),
      );
      return;
    }

    if (op is PocketRoundedGradientOp) {
      final radius = op.radius
          .clamp(0.0, outerRect.shortestSide * 0.5)
          .toDouble();
      if (radius <= 0) return;
      _stack.add(
        PocketRoundedClipScope(
          scissorBounds: scissorBounds,
          rrect: RRect.fromRectAndRadius(outerRect, Radius.circular(radius)),
        ),
      );
    }
  }
}

BlendMode _pocketMeshBlendMode(int blend) => switch (blend) {
  1 => BlendMode.plus,
  2 => BlendMode.multiply,
  3 => BlendMode.screen,
  _ => BlendMode.srcOver,
};

ColorFilter _meshTintFilter(PocketMeshLayerBeginOp layer) {
  final multiply = layer.multiplyRgb;
  final screen = layer.screenRgb;
  double scale(int channel) => (1 - screen[channel]) * multiply[channel];
  double offset(int channel) => screen[channel] * multiply[channel];
  return ColorFilter.matrix(<double>[
    scale(0),
    0,
    0,
    0,
    offset(0) * 255,
    0,
    scale(1),
    0,
    0,
    offset(1) * 255,
    0,
    0,
    scale(2),
    0,
    offset(2) * 255,
    0,
    0,
    0,
    1,
    0,
  ]);
}

bool _samePocketClip(PocketClip? first, PocketClip? second) {
  if (identical(first, second)) return true;
  if (first == null || second == null) return false;
  return first.x == second.x &&
      first.y == second.y &&
      first.width == second.width &&
      first.height == second.height;
}

bool _pocketArgbPaints(int color) => (color >>> 24) != 0;

bool _pocketRoundedPaintsAt(PocketRoundedOp op, Offset point) {
  if (!_pocketArgbPaints(op.color)) return false;
  final rect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
  final radius = op.radius.clamp(0.0, rect.shortestSide / 2).toDouble();
  if (!RRect.fromRectAndRadius(rect, Radius.circular(radius)).contains(point)) {
    return false;
  }
  final borderWidth = op.borderWidth
      .clamp(0.0, rect.shortestSide / 2)
      .toDouble();
  if (borderWidth == 0.0) return true;
  final innerRect = rect.deflate(borderWidth);
  if (innerRect.width <= 0 || innerRect.height <= 0) return true;
  final innerRadius = (radius - borderWidth)
      .clamp(0.0, innerRect.shortestSide / 2)
      .toDouble();
  return !RRect.fromRectAndRadius(
    innerRect,
    Radius.circular(innerRadius),
  ).contains(point);
}

bool _pocketArcPaintsAt(PocketArcOp op, Offset point) {
  if (!_pocketArgbPaints(op.color)) return false;
  final center = Offset(op.x + op.width * 0.5, op.y + op.height * 0.5);
  final dx = point.dx - center.dx;
  final dy = point.dy - center.dy;
  final half = op.strokeWidth * 0.5;
  final distance = math.sqrt(dx * dx + dy * dy);
  final onStroke = (distance - op.radius).abs() <= half;
  if (op.sweepAngle.abs() >= 360.0) return onStroke;
  final angle = (math.atan2(dx, -dy) * 180.0 / math.pi + 360.0) % 360.0;
  final start = (op.startAngle % 360.0 + 360.0) % 360.0;
  final delta = op.sweepAngle > 0
      ? (angle - start + 360.0) % 360.0
      : (start - angle + 360.0) % 360.0;
  if (onStroke && delta <= op.sweepAngle.abs()) return true;
  Offset endpoint(double degrees) {
    final radians = degrees * math.pi / 180.0;
    return Offset(
      center.dx + math.sin(radians) * op.radius,
      center.dy - math.cos(radians) * op.radius,
    );
  }

  final first = endpoint(op.startAngle);
  final last = endpoint(op.startAngle + op.sweepAngle);
  return (point - first).distance <= half || (point - last).distance <= half;
}

bool _pocketRoundedGradientPaintsAt(PocketRoundedGradientOp op, Offset point) {
  if (!_pocketArgbPaints(op.fromColor) &&
      !_pocketArgbPaints(op.toColor) &&
      (op.viaColor == null || !_pocketArgbPaints(op.viaColor!))) {
    return false;
  }
  final rect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
  final radius = op.radius.clamp(0.0, rect.shortestSide / 2).toDouble();
  return RRect.fromRectAndRadius(rect, Radius.circular(radius)).contains(point);
}

/// Conservative visual hit approximation for a DrawOp. The native Guest
/// remains the authority for JS activation; this is only the Flutter sibling
/// hit-test needed to choose between a host surface and later root paint.
bool _pocketOpPaintsAt(PocketOp op, Offset point) {
  if (op is PocketHostSurfaceOp || op.width <= 0 || op.height <= 0) {
    return false;
  }
  final clip = op.clip;
  if (clip != null &&
      !Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height).contains(point)) {
    return false;
  }
  if (op is PocketTextOp && op.affine != null) {
    if (!_pocketArgbPaints(op.color)) return false;
    final m = op.affine!;
    final det = m[0] * m[3] - m[1] * m[2];
    if (!det.isFinite || det.abs() <= 1e-9) return false;
    final dx = point.dx - op.x;
    final dy = point.dy - op.y;
    final lx = (m[3] * dx - m[2] * dy) / det;
    final ly = (m[0] * dy - m[1] * dx) / det;
    return lx >= 0 && lx <= op.width && ly >= 0 && ly <= op.height;
  }
  if (!Rect.fromLTWH(op.x, op.y, op.width, op.height).contains(point)) {
    return false;
  }
  return switch (op) {
    PocketRectOp(:final color) => _pocketArgbPaints(color),
    PocketRoundedOp() => _pocketRoundedPaintsAt(op, point),
    PocketRoundedGradientOp() => _pocketRoundedGradientPaintsAt(op, point),
    PocketArcOp() => _pocketArcPaintsAt(op, point),
    PocketGradientOp(:final fromColor, :final toColor) =>
      _pocketArgbPaints(fromColor) || _pocketArgbPaints(toColor),
    PocketTriangleOp(:final packedColors) =>
      packedColors != null
          ? (_pocketArgbPaints(packedColors[0]) ||
                _pocketArgbPaints(packedColors[1]) ||
                _pocketArgbPaints(packedColors[2]))
          : op.colors.any(_pocketArgbPaints),
    PocketTextureTriangleOp(:final color) => _pocketArgbPaints(color),
    PocketTextOp(:final color) => _pocketArgbPaints(color),
    // A loaded image/video may contain transparent pixels, but its DrawOp is
    // still the only host-visible sibling at this point. Keep the hit region
    // conservative; JS performs the precise semantic hit test afterwards.
    PocketImageOp(:final tint) => tint == null || _pocketArgbPaints(tint),
    PocketVectorOp(:final tint) => tint == null || _pocketArgbPaints(tint),
    PocketVideoOp() => true,
    PocketMeshLayerBeginOp() ||
    PocketMeshMaskBeginOp() ||
    PocketMeshLayerRestoreOp() => false,
    PocketHostSurfaceOp() => false,
  };
}

/// Align rectangle fills and image quads to the device-pixel grid after the
/// painter's logical surface transform. Both near and far edges are rounded
/// independently, so two quads sharing an edge receive the same boundary.
/// This intentionally does not ceil the far edge: extending a translucent
/// tile would overlap its neighbour and make the seam darker.
Rect _pocketPixelAlignedRect(
  Rect rect, {
  required double sx,
  required double sy,
  required double devicePixelRatio,
}) {
  final pixelScaleX = sx * devicePixelRatio;
  final pixelScaleY = sy * devicePixelRatio;
  if (![
        pixelScaleX,
        pixelScaleY,
      ].every((value) => value.isFinite && value > 0) ||
      ![
        rect.left,
        rect.top,
        rect.right,
        rect.bottom,
      ].every((value) => value.isFinite)) {
    return rect;
  }

  double snap(double value, double scale) =>
      (value * scale).roundToDouble() / scale;

  // Do not collapse a sub-device-pixel image to an empty rect. Such a quad
  // is not a DeepZoom tile and retaining the original coverage is the least
  // surprising behaviour for icons/sprites.
  final snapped = Rect.fromLTRB(
    snap(rect.left, pixelScaleX),
    snap(rect.top, pixelScaleY),
    snap(rect.right, pixelScaleX),
    snap(rect.bottom, pixelScaleY),
  );
  if (snapped.width <= 0 || snapped.height <= 0) return rect;
  return snapped;
}

bool _pocketCanvasEquals(
  PocketCanvasPainter oldPainter,
  PocketCanvasPainter newPainter,
) {
  if (oldPainter.width != newPainter.width ||
      oldPainter.height != newPainter.height ||
      oldPainter.devicePixelRatio != newPainter.devicePixelRatio ||
      oldPainter.vectorRenderMode != newPainter.vectorRenderMode ||
      !_pocketSizeEquals(oldPainter.renderedSize, newPainter.renderedSize) ||
      !_pocketStringListEquals(
        oldPainter.fontFamilyFallback,
        newPainter.fontFamilyFallback,
      ) ||
      !listEquals(
        oldPainter.initialRoundedClips,
        newPainter.initialRoundedClips,
      ) ||
      oldPainter.ops.length != newPainter.ops.length) {
    return false;
  }
  if (oldPainter._meshLevelIdentities.length !=
      newPainter._meshLevelIdentities.length)
    return false;
  for (final entry in oldPainter._meshLevelIdentities.entries) {
    if (!listEquals(entry.value, newPainter._meshLevelIdentities[entry.key]))
      return false;
  }
  if (!mapEquals(
    oldPainter._imageLinearIdentities,
    newPainter._imageLinearIdentities,
  )) {
    return false;
  }
  if (identical(oldPainter.ops, newPainter.ops) &&
      _pocketImageIdentityMapsEqual(
        oldPainter._imageIdentities,
        newPainter._imageIdentities,
      ) &&
      _pocketVectorIdentityMapsEqual(
        oldPainter._vectorIdentities,
        newPainter._vectorIdentities,
      )) {
    return true;
  }
  for (var index = 0; index < oldPainter.ops.length; index++) {
    if (!_pocketOpEquals(
      oldPainter.ops[index],
      newPainter.ops[index],
      oldPainter._imageIdentities,
      newPainter._imageIdentities,
      oldPainter._vectorIdentities,
      newPainter._vectorIdentities,
    )) {
      return false;
    }
  }
  return true;
}

bool _pocketSizeEquals(Size? first, Size? second) {
  if (first == null || second == null) return first == second;
  return first.width == second.width && first.height == second.height;
}

bool _pocketStringListEquals(List<String> first, List<String> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

bool _pocketClipEquals(PocketClip? first, PocketClip? second) {
  if (identical(first, second)) return true;
  if (first == null || second == null) return false;
  return first.x == second.x &&
      first.y == second.y &&
      first.width == second.width &&
      first.height == second.height;
}

bool _pocketPointListEquals(List<PocketPoint> first, List<PocketPoint> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index].x != second[index].x ||
        first[index].y != second[index].y) {
      return false;
    }
  }
  return true;
}

bool _pocketIntListEquals(List<int> first, List<int> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

bool _pocketDoubleListEquals(List<double> first, List<double> second) {
  if (first.length != second.length) return false;
  for (var index = 0; index < first.length; index++) {
    if (first[index] != second[index]) return false;
  }
  return true;
}

bool _pocketImageIdentityMapsEqual(
  Map<String, ui.Image?> first,
  Map<String, ui.Image?> second,
) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (final entry in first.entries) {
    if (!second.containsKey(entry.key) ||
        !identical(entry.value, second[entry.key])) {
      return false;
    }
  }
  return true;
}

bool _pocketVectorIdentityMapsEqual(
  Map<String, PocketCompiledVector?> first,
  Map<String, PocketCompiledVector?> second,
) {
  if (identical(first, second)) return true;
  if (first.length != second.length) return false;
  for (final entry in first.entries) {
    if (!second.containsKey(entry.key) ||
        !identical(entry.value, second[entry.key])) {
      return false;
    }
  }
  return true;
}

bool _pocketFloat32ListEquals(Float32List a, Float32List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _pocketInt32ListEquals(Int32List a, Int32List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _pocketOpEquals(
  PocketOp first,
  PocketOp second,
  Map<String, ui.Image?> firstImages,
  Map<String, ui.Image?> secondImages, [
  Map<String, PocketCompiledVector?> firstVectors =
      const <String, PocketCompiledVector?>{},
  Map<String, PocketCompiledVector?> secondVectors =
      const <String, PocketCompiledVector?>{},
]) {
  if (identical(first, second)) {
    if (identical(firstImages, secondImages) &&
        identical(firstVectors, secondVectors)) {
      return true;
    }
    return switch (first) {
      PocketImageOp(:final asset) ||
      PocketTextureTriangleOp(:final asset) =>
        identical(firstImages[asset], secondImages[asset]),
      PocketVectorOp(:final asset) =>
        identical(firstVectors[asset], secondVectors[asset]),
      _ => true,
    };
  }
  if (first.runtimeType != second.runtimeType ||
      first.x != second.x ||
      first.y != second.y ||
      first.width != second.width ||
      first.height != second.height ||
      !_pocketClipEquals(first.clip, second.clip)) {
    return false;
  }
  switch (first) {
    case PocketHostSurfaceOp():
      final other = second as PocketHostSurfaceOp;
      return first.id == other.id &&
          first.kind == other.kind &&
          first.surfaceHandle == other.surfaceHandle &&
          first.focused == other.focused &&
          mapEquals(first.parameters, other.parameters);
    case PocketRectOp():
      return (second as PocketRectOp).color == first.color;
    case PocketRoundedOp():
      final other = second as PocketRoundedOp;
      return other.color == first.color &&
          other.radius == first.radius &&
          other.borderWidth == first.borderWidth;
    case PocketArcOp():
      final other = second as PocketArcOp;
      return other.color == first.color &&
          other.radius == first.radius &&
          other.strokeWidth == first.strokeWidth &&
          other.startAngle == first.startAngle &&
          other.sweepAngle == first.sweepAngle;
    case PocketGradientOp():
      final other = second as PocketGradientOp;
      return other.fromColor == first.fromColor &&
          other.toColor == first.toColor &&
          other.direction == first.direction;
    case PocketRoundedGradientOp():
      final other = second as PocketRoundedGradientOp;
      return other.radius == first.radius &&
          other.fromColor == first.fromColor &&
          other.toColor == first.toColor &&
          other.direction == first.direction &&
          other.viaColor == first.viaColor &&
          other.viaPosition == first.viaPosition;
    case PocketTriangleOp():
      final other = second as PocketTriangleOp;
      final ptsA = first.packedPoints;
      final ptsB = other.packedPoints;
      final colsA = first.packedColors;
      final colsB = other.packedColors;
      if (ptsA != null && ptsB != null && colsA != null && colsB != null) {
        return _pocketFloat32ListEquals(ptsA, ptsB) &&
            _pocketInt32ListEquals(colsA, colsB);
      }
      return _pocketPointListEquals(first.points, other.points) &&
          _pocketIntListEquals(first.colors, other.colors);
    case PocketTextureTriangleOp():
      final other = second as PocketTextureTriangleOp;
      if (first.asset != other.asset ||
          first.color != other.color ||
          first.repeatTexture != other.repeatTexture ||
          !identical(firstImages[first.asset], secondImages[other.asset])) {
        return false;
      }
      final gA = first.packedGeometry;
      final gB = other.packedGeometry;
      if (gA != null && gB != null) {
        return _pocketFloat32ListEquals(gA, gB);
      }
      return _pocketPointListEquals(first.points, other.points) &&
          _pocketDoubleListEquals(first.uvs, other.uvs);
    case PocketMeshLayerBeginOp():
      final other = second as PocketMeshLayerBeginOp;
      return first.blend == other.blend &&
          _pocketDoubleListEquals(first.multiplyRgb, other.multiplyRgb) &&
          _pocketDoubleListEquals(first.screenRgb, other.screenRgb);
    case PocketMeshMaskBeginOp():
      return first.inverted == (second as PocketMeshMaskBeginOp).inverted;
    case PocketMeshLayerRestoreOp():
      return true;
    case PocketTextOp():
      final other = second as PocketTextOp;
      return first.text == other.text &&
          first.size == other.size &&
          first.color == other.color &&
          first.fontSlot == other.fontSlot &&
          first.align == other.align &&
          first.tracking == other.tracking &&
          _pocketDoubleListNullableEquals(first.affine, other.affine);
    case PocketImageOp():
      final other = second as PocketImageOp;
      return first.asset == other.asset &&
          _pocketDoubleListNullableEquals(first.uv, other.uv) &&
          first.tint == other.tint &&
          identical(firstImages[first.asset], secondImages[other.asset]);
    case PocketVectorOp():
      final other = second as PocketVectorOp;
      return first.asset == other.asset &&
          first.fit == other.fit &&
          first.tint == other.tint &&
          identical(firstVectors[first.asset], secondVectors[other.asset]);
    case PocketVideoOp():
      final other = second as PocketVideoOp;
      return first.id == other.id &&
          first.asset == other.asset &&
          first.autoplay == other.autoplay;
  }
}

bool _pocketDoubleListNullableEquals(
  List<double>? first,
  List<double>? second,
) {
  if (first == null || second == null) return first == second;
  return _pocketDoubleListEquals(first, second);
}

Map<String, ui.Image?> _pocketImageIdentities(
  List<PocketOp> ops,
  Map<String, ui.Image> images,
) {
  if (ops.isEmpty || images.isEmpty) {
    // Still need to record null identities if any op references an image.
    var hasImageOp = false;
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      if (op is PocketImageOp || op is PocketTextureTriangleOp) {
        hasImageOp = true;
        break;
      }
    }
    if (!hasImageOp) return const <String, ui.Image?>{};
  }
  Map<String, ui.Image?>? identities;
  String? lastAsset;
  for (var i = 0; i < ops.length; i++) {
    final op = ops[i];
    final String? asset;
    if (op is PocketImageOp) {
      asset = op.asset;
    } else if (op is PocketTextureTriangleOp) {
      asset = op.asset;
    } else {
      continue;
    }
    if (asset == lastAsset) continue;
    lastAsset = asset;
    (identities ??= <String, ui.Image?>{})[asset] = images[asset];
  }
  return identities ?? const <String, ui.Image?>{};
}

Map<String, bool> _pocketImageLinearIdentities(
  List<PocketOp> ops,
  Map<String, bool> imageLinear,
) {
  if (ops.isEmpty) return const <String, bool>{};
  Map<String, bool>? flags;
  String? lastAsset;
  for (var i = 0; i < ops.length; i++) {
    final op = ops[i];
    if (op is! PocketImageOp) continue;
    final asset = op.asset;
    if (asset == lastAsset) continue;
    lastAsset = asset;
    (flags ??= <String, bool>{})[asset] = imageLinear[asset] ?? true;
  }
  return flags ?? const <String, bool>{};
}

Map<String, PocketCompiledVector?> _pocketVectorIdentities(
  List<PocketOp> ops,
  Map<String, PocketCompiledVector> vectors,
) {
  if (ops.isEmpty || vectors.isEmpty) {
    var hasVectorOp = false;
    for (var i = 0; i < ops.length; i++) {
      if (ops[i] is PocketVectorOp) {
        hasVectorOp = true;
        break;
      }
    }
    if (!hasVectorOp) return const <String, PocketCompiledVector?>{};
  }
  Map<String, PocketCompiledVector?>? identities;
  String? lastAsset;
  for (var i = 0; i < ops.length; i++) {
    final op = ops[i];
    if (op is! PocketVectorOp) continue;
    final asset = op.asset;
    if (asset == lastAsset) continue;
    lastAsset = asset;
    (identities ??= <String, PocketCompiledVector?>{})[asset] = vectors[asset];
  }
  return identities ?? const <String, PocketCompiledVector?>{};
}

Map<String, List<ui.Image>> _pocketMeshLevelIdentities(
  List<PocketOp> ops,
  Map<String, List<ui.Image>> meshImageLevels,
) {
  if (meshImageLevels.isEmpty) return const <String, List<ui.Image>>{};
  Map<String, List<ui.Image>>? copied;
  String? lastAsset;
  for (var i = 0; i < ops.length; i++) {
    final op = ops[i];
    if (op is! PocketTextureTriangleOp || !op.repeatTexture) continue;
    final asset = op.asset;
    if (asset == lastAsset) continue;
    lastAsset = asset;
    final levels = meshImageLevels[asset];
    if (levels != null && levels.isNotEmpty) {
      (copied ??= <String, List<ui.Image>>{})[asset] = List<ui.Image>.of(levels);
    }
  }
  return copied ?? const <String, List<ui.Image>>{};
}

final Float64List _identityMatrix = Float64List.fromList(<double>[
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  1,
]);



(Alignment, Alignment) _gradientAlignment(int direction) {
  return switch (direction) {
    0 => (Alignment.bottomCenter, Alignment.topCenter),
    1 => (Alignment.topCenter, Alignment.bottomCenter),
    2 => (Alignment.centerRight, Alignment.centerLeft),
    _ => (Alignment.centerLeft, Alignment.centerRight),
  };
}
