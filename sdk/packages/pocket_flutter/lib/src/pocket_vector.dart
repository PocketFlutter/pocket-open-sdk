import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

enum PocketVectorRenderMode {
  directPath,
  cachedPicture,
  autoRasterCache,
}

enum PocketVectorFit {
  contain,
  cover,
  fill,
}

PocketVectorFit pocketVectorFitFromWire(String? value) {
  switch (value) {
    case 'cover':
      return PocketVectorFit.cover;
    case 'fill':
      return PocketVectorFit.fill;
    case 'contain':
    default:
      return PocketVectorFit.contain;
  }
}

enum _PvecPaintKind {
  fill,
  stroke,
}

enum _PvecColorMode {
  fixed,
  currentColor,
  linearGradient,
}

ui.Color abgrToColor(int abgr) {
  return ui.Color(
    ((abgr & 0xff00ff00) |
            ((abgr & 0xff) << 16) |
            ((abgr >> 16) & 0xff)) &
        0xffffffff,
  );
}

ui.Color _applyOpacityByte(ui.Color color, int opacityByte) {
  if (opacityByte >= 255) {
    return color;
  }
  if (opacityByte <= 0) {
    return color.withAlpha(0);
  }
  final int baseAlpha = (color.value >> 24) & 0xff;
  final int combinedAlpha = ((baseAlpha * opacityByte + 127) ~/ 255).clamp(0, 255);
  return ui.Color((color.value & 0x00ffffff) | (combinedAlpha << 24));
}

final class _PvecLinearGradient {
  const _PvecLinearGradient({
    required this.objectBoundingBox,
    required this.tileMode,
    required this.x1,
    required this.y1,
    required this.x2,
    required this.y2,
    required this.stops,
    required this.colors,
  });

  final bool objectBoundingBox;
  final ui.TileMode tileMode;
  final double x1;
  final double y1;
  final double x2;
  final double y2;
  final List<double> stops;
  final List<ui.Color> colors;

  ui.Shader createShader(ui.Rect pathBounds, int opacityByte) {
    final ui.Offset from;
    final ui.Offset to;
    if (objectBoundingBox) {
      from = ui.Offset(
        pathBounds.left + x1 * pathBounds.width,
        pathBounds.top + y1 * pathBounds.height,
      );
      to = ui.Offset(
        pathBounds.left + x2 * pathBounds.width,
        pathBounds.top + y2 * pathBounds.height,
      );
    } else {
      from = ui.Offset(x1, y1);
      to = ui.Offset(x2, y2);
    }
    final List<ui.Color> effectiveColors = opacityByte >= 255
        ? colors
        : colors
            .map((ui.Color c) => _applyOpacityByte(c, opacityByte))
            .toList(growable: false);
    return ui.Gradient.linear(
      from,
      to,
      effectiveColors,
      stops,
      tileMode,
    );
  }
}

final class _PvecPaint {
  const _PvecPaint({
    required this.kind,
    required this.colorMode,
    required this.fillType,
    required this.strokeCap,
    required this.strokeJoin,
    required this.fixedColor,
    required this.gradIndex,
    required this.opacityByte,
    required this.strokeWidth,
    required this.miterLimit,
    required this.dashOffset,
    required this.dashArray,
  });

  final _PvecPaintKind kind;
  final _PvecColorMode colorMode;
  final ui.PathFillType fillType;
  final ui.StrokeCap strokeCap;
  final ui.StrokeJoin strokeJoin;
  final ui.Color fixedColor;
  final int gradIndex;
  final int opacityByte;
  final double strokeWidth;
  final double miterLimit;
  final double dashOffset;
  final Float32List dashArray;

  bool get isDashed => kind == _PvecPaintKind.stroke && dashArray.isNotEmpty;

