part of '../pocket_view.dart';

/// Paints adjacent original mesh partitions into one temporary high-resolution
/// surface, then composites the crop once. The partitions remain intact so
/// their mesh batches and source order do not change.
final class PocketMeshSpanPainter extends CustomPainter {
  PocketMeshSpanPainter({
    required List<PocketCanvasPainter> partitions,
    this.sampleScale = 1,
  }) : partitions = List<PocketCanvasPainter>.unmodifiable(partitions);

  /// Original DrawOp partitions retained in source order for drawing and
  /// diagnostics. This list is immutable, but each painter remains the actual
  /// painter used by the span.
  final List<PocketCanvasPainter> partitions;

  /// Multiplier applied after the physical device pixel ratio.
  final int sampleScale;

  static int spanPaintCount = 0;
  static int snapshotCount = 0;
  static int disposedSnapshotCount = 0;
  static int snapshottedPixelCount = 0;
  static int budgetBypassCount = 0;
  static int ineligibleBypassCount = 0;
  static int snapshotFailureBypassCount = 0;

  static void resetDiagnostics() {
    spanPaintCount = 0;
    snapshotCount = 0;
    disposedSnapshotCount = 0;
    snapshottedPixelCount = 0;
    budgetBypassCount = 0;
    ineligibleBypassCount = 0;
    snapshotFailureBypassCount = 0;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (partitions.isEmpty) return;
    spanPaintCount++;
    if (sampleScale <= 1) {
      _paintPartitions(canvas, size);
      return;
    }
    if (!_isEligibleMeshSpan(partitions)) {
      ineligibleBypassCount++;
      _paintPartitions(canvas, size);
      return;
    }

    final first = partitions.first;
    final bounds = _meshSpanCropBounds(
      partitions,
      size,
      first.devicePixelRatio,
    );
    if (bounds == null) {
      ineligibleBypassCount++;
      _paintPartitions(canvas, size);
      return;
    }
    final targetWidth = (bounds.width * sampleScale).round();
    final targetHeight = (bounds.height * sampleScale).round();
    final targetPixels = targetWidth * targetHeight;
    if (targetWidth <= 0 ||
        targetHeight <= 0 ||
        targetWidth > 4096 ||
        targetHeight > 4096 ||
        targetPixels > 2097152) {
      budgetBypassCount++;
      _paintPartitions(canvas, size);
      return;
    }

    final physicalDpr = first.devicePixelRatio;
    final destination = Rect.fromLTRB(
      bounds.left / physicalDpr,
      bounds.top / physicalDpr,
      bounds.right / physicalDpr,
      bounds.bottom / physicalDpr,
    );
    ui.PictureRecorder? recorder;
    ui.Picture? picture;
    ui.Image? image;
    void disposeRecordedResources() {
      final snapshot = image;
      if (snapshot != null) {
        snapshot.dispose();
        disposedSnapshotCount++;
        image = null;
      }
      final recordedPicture = picture;
      if (recordedPicture != null) {
        recordedPicture.dispose();
        picture = null;
      } else if (recorder?.isRecording ?? false) {
        recorder!.endRecording().dispose();
      }
    }

    try {
      final activeRecorder = ui.PictureRecorder();
      recorder = activeRecorder;
      final offscreen = Canvas(
        activeRecorder,
        Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
      );
      offscreen
        ..scale(physicalDpr * sampleScale)
        ..translate(-destination.left, -destination.top);
      for (final partition in partitions) {
        partition._paintWithDevicePixelRatio(
          offscreen,
          size,
          physicalDpr * sampleScale,
        );
      }
      final completedPicture = activeRecorder.endRecording();
      picture = completedPicture;
      image = completedPicture.toImageSync(targetWidth, targetHeight);
      snapshotCount++;
      snapshottedPixelCount += targetPixels;
    } catch (_) {
      snapshotFailureBypassCount++;
      disposeRecordedResources();
      _paintPartitions(canvas, size);
      return;
    }

    final snapshot = image!;
    var canvasSaved = false;
    try {
      canvas.save();
      canvasSaved = true;
      canvas.clipRect(
        Rect.fromLTWH(0, 0, size.width, size.height),
        doAntiAlias: false,
      );
      canvas.drawImageRect(
        snapshot,
        Rect.fromLTWH(0, 0, targetWidth.toDouble(), targetHeight.toDouble()),
        destination,
        Paint()..filterQuality = FilterQuality.medium,
      );
    } finally {
      try {
        if (canvasSaved) canvas.restore();
      } finally {
        disposeRecordedResources();
      }
    }
  }

