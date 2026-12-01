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

double _activeOpticalHalo(Map<String, dynamic> p) {
  final opticalInset = _surfaceNumber(p, 'opticalInset', 0, 0, 64);
  if (opticalInset <= 0.001) return 0.0;
  final variant = switch (p['material']) {
    'regular' => 1.0,
    'clear' => 2.0,
    _ => 0.0,
  };
  if (variant < 0.5) return opticalInset;
  final companion = p['companion'] is Map
      ? Map<String, dynamic>.from(p['companion'] as Map)
      : const <String, dynamic>{};
  final hasCompanion =
      _surfaceNumber(companion, 'smoothing', 0, 0, 64) > 0.5 &&
      _surfaceNumber(companion, 'width', 0, 0, 2048) > 1.0 &&
      _surfaceNumber(companion, 'height', 0, 0, 2048) > 1.0;
  if (hasCompanion) return opticalInset;
  final deformation = p['deformation'] is Map
      ? Map<String, dynamic>.from(p['deformation'] as Map)
      : const <String, dynamic>{};
  final offsetX = _surfaceNumber(deformation, 'offsetX', 0, -12, 12).abs();
  final offsetY = _surfaceNumber(deformation, 'offsetY', 0, -12, 12).abs();
  final radius = _surfaceNumber(deformation, 'radius', 0, 0, 128);
  final maxPull = radius > 0.001 ? math.max(offsetX, offsetY) : 0.0;
  // `liquid_glass.frag` writes `rawBg` untouched for `d > 16.0` (with a 4.5px
  // downward shadow offset). Trimming unused `opticalInset` margin avoids
  // shading no-op fragments and keeps nearby controls groupable.
  return (21.0 + maxPull).clamp(0.0, opticalInset);
}