  ui.Paint buildPaint({
    required List<_PvecLinearGradient> gradients,
    required ui.Rect pathBounds,
    required int? tintColor,
  }) {
    final ui.Paint paint = ui.Paint()..isAntiAlias = true;
    if (kind == _PvecPaintKind.stroke) {
      paint
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = strokeCap
        ..strokeJoin = strokeJoin
        ..strokeMiterLimit = miterLimit;
    } else {
      paint.style = ui.PaintingStyle.fill;
    }

    switch (colorMode) {
      case _PvecColorMode.fixed:
        paint.color = _applyOpacityByte(fixedColor, opacityByte);
        break;
      case _PvecColorMode.currentColor:
        final ui.Color base =
            tintColor != null ? ui.Color(tintColor) : fixedColor;
        paint.color = _applyOpacityByte(base, opacityByte);
        break;
      case _PvecColorMode.linearGradient:
        if (gradIndex >= 0 && gradIndex < gradients.length) {
          paint.color = const ui.Color(0xffffffff);
          paint.shader =
              gradients[gradIndex].createShader(pathBounds, opacityByte);
        } else {
          paint.color = _applyOpacityByte(fixedColor, opacityByte);
        }
        break;
    }
    return paint;
  }
}

final class _PvecDrawPath {
  const _PvecDrawPath({
    required this.paintIndex,
    required this.drawPath,
    required this.bounds,
    this.staticPaint,
  });

  final int paintIndex;
  final ui.Path drawPath;
  final ui.Rect bounds;
  final ui.Paint? staticPaint;
}

ui.Path _buildDashedPath(
  ui.Path source,
  Float32List dashArray,
  double dashOffset,
) {
  if (dashArray.isEmpty) {
    return source;
  }
  double totalDashLength = 0;
  for (int i = 0; i < dashArray.length; i++) {
    final double d = dashArray[i];
    if (d > 0 && d.isFinite) {
      totalDashLength += d;
    }
  }
  if (totalDashLength <= 0) {
    return source;
  }

  final int intervalCount =
      dashArray.length.isOdd ? dashArray.length * 2 : dashArray.length;
  final double cycleLength =
      dashArray.length.isOdd ? totalDashLength * 2 : totalDashLength;

  double normalizedOffset = dashOffset.isFinite ? dashOffset % cycleLength : 0.0;
  if (normalizedOffset < 0) {
    normalizedOffset += cycleLength;
  }

  final ui.Path dest = ui.Path();
  for (final ui.PathMetric metric in source.computeMetrics()) {
    final double length = metric.length;
    if (length <= 0) {
      continue;
    }
    double distance = -normalizedOffset;
    int index = 0;
    while (distance < length) {
      final double segmentLength = dashArray[index % dashArray.length];
      final bool isDraw = (index & 1) == 0;
      index = (index + 1) % intervalCount;
      if (segmentLength <= 0 || !segmentLength.isFinite) {
        continue;
      }
      final double start = distance;
      final double end = distance + segmentLength;
      distance = end;
      if (isDraw && end > 0) {
        final double clampedStart = start < 0 ? 0.0 : start;
        final double clampedEnd = end > length ? length : end;
        if (clampedEnd > clampedStart) {
          dest.addPath(
            metric.extractPath(clampedStart, clampedEnd),
            ui.Offset.zero,
          );
        }
      }
    }
  }
  return dest;
}

final class PocketCompiledVector {
  PocketCompiledVector._({
    required this.viewWidth,
    required this.viewHeight,
    required this.hasCurrentColor,
    required List<_PvecLinearGradient> gradients,
    required List<_PvecPaint> paints,
    required List<_PvecDrawPath> paths,
  })  : _gradients = gradients,
        _paints = paints,
        _paths = paths;

  static const int magic = 0x43455650; // 'PVEC' little-endian
  static const int supportedVersion = 1;
  static const int _headerSize = 24;
  static const int _maxCachedPictures = 4;

