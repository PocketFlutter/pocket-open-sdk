part of 'pocket_view.dart';

double _surfaceNumber(
  Map<String, dynamic> values,
  String key,
  double fallback,
  double minimum,
  double maximum,
) {
  final value = values[key];
  return value is num && value.isFinite
      ? value.toDouble().clamp(minimum, maximum)
      : fallback;
}

/// Assigns one shared backdrop capture ([BackdropKey]) to consecutive glass
/// surfaces whose sampling region is untouched since that capture.
///
/// Without a key, every `BackdropFilter` ends the render pass and snapshots
/// the scene again, so N glass controls cost N full backdrop copies per frame.
/// A shared key lets the engine capture once for the group. A member may join
/// only when nothing painted after the group's capture (canvas ops, other
/// surfaces, or earlier members) intersects the area it samples; otherwise it
/// starts a new group, so the output is identical to unshared capture.
final class _PocketBackdropGrouper {
  _PocketBackdropGrouper(this._keys, this._viewport);

  /// Retained across frames so stable groups keep stable keys.
  final List<BackdropKey> _keys;
  final Rect _viewport;
  final List<Rect> _dirty = <Rect>[];
  int _group = -1;

  int get groupCount => _group + 1;

  /// Record pixels painted in draw order after the open group's capture.
  void paint(PocketOp op) {
    if (_group < 0) return;
    _dirty.add(_paintBounds(op));
  }

  BackdropKey glass(PocketHostSurfaceOp op) {
    final sample = _sampleRegion(op);
    final reuse =
        _group >= 0 && !_dirty.any((painted) => painted.overlaps(sample));
    if (!reuse) {
      _group += 1;
      if (_group == _keys.length) _keys.add(BackdropKey());
      _dirty.clear();
    }
    // This member's own output is part of later members' backdrop.
    _dirty.add(_paintBounds(op));
    return _keys[_group];
  }

  Rect _paintBounds(PocketOp op) {
    final bounded =
        op is PocketRectOp ||
        op is PocketRoundedOp ||
        op is PocketArcOp ||
        op is PocketGradientOp ||
        op is PocketRoundedGradientOp ||
        op is PocketTextOp ||
        op is PocketImageOp ||
        op is PocketVideoOp ||
        op is PocketHostSurfaceOp;
    if (!bounded || !(op.width > 0) || !(op.height > 0)) return _viewport;
    // Anti-aliasing, borders and glyph overhang can bleed past the box.
    var rect = Rect.fromLTWH(op.x, op.y, op.width, op.height).inflate(4);
    final clip = op.clip;
    if (clip != null) {
      rect = rect.intersect(
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      );
    }
    return rect;
  }

  /// The furthest the optical shader reads from its quad: refracted ray
  /// length, frost radius, local pull, warp and ripple. Mirrors the Web
  /// Preview's capture ROI so both hosts reason about the same samples.
  Rect _sampleRegion(PocketHostSurfaceOp op) {
    final p = op.parameters;
    final bounds = Rect.fromLTWH(op.x, op.y, op.width, op.height);
    if (p['effect'] == 'blur') {
      return bounds.inflate(_surfaceNumber(p, 'blur', 5, 0, 20) * 3 + 2);
    }
    if (p['effect'] == 'gradientBlur') {
      return bounds.inflate(_surfaceNumber(p, 'blur', 12, 0, 24) * 3 + 2);
    }
    final edge = _surfaceNumber(p, 'edgeIntensity', .015, 0, .2);
    final rim = _surfaceNumber(p, 'rimIntensity', .05, 0, .3);
    final base = _surfaceNumber(p, 'baseIntensity', .01, 0, .1);
    final corner = _surfaceNumber(p, 'cornerBoost', .02, 0, .5);
    final ripple = _surfaceNumber(p, 'rippleEffect', .08, 0, 1);
    final blur = _surfaceNumber(p, 'blur', 5, 0, 20);
    final variant = switch (p['material']) {
      'regular' => 1,
      'clear' => 2,
      _ => 0,
    };
    final press = p['pressed'] == true ? 1.18 : 1.0;
    final materialStrength = _surfaceNumber(p, 'materialStrength', 0, 0, 1);
    final thickBoost = variant == 0
        ? 0.0
        : ((materialStrength - 0.30) * 1.4).clamp(0.0, 0.35);
    final baseLensThickness =
        (variant == 2 ? 11.0 : 14.0) + thickBoost * 11.5;
    final thickness = variant == 0
        ? (24 + edge * 340 + rim * 130) * (1 + corner * 2) * press
        : (baseLensThickness + edge * 95 + rim * 42) *
              (1 + corner * .85) *
              (variant == 2 ? .84 : 1) *
              press;
    final reflectionOffset = variant == 2 ? 16.0 : 18.0;
    final extent = math.max(op.width, op.height);
    final halo =
        (variant == 0
            ? thickness + blur * 3
            : math.max(reflectionOffset, 16.0) + blur * 2.2 + 16) +
        extent *
            (p['warp'] == true
                ? (variant == 0 ? .045 + base * 1.8 : .012 + base * .4)
                : 0) /
            2 +
        math.max(_viewport.width, _viewport.height) * ripple * .004 +
        2;
    return bounds.inflate(halo.ceilToDouble());
  }
}

