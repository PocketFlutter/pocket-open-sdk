import 'dart:collection' show LinkedHashMap;
import 'dart:convert' show utf8;
import 'dart:ffi' show Pointer, Uint8, Uint8Pointer;
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show FontFeature;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';

import 'pocket_ohos_host.dart';
import 'pocket_recording.dart';
import 'pocket_runtime.dart';

/// Active PocketJS font slots (`0..20`).
const int pocketHostFontSlotCount = 21;

/// First printable ASCII scalar warmed into the host advance table.
const int pocketHostAsciiStart = 0x20;

/// Printable ASCII count (`0x20..=0x7E`).
const int pocketHostAsciiCount = 95;

/// Quantization step (`1/64 px`) applied to continuous runtime `fontSize`
/// values so `PocketTextLayoutCache` stays bounded under fractional scaling.
const double pocketFontSizeQuantizationStep = 64.0;

/// Minimum supported logical font size in pixels.
const double pocketMinFontSizePx = 1.0;

/// Maximum supported logical font size in pixels.
const double pocketMaxFontSizePx = 1024.0;

/// Quantizes a continuous logical font size to the nearest `1/64 px` bucket,
/// clamped to `[pocketMinFontSizePx, pocketMaxFontSizePx]`. Non-finite or
/// non-positive inputs fall back to `16.0`.
double quantizePocketFontSize(double fontSize) {
  if (!fontSize.isFinite || fontSize <= 0.0) return 16.0;
  final clamped = fontSize.clamp(pocketMinFontSizePx, pocketMaxFontSizePx);
  final quantized =
      (clamped * pocketFontSizeQuantizationStep).roundToDouble() /
      pocketFontSizeQuantizationStep;
  return quantized < pocketMinFontSizePx ? pocketMinFontSizePx : quantized;
}

/// Canonical logical pixel size per PocketJS font slot (`0..20`).
const List<double> pocketFontSlotSizes = <double>[
  12,
  14,
  16,
  18,
  20,
  24,
  36,
  12,
  14,
  16,
  18,
  20,
  24,
  36,
  54,
  54,
  12,
  14,
  16,
  10,
  10,
];

/// Disables ligatures and kerning so PocketJS's additive ASCII advances
/// match whole-run `TextPainter` widths 1:1 while preserving grapheme/ZWJ
/// and script shaping (`ccmp`/`mark`/`mkmk`/`calt`) on non-ASCII runs.
const List<ui.FontFeature> pocketAdditiveFontFeatures = <ui.FontFeature>[
  ui.FontFeature.disable('liga'),
  ui.FontFeature.disable('clig'),
  ui.FontFeature.disable('dlig'),
  ui.FontFeature.disable('kern'),
];

const List<String> _defaultMonoFallback = <String>[
  'Menlo',
  'SF Mono',
  'Consolas',
  'Roboto Mono',
  'HarmonyOS Sans Mono',
  'DejaVu Sans Mono',
  'Courier New',
];

const List<String> _ohosProportionalFallback = <String>[
  'HarmonyOS Sans',
  'HarmonyOS Sans SC',
  'HarmonyOS Sans TC',
  'HarmonyOS Sans Naskh Arabic UI',
  'HarmonyOS Sans Naskh',
];

const List<String> _ohosMonoFallback = <String>[
  'HarmonyOS Sans Mono',
  'HarmonyOS Sans',
  'HarmonyOS Sans SC',
  'HarmonyOS Sans TC',
  'HarmonyOS Sans Naskh Arabic UI',
  'HarmonyOS Sans Naskh',
  'Roboto Mono',
  'DejaVu Sans Mono',
  'Courier New',
];

bool _isOhosFontHost() =>
    Platform.operatingSystem == 'ohos' || isPocketOhosHost();

List<String> _mergeUniqueFallbacks(
  List<String> primary,
  List<String> secondary,
) {
  if (primary.isEmpty) return secondary;
  if (secondary.isEmpty) return primary;
  final merged = <String>[...primary];
  for (final family in secondary) {
    if (!merged.contains(family)) {
      merged.add(family);
    }
  }
  return merged;
}

bool pocketIsMonoSlot(int? slot) => slot != null && slot >= 16 && slot <= 18;

double pocketFontSizeForSlot(int? slot) {
  if (slot != null && slot >= 0 && slot < pocketFontSlotSizes.length) {
    return pocketFontSlotSizes[slot];
  }
  return 16.0;
}

FontWeight? pocketFontWeightForSlot(int? slot) {
  if (slot == 7 ||
      slot == 8 ||
      slot == 9 ||
      slot == 10 ||
      slot == 11 ||
      slot == 12 ||
      slot == 13 ||
      slot == 15 ||
      slot == 20) {
    return FontWeight.w700;
  }
  return null;
}