  final double viewWidth;
  final double viewHeight;
  final bool hasCurrentColor;
  final List<_PvecLinearGradient> _gradients;
  final List<_PvecPaint> _paints;
  final List<_PvecDrawPath> _paths;
  final LinkedHashMap<int, ui.Picture> _pictureCache =
      LinkedHashMap<int, ui.Picture>();
  bool _disposed = false;

  static PocketCompiledVector decode(Uint8List bytes) {
    if (bytes.lengthInBytes < _headerSize) {
      throw const FormatException('PVEC buffer shorter than 24-byte header');
    }
    final ByteData data = ByteData.sublistView(bytes);
    int offset = 0;

    void requireBytes(int count) {
      if (offset + count > data.lengthInBytes) {
        throw FormatException(
          'PVEC buffer truncated at offset $offset (needed $count bytes, length ${data.lengthInBytes})',
        );
      }
    }

    final int fileMagic = data.getUint32(0, Endian.little);
    if (fileMagic != magic) {
      throw FormatException(
        'Invalid PVEC magic: 0x${fileMagic.toRadixString(16)}',
      );
    }
    final int version = data.getUint16(4, Endian.little);
    if (version != supportedVersion) {
      throw FormatException('Unsupported PVEC version: $version');
    }
    final int flags = data.getUint16(6, Endian.little);
    final bool quantizedI16 = (flags & 0x1) != 0;
    final bool hasCurrentColor = (flags & 0x2) != 0;

    final double viewW = data.getFloat32(8, Endian.little);
    final double viewH = data.getFloat32(12, Endian.little);
    if (!viewW.isFinite || !viewH.isFinite || viewW <= 0 || viewH <= 0) {
      throw FormatException('Invalid PVEC viewBox dimensions: $viewW x $viewH');
    }

    final int gradCount = data.getUint16(16, Endian.little);
    final int paintCount = data.getUint16(18, Endian.little);
    final int pathCount = data.getUint16(20, Endian.little);
    offset = _headerSize;

    final List<_PvecLinearGradient> gradients = <_PvecLinearGradient>[];
    for (int i = 0; i < gradCount; i++) {
      requireBytes(20);
      final int units = data.getUint8(offset);
      final int spread = data.getUint8(offset + 1);
      final int stopCount = data.getUint8(offset + 2);
      // offset + 3 is reserved
      final double x1 = data.getFloat32(offset + 4, Endian.little);
      final double y1 = data.getFloat32(offset + 8, Endian.little);
      final double x2 = data.getFloat32(offset + 12, Endian.little);
      final double y2 = data.getFloat32(offset + 16, Endian.little);
      offset += 20;

      requireBytes(stopCount * 8);
      final List<double> stops = List<double>.filled(stopCount, 0.0);
      final List<ui.Color> colors =
          List<ui.Color>.filled(stopCount, const ui.Color(0x00000000));
      for (int s = 0; s < stopCount; s++) {
        stops[s] = data.getFloat32(offset, Endian.little).clamp(0.0, 1.0);
        final int colorAbgr = data.getUint32(offset + 4, Endian.little);
        colors[s] = abgrToColor(colorAbgr);
        offset += 8;
      }

      final ui.TileMode tileMode;
      switch (spread) {
        case 1:
          tileMode = ui.TileMode.mirror;
          break;
        case 2:
          tileMode = ui.TileMode.repeated;
          break;
        case 0:
        default:
          tileMode = ui.TileMode.clamp;
          break;
      }

      gradients.add(
        _PvecLinearGradient(
          objectBoundingBox: units == 1,
          tileMode: tileMode,
          x1: x1,
          y1: y1,
          x2: x2,
          y2: y2,
          stops: stops,
          colors: colors,
        ),
      );
    }

    final List<_PvecPaint> paints = <_PvecPaint>[];
    for (int i = 0; i < paintCount; i++) {
      requireBytes(24);
      final int kindRaw = data.getUint8(offset);
      final int colorModeRaw = data.getUint8(offset + 1);
      final int fillRuleRaw = data.getUint8(offset + 2);
      final int capJoin = data.getUint8(offset + 3);
      final int colorAbgr = data.getUint32(offset + 4, Endian.little);
      final int gradIndex = data.getUint16(offset + 8, Endian.little);
      final int dashCount = data.getUint8(offset + 10);
      final int opacityByte = data.getUint8(offset + 11);
      final double strokeWidth = data.getFloat32(offset + 12, Endian.little);
      final double miterLimit = data.getFloat32(offset + 16, Endian.little);
      final double dashOffset = data.getFloat32(offset + 20, Endian.little);
      offset += 24;

      requireBytes(dashCount * 4);
      final Float32List dashArray = Float32List(dashCount);
      for (int d = 0; d < dashCount; d++) {
        dashArray[d] = data.getFloat32(offset, Endian.little);
        offset += 4;
      }

      final _PvecPaintKind kind =
          kindRaw == 1 ? _PvecPaintKind.stroke : _PvecPaintKind.fill;
      final _PvecColorMode colorMode;
      switch (colorModeRaw) {
        case 1:
          colorMode = _PvecColorMode.currentColor;
          break;
        case 2:
          colorMode = _PvecColorMode.linearGradient;
          break;
        case 0:
        default:
          colorMode = _PvecColorMode.fixed;
          break;
      }

      final ui.PathFillType fillType = fillRuleRaw == 1
          ? ui.PathFillType.evenOdd
          : ui.PathFillType.nonZero;

      final int capRaw = capJoin & 0x3;
      final ui.StrokeCap strokeCap;
      switch (capRaw) {
        case 1:
          strokeCap = ui.StrokeCap.round;
          break;
        case 2:
          strokeCap = ui.StrokeCap.square;
          break;
        case 0:
        default:
          strokeCap = ui.StrokeCap.butt;
          break;
      }

      final int joinRaw = (capJoin >> 2) & 0x3;
      final ui.StrokeJoin strokeJoin;
      switch (joinRaw) {
        case 1:
          strokeJoin = ui.StrokeJoin.round;
          break;
        case 2:
          strokeJoin = ui.StrokeJoin.bevel;
          break;
        case 0:
        default:
          strokeJoin = ui.StrokeJoin.miter;
          break;
      }

      paints.add(
        _PvecPaint(
          kind: kind,
          colorMode: colorMode,
          fillType: fillType,
          strokeCap: strokeCap,
          strokeJoin: strokeJoin,
          fixedColor: abgrToColor(colorAbgr),
          gradIndex: gradIndex,
          opacityByte: opacityByte,
          strokeWidth: strokeWidth,
          miterLimit: miterLimit,
          dashOffset: dashOffset,
          dashArray: dashArray,
        ),
      );
    }

    final double quantScale = math.max(viewW, viewH) / 16384.0;
    final List<_PvecDrawPath> paths = <_PvecDrawPath>[];

    for (int i = 0; i < pathCount; i++) {
      requireBytes(4);
      final int paintIndex = data.getUint16(offset, Endian.little);
      final int verbCount = data.getUint16(offset + 2, Endian.little);
      offset += 4;

      if (paintIndex >= paints.length) {
        throw FormatException(
          'PVEC path $i references out-of-range paintIndex $paintIndex (paintCount=${paints.length})',
        );
      }

      final int verbPad = (4 - (verbCount & 3)) & 3;
      requireBytes(verbCount + verbPad);
      final int verbsOffset = offset;
      int coordCount = 0;
      for (int v = 0; v < verbCount; v++) {
        final int verb = data.getUint8(verbsOffset + v);
        switch (verb) {
          case 0: // moveTo
          case 1: // lineTo
            coordCount += 2;
            break;
          case 2: // quadTo
            coordCount += 4;
            break;
          case 3: // cubicTo
            coordCount += 6;
            break;
          case 4: // close
            break;
          default:
            throw FormatException('Invalid PVEC path verb $verb in path $i');
        }
      }
      offset += verbCount + verbPad;

      final int coordBytes =
          quantizedI16 ? (coordCount * 2 + ((coordCount & 1) * 2)) : (coordCount * 4);
      requireBytes(coordBytes);
      int coordOffset = offset;

      double nextCoord() {
        if (quantizedI16) {
          final int raw = data.getInt16(coordOffset, Endian.little);
          coordOffset += 2;
          return raw * quantScale;
        } else {
          final double val = data.getFloat32(coordOffset, Endian.little);
          coordOffset += 4;
          return val;
        }
      }

      final _PvecPaint paintSpec = paints[paintIndex];
      final ui.Path rawPath = ui.Path()..fillType = paintSpec.fillType;

      for (int v = 0; v < verbCount; v++) {
        final int verb = data.getUint8(verbsOffset + v);
        switch (verb) {
          case 0:
            final double x = nextCoord();
            final double y = nextCoord();
            rawPath.moveTo(x, y);
            break;
          case 1:
            final double x = nextCoord();
            final double y = nextCoord();
            rawPath.lineTo(x, y);
            break;
          case 2:
            final double x1 = nextCoord();
            final double y1 = nextCoord();
            final double x2 = nextCoord();
            final double y2 = nextCoord();
            rawPath.quadraticBezierTo(x1, y1, x2, y2);
            break;
          case 3:
            final double x1 = nextCoord();
            final double y1 = nextCoord();
            final double x2 = nextCoord();
            final double y2 = nextCoord();
            final double x3 = nextCoord();
            final double y3 = nextCoord();
            rawPath.cubicTo(x1, y1, x2, y2, x3, y3);
            break;
          case 4:
            rawPath.close();
            break;
        }
      }
      offset += coordBytes;

      final ui.Rect bounds = rawPath.getBounds();
      final ui.Path drawPath = paintSpec.isDashed
          ? _buildDashedPath(rawPath, paintSpec.dashArray, paintSpec.dashOffset)
          : rawPath;
      final ui.Paint? staticPaint =
          paintSpec.colorMode == _PvecColorMode.currentColor
              ? null
              : paintSpec.buildPaint(
                  gradients: gradients,
                  pathBounds: bounds,
                  tintColor: null,
                );

      paths.add(
        _PvecDrawPath(
          paintIndex: paintIndex,
          drawPath: drawPath,
          bounds: bounds,
          staticPaint: staticPaint,
        ),
      );
    }

    return PocketCompiledVector._(
      viewWidth: viewW,
      viewHeight: viewH,
      hasCurrentColor: hasCurrentColor,
      gradients: gradients,
      paints: paints,
      paths: paths,
    );
  }