/// One generic optical compositor surface. Recipes and geometry live in JS;
/// Flutter supplies backdrop sampling and the original optical shader math.
final class _PocketGlassFilter extends StatefulWidget {
  const _PocketGlassFilter({
    super.key,
    required this.parameters,
    required this.geometry,
    required this.surfaceSize,
    required this.scale,
    this.backdropKey,
  });
  final Map<String, dynamic> parameters;

  /// Shared capture assigned by [_PocketBackdropGrouper]; `null` captures alone.
  final BackdropKey? backdropKey;
  final Rect geometry;
  final Size surfaceSize;
  final double scale;

  @override
  State<_PocketGlassFilter> createState() => _PocketGlassFilterState();
}

final class _PocketGlassFilterState extends State<_PocketGlassFilter> {
  static Future<ui.FragmentProgram>? _program;
  static Future<ui.FragmentProgram>? _progressiveProgram;
  static ui.FragmentProgram? _readyProgressiveProgram;
  Future<void>? _shaderLoad;
  ui.FragmentShader? _shader;
  bool _failed = false;
  Future<void>? _progressiveShaderLoad;
  ui.FragmentShader? _progressiveHorizontal;
  ui.FragmentShader? _progressiveVertical;

  @override
  void initState() {
    super.initState();
    _ensureShader();
  }

  @override
  void didUpdateWidget(_PocketGlassFilter oldWidget) {
    super.didUpdateWidget(oldWidget);
    _ensureShader();
  }

  void _ensureShader() {
    if (widget.parameters['effect'] == 'gradientBlur') {
      if (ui.ImageFilter.isShaderFilterSupported &&
          _progressiveShaderLoad == null &&
          _hasProgressiveBlur) {
        _progressiveShaderLoad = _loadProgressive();
      }
      return;
    }
    if (widget.parameters['effect'] != 'blur' &&
        ui.ImageFilter.isShaderFilterSupported &&
        _shaderLoad == null) {
      _shaderLoad = _load();
    }
  }

