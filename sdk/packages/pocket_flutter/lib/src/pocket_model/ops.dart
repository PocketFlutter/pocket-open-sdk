part of '../pocket_model.dart';

class PocketRectOp extends PocketOp {
  const PocketRectOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.color,
    super.clip,
  });

  final int color;
}

class PocketRoundedOp extends PocketOp {
  const PocketRoundedOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.color,
    required this.radius,
    this.borderWidth = 0,
    super.clip,
  });

  final int color;
  final double radius;

  /// Zero paints a fill; a positive width paints an inward hollow ring.
  /// The painter clamps it to half the shortest side.
  final double borderWidth;
}

/// A screen-space stroked arc. Angles are degrees from 12 o'clock, with
/// positive sweeps moving clockwise; full sweeps are closed rings.
class PocketArcOp extends PocketOp {
  const PocketArcOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.color,
    required this.radius,
    required this.strokeWidth,
    required this.startAngle,
    required this.sweepAngle,
    super.clip,
  });

  final int color;

  /// Radius to the stroke centerline, in logical screen pixels.
  final double radius;

  final double strokeWidth;
  final double startAngle;
  final double sweepAngle;
}

class PocketGradientOp extends PocketOp {
  const PocketGradientOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.fromColor,
    required this.toColor,
    required this.direction,
    super.clip,
  });

  final int fromColor;
  final int toColor;
  final int direction;
}

class PocketRoundedGradientOp extends PocketOp {
  const PocketRoundedGradientOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.radius,
    required this.fromColor,
    required this.toColor,
    required this.direction,
    this.viaColor,
    this.viaPosition,
    super.clip,
  });

  final double radius;
  final int fromColor;
  final int toColor;
  final int direction;
  final int? viaColor;
  final double? viaPosition;
}

class PocketPoint {
  const PocketPoint({required this.x, required this.y});

  factory PocketPoint.fromJson(Object? value) {
    if (value is! Map) {
      throw const FormatException('Pocket triangle point must be an object');
    }
    final json = Map<String, dynamic>.from(value);
    return PocketPoint(x: _number(json['x']), y: _number(json['y']));
  }

  final double x;
  final double y;
}

class PocketTriangleOp extends PocketOp {
  const PocketTriangleOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required List<PocketPoint> points,
    required List<int> colors,
    super.clip,
  }) : _points = points,
       _colors = colors,
       packedPoints = null,
       packedColors = null;

  const PocketTriangleOp._packed({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required Float32List this.packedPoints,
    required Int32List this.packedColors,
    super.clip,
  }) : _points = null,
       _colors = null;

  final List<PocketPoint>? _points;
  final List<int>? _colors;

  /// Optional flat `[x0, y0, x1, y1, x2, y2]` coordinates populated by PFB1.
  final Float32List? packedPoints;

  /// Optional flat `[c0, c1, c2]` ARGB colors populated by PFB1.
  final Int32List? packedColors;

  List<PocketPoint> get points {
    final existing = _points;
    if (existing != null) return existing;
    final raw = packedPoints!;
    return List<PocketPoint>.unmodifiable(<PocketPoint>[
      PocketPoint(x: raw[0], y: raw[1]),
      PocketPoint(x: raw[2], y: raw[3]),
      PocketPoint(x: raw[4], y: raw[5]),
    ]);
  }

  List<int> get colors {
    final existing = _colors;
    if (existing != null) return existing;
    final raw = packedColors!;
    return List<int>.unmodifiable(<int>[
      raw[0] & 0xffffffff,
      raw[1] & 0xffffffff,
      raw[2] & 0xffffffff,
    ]);
  }
}