/// Test-only override for the base proportional font family under `flutter_tester`,
/// which otherwise substitutes the 1em-wide `Ahem` block font whenever
/// [TextStyle.fontFamily] is `null`.
@visibleForTesting
String? debugPocketHostFontFamily;

/// Test-only fallback font families appended under `flutter_tester` so CJK and
/// symbol faces registered via [FontLoader] resolve alongside [debugPocketHostFontFamily].
@visibleForTesting
List<String> debugPocketHostFontFallback = const <String>[];

/// Constructs the canonical host [TextStyle] shared by both FFI metric
/// pre-warming/lazy measurement and [PocketCanvasPainter] rendering.
TextStyle pocketTextStyleForSlot({
  required int? slot,
  required double fontSize,
  Color? color,
  List<String> fontFamilyFallback = const <String>[],
  double? height,
  TextLeadingDistribution? leadingDistribution,
  double letterSpacing = 0.0,
}) {
  final isMono = pocketIsMonoSlot(slot);
  final isOhos = _isOhosFontHost();
  final mergedFallback = debugPocketHostFontFallback.isEmpty
      ? fontFamilyFallback
      : <String>[...fontFamilyFallback, ...debugPocketHostFontFallback];
  final List<String>? effectiveFallback;
  if (isMono) {
    final baseMono = isOhos ? _ohosMonoFallback : _defaultMonoFallback;
    effectiveFallback = mergedFallback.isEmpty
        ? baseMono
        : _mergeUniqueFallbacks(baseMono, mergedFallback);
  } else if (isOhos) {
    effectiveFallback = mergedFallback.isEmpty
        ? _ohosProportionalFallback
        : _mergeUniqueFallbacks(mergedFallback, _ohosProportionalFallback);
  } else {
    effectiveFallback = mergedFallback.isEmpty ? null : mergedFallback;
  }
  return TextStyle(
    color: color,
    fontSize: fontSize,
    fontFamily: isMono
        ? (isOhos ? 'HarmonyOS Sans Mono' : 'monospace')
        : (debugPocketHostFontFamily ?? (isOhos ? 'HarmonyOS Sans' : null)),
    fontFamilyFallback: effectiveFallback,
    fontWeight: pocketFontWeightForSlot(slot),
    height: height,
    leadingDistribution: leadingDistribution,
    letterSpacing: letterSpacing == 0.0 ? null : letterSpacing,
    fontFeatures: pocketAdditiveFontFeatures,
  );
}

/// Measures a single Unicode scalar's unscaled advance width in logical pixels
/// for [slot] (or an explicit continuous [fontSize] when supplied). Returns
/// `-1.0` for invalid slots or surrogate code points.
double measurePocketHostScalarAdvance(
  int slot,
  int codepoint, {
  double? fontSize,
  List<String> fontFamilyFallback = const <String>[],
}) {
  if (slot < 0 || slot >= pocketHostFontSlotCount) return -1.0;
  if (codepoint < 0 ||
      codepoint > 0x10ffff ||
      (codepoint >= 0xd800 && codepoint <= 0xdfff)) {
    return -1.0;
  }
  if (codepoint < 0x20 || codepoint == 0x7f) return 0.0;
  return measurePocketHostTextRunString(
    slot,
    String.fromCharCode(codepoint),
    fontSize: fontSize,
    fontFamilyFallback: fontFamilyFallback,
  );
}

/// Measures a shaped single-line string (including grapheme clusters, emoji
/// ZWJ sequences, combining marks, and complex scripts) using the exact slot
/// [TextStyle] (with optional continuous [fontSize]) and [tracking] used by
/// `PocketCanvasPainter`.
double measurePocketHostTextRunString(
  int slot,
  String text, {
  double tracking = 0.0,
  double? fontSize,
  List<String> fontFamilyFallback = const <String>[],
}) {
  if (slot < 0 || slot >= pocketHostFontSlotCount) return -1.0;
  if (!tracking.isFinite) return -1.0;
  if (fontSize != null && (!fontSize.isFinite || fontSize <= 0.0)) return -1.0;
  if (text.isEmpty) return 0.0;
  final sanitized = text.contains('\r') ? text.replaceAll('\r', '') : text;
  if (sanitized.isEmpty) return 0.0;
  final resolvedSize = fontSize == null
      ? pocketFontSizeForSlot(slot)
      : quantizePocketFontSize(fontSize);
  final style = pocketTextStyleForSlot(
    slot: slot,
    fontSize: resolvedSize,
    fontFamilyFallback: fontFamilyFallback,
    letterSpacing: tracking,
  );
  final painter = TextPainter(
    text: TextSpan(text: sanitized, style: style),
    textDirection: TextDirection.ltr,
    textScaler: TextScaler.noScaling,
  )..layout();
  try {
    final width = painter.width;
    return width.isFinite && width >= 0.0 ? width : -1.0;
  } finally {
    painter.dispose();
  }
}

