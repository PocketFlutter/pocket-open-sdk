part of '../pocket_view.dart';

/// Paints the non-video portion of a PocketJS frame onto a Flutter canvas.
///
/// Video ops remain sibling texture widgets in [PocketView], while this
/// painter keeps every Canvas op in the frame's original order. Exposing the
/// painter also lets host tests render a frame through the same code path
/// without starting a runtime ticker.
final class PocketCanvasPainter extends CustomPainter {
  PocketCanvasPainter({
    required this.width,
    required this.height,
    required this.ops,
    required this.images,
    this.imageLinear = const <String, bool>{},
    this.vectors = const <String, PocketCompiledVector>{},
    this.vectorCache,
    this.vectorRenderMode = PocketVectorRenderMode.cachedPicture,
    this.meshImageLevels = const <String, List<ui.Image>>{},
    this.renderedSize,
    this.devicePixelRatio = 1,
    this.fontFamilyFallback = const <String>[],
    this.textLayoutCache,
    this.onPaintMicroseconds,
    List<PocketRoundedClipScope> initialRoundedClips =
        const <PocketRoundedClipScope>[],
  }) : initialRoundedClips = initialRoundedClips.isEmpty
           ? const <PocketRoundedClipScope>[]
           : List<PocketRoundedClipScope>.unmodifiable(initialRoundedClips),
       _imageIdentities = _pocketImageIdentities(ops, images),
       _imageLinearIdentities = _pocketImageLinearIdentities(ops, imageLinear),
       _vectorIdentities = _pocketVectorIdentities(ops, vectors),
       _meshLevelIdentities = _pocketMeshLevelIdentities(ops, meshImageLevels);

  final double width;
  final double height;
  final List<PocketOp> ops;
  final Map<String, ui.Image> images;
  final Map<String, bool> imageLinear;
  final Map<String, PocketCompiledVector> vectors;
  final PocketVectorCache? vectorCache;
  final PocketVectorRenderMode vectorRenderMode;

  /// Resource-owned, descending-resolution variants for mesh minification.
  /// Ordinary image ops always retain the original decoded image.
  final Map<String, List<ui.Image>> meshImageLevels;
  final Map<String, List<ui.Image>> _meshLevelIdentities;
  final Size? renderedSize;

  /// Device pixels per Flutter logical pixel at the canvas surface. Image
  /// quads are snapped against this grid after the logical surface scale is
  /// applied. Keeping this explicit is important on fractional-DPR devices:
  /// snapping only to the guest/logical grid still leaves a half-device-pixel
  /// edge and the filtered tile sampler can expose a dark seam.
  final double devicePixelRatio;
  final List<String> fontFamilyFallback;

  /// View-owned painters share one bounded cache across retained blocks. Tests
  /// may omit it to exercise the original one-shot TextPainter path without
  /// creating a process-global cache.
  final PocketTextLayoutCache? textLayoutCache;

  /// Optional per-paint attribution sink supplied by [PocketView] only when
  /// performance sampling is enabled.
  final ValueSetter<int>? onPaintMicroseconds;

  /// Active rounded `overflow-hidden` / `overflow-scroll` ancestor clips
  /// inherited from earlier DrawOps blocks on the same surface.
  final List<PocketRoundedClipScope> initialRoundedClips;
  // The render map is intentionally shared so an image upload can become
  // visible without rebuilding every op object. Keep only identities used by
  // this block as an immutable snapshot for visual equality checks.
  final Map<String, ui.Image?> _imageIdentities;
  final Map<String, bool> _imageLinearIdentities;
  final Map<String, PocketCompiledVector?> _vectorIdentities;
  final Float64List _textTransformScratch = Float64List(16)
    ..[10] = 1.0
    ..[15] = 1.0;

  /// A stable diagnostic counter used by widget tests and profiling builds.
  /// It counts actual [paint] calls, not frame/ticker callbacks. A retained
  /// static segment therefore does not increment it on every unchanged frame.
  static int paintInvocationCount = 0;
  static int drawOpInvocationCount = 0;
  static int textureTriangleBatchDrawCount = 0;