  static ({double dx, double dy, double sx, double sy}) computeFitTransform(
    ui.Size viewBox,
    ui.Rect dst,
    PocketVectorFit fit,
  ) {
    final double vw = viewBox.width;
    final double vh = viewBox.height;
    if (vw <= 0 || vh <= 0 || dst.width <= 0 || dst.height <= 0) {
      return (dx: dst.left, dy: dst.top, sx: 1.0, sy: 1.0);
    }
    switch (fit) {
      case PocketVectorFit.fill:
        return (
          dx: dst.left,
          dy: dst.top,
          sx: dst.width / vw,
          sy: dst.height / vh,
        );
      case PocketVectorFit.cover:
        final double scale = math.max(dst.width / vw, dst.height / vh);
        return (
          dx: dst.left + (dst.width - vw * scale) * 0.5,
          dy: dst.top + (dst.height - vh * scale) * 0.5,
          sx: scale,
          sy: scale,
        );
      case PocketVectorFit.contain:
        final double scale = math.min(dst.width / vw, dst.height / vh);
        return (
          dx: dst.left + (dst.width - vw * scale) * 0.5,
          dy: dst.top + (dst.height - vh * scale) * 0.5,
          sx: scale,
          sy: scale,
        );
    }
  }

  static Matrix4 fitTransform(
    ui.Size viewBox,
    ui.Rect dst,
    PocketVectorFit fit,
  ) {
    final ({double dx, double dy, double sx, double sy}) t =
        computeFitTransform(viewBox, dst, fit);
    return Matrix4.identity()
      ..translate(t.dx, t.dy)
      ..scale(t.sx, t.sy);
  }