  Future<void> _load() async {
    try {
      final program = await (_program ??= ui.FragmentProgram.fromAsset(
        'packages/pocket_flutter/shaders/liquid_glass.frag',
      ));
      if (!mounted) return;
      setState(() => _shader = program.fragmentShader());
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  bool get _hasProgressiveBlur =>
      _surfaceNumber(widget.parameters, 'blur', 12, 0, 24) > 0 &&
      _surfaceNumber(widget.parameters, 'opacity', 1, 0, 1) > 0;

  Future<void> _loadProgressive() async {
    try {
      final program = _readyProgressiveProgram ??=
          await (_progressiveProgram ??= _loadProgressiveProgram());
      if (!mounted) return;
      _progressiveHorizontal = program.fragmentShader();
      _progressiveVertical = program.fragmentShader();
      // Completion during a route slide only warms the shader cache.
      if (_hasProgressiveBlur) setState(() {});
    } catch (_) {
      // Retain the fallback when the shader cannot be loaded.
    }
  }

  static Future<ui.FragmentProgram> _loadProgressiveProgram() async {
    try {
      return await ui.FragmentProgram.fromAsset(
        'packages/pocket_flutter/shaders/progressive_blur.frag',
      );
    } catch (_) {
      return ui.FragmentProgram.fromAsset('shaders/progressive_blur.frag');
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _progressiveHorizontal?.dispose();
    _progressiveVertical?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.parameters;
    final opacity = _surfaceNumber(p, 'opacity', 1, 0, 1);
    final gradientBlur = p['effect'] == 'gradientBlur';
    if (gradientBlur) {
      if (opacity == 0) return const SizedBox.expand();
      final fadeBottom = p['fadeEdge'] == 'bottom';
      final gradSigma = _surfaceNumber(p, 'blur', 12, 0, 24) * widget.scale;
      final tintStrength = _surfaceNumber(p, 'tintStrength', 0.88, 0, 1);
      final tintBits = _surfaceNumber(
        p,
        'tintColor',
        0xfffafafa,
        0,
        0xffffffff,
      ).toInt();
      final tintColor = Color(tintBits);
      final fadeToColor = p['fadeToColor'];
      final fadeColor = fadeToColor is num && fadeToColor.isFinite
          ? Color(fadeToColor.toInt()).withValues(alpha: 1)
          : null;
      final tintLayers = [
        _progressiveTint(tintColor, tintStrength * opacity, fadeBottom),
        if (fadeColor != null)
          _progressiveTint(fadeColor, opacity, fadeBottom, fullFade: true),
      ];
      final horizontal = _progressiveHorizontal;
      final vertical = _progressiveVertical;
      if (horizontal != null && vertical != null) {
        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (gradSigma > 0)
                BackdropFilter(
                  key: const ValueKey('pocket-glass-gradient-blur-shader'),
                  // Replace the sampled pixels inside the optical layer so
                  // translucent scene content keeps its alpha.
                  blendMode: BlendMode.src,
                  backdropGroupKey: widget.backdropKey,
                  filter: _progressiveFilter(
                    horizontal,
                    vertical,
                    widget.geometry,
                    View.of(context).devicePixelRatio,
                    gradSigma * opacity,
                    fadeBottom,
                    fadeStart: fadeColor != null ? 0.0 : 0.60,
                  ),
                  child: const SizedBox.expand(),
                ),
              ...tintLayers,
            ],
          ),
        );
      }
      // Use one Gaussian through the title band on Android. Fade only the
      // trailing band so there are no filter seams behind the controls.
      final isAndroid = defaultTargetPlatform == TargetPlatform.android;
      final stripWeights = isAndroid
          ? const <(int, double, double)>[
              (80, 0.70, 1.0),
              (4, 0.70, 0.82),
              (4, 0.70, 0.59),
              (4, 0.70, 0.36),
              (4, 0.70, 0.15),
              (4, 0.70, 0.04),
            ]
          : const <(int, double, double)>[
              (25, 1.0, 1.0),
              (25, 0.72, 0.78),
              (25, 0.42, 0.48),
              (25, 0.16, 0.20),
            ];
      ui.ImageFilter stripFilter(double blurFactor, double stripAlpha) {
        final blur = ui.ImageFilter.blur(
          sigmaX: gradSigma * blurFactor,
          sigmaY: gradSigma * blurFactor,
        );
        final alpha = stripAlpha * opacity;
        if (isAndroid && alpha == 1.0) return blur;
        return ui.ImageFilter.compose(
          outer: ui.ColorFilter.matrix(<double>[
            1,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            0,
            0,
            alpha,
            0,
          ]),
          inner: blur,
        );
      }

      final orderedStrips = fadeBottom
          ? stripWeights.reversed.toList(growable: false)
          : stripWeights;
      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (gradSigma > 0)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final (heightWeight, blurFactor, stripAlpha)
                      in orderedStrips)
                    Expanded(
                      flex: heightWeight,
                      child: ClipRect(
                        child: BackdropFilter(
                          backdropGroupKey: widget.backdropKey,
                          filter: stripFilter(blurFactor, stripAlpha),
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                ],
              ),
            ...tintLayers,
          ],
        ),
      );
    }
    final radius = _surfaceNumber(p, 'radius', 24, 0, 200) * widget.scale;
    final blur = _surfaceNumber(p, 'blur', 5, 0, 20);
    final sigma = blur * widget.scale;
    final plainBlur = p['effect'] == 'blur';
    final tint = _surfaceNumber(p, 'tintOpacity', .16, 0, 1);
    final materialStrength = _surfaceNumber(p, 'materialStrength', 0, 0, 1);
    final materialVariant = switch (p['material']) {
      'regular' => 1.0,
      'clear' => 2.0,
      _ => 0.0,
    };
    final materialBits = _surfaceNumber(
      p,
      'materialTint',
      0xfff2f2f7,
      0,
      0xffffffff,
    ).toInt();
    final materialColor = Color(materialBits);
    final deformation = p['deformation'] is Map
        ? Map<String, dynamic>.from(p['deformation'] as Map)
        : const <String, dynamic>{};
    // The interaction contract is intentionally local to this surface. JS
    // supplies the contact anchor relative to the glass centre and a bounded
    // logical-pixel offset; Flutter only forwards the immutable paint values.
    final deformationExtent = math.max(
      widget.geometry.width,
      widget.geometry.height,
    );
    final deformationAnchorX = _surfaceNumber(
      deformation,
      'anchorX',
      0,
      -deformationExtent,
      deformationExtent,
    );
    final deformationAnchorY = _surfaceNumber(
      deformation,
      'anchorY',
      0,
      -deformationExtent,
      deformationExtent,
    );
    final deformationOffsetX = _surfaceNumber(
      deformation,
      'offsetX',
      0,
      -12,
      12,
    );
    final deformationOffsetY = _surfaceNumber(
      deformation,
      'offsetY',
      0,
      -12,
      12,
    );
    final deformationRadius = _surfaceNumber(deformation, 'radius', 0, 0, 128);
    final magnification = _surfaceNumber(p, 'magnification', 1, 1, 1.35);
    final shape = p['shape'];
    final rounded = BorderRadius.circular(
      shape == 'pill' || shape == 'circle' ? 10000 : radius,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Modal blur samples the scene without the optical glass material's
        // tint, refraction or rim. JS supplies the animation progress.
        // A fully faded surface contributes no pixels; skip the backdrop
        // pass for both plain blur and optical glass crossfades.
        if (opacity == 0) return const SizedBox.expand();
        final shader = plainBlur ? null : _shader;
        ui.ImageFilter filter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
        );
        // The optical shader fades itself through `uOpacity`; plain blur and
        // the frosted glass fallback fade the filtered backdrop instead.
        if ((plainBlur || shader == null) && opacity < 1) {
          // Fade the filtered backdrop itself. An Opacity ancestor would put
          // BackdropFilter in an isolated layer and change what it samples.
          filter = ui.ImageFilter.compose(
            outer: ui.ColorFilter.matrix(<double>[
              1,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              0,
              1,
              0,
              0,
              0,
              0,
              0,
              opacity,
              0,
            ]),
            inner: filter,
          );
        }
        final cornerSmoothing = _surfaceNumber(p, 'cornerSmoothing', 0.6, 0, 1);
        final surfaceProfile = switch (p['surfaceProfile']) {
          'concave' => 1.0,
          'lip' => 2.0,
          _ => 0.0,
        };
        final ior = _surfaceNumber(p, 'ior', 1.50, 1.0, 2.4);
        final dispersion = p['dispersion'] is num && (p['dispersion'] as num).isFinite
            ? (p['dispersion'] as num).toDouble().clamp(0.0, 0.35)
            : -1.0;
        final lightAngleRaw = p['lightAngle'] ?? p['lightDirection'];
        final double lightDirX;
        final double lightDirY;
        if (lightAngleRaw is num && lightAngleRaw.isFinite) {
          final angle = lightAngleRaw.toDouble();
          lightDirX = math.cos(angle);
          lightDirY = math.sin(angle);
        } else {
          lightDirX = -0.70710678;
          lightDirY = -0.70710678;
        }
        final specularOpacity = p['specularOpacity'] is num && (p['specularOpacity'] as num).isFinite
            ? (p['specularOpacity'] as num).toDouble().clamp(0.0, 1.0)
            : -1.0;
        final companion = p['companion'] is Map
            ? Map<String, dynamic>.from(p['companion'] as Map)
            : const <String, dynamic>{};
        final companionSmoothing =
            _surfaceNumber(companion, 'smoothing', 0, 0, 64) * widget.scale;
        final companionHalfW =
            _surfaceNumber(companion, 'width', 0, 0, 2048) * 0.5 * widget.scale;
        final companionHalfH =
            _surfaceNumber(companion, 'height', 0, 0, 2048) * 0.5 * widget.scale;
        final companionOffsetX =
            _surfaceNumber(companion, 'offsetX', 0, -2048, 2048) * widget.scale;
        final companionOffsetY =
            _surfaceNumber(companion, 'offsetY', 0, -2048, 2048) * widget.scale;
        final hasCompanionBridge =
            companionSmoothing > 0.5 * widget.scale &&
            companionHalfW > 0.5 * widget.scale &&
            companionHalfH > 0.5 * widget.scale;
        final preBlurBackdrop =
            shader != null &&
            materialVariant >= 0.5 &&
            materialVariant < 1.5 &&
            blur > 0.5 &&
            deformationRadius <= 0.001 &&
            deformationOffsetX.abs() <= 0.001 &&
            deformationOffsetY.abs() <= 0.001 &&
            magnification <= 1.001 &&
            !hasCompanionBridge;
        if (shader != null) {
          final shaderBlur = preBlurBackdrop ? 0.0 : sigma;
          // First vec2 and sampler 0 are set by ImageFilter.shader itself.
          final values = <double>[
            widget.geometry.center.dx / widget.surfaceSize.width,
            widget.geometry.center.dy / widget.surfaceSize.height,
            widget.surfaceSize.width,
            widget.surfaceSize.height,
            widget.geometry.width / widget.surfaceSize.width,
            widget.geometry.height / widget.surfaceSize.height,
            radius / widget.surfaceSize.width,
            shape == 'circle'
                ? 2
                : shape == 'pill'
                ? 1
                : 0,
            _surfaceNumber(p, 'edgeIntensity', .015, 0, .2),
            _surfaceNumber(p, 'rimIntensity', .05, 0, .3),
            _surfaceNumber(p, 'baseIntensity', .01, 0, .1),
            tint,
            _surfaceNumber(p, 'cornerBoost', .02, 0, .5),
            _surfaceNumber(p, 'rippleEffect', .08, 0, 1),
            p['warp'] == true ? 1 : 0,
            p['pressed'] == true ? 1 : 0,
            shaderBlur,
            materialStrength,
            materialColor.r,
            materialColor.g,
            materialColor.b,
            materialVariant,
            deformationAnchorX,
            deformationAnchorY,
            deformationOffsetX,
            deformationOffsetY,
            deformationRadius,
            magnification,
            opacity,
            cornerSmoothing,
            surfaceProfile,
            ior,
            dispersion,
            lightDirX,
            lightDirY,
            specularOpacity,
            companionSmoothing,
            companionOffsetX,
            companionOffsetY,
            companionHalfW,
            companionHalfH,
          ];
          for (var i = 0; i < values.length; i++) {
            shader.setFloat(i + 2, values[i]);
          }
          final shaderFilter = ui.ImageFilter.shader(shader);
          final effectiveSigma = sigma * opacity;
          filter = preBlurBackdrop && effectiveSigma > 0.001
              ? ui.ImageFilter.compose(
                  outer: shaderFilter,
                  inner: ui.ImageFilter.blur(
                    sigmaX: effectiveSigma,
                    sigmaY: effectiveSigma,
                    tileMode: ui.TileMode.mirror,
                  ),
                )
              : shaderFilter;
        }
        final mode = plainBlur
            ? 'blur'
            : shader != null
            ? 'refractive'
            : _failed
            ? 'failed'
            : ui.ImageFilter.isShaderFilterSupported
            ? 'loading'
            : 'frosted';
        final opticalInset = _surfaceNumber(p, 'opticalInset', 0, 0, 64);
        final backdrop = BackdropFilter(
          key: ValueKey('pocket-glass-$mode'),
          backdropGroupKey: widget.backdropKey,
          filter: filter,
          child: DecoratedBox(
            // An unavailable shader retains real frost at the original shape.
            decoration: BoxDecoration(
              borderRadius: rounded,
              color: !plainBlur && shader == null
                  ? materialStrength > 0
                        ? materialColor.withValues(
                            alpha: materialStrength * opacity,
                          )
                        : Colors.white.withValues(alpha: tint * opacity)
                  : null,
              border: !plainBlur && shader == null
                  ? Border.all(
                      color: Colors.white.withValues(alpha: .4 * opacity),
                      width: .75,
                    )
                  : null,
            ),
            child: const SizedBox.expand(),
          ),
        );
        // The optical shader owns the original SDF silhouette and may paint
        // a local shoulder into the rectangular halo. Frost has no such SDF;
        // inset its rounded clip so fallback cannot enlarge the control.
        final useSquirclePreBlur =
            preBlurBackdrop && shape != 'pill' && shape != 'circle';
        final squircleBorder = useSquirclePreBlur
            ? _SquircleBorder(
                radius: radius,
                cornerSmoothing: cornerSmoothing,
              )
            : null;
        final preBlurShadows = <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.07 * opacity),
            blurRadius: 14 * widget.scale,
            offset: Offset(0, 3 * widget.scale),
          ),
        ];
        final surfaceChild =
            opticalInset > 0.001 && shader != null && !preBlurBackdrop
            ? ClipRect(child: backdrop)
            : Padding(
                padding: EdgeInsets.all(opticalInset * widget.scale),
                child: squircleBorder != null
                    ? DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: squircleBorder,
                          shadows: preBlurShadows,
                        ),
                        child: ClipPath(
                          clipper: ShapeBorderClipper(shape: squircleBorder),
                          child: backdrop,
                        ),
                      )
                    : preBlurBackdrop
                    ? DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: rounded,
                          boxShadow: preBlurShadows,
                        ),
                        child: ClipRRect(
                          borderRadius: rounded,
                          child: backdrop,
                        ),
                      )
                    : ClipRRect(borderRadius: rounded, child: backdrop),
              );
        return surfaceChild;
      },
    );
  }
}