  static void resetPaintInvocationCount() {
    paintInvocationCount = 0;
    drawOpInvocationCount = 0;
    textureTriangleBatchDrawCount = 0;
  }

  @override
  void paint(Canvas canvas, Size size) {
    _paintWithDevicePixelRatio(canvas, size, devicePixelRatio);
  }

  void _paintWithDevicePixelRatio(
    Canvas canvas,
    Size size,
    double paintDevicePixelRatio,
  ) {
    final paintCallback = onPaintMicroseconds;
    final stopwatch = paintCallback == null ? null : (Stopwatch()..start());
    try {
      developer.Timeline.timeSync(
        'pocket.paint',
        () =>
            _paintWithDevicePixelRatioBody(canvas, size, paintDevicePixelRatio),
      );
    } finally {
      if (stopwatch != null) {
        stopwatch.stop();
        paintCallback!(stopwatch.elapsedMicroseconds);
      }
    }
  }

  void _paintWithDevicePixelRatioBody(
    Canvas canvas,
    Size size,
    double paintDevicePixelRatio,
  ) {
    paintInvocationCount++;
    if (width <= 0 || height <= 0) return;
    final sx = size.width / width;
    final sy = size.height / height;
    final pixelScale =
        (sx * sy).abs() * paintDevicePixelRatio * paintDevicePixelRatio;
    canvas.save();
    canvas.scale(sx, sy);

    final rectPaint = Paint()..isAntiAlias = false;
    final shapePaint = Paint()..isAntiAlias = true;
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    final shaderPaint = Paint();
    final verticesPaint = Paint();
    final imagePaint = Paint()..filterQuality = FilterQuality.medium;

    final roundedClipTracker = _PocketRoundedClipTracker(
      viewportRect: Rect.fromLTWH(0, 0, width, height),
      initialScopes: initialRoundedClips,
    );
    PocketClip? activeClip;
    List<RRect> activeRRects = const <RRect>[];
    var clipSaveOpen = false;
    void closeActiveClip() {
      if (clipSaveOpen) {
        canvas.restore();
        clipSaveOpen = false;
        activeClip = null;
        activeRRects = const <RRect>[];
      }
    }

    void syncClip(PocketClip? nextClip, List<RRect> nextRRects) {
      if (_samePocketClip(activeClip, nextClip) &&
          _samePocketRRectList(activeRRects, nextRRects)) {
        return;
      }
      if (clipSaveOpen) {
        canvas.restore();
        clipSaveOpen = false;
      }
      activeClip = nextClip;
      activeRRects = nextRRects;
      if (nextClip != null || nextRRects.isNotEmpty) {
        canvas.save();
        if (nextClip != null) {
          canvas.clipRect(
            Rect.fromLTWH(
              nextClip.x,
              nextClip.y,
              nextClip.width,
              nextClip.height,
            ),
            doAntiAlias: false,
          );
        }
        for (final rrect in nextRRects) {
          canvas.clipRRect(rrect, doAntiAlias: true);
        }
        clipSaveOpen = true;
      }
    }

    PocketMeshLayerBeginOp? meshLayer;
    var meshMaskActive = false;
    var index = 0;
    while (index < ops.length) {
      final op = ops[index];
      drawOpInvocationCount++;
      if (op is PocketMeshLayerBeginOp) {
        final layerRRects = roundedClipTracker.beforeOp(ops, index);
        if (meshLayer == null) {
          closeActiveClip();
          meshLayer = op;
          canvas.save();
          _clipPocketOp(canvas, op, layerRRects);
          canvas.saveLayer(
            Rect.fromLTWH(op.x, op.y, op.width, op.height),
            Paint()..blendMode = _pocketMeshBlendMode(op.blend),
          );
        }
        roundedClipTracker.afterOp(ops, index);
        index++;
        continue;
      }
      if (op is PocketMeshMaskBeginOp) {
        final maskRRects = roundedClipTracker.beforeOp(ops, index);
        if (meshLayer != null && !meshMaskActive) {
          closeActiveClip();
          meshMaskActive = true;
          canvas.save();
          _clipPocketOp(canvas, op, maskRRects);
          canvas.saveLayer(
            Rect.fromLTWH(op.x, op.y, op.width, op.height),
            Paint()
              ..blendMode = op.inverted ? BlendMode.dstOut : BlendMode.dstIn,
          );
        }
        roundedClipTracker.afterOp(ops, index);
        index++;
        continue;
      }
      if (op is PocketMeshLayerRestoreOp) {
        if (meshLayer != null) {
          closeActiveClip();
          if (meshMaskActive) {
            canvas.restore();
            canvas.restore();
            meshMaskActive = false;
          }
          canvas.restore();
          canvas.restore();
          meshLayer = null;
        }
        index++;
        continue;
      }
      if (op is PocketHostSurfaceOp || op is PocketVideoOp) {
        roundedClipTracker.beforeOp(ops, index);
        roundedClipTracker.afterOp(ops, index);
        index++;
        continue;
      }
      final batchBoundsOverride = op is PocketTextureTriangleOp
          ? _textureTriangleBatchBounds(ops, index)
          : null;
      final effectiveRRects = roundedClipTracker.beforeOp(
        ops,
        index,
        targetBoundsOverride: batchBoundsOverride,
      );
      syncClip(op.clip, effectiveRRects);
      if (op is PocketTextureTriangleOp) {
        final next = _drawTextureTriangleBatch(
          canvas,
          index,
          image: images[op.asset],
          pixelScale: pixelScale,
          layer: meshMaskActive ? null : meshLayer,
        );
        roundedClipTracker.afterOp(ops, index);
        for (var k = index + 1; k < next; k++) {
          roundedClipTracker.beforeOp(ops, k);
          roundedClipTracker.afterOp(ops, k);
        }
        index = next;
        continue;
      }
      final rect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
      switch (op) {
        case PocketHostSurfaceOp():
        case PocketVideoOp():
        case PocketTextureTriangleOp():
        case PocketMeshLayerBeginOp():
        case PocketMeshMaskBeginOp():
        case PocketMeshLayerRestoreOp():
          break;
        case PocketRectOp():
          final paint = effectiveRRects.isEmpty ? rectPaint : shapePaint;
          paint.color = Color(op.color);
          canvas.drawRect(
            _pocketPixelAlignedRect(
              rect,
              sx: sx,
              sy: sy,
              devicePixelRatio: paintDevicePixelRatio,
            ),
            paint,
          );
        case PocketRoundedOp():
          final radius = op.radius.clamp(0.0, rect.shortestSide / 2).toDouble();
          final outer = RRect.fromRectAndRadius(rect, Radius.circular(radius));
          final borderWidth = op.borderWidth
              .clamp(0.0, rect.shortestSide / 2)
              .toDouble();
          shapePaint.color = Color(op.color);
          if (borderWidth == 0.0) {
            canvas.drawRRect(outer, shapePaint);
          } else {
            final innerRect = rect.deflate(borderWidth);
            if (innerRect.width <= 0 || innerRect.height <= 0) {
              canvas.drawRRect(outer, shapePaint);
            } else {
              final innerRadius = (radius - borderWidth)
                  .clamp(0.0, innerRect.shortestSide / 2)
                  .toDouble();
              final inner = RRect.fromRectAndRadius(
                innerRect,
                Radius.circular(innerRadius),
              );
              canvas.drawDRRect(outer, inner, shapePaint);
            }
          }
        case PocketArcOp():
          strokePaint
            ..color = Color(op.color)
            ..strokeWidth = op.strokeWidth;
          if (op.sweepAngle.abs() >= 360.0) {
            canvas.drawCircle(rect.center, op.radius, strokePaint);
          } else {
            final oval = Rect.fromCircle(
              center: rect.center,
              radius: op.radius,
            );
            final start = (op.startAngle - 90.0) * math.pi / 180.0;
            final sweep = op.sweepAngle * math.pi / 180.0;
            canvas.drawArc(oval, start, sweep, false, strokePaint);
          }
        case PocketGradientOp():
          final (begin, end) = _gradientAlignment(op.direction);
          final shader = LinearGradient(
            begin: begin,
            end: end,
            colors: <Color>[Color(op.fromColor), Color(op.toColor)],
          ).createShader(rect);
          shaderPaint.shader = shader;
          canvas.drawRect(rect, shaderPaint);
        case PocketRoundedGradientOp():
          final (begin, end) = _gradientAlignment(op.direction);
          final colors = op.viaColor == null
              ? <Color>[Color(op.fromColor), Color(op.toColor)]
              : <Color>[
                  Color(op.fromColor),
                  Color(op.viaColor!),
                  Color(op.toColor),
                ];
          final stops = op.viaPosition == null
              ? null
              : <double>[0, op.viaPosition!, 1];
          final shader = LinearGradient(
            begin: begin,
            end: end,
            colors: colors,
            stops: stops,
          ).createShader(rect);
          final radius = op.radius.clamp(0.0, rect.shortestSide / 2).toDouble();
          final roundedRect = RRect.fromRectAndRadius(
            rect,
            Radius.circular(radius),
          );
          shaderPaint.shader = shader;
          canvas.drawRRect(roundedRect, shaderPaint);
        case PocketTriangleOp():
          final packedPts = op.packedPoints;
          final packedCols = op.packedColors;
          final ui.Vertices vertices;
          if (packedPts != null && packedCols != null) {
            vertices = ui.Vertices.raw(
              ui.VertexMode.triangles,
              packedPts,
              colors: packedCols,
            );
          } else {
            final pts = op.points;
            final cols = op.colors;
            final rawPts = Float32List(pts.length * 2);
            final rawCols = Int32List(cols.length);
            for (var i = 0; i < pts.length; i++) {
              rawPts[i * 2] = pts[i].x;
              rawPts[i * 2 + 1] = pts[i].y;
              rawCols[i] = cols[i];
            }
            vertices = ui.Vertices.raw(
              ui.VertexMode.triangles,
              rawPts,
              colors: rawCols,
            );
          }
          try {
            canvas.drawVertices(vertices, BlendMode.srcOver, verticesPaint);
          } finally {
            vertices.dispose();
          }
        case PocketTextOp():
          final lines = op.text.split('\n');
          final quantizedSize = quantizePocketFontSize(op.size);
          // Canvas textBaseline "top" anchors to the em box. The guest box
          // height controls only line advance.
          final lineAdvance = op.height > 0
              ? op.height / lines.length
              : (quantizedSize * 1.2);
          final slot = op.fontSlot;
          final hasHostSlot =
              slot != null && slot >= 0 && slot < pocketHostFontSlotCount;
          final double? slotLineHeight = hasHostSlot
              ? PocketHostFontMetrics.forFallback(
                    fontFamilyFallback,
                  ).lineHeights[slot] *
                  (quantizedSize / pocketFontSizeForSlot(slot))
              : null;
          final hasCustomFontSize =
              hasHostSlot &&
              (quantizedSize - pocketFontSizeForSlot(slot)).abs() > 1e-4;
          final hasExplicitLineHeight =
              hasHostSlot &&
              op.height > 0 &&
              slotLineHeight != null &&
              (lineAdvance - slotLineHeight).abs() > 0.05;
          final useExactLineBox = hasCustomFontSize || hasExplicitLineHeight;
          final quantizedLineAdvance =
              (lineAdvance * pocketFontSizeQuantizationStep).roundToDouble() /
              pocketFontSizeQuantizationStep;
          final textStyle = pocketTextStyleForSlot(
            slot: slot,
            fontSize: quantizedSize,
            color: Color(op.color),
            fontFamilyFallback: fontFamilyFallback,
            height: !hasHostSlot
                ? 1.0
                : (useExactLineBox && quantizedLineAdvance > 0
                    ? quantizedLineAdvance / quantizedSize
                    : null),
            leadingDistribution: useExactLineBox
                ? TextLeadingDistribution.even
                : null,
            letterSpacing: op.tracking,
          );
          TextPainter layoutLine(String value) =>
              textLayoutCache?.obtain(
                text: value,
                style: textStyle,
                textDirection: TextDirection.ltr,
              ) ??
              (TextPainter(
                text: TextSpan(text: value, style: textStyle),
                textDirection: TextDirection.ltr,
                textScaler: TextScaler.noScaling,
              )..layout());
          final affine = op.affine;
          final originX = affine == null ? op.x : 0.0;
          final originY = affine == null ? op.y : 0.0;
          if (affine != null) {
            canvas.save();
            canvas.translate(op.x, op.y);
            _textTransformScratch[0] = affine[0];
            _textTransformScratch[1] = affine[1];
            _textTransformScratch[4] = affine[2];
            _textTransformScratch[5] = affine[3];
            canvas.transform(_textTransformScratch);
          }
          try {
            for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
              final value = lines[lineIndex];
              if (value.isEmpty) continue;
              final text = layoutLine(value);
              final offset = switch (op.align) {
                1 => (op.width - text.width) / 2,
                2 => op.width - text.width,
                _ => 0.0,
              };
              // Match the natural font metrics measured by PocketHostFontMetrics
              // (without height: 1.0 baseline compression on CJK faces) and
              // optically center pure-Latin runs whose natural height is shorter
              // than the mixed Latin+CJK slot line height. Continuous fontSize
              // and explicit lineHeight paths already distribute half-leading
              // evenly via TextLeadingDistribution.even inside TextPainter.
              final verticalOffset =
                  !useExactLineBox &&
                      slotLineHeight != null &&
                      slotLineHeight > text.height
                  ? (slotLineHeight - text.height) * 0.30
                  : 0.0;
              text.paint(
                canvas,
                Offset(
                  originX + offset,
                  originY + verticalOffset + lineIndex * lineAdvance,
                ),
              );
              if (textLayoutCache == null) text.dispose();
            }
          } finally {
            if (affine != null) canvas.restore();
          }
        case PocketImageOp():
          final image = images[op.asset];
          if (image != null) {
            final uv = op.uv;
            final tint = op.tint;
            imagePaint
              ..filterQuality = (imageLinear[op.asset] ?? true)
                  ? FilterQuality.medium
                  : FilterQuality.none
              ..colorFilter = tint == null
                  ? null
                  : ColorFilter.mode(Color(tint), BlendMode.modulate);
            final destination = _pocketPixelAlignedRect(
              rect,
              sx: sx,
              sy: sy,
              devicePixelRatio: paintDevicePixelRatio,
            );
            canvas.drawImageRect(
              image,
              uv == null
                  ? Rect.fromLTWH(
                      0,
                      0,
                      image.width.toDouble(),
                      image.height.toDouble(),
                    )
                  : Rect.fromLTRB(
                      uv[0] * image.width,
                      uv[1] * image.height,
                      uv[2] * image.width,
                      uv[3] * image.height,
                    ),
              destination,
              imagePaint,
            );
          }
        case PocketVectorOp():
          final compiled = vectors[op.asset];
          if (compiled != null) {
            final fit = pocketVectorFitFromWire(op.fit);
            if (vectorCache != null) {
              final scaleFactor = math.max(sx.abs(), sy.abs());
              final effectiveVectorDpr = paintDevicePixelRatio *
                  (scaleFactor.isFinite && scaleFactor > 0 ? scaleFactor : 1.0);
              vectorCache!.paintOp(
                canvas,
                rect,
                op.asset,
                compiled,
                tintColor: op.tint,
                fit: fit,
                mode: vectorRenderMode,
                devicePixelRatio: effectiveVectorDpr,
              );
            } else {
              compiled.paintVector(
                canvas,
                rect,
                tintColor: op.tint,
                fit: fit,
                mode: vectorRenderMode,
              );
            }
          }
      }
      roundedClipTracker.afterOp(ops, index);
      index++;
    }
    closeActiveClip();
    if (meshLayer != null) {
      if (meshMaskActive) {
        canvas.restore();
        canvas.restore();
      }
      canvas.restore();
      canvas.restore();
    }
    canvas.restore();
  }

  int _drawTextureTriangleBatch(
    Canvas canvas,
    int start, {
    required ui.Image? image,
    required double pixelScale,
    required PocketMeshLayerBeginOp? layer,
  }) {
    final first = ops[start] as PocketTextureTriangleOp;
    var end = start + 1;
    var vertexCount = first.vertexCount;
    while (end < ops.length) {
      final candidate = ops[end];
      if (candidate is! PocketTextureTriangleOp) break;
      drawOpInvocationCount++;
      if (candidate.asset != first.asset ||
          candidate.color != first.color ||
          candidate.repeatTexture != first.repeatTexture ||
          !_samePocketClip(candidate.clip, first.clip)) {
        drawOpInvocationCount--;
        break;
      }
      vertexCount += candidate.vertexCount;
      end++;
    }
    final sourceImage = image;
    if (sourceImage == null || vertexCount == 0) return end;
    var sampledImage = sourceImage;
    final levels = meshImageLevels[first.asset];
    // Clamped meshes also carry pixel-preserving nine-slice UI skins. Keep
    // their original sampling even when a repeated mesh shares the image.
    if (first.repeatTexture &&
        levels != null &&
        levels.isNotEmpty &&
        pixelScale > 0) {
      var textureArea = 0.0;
      var screenArea = 0.0;
      final texPixels = sourceImage.width * sourceImage.height;
      for (var opIdx = start; opIdx < end; opIdx++) {
        final op = ops[opIdx] as PocketTextureTriangleOp;
        final g = op.packedGeometry;
        if (g != null) {
          final area =
              ((g[2] - g[0]) * (g[5] - g[1]) - (g[3] - g[1]) * (g[4] - g[0]))
                  .abs();
          if (area <= 1e-9) continue;
          final du1 = g[8] - g[6];
          final dv1 = g[9] - g[7];
          final du2 = g[10] - g[6];
          final dv2 = g[11] - g[7];
          textureArea += (du1 * dv2 - dv1 * du2).abs() * texPixels;
          screenArea += area * pixelScale;
        } else {
          final pts = op.points;
          final uvs = op.uvs;
          for (var i = 0; i + 2 < pts.length; i += 3) {
            final a = pts[i], b = pts[i + 1], c = pts[i + 2];
            final area = ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x))
                .abs();
            if (area <= 1e-9) continue;
            final u = i * 2;
            final du1 = uvs[u + 2] - uvs[u];
            final dv1 = uvs[u + 3] - uvs[u + 1];
            final du2 = uvs[u + 4] - uvs[u];
            final dv2 = uvs[u + 5] - uvs[u + 1];
            textureArea += (du1 * dv2 - dv1 * du2).abs() * texPixels;
            screenArea += area * pixelScale;
          }
        }
      }
      if (screenArea > 0 && textureArea.isFinite) {
        final density = math.sqrt(textureArea / screenArea);
        final original = sourceImage;
        for (final level in levels) {
          if (level.width < original.width &&
              level.height < original.height &&
              level.width * original.height == level.height * original.width &&
              level.width <= sampledImage.width &&
              level.width * density + 1e-6 >= original.width &&
              level.height * density + 1e-6 >= original.height) {
            sampledImage = level;
          }
        }
      }
    }
    final positions = Float32List(vertexCount * 2);
    final textureCoordinates = Float32List(vertexCount * 2);
    final colors = Int32List(vertexCount)..fillRange(0, vertexCount, first.color);
    final imgW = sampledImage.width.toDouble();
    final imgH = sampledImage.height.toDouble();
    var out = 0;
    for (var opIdx = start; opIdx < end; opIdx++) {
      final op = ops[opIdx] as PocketTextureTriangleOp;
      final g = op.packedGeometry;
      if (g != null) {
        positions[out] = g[0];
        positions[out + 1] = g[1];
        positions[out + 2] = g[2];
        positions[out + 3] = g[3];
        positions[out + 4] = g[4];
        positions[out + 5] = g[5];
        textureCoordinates[out] = g[6] * imgW;
        textureCoordinates[out + 1] = g[7] * imgH;
        textureCoordinates[out + 2] = g[8] * imgW;
        textureCoordinates[out + 3] = g[9] * imgH;
        textureCoordinates[out + 4] = g[10] * imgW;
        textureCoordinates[out + 5] = g[11] * imgH;
        out += 6;
      } else {
        final pts = op.points;
        final uvs = op.uvs;
        for (var vertex = 0; vertex < pts.length; vertex++) {
          final point = pts[vertex];
          positions[out] = point.x;
          positions[out + 1] = point.y;
          textureCoordinates[out] = uvs[vertex * 2] * imgW;
          textureCoordinates[out + 1] = uvs[vertex * 2 + 1] * imgH;
          out += 2;
        }
      }
    }
    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      colors: colors,
      textureCoordinates: textureCoordinates,
    );
    try {
      final shader = ui.ImageShader(
        sampledImage,
        first.repeatTexture ? TileMode.repeated : TileMode.clamp,
        first.repeatTexture ? TileMode.repeated : TileMode.clamp,
        _identityMatrix,
      );
      try {
        final paint = Paint()
          ..shader = shader
          ..filterQuality = (imageLinear[first.asset] ?? true)
              ? FilterQuality.medium
              : FilterQuality.none;
        if (layer != null) paint.colorFilter = _meshTintFilter(layer);
        // Active scissor clip for `first.clip` is already synchronized by caller.
        canvas.drawVertices(vertices, BlendMode.modulate, paint);
        textureTriangleBatchDrawCount++;
      } finally {
        shader.dispose();
      }
    } finally {
      vertices.dispose();
    }
    return end;
  }

  /// Canvas blocks are full-size Stack siblings so retained layers can keep
  /// their original DrawOps order. A full-size CustomPaint is otherwise a
  /// full-size hit target too, which hides a focused host surface that is
  /// painted before a sparse root overlay (the mini-app close control is one
  /// such overlay). Restrict hit testing to the actual painted op bounds and
  /// let Flutter continue its Stack walk for uncovered points.
  @override
  bool hitTest(Offset position) {
    if (width <= 0 || height <= 0) return false;
    final rendered = renderedSize;
    final scaleX = rendered == null ? 1.0 : rendered.width / width;
    final scaleY = rendered == null ? 1.0 : rendered.height / height;
    if (!scaleX.isFinite || !scaleY.isFinite || scaleX <= 0 || scaleY <= 0) {
      return false;
    }
    final logical = Offset(position.dx / scaleX, position.dy / scaleY);
    final tracker = _PocketRoundedClipTracker(
      viewportRect: Rect.fromLTWH(0, 0, width, height),
      initialScopes: initialRoundedClips,
    );
    final pointRect = Rect.fromLTWH(logical.dx, logical.dy, 0.01, 0.01);
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      final rrects = tracker.beforeOp(ops, i, targetBoundsOverride: pointRect);
      final insideRounded = rrects.every((r) => r.contains(logical));
      tracker.afterOp(ops, i);
      if (insideRounded && _pocketOpPaintsAt(op, logical)) {
        return true;
      }
    }
    return false;
  }

  @override
  bool shouldRepaint(PocketCanvasPainter oldDelegate) {
    // Structural comparison already covers all painted fields and can stop
    // at the first changed op. A full-block hash before it duplicates work.
    return !_pocketCanvasEquals(oldDelegate, this);
  }
}