  void _drawViewSpaceCommands(ui.Canvas canvas, int? tintColor) {
    for (int i = 0; i < _paths.length; i++) {
      final _PvecDrawPath entry = _paths[i];
      final ui.Paint paint = entry.staticPaint ??
          _paints[entry.paintIndex].buildPaint(
            gradients: _gradients,
            pathBounds: entry.bounds,
            tintColor: tintColor,
          );
      canvas.drawPath(entry.drawPath, paint);
    }
  }

  ui.Picture _resolvePicture(int? tintColor) {
    final int key = hasCurrentColor ? (tintColor ?? -1) : -1;
    final ui.Picture? existing = _pictureCache.remove(key);
    if (existing != null) {
      _pictureCache[key] = existing;
      return existing;
    }

    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final ui.Canvas pictureCanvas = ui.Canvas(
      recorder,
      ui.Rect.fromLTWH(0, 0, viewWidth, viewHeight),
    );
    _drawViewSpaceCommands(pictureCanvas, tintColor);
    final ui.Picture picture = recorder.endRecording();

    if (_pictureCache.length >= _maxCachedPictures) {
      final int oldestKey = _pictureCache.keys.first;
      final ui.Picture? evicted = _pictureCache.remove(oldestKey);
      evicted?.dispose();
    }
    _pictureCache[key] = picture;
    return picture;
  }