  @override
  bool? hitTest(Offset position) =>
      partitions.any((partition) => partition.hitTest(position));

  @override
  bool shouldRepaint(PocketMeshSpanPainter oldDelegate) {
    if (sampleScale != oldDelegate.sampleScale ||
        partitions.length != oldDelegate.partitions.length) {
      return true;
    }
    for (var index = 0; index < partitions.length; index++) {
      if (!_pocketCanvasEquals(
        oldDelegate.partitions[index],
        partitions[index],
      )) {
        return true;
      }
    }
    return false;
  }

  void _paintPartitions(Canvas canvas, Size size) {
    for (final partition in partitions) {
      partition.paint(canvas, size);
    }
  }
}

bool _isEligibleMeshSpan(List<PocketCanvasPainter> partitions) {
  if (partitions.isEmpty) return false;
  final first = partitions.first;
  final dpr = first.devicePixelRatio;
  if (first.width <= 0 || first.height <= 0 || !dpr.isFinite || dpr <= 0) {
    return false;
  }
  var foundTriangle = false;
  for (final partition in partitions) {
    if (partition.width != first.width ||
        partition.height != first.height ||
        partition.devicePixelRatio != dpr) {
      return false;
    }
    var layerOpen = false;
    var maskOpen = false;
    var layerTriangleSeen = false;
    var maskTriangleSeen = false;
    for (final op in partition.ops) {
      if (op is PocketTextureTriangleOp) {
        if (partition.images[op.asset] == null || op.vertexCount == 0) {
          return false;
        }
        foundTriangle = true;
        if (layerOpen) {
          if (maskOpen) {
            maskTriangleSeen = true;
          } else {
            layerTriangleSeen = true;
          }
        } else if (!op.repeatTexture) {
          // Clamped mesh quads can represent pixel-preserving UI skins. They
          // only join supersampled work when part of a complete model layer.
          return false;
        }
        continue;
      }
      if (op is PocketMeshLayerBeginOp) {
        if (layerOpen || op.blend != 0) return false;
        layerOpen = true;
        layerTriangleSeen = false;
        maskOpen = false;
        maskTriangleSeen = false;
        continue;
      }
      if (op is PocketMeshMaskBeginOp) {
        if (!layerOpen || maskOpen || !layerTriangleSeen) return false;
        maskOpen = true;
        maskTriangleSeen = false;
        continue;
      }
      if (op is PocketMeshLayerRestoreOp) {
        if (!layerOpen ||
            !layerTriangleSeen ||
            (maskOpen && !maskTriangleSeen)) {
          return false;
        }
        layerOpen = false;
        maskOpen = false;
        continue;
      }
      return false;
    }
    // PocketCanvasPainter owns layer saveLayer state per partition. A group
    // split across partitions would not preserve its original composition.
    if (layerOpen || maskOpen) return false;
  }
  return foundTriangle;
}

Rect? _meshSpanCropBounds(
  List<PocketCanvasPainter> partitions,
  Size size,
  double devicePixelRatio,
) {
  final first = partitions.first;
  if (size.width <= 0 ||
      size.height <= 0 ||
      first.width <= 0 ||
      first.height <= 0 ||
      !devicePixelRatio.isFinite ||
      devicePixelRatio <= 0) {
    return null;
  }
  final sx = size.width / first.width;
  final sy = size.height / first.height;
  var left = double.infinity;
  var top = double.infinity;
  var right = double.negativeInfinity;
  var bottom = double.negativeInfinity;
  for (final partition in partitions) {
    for (final op in partition.ops) {
      if (op is! PocketTextureTriangleOp) continue;
      final g = op.packedGeometry;
      if (g != null) {
        for (var i = 0; i < 6; i += 2) {
          final x = g[i] * sx * devicePixelRatio;
          final y = g[i + 1] * sy * devicePixelRatio;
          if (!x.isFinite || !y.isFinite) return null;
          left = math.min(left, x);
          top = math.min(top, y);
          right = math.max(right, x);
          bottom = math.max(bottom, y);
        }
      } else {
        for (final point in op.points) {
          final x = point.x * sx * devicePixelRatio;
          final y = point.y * sy * devicePixelRatio;
          if (!x.isFinite || !y.isFinite) return null;
          left = math.min(left, x);
          top = math.min(top, y);
          right = math.max(right, x);
          bottom = math.max(bottom, y);
        }
      }
    }
  }
  if (!left.isFinite || !top.isFinite || !right.isFinite || !bottom.isFinite) {
    return null;
  }
  const margin = 2;
  final viewportWidth = (size.width * devicePixelRatio).ceil();
  final viewportHeight = (size.height * devicePixelRatio).ceil();
  final cropLeft = math.max(0, left.floor() - margin);
  final cropTop = math.max(0, top.floor() - margin);
  final cropRight = math.min(viewportWidth, right.ceil() + margin);
  final cropBottom = math.min(viewportHeight, bottom.ceil() + margin);
  if (cropRight <= cropLeft || cropBottom <= cropTop) return null;
  return Rect.fromLTRB(
    cropLeft.toDouble(),
    cropTop.toDouble(),
    cropRight.toDouble(),
    cropBottom.toDouble(),
  );
}