class PocketTextureTriangleOp extends PocketOp {
  const PocketTextureTriangleOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.asset,
    required this.color,
    required List<PocketPoint> points,
    required List<double> uvs,
    this.repeatTexture = false,
    super.clip,
  }) : _points = points,
       _uvs = uvs,
       packedGeometry = null;

  const PocketTextureTriangleOp._packed({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.asset,
    required this.color,
    required Float32List this.packedGeometry,
    this.repeatTexture = false,
    super.clip,
  }) : _points = null,
       _uvs = null;

  final String asset;
  final int color;
  final List<PocketPoint>? _points;
  final List<double>? _uvs;

  /// Flat 12-float slice `[x0, y0, x1, y1, x2, y2, u0, v0, u1, v1, u2, v2]`
  /// decoded directly from PFB1 without boxing intermediate objects.
  final Float32List? packedGeometry;
  final bool repeatTexture;

  int get vertexCount {
    if (packedGeometry != null) return 3;
    return _points!.length;
  }

  List<PocketPoint> get points {
    final existing = _points;
    if (existing != null) return existing;
    final g = packedGeometry!;
    return List<PocketPoint>.unmodifiable(<PocketPoint>[
      PocketPoint(x: g[0], y: g[1]),
      PocketPoint(x: g[2], y: g[3]),
      PocketPoint(x: g[4], y: g[5]),
    ]);
  }

  List<double> get uvs {
    final existing = _uvs;
    if (existing != null) return existing;
    final g = packedGeometry!;
    return List<double>.unmodifiable(<double>[
      g[6],
      g[7],
      g[8],
      g[9],
      g[10],
      g[11],
    ]);
  }
}

/// Begins an isolated Live2D mesh group. RGB tints apply to its target meshes;
/// blend is one of 0 normal, 1 add, 2 multiply or 3 screen.
class PocketMeshLayerBeginOp extends PocketOp {
  const PocketMeshLayerBeginOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.blend,
    required this.multiplyRgb,
    required this.screenRgb,
    super.clip,
  });

  final int blend;
  final List<double> multiplyRgb;
  final List<double> screenRgb;
}

/// Starts a mask pass composited onto the active mesh layer.
class PocketMeshMaskBeginOp extends PocketOp {
  const PocketMeshMaskBeginOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.inverted,
    super.clip,
  });

  final bool inverted;
}

/// Closes the optional mask pass and its enclosing mesh layer.
class PocketMeshLayerRestoreOp extends PocketOp {
  const PocketMeshLayerRestoreOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    super.clip,
  });
}

class PocketTextOp extends PocketOp {
  const PocketTextOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.text,
    required this.size,
    required this.color,
    this.fontSlot,
    this.align = 0,
    this.tracking = 0.0,
    this.affine,
    super.clip,
  });

  final String text;
  final double size;
  final int color;
  final int? fontSlot;

  /// PocketJS TextAlign: 0 left, 1 center, 2 right; never rewrap native lines.
  final int align;

  /// Additional per-glyph tracking in logical pixels.
  final double tracking;

  /// Optional 2x2 linear transform `[a, b, c, d]` anchored at `(x, y)`.
  final List<double>? affine;
}

class PocketImageOp extends PocketOp {
  const PocketImageOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.asset,
    this.uv,
    this.tint,
    super.clip,
  });

  final String asset;
  final List<double>? uv;

  /// Optional ARGB modulation supplied by the native TEX_QUAD adapter's
  /// canonical `color` field. A null tint preserves the unmodulated path.
  final int? tint;
}

class PocketVectorOp extends PocketOp {
  const PocketVectorOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.asset,
    this.fit = 'contain',
    this.tint,
    super.clip,
  });

  final String asset;
  final String fit;
  final int? tint;
}

class PocketVideoOp extends PocketOp {
  const PocketVideoOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    required this.id,
    required this.asset,
    required this.autoplay,
    this.fit = 'cover',
    super.clip,
  });

  final String id;
  final String asset;
  final bool autoplay;

  /// Flutter texture fitting policy. Native SURFACE_QUAD records carry the
  /// canonical host metadata when available; older hosts default to `cover`.
  final String fit;
}


class PocketHostSurfaceOp extends PocketOp {
  const PocketHostSurfaceOp({
    required super.x,
    required super.y,
    required super.width,
    required super.height,
    super.clip,
    required this.id,
    required this.kind,
    required this.parameters,
    this.surfaceHandle = 0,
    this.focused = false,
  });
  final int surfaceHandle;
  final bool focused;
  final String id;
  final String kind;
  final Map<String, dynamic> parameters;
}