  void paintDirectPath(
    ui.Canvas canvas,
    ui.Rect dst, {
    int? tintColor,
    PocketVectorFit fit = PocketVectorFit.contain,
  }) {
    if (_disposed || dst.width <= 0 || dst.height <= 0) {
      return;
    }
    final ({double dx, double dy, double sx, double sy}) t =
        computeFitTransform(ui.Size(viewWidth, viewHeight), dst, fit);
    canvas.save();
    if (fit == PocketVectorFit.cover) {
      canvas.clipRect(dst);
    }
    canvas.translate(t.dx, t.dy);
    canvas.scale(t.sx, t.sy);
    canvas.clipRect(ui.Rect.fromLTWH(0, 0, viewWidth, viewHeight));
    _drawViewSpaceCommands(canvas, tintColor);
    canvas.restore();
  }

  void paintCachedPicture(
    ui.Canvas canvas,
    ui.Rect dst, {
    int? tintColor,
    PocketVectorFit fit = PocketVectorFit.contain,
  }) {
    if (_disposed || dst.width <= 0 || dst.height <= 0) {
      return;
    }
    final ui.Picture picture = _resolvePicture(tintColor);
    final ({double dx, double dy, double sx, double sy}) t =
        computeFitTransform(ui.Size(viewWidth, viewHeight), dst, fit);
    canvas.save();
    if (fit == PocketVectorFit.cover) {
      canvas.clipRect(dst);
    }
    canvas.translate(t.dx, t.dy);
    canvas.scale(t.sx, t.sy);
    canvas.clipRect(ui.Rect.fromLTWH(0, 0, viewWidth, viewHeight));
    canvas.drawPicture(picture);
    canvas.restore();
  }

  void paintVector(
    ui.Canvas canvas,
    ui.Rect dst, {
    int? tintColor,
    PocketVectorFit fit = PocketVectorFit.contain,
    PocketVectorRenderMode mode = PocketVectorRenderMode.cachedPicture,
  }) {
    switch (mode) {
      case PocketVectorRenderMode.directPath:
        paintDirectPath(canvas, dst, tintColor: tintColor, fit: fit);
        break;
      case PocketVectorRenderMode.cachedPicture:
      case PocketVectorRenderMode.autoRasterCache:
        paintCachedPicture(canvas, dst, tintColor: tintColor, fit: fit);
        break;
    }
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final ui.Picture picture in _pictureCache.values) {
      picture.dispose();
    }
    _pictureCache.clear();
  }
}