void _clipPocketOp(
  Canvas canvas,
  PocketOp op, [
  List<RRect> roundedClips = const <RRect>[],
]) {
  final clip = op.clip;
  if (clip != null) {
    // PocketJS SCISSOR is a hard rectangular boundary. Flutter defaults to
    // antialiased clipping; retaining this false setting avoids a measured
    // Impeller cost increase on ordinary frames (see ANDROID_IMPELLER_SCISSOR).
    canvas.clipRect(
      Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      doAntiAlias: false,
    );
  }
  for (final rrect in roundedClips) {
    canvas.clipRRect(rrect, doAntiAlias: true);
  }
}

/// Active rounded `overflow-hidden` / `overflow-scroll` ancestor clip scope
/// carried across retained [PocketCanvasPainter] blocks and host surfaces.
final class PocketRoundedClipScope {
  const PocketRoundedClipScope({
    required this.scissorBounds,
    required this.rrect,
  });

  final Rect scissorBounds;
  final RRect rrect;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PocketRoundedClipScope &&
        scissorBounds == other.scissorBounds &&
        rrect == other.rrect;
  }

  @override
  int get hashCode => Object.hash(scissorBounds, rrect);
}

final class _PocketOffsetRRectClipper extends CustomClipper<RRect> {
  const _PocketOffsetRRectClipper(this.rrect);

  final RRect rrect;

  @override
  RRect getClip(Size size) => rrect;

  @override
  bool shouldReclip(_PocketOffsetRRectClipper oldClipper) =>
      oldClipper.rrect != rrect;
}

Widget _wrapWithPocketRoundedClips(
  Widget child, {
  required List<RRect> rrects,
  required double originX,
  required double originY,
  required double scaleX,
  required double scaleY,
}) {
  if (rrects.isEmpty) return child;
  var current = child;
  for (final rrect in rrects) {
    final mapped = RRect.fromRectAndCorners(
      Rect.fromLTRB(
        (rrect.left - originX) * scaleX,
        (rrect.top - originY) * scaleY,
        (rrect.right - originX) * scaleX,
        (rrect.bottom - originY) * scaleY,
      ),
      topLeft: Radius.elliptical(
        rrect.tlRadiusX * scaleX,
        rrect.tlRadiusY * scaleY,
      ),
      topRight: Radius.elliptical(
        rrect.trRadiusX * scaleX,
        rrect.trRadiusY * scaleY,
      ),
      bottomRight: Radius.elliptical(
        rrect.brRadiusX * scaleX,
        rrect.brRadiusY * scaleY,
      ),
      bottomLeft: Radius.elliptical(
        rrect.blRadiusX * scaleX,
        rrect.blRadiusY * scaleY,
      ),
    );
    current = ClipRRect(
      clipBehavior: Clip.antiAlias,
      clipper: _PocketOffsetRRectClipper(mapped),
      child: current,
    );
  }
  return current;
}

Rect _pocketEffectiveOpClipRect(PocketOp op, Rect viewportRect) {
  final clip = op.clip;
  if (clip == null) return viewportRect;
  return Rect.fromLTWH(
    clip.x,
    clip.y,
    clip.width,
    clip.height,
  ).intersect(viewportRect);
}

bool _pocketRectContainedIn(
  Rect inner,
  Rect outer, {
  double epsilon = 0.05,
}) {
  if (inner.isEmpty) return true;
  if (outer.isEmpty) return false;
  return inner.left >= outer.left - epsilon &&
      inner.top >= outer.top - epsilon &&
      inner.right <= outer.right + epsilon &&
      inner.bottom <= outer.bottom + epsilon;
}

bool _pocketRRectStrictlyContainsRect(
  RRect rrect,
  Rect target, {
  double margin = 1.0,
}) {
  if (target.isEmpty) return true;
  final shrunk = rrect.deflate(margin);
  if (shrunk.width <= 0 || shrunk.height <= 0) return false;
  return shrunk.contains(target.topLeft) &&
      shrunk.contains(target.topRight) &&
      shrunk.contains(target.bottomRight) &&
      shrunk.contains(target.bottomLeft);
}