/// Superellipse (`cornerSmoothing = 0.6`) border matching `sdSmoothRoundRect`
/// in `liquid_glass.frag` so hardware pre-blurred `rounded` cards keep their
/// continuous squircle corners and rim specular intact.
final class _SquircleBorder extends OutlinedBorder {
  const _SquircleBorder({
    required this.radius,
    this.cornerSmoothing = 0.6,
    super.side,
  });

  final double radius;
  final double cornerSmoothing;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  OutlinedBorder copyWith({BorderSide? side}) => _SquircleBorder(
    radius: radius,
    cornerSmoothing: cornerSmoothing,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => _SquircleBorder(
    radius: radius * t,
    cornerSmoothing: cornerSmoothing,
    side: side.scale(t),
  );

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final cornerLimit = math.min(rect.width, rect.height) * 0.5;
    final r = radius.clamp(0.0, cornerLimit);
    final maxSmoothingThatFits = r > 1e-4
        ? math.max(cornerLimit / r - 1.0, 0.0)
        : 0.0;
    final effectiveSmoothing = math.min(
      cornerSmoothing.clamp(0.0, 1.0),
      maxSmoothingThatFits,
    );
    if (r <= 1e-4 || effectiveSmoothing <= 1e-4) {
      return Path()
        ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(r)));
    }
    final exponent = 2.0 + effectiveSmoothing * (10.0 / 3.0);
    final power = 2.0 / exponent;
    const segments = 12;
    final path = Path();
    final trCx = rect.right - r;
    final trCy = rect.top + r;
    path.moveTo(trCx, rect.top);
    for (var i = 1; i <= segments; i++) {
      final t = (math.pi * 0.5) * i / segments;
      path.lineTo(
        trCx + r * math.pow(math.max(0.0, math.sin(t)), power),
        trCy - r * math.pow(math.max(0.0, math.cos(t)), power),
      );
    }
    final brCx = rect.right - r;
    final brCy = rect.bottom - r;
    path.lineTo(rect.right, brCy);
    for (var i = 1; i <= segments; i++) {
      final t = (math.pi * 0.5) * i / segments;
      path.lineTo(
        brCx + r * math.pow(math.max(0.0, math.cos(t)), power),
        brCy + r * math.pow(math.max(0.0, math.sin(t)), power),
      );
    }
    final blCx = rect.left + r;
    final blCy = rect.bottom - r;
    path.lineTo(blCx, rect.bottom);
    for (var i = 1; i <= segments; i++) {
      final t = (math.pi * 0.5) * i / segments;
      path.lineTo(
        blCx - r * math.pow(math.max(0.0, math.sin(t)), power),
        blCy + r * math.pow(math.max(0.0, math.cos(t)), power),
      );
    }
    final tlCx = rect.left + r;
    final tlCy = rect.top + r;
    path.lineTo(rect.left, tlCy);
    for (var i = 1; i <= segments; i++) {
      final t = (math.pi * 0.5) * i / segments;
      path.lineTo(
        tlCx - r * math.pow(math.max(0.0, math.cos(t)), power),
        tlCy - r * math.pow(math.max(0.0, math.sin(t)), power),
      );
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _SquircleBorder &&
          other.radius == radius &&
          other.cornerSmoothing == cornerSmoothing &&
          other.side == side;

  @override
  int get hashCode => Object.hash(radius, cornerSmoothing, side);
}