final class _RasterEntry {
  _RasterEntry({
    required this.asset,
    required this.image,
    required this.byteSize,
  });

  final String asset;
  final ui.Image image;
  final int byteSize;
}

final class PocketVectorCache {
  static const int maxRasterEntries = 256;
  static const int maxRasterBytes = 8 * 1024 * 1024;
  static const int maxSingleRasterDimension = 2048;

  final Map<String, PocketCompiledVector> _vectors =
      <String, PocketCompiledVector>{};
  final Map<String, int> _revisions = <String, int>{};
  final LinkedHashMap<String, _RasterEntry> _rasterLru =
      LinkedHashMap<String, _RasterEntry>();
  int _rasterBytes = 0;

  PocketCompiledVector? operator [](String asset) => _vectors[asset];

  Map<String, PocketCompiledVector> get entries =>
      UnmodifiableMapView<String, PocketCompiledVector>(_vectors);

  void upsert(String asset, int revision, Uint8List bytes) {
    final int? existingRev = _revisions[asset];
    if (existingRev != null &&
        existingRev == revision &&
        _vectors.containsKey(asset)) {
      return;
    }
    final PocketCompiledVector compiled = PocketCompiledVector.decode(bytes);
    final PocketCompiledVector? old = _vectors.remove(asset);
    old?.dispose();
    _evictRastersForAsset(asset);
    _vectors[asset] = compiled;
    _revisions[asset] = revision;
  }

  void release(Iterable<String> assets) {
    for (final String asset in assets) {
      final PocketCompiledVector? old = _vectors.remove(asset);
      old?.dispose();
      _revisions.remove(asset);
      _evictRastersForAsset(asset);
    }
  }

  /// Disposes and clears all cached compiled vectors and rasterized tiles
  /// without marking this cache unusable for future runtime generations.
  void clear() {
    for (final PocketCompiledVector vector in _vectors.values) {
      vector.dispose();
    }
    _vectors.clear();
    _revisions.clear();
    for (final _RasterEntry entry in _rasterLru.values) {
      entry.image.dispose();
    }
    _rasterLru.clear();
    _rasterBytes = 0;
  }

  void _evictRastersForAsset(String asset) {
    final List<String> keysToRemove = <String>[];
    for (final MapEntry<String, _RasterEntry> entry in _rasterLru.entries) {
      if (entry.value.asset == asset) {
        keysToRemove.add(entry.key);
      }
    }
    for (final String key in keysToRemove) {
      final _RasterEntry? removed = _rasterLru.remove(key);
      if (removed != null) {
        _rasterBytes -= removed.byteSize;
        removed.image.dispose();
      }
    }
  }