bool _pocketCircularRRectContains(RRect outer, RRect inner) {
  if (!_pocketRectContainedIn(inner.outerRect, outer.outerRect)) {
    return false;
  }
  final outerR = outer.tlRadiusX;
  final innerR = inner.tlRadiusX;
  if ((outer.trRadiusX - outerR).abs() > 0.05 ||
      (outer.brRadiusX - outerR).abs() > 0.05 ||
      (outer.blRadiusX - outerR).abs() > 0.05 ||
      (inner.trRadiusX - innerR).abs() > 0.05 ||
      (inner.brRadiusX - innerR).abs() > 0.05 ||
      (inner.blRadiusX - innerR).abs() > 0.05) {
    return false;
  }
  if (outerR <= 0.05) return true;
  if (innerR > outerR + 0.05) return false;
  bool cornerContained(Offset outerArcCenter, Offset innerArcCenter) {
    return (innerArcCenter - outerArcCenter).distance + innerR <= outerR + 0.1;
  }

  return cornerContained(
        Offset(outer.left + outerR, outer.top + outerR),
        Offset(inner.left + innerR, inner.top + innerR),
      ) &&
      cornerContained(
        Offset(outer.right - outerR, outer.top + outerR),
        Offset(inner.right - innerR, inner.top + innerR),
      ) &&
      cornerContained(
        Offset(outer.right - outerR, outer.bottom - outerR),
        Offset(inner.right - innerR, inner.bottom - innerR),
      ) &&
      cornerContained(
        Offset(outer.left + outerR, outer.bottom - outerR),
        Offset(inner.left + innerR, inner.bottom - innerR),
      );
}

bool _samePocketRRectList(List<RRect> a, List<RRect> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Rect _textureTriangleBatchBounds(List<PocketOp> ops, int start) {
  final first = ops[start] as PocketTextureTriangleOp;
  var left = first.x;
  var top = first.y;
  var right = first.x + first.width;
  var bottom = first.y + first.height;
  for (var i = start + 1; i < ops.length; i++) {
    final cand = ops[i];
    if (cand is! PocketTextureTriangleOp ||
        cand.asset != first.asset ||
        cand.color != first.color ||
        cand.repeatTexture != first.repeatTexture ||
        !_samePocketClip(cand.clip, first.clip)) {
      break;
    }
    if (cand.x < left) left = cand.x;
    if (cand.y < top) top = cand.y;
    if (cand.x + cand.width > right) right = cand.x + cand.width;
    if (cand.y + cand.height > bottom) bottom = cand.y + cand.height;
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _isPocketBorderFillPairStart(List<PocketOp> ops, int index) {
  if (index < 0 || index + 1 >= ops.length) return false;
  final op = ops[index];
  if (op is! PocketRoundedOp || op.borderWidth > 0 || op.radius <= 0) {
    return false;
  }
  final next = ops[index + 1];
  final double? pairedRadius = switch (next) {
    PocketRoundedOp(:final radius, :final borderWidth) when borderWidth == 0 =>
      radius,
    PocketRoundedGradientOp(:final radius) => radius,
    _ => null,
  };
  if (pairedRadius == null || !_samePocketClip(op.clip, next.clip)) {
    return false;
  }
  final outerRect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
  final nextRect = Rect.fromLTWH(next.x, next.y, next.width, next.height);
  if (outerRect.width <= 0 ||
      outerRect.height <= 0 ||
      nextRect.width <= 0 ||
      nextRect.height <= 0) {
    return false;
  }
  final insetL = nextRect.left - outerRect.left;
  final insetT = nextRect.top - outerRect.top;
  final insetR = outerRect.right - nextRect.right;
  final insetB = outerRect.bottom - nextRect.bottom;
  if (insetL < 0.25 ||
      insetL > 16.0 ||
      (insetT - insetL).abs() > 0.1 ||
      (insetR - insetL).abs() > 0.1 ||
      (insetB - insetL).abs() > 0.1) {
    return false;
  }
  final outerRadius = op.radius
      .clamp(0.0, outerRect.shortestSide * 0.5)
      .toDouble();
  final clampedInnerRadius = pairedRadius
      .clamp(0.0, nextRect.shortestSide * 0.5)
      .toDouble();
  return clampedInnerRadius > 0 &&
      (clampedInnerRadius - math.max(0.0, outerRadius - insetL)).abs() <= 1.5;
}