// Flutter's ProgressiveBlur sends the device-pixel rect in the backdrop's
// coordinate space. PocketView isolates this canvas in its own saveLayer, so
// its backdrop and bounds start at the guest origin even during a route slide.
ui.ImageFilter _progressiveFilter(
  ui.FragmentShader horizontal,
  ui.FragmentShader vertical,
  Rect guestRect,
  double pixelRatio,
  double sigma,
  bool fadeBottom, {
  required double fadeStart,
}) {
  void configurePass(ui.FragmentShader shader, double axis) {
    final uniforms = <double>[
      sigma * pixelRatio,
      fadeStart,
      fadeBottom ? 1 : 0,
      axis,
      guestRect.left * pixelRatio,
      guestRect.top * pixelRatio,
      guestRect.width * pixelRatio,
      guestRect.height * pixelRatio,
    ];
    for (var index = 0; index < uniforms.length; index++) {
      shader.setFloat(index + 2, uniforms[index]);
    }
  }

  configurePass(horizontal, 0);
  configurePass(vertical, 1);
  return ui.ImageFilter.compose(
    outer: ui.ImageFilter.shader(vertical),
    inner: ui.ImageFilter.shader(horizontal),
  );
}

Widget _progressiveTint(
  Color color,
  double strength,
  bool fadeBottom, {
  bool fullFade = false,
}) {
  if (strength <= 0) return const SizedBox.shrink();
  return Positioned.fill(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: fadeBottom ? Alignment.bottomCenter : Alignment.topCenter,
          end: fadeBottom ? Alignment.topCenter : Alignment.bottomCenter,
          stops: fullFade ? null : const [0.0, 0.35, 0.72, 1.0],
          colors: [
            color.withValues(alpha: strength),
            if (!fullFade) ...[
              color.withValues(alpha: strength * 0.62),
              color.withValues(alpha: strength * 0.22),
            ],
            color.withValues(alpha: 0),
          ],
        ),
      ),
    ),
  );
}