bool _isPreBlurEligible(Map<String, dynamic> p) {
  // Disabled: on Flutter Impeller, `ui.ImageFilter.compose(outer: shader,
  // inner: blur)` expands/shifts the intermediate backdrop texture by the blur
  // halo, breaking `liquid_glass.frag`'s assumption that
  // `FlutterFragCoord().xy / uSize` maps to full-canvas `uSurfaceSize` (causing
  // vertical SDF/rim drift near screen edges such as bottom navigation bars).
  // Keep `liquid_glass.frag` as the sole top-level `ImageFilter.shader` so its
  // built-in 48-tap Gaussian disk blur runs in exact full-canvas coordinates.
  return false;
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
    final bounds = _paintBounds(op);
    if (!bounds.isEmpty) _dirty.add(bounds);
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
    final painted = _paintBounds(op);
    if (!painted.isEmpty) _dirty.add(painted);
    return _keys[_group];
  }

  Rect _glassShapeBounds(PocketHostSurfaceOp op) {
    final inset = _surfaceNumber(op.parameters, 'opticalInset', 0, 0, 64);
    if (inset <= 0.001) {
      return Rect.fromLTWH(op.x, op.y, op.width, op.height);
    }
    return Rect.fromLTWH(
      op.x + inset,
      op.y + inset,
      math.max(0, op.width - inset * 2),
      math.max(0, op.height - inset * 2),
    );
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
    Rect rect;
    if (op is PocketHostSurfaceOp && op.kind == 'glass') {
      final p = op.parameters;
      if (_surfaceNumber(p, 'opacity', 1, 0, 1) <= 0.002) {
        return Rect.zero;
      }
      final effect = p['effect'];
      if (effect == 'blur' || effect == 'gradientBlur') {
        rect = Rect.fromLTWH(op.x, op.y, op.width, op.height).inflate(2);
      } else {
        final shape = _glassShapeBounds(op);
        final halo = _isPreBlurEligible(p)
            ? 17.0
            : math.max(4.0, _activeOpticalHalo(p));
        rect = shape.inflate(halo);
      }
    } else {
      // Anti-aliasing, borders and glyph overhang can bleed past the box.
      rect = Rect.fromLTWH(op.x, op.y, op.width, op.height).inflate(4);
    }
    final clip = op.clip;
    if (clip != null) {
      rect = rect.intersect(
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      );
    }
    return rect;
  }

  /// The furthest the optical shader reads from its logical shape: refracted
  /// ray length, frost radius, local pull, warp and ripple (subtracting any
  /// already-included `opticalInset`, matching Web Preview's capture ROI).
  Rect _sampleRegion(PocketHostSurfaceOp op) {
    final p = op.parameters;
    final rawBounds = Rect.fromLTWH(op.x, op.y, op.width, op.height);
    if (p['effect'] == 'blur') {
      return rawBounds.inflate(_surfaceNumber(p, 'blur', 5, 0, 20) * 3 + 2);
    }
    if (p['effect'] == 'gradientBlur') {
      return rawBounds.inflate(_surfaceNumber(p, 'blur', 12, 0, 24) * 3 + 2);
    }
    final shapeBounds = _glassShapeBounds(op);
    final edge = _surfaceNumber(p, 'edgeIntensity', .015, 0, .2);
    final rim = _surfaceNumber(p, 'rimIntensity', .05, 0, .3);
    final base = _surfaceNumber(p, 'baseIntensity', .01, 0, .1);
    final corner = _surfaceNumber(p, 'cornerBoost', .02, 0, .5);
    final variant = switch (p['material']) {
      'regular' => 1,
      'clear' => 2,
      _ => 0,
    };
    final ripple = variant == 2
        ? _surfaceNumber(p, 'rippleEffect', 0, 0, 1)
        : _surfaceNumber(p, 'rippleEffect', .08, 0, 1);
    final blur = _surfaceNumber(p, 'blur', 5, 0, 20);
    final press = p['pressed'] == true ? 1.18 : 1.0;
    final thickness =
        (24 + edge * 340 + rim * 130) * (1 + corner * 2) * press;
    final reflectionOffset = variant == 2 ? 16.0 : 18.0;
    final activeFilterHalo = _isPreBlurEligible(p)
        ? 0.0
        : _activeOpticalHalo(p);
    final extent = math.max(shapeBounds.width, shapeBounds.height);
    final sampleHalo =
        (variant == 0
            ? thickness + blur * 3
            : math.max(reflectionOffset, activeFilterHalo) + blur * 2.2) +
        extent *
            (p['warp'] == true
                ? (variant == 0 ? .045 + base * 1.8 : .012 + base * .4)
                : 0) /
            2 +
        math.max(_viewport.width, _viewport.height) * ripple * .004 +
        2;
    var region = shapeBounds.inflate(
      math.max(sampleHalo, activeFilterHalo).ceilToDouble(),
    );
    final clip = op.clip;
    if (clip != null) {
      region = region.intersect(
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      );
    }
    return region;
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
  static ui.FragmentProgram? _readyProgram;
  static Future<ui.FragmentProgram>? _progressiveProgram;
  static ui.FragmentProgram? _readyProgressiveProgram;

  static bool get isOpticalShaderReady => _readyProgram != null;

  /// Asynchronously preloads `liquid_glass.frag` and `progressive_blur.frag`
  /// into memory so newly opened menus, popovers, dialogs, and controls bind
  /// their `FragmentShader` synchronously on Frame 0 without a 1-frame frosted
  /// fallback flash.
  static Future<void> prewarmShaders() async {
    if (!ui.ImageFilter.isShaderFilterSupported) return;
    await Future.wait<void>(<Future<void>>[
      (() async {
        try {
          _readyProgram ??= await (_program ??= _loadOpticalProgram());
        } catch (_) {}
      })(),
      (() async {
        try {
          _readyProgressiveProgram ??=
              await (_progressiveProgram ??= _loadProgressiveProgram());
        } catch (_) {}
      })(),
    ]);
  }

  static Future<ui.FragmentProgram> _loadOpticalProgram() async {
    try {
      return await ui.FragmentProgram.fromAsset(
        'packages/pocket_flutter/shaders/liquid_glass.frag',
      );
    } catch (_) {
      return ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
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
      if (!ui.ImageFilter.isShaderFilterSupported || !_hasProgressiveBlur) {
        return;
      }
      final readyProgressive = _readyProgressiveProgram;
      if (readyProgressive != null) {
        _progressiveHorizontal ??= readyProgressive.fragmentShader();
        _progressiveVertical ??= readyProgressive.fragmentShader();
        return;
      }
      _progressiveShaderLoad ??= _loadProgressive();
      return;
    }
    if (widget.parameters['effect'] != 'blur' &&
        ui.ImageFilter.isShaderFilterSupported &&
        _shader == null &&
        !_failed) {
      final readyOptical = _readyProgram;
      if (readyOptical != null) {
        _shader = readyOptical.fragmentShader();
        return;
      }
      _shaderLoad ??= _load();
    }
  }

  Future<void> _load() async {
    try {
      final program = _readyProgram ??=
          await (_program ??= _loadOpticalProgram());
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
            1, 0, 0, 0, 0,
            0, 1, 0, 0, 0,
            0, 0, 1, 0, 0,
            0, 0, 0, alpha, 0,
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
        if (opacity <= 0.002) return const SizedBox.expand();
        final shader = plainBlur ? null : _shader;
        ui.ImageFilter filter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
        );
        if ((plainBlur || shader == null) && opacity < 1) {
          filter = ui.ImageFilter.compose(
            outer: ui.ColorFilter.matrix(<double>[
              1, 0, 0, 0, 0,
              0, 1, 0, 0, 0,
              0, 0, 1, 0, 0,
              0, 0, 0, opacity, 0,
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
            _isPreBlurEligible(p) &&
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
        if (opticalInset > 0.001 && shader != null && !preBlurBackdrop) {
          final activeHalo = _activeOpticalHalo(p);
          final trimInset = math.max(0.0, opticalInset - activeHalo) * widget.scale;
          return trimInset > 0.001
              ? Padding(
                  padding: EdgeInsets.all(trimInset),
                  child: ClipRect(child: backdrop),
                )
              : ClipRect(child: backdrop);
        }
        return Padding(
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
      },
    );
  }
}