/// FFI entry point decoding a borrowed UTF-8 slice and delegating to
/// [measurePocketHostTextRunString].
double measurePocketHostTextRunUtf8(
  int slot,
  double tracking,
  Pointer<Uint8> utf8Ptr,
  int utf8Len, {
  List<String> fontFamilyFallback = const <String>[],
}) {
  if (utf8Len <= 0) return 0.0;
  if (utf8Ptr.address == 0 || utf8Len > 1024 * 1024) return -1.0;
  final String decoded;
  try {
    decoded = utf8.decode(utf8Ptr.asTypedList(utf8Len), allowMalformed: false);
  } on FormatException {
    return -1.0;
  }
  return measurePocketHostTextRunString(
    slot,
    decoded,
    tracking: tracking,
    fontFamilyFallback: fontFamilyFallback,
  );
}

/// Pre-warmed 21-slot host font metric table pushed once per font stack to the
/// native PocketJS layout engine.
final class PocketHostFontMetrics {
  PocketHostFontMetrics._({
    required this.lineHeights,
    required this.cjkAdvances,
    required this.asciiAdvances,
  });

  static const int _maxCachedStacks = 16;
  static final LinkedHashMap<String, PocketHostFontMetrics> _cache =
      LinkedHashMap<String, PocketHostFontMetrics>();

  final Float32List lineHeights;
  final Float32List cjkAdvances;
  final Float32List asciiAdvances;

  PocketHostFontMetricsSnapshot toSnapshot() => PocketHostFontMetricsSnapshot(
    lineHeights: lineHeights,
    cjkAdvances: cjkAdvances,
    asciiAdvances: asciiAdvances,
  );

  /// Returns cached or freshly measured 21-slot host font metrics for
  /// [fontFamilyFallback].
  static PocketHostFontMetrics forFallback([
    List<String> fontFamilyFallback = const <String>[],
  ]) {
    final hostTag = _isOhosFontHost() ? kPocketOhosOperatingSystem : 'default';
    final key = '$hostTag\u0000${fontFamilyFallback.join('\u0000')}';
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final computed = _measureAllSlots(fontFamilyFallback);
    if (_cache.length >= _maxCachedStacks) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = computed;
    return computed;
  }

  static void clearCache() => _cache.clear();

  static PocketHostFontMetrics _measureAllSlots(
    List<String> fontFamilyFallback,
  ) {
    final lineHeights = Float32List(pocketHostFontSlotCount);
    final cjkAdvances = Float32List(pocketHostFontSlotCount);
    final asciiAdvances = Float32List(
      pocketHostFontSlotCount * pocketHostAsciiCount,
    );
    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      textScaler: TextScaler.noScaling,
    );
    try {
      for (var slot = 0; slot < pocketHostFontSlotCount; slot++) {
        final slotSize = pocketFontSlotSizes[slot];
        final style = pocketTextStyleForSlot(
          slot: slot,
          fontSize: slotSize,
          fontFamilyFallback: fontFamilyFallback,
        );

        painter.text = TextSpan(text: 'Mg\u6C38', style: style);
        painter.layout();
        final naturalHeight = painter.height;
        final minLineHeight = (slotSize * 1.2).ceilToDouble();
        lineHeights[slot] = naturalHeight.isFinite && naturalHeight > 0.0
            ? math.max(naturalHeight.ceilToDouble(), minLineHeight)
            : minLineHeight;

        painter.text = TextSpan(text: '\u6C38', style: style);
        painter.layout();
        final cjkWidth = painter.width;
        cjkAdvances[slot] = cjkWidth.isFinite && cjkWidth > 0.0
            ? cjkWidth
            : slotSize;

        final baseOffset = slot * pocketHostAsciiCount;
        for (var i = 0; i < pocketHostAsciiCount; i++) {
          final charText = String.fromCharCode(pocketHostAsciiStart + i);
          painter.text = TextSpan(text: charText, style: style);
          painter.layout();
          final width = painter.width;
          asciiAdvances[baseOffset + i] = width.isFinite && width >= 0.0
              ? width
              : slotSize * 0.56;
        }
      }
    } finally {
      painter.dispose();
    }
    return PocketHostFontMetrics._(
      lineHeights: lineHeights,
      cjkAdvances: cjkAdvances,
      asciiAdvances: asciiAdvances,
    );
  }
}

/// Synchronizes OS/Flutter font metrics and on-demand UTF-8 text run shaping
/// into [runtime] when backed by [FfiPocketRuntime] outside deterministic replay.
bool syncPocketHostFonts(
  PocketRuntime runtime, {
  List<String> fontFamilyFallback = const <String>[],
}) {
  if (runtime is FfiPocketRuntime) {
    return runtime.syncHostFonts(fontFamilyFallback: fontFamilyFallback);
  }
  return false;
}