  ui.Image? resolveRasterImage(
    String asset,
    PocketCompiledVector vector,
    double logicalW,
    double logicalH,
    double dpr,
    int? tintColor, {
    PocketVectorFit fit = PocketVectorFit.contain,
  }) {
    if (logicalW <= 0 ||
        logicalH <= 0 ||
        !logicalW.isFinite ||
        !logicalH.isFinite) {
      return null;
    }
    final double effectiveDpr = (dpr.isFinite && dpr > 0) ? dpr : 1.0;
    final int qW = math.max(1, (logicalW * effectiveDpr * 16.0).round());
    final int qH = math.max(1, (logicalH * effectiveDpr * 16.0).round());
    final double quantW = qW / 16.0;
    final double quantH = qH / 16.0;
    final int pixelW = quantW.ceil();
    final int pixelH = quantH.ceil();
    if (pixelW <= 0 ||
        pixelH <= 0 ||
        pixelW > maxSingleRasterDimension ||
        pixelH > maxSingleRasterDimension) {
      return null;
    }
    final int byteSize = pixelW * pixelH * 4;
    if (byteSize > maxRasterBytes) {
      return null;
    }

    final int revision = _revisions[asset] ?? 0;
    final int effectiveTint = vector.hasCurrentColor ? (tintColor ?? -1) : -1;
    final String cacheKey =
        '$asset@$revision:${qW}x$qH:$effectiveTint:${fit.index}';

    final _RasterEntry? hit = _rasterLru.remove(cacheKey);
    if (hit != null) {
      _rasterLru[cacheKey] = hit;
      return hit.image;
    }

    ui.Picture? picture;
    try {
      final ui.PictureRecorder recorder = ui.PictureRecorder();
      final ui.Rect clipRect =
          ui.Rect.fromLTWH(0, 0, pixelW.toDouble(), pixelH.toDouble());
      final ui.Rect targetRect = ui.Rect.fromLTWH(0, 0, quantW, quantH);
      final ui.Canvas pictureCanvas = ui.Canvas(recorder, clipRect);
      vector.paintDirectPath(
        pictureCanvas,
        targetRect,
        tintColor: tintColor,
        fit: fit,
      );
      picture = recorder.endRecording();
      final ui.Image image = picture.toImageSync(pixelW, pixelH);

      while ((_rasterLru.length >= maxRasterEntries ||
              _rasterBytes + byteSize > maxRasterBytes) &&
          _rasterLru.isNotEmpty) {
        final String oldestKey = _rasterLru.keys.first;
        final _RasterEntry? evicted = _rasterLru.remove(oldestKey);
        if (evicted != null) {
          _rasterBytes -= evicted.byteSize;
          evicted.image.dispose();
        }
      }

      _rasterLru[cacheKey] = _RasterEntry(
        asset: asset,
        image: image,
        byteSize: byteSize,
      );
      _rasterBytes += byteSize;
      return image;
    } catch (_) {
      return null;
    } finally {
      picture?.dispose();
    }
  }

  void paintOp(
    ui.Canvas canvas,
    ui.Rect dst,
    String asset,
    PocketCompiledVector vector, {
    int? tintColor,
    PocketVectorFit fit = PocketVectorFit.contain,
    PocketVectorRenderMode mode = PocketVectorRenderMode.cachedPicture,
    double devicePixelRatio = 1.0,
  }) {
    if (dst.width <= 0 || dst.height <= 0) {
      return;
    }
    if (mode == PocketVectorRenderMode.autoRasterCache) {
      final ui.Image? raster = resolveRasterImage(
        asset,
        vector,
        dst.width,
        dst.height,
        devicePixelRatio,
        tintColor,
        fit: fit,
      );
      if (raster != null) {
        final double effectiveDpr =
            (devicePixelRatio.isFinite && devicePixelRatio > 0)
                ? devicePixelRatio
                : 1.0;
        final double quantW =
            math.max(1, (dst.width * effectiveDpr * 16.0).round()) / 16.0;
        final double quantH =
            math.max(1, (dst.height * effectiveDpr * 16.0).round()) / 16.0;
        final ui.Rect src = ui.Rect.fromLTWH(
          0,
          0,
          quantW.clamp(0.0, raster.width.toDouble()),
          quantH.clamp(0.0, raster.height.toDouble()),
        );
        final ui.Paint imagePaint = ui.Paint()
          ..isAntiAlias = true
          ..filterQuality = ui.FilterQuality.low;
        canvas.drawImageRect(raster, src, dst, imagePaint);
        return;
      }
    }
    vector.paintVector(
      canvas,
      dst,
      tintColor: tintColor,
      fit: fit,
      mode: mode,
    );
  }

  void dispose() {
    for (final PocketCompiledVector vector in _vectors.values) {
      vector.dispose();
    }
    _vectors.clear();
    _revisions.clear();
    for (final _RasterEntry entry in _rasterLru.values) {
      entry.image.dispose();
    }
    _rasterLru.clear();
    _rasterBytes = 0;
  }
}
