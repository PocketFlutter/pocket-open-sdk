part of '../pocket_view.dart';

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
