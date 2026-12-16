part of '../pocket_view.dart';

final RegExp _cssHexBodyRegex = RegExp(r'^[0-9a-fA-F]+$');

final RegExp _cssColorFuncRegex = RegExp(
  r'^(rgba?|hsla?)\(([\s\S]*)\)$',
  caseSensitive: false,
);

final RegExp _cssNumOrPercentRegex = RegExp(
  r'^([+-]?(?:\d+\.?\d*|\.\d+))(%?)$',
);

final RegExp _cssHueRegex = RegExp(
  r'^([+-]?(?:\d+\.?\d*|\.\d+))(deg|rad|grad|turn)?$',
  caseSensitive: false,
);

final RegExp _cssPercentRegex = RegExp(
  r'^([+-]?(?:\d+\.?\d*|\.\d+))%$',
);

final RegExp _cssWhitespaceRegex = RegExp(r'\s+');

extension _PocketViewStateTextStyle on _PocketViewState {
  Rect? _textInputRectFromRaw(Object? rawRect) {
    final rect = rawRect is Map ? Map<String, dynamic>.from(rawRect) : null;
    if (rect == null) return null;
    final x = _finiteTextInputNumber(rect['x']);
    final y = _finiteTextInputNumber(rect['y']);
    final width = _finiteTextInputNumber(rect['width'] ?? rect['w']);
    final height = _finiteTextInputNumber(rect['height'] ?? rect['h']);
    if (x == null ||
        y == null ||
        width == null ||
        height == null ||
        width <= 0 ||
        height <= 0) {
      return null;
    }
    return Rect.fromLTWH(x, y, width, height);
  }

  Rect? _textInputRectFromParams(Map<String, dynamic> params) {
    final parsed = _textInputRectFromRaw(params['rect']);
    if (parsed != null) return parsed;
    return _textInputRectFromRaw(<String, dynamic>{
      'x': params['x'],
      'y': params['y'],
      'width': params['width'] ?? params['w'],
      'height': params['height'] ?? params['h'],
    });
  }

  /// Returns the portion of the native editor that is actually visible to
  /// hit testing. The TextField is clipped by [_textInputClipRect] in the
  /// widget tree, so pointer routing must use the same effective geometry;
  /// otherwise an invisible part of a scrolled editor can swallow a guest
  /// button or navigation tap underneath it.
  Rect? _effectiveTextInputRect() {
    final rect = _textInputRect;
    if (rect == null) {
      return null;
    }
    final clipRect = _textInputClipRect;
    final visible = clipRect == null ? rect : rect.intersect(clipRect);
    if (visible.width <= 0 || visible.height <= 0) {
      return null;
    }
    return visible;
  }

  Rect? _textInputClipRectFromParams(Map<String, dynamic> params) {
    return _textInputRectFromRaw(params['clip']);
  }

  (List<String>, String?)? _splitCssColorArgs(String rawBody) {
    final body = rawBody.trim();
    if (body.isEmpty) return null;
    if (body.contains(',')) {
      if (body.contains('/')) return null;
      final parts = body.split(',').map((part) => part.trim()).toList();
      if (parts.any((part) => part.isEmpty)) return null;
      if (parts.length != 3 && parts.length != 4) return null;
      return (parts.sublist(0, 3), parts.length == 4 ? parts[3] : null);
    }
    final slashParts = body.split('/');
    if (slashParts.length > 2) return null;
    final left = slashParts[0].trim();
    if (left.isEmpty) return null;
    final channels = left.split(_cssWhitespaceRegex);
    if (channels.length != 3) return null;
    if (slashParts.length == 2) {
      final alpha = slashParts[1].trim();
      if (alpha.isEmpty || _cssWhitespaceRegex.hasMatch(alpha)) return null;
      return (channels, alpha);
    }
    return (channels, null);
  }

  int? _parseCssRgbChannel(String token) {
    final match = _cssNumOrPercentRegex.firstMatch(token);
    if (match == null) return null;
    final num = double.tryParse(match.group(1)!);
    if (num == null || !num.isFinite) return null;
    final scaled = match.group(2) == '%' ? (num / 100.0) * 255.0 : num;
    return scaled.clamp(0.0, 255.0).round();
  }

  int? _parseCssAlpha(String? token) {
    if (token == null) return 255;
    final match = _cssNumOrPercentRegex.firstMatch(token);
    if (match == null) return null;
    final num = double.tryParse(match.group(1)!);
    if (num == null || !num.isFinite) return null;
    final unit = match.group(2) == '%' ? num / 100.0 : num;
    return (unit.clamp(0.0, 1.0) * 255.0).round();
  }

  double? _parseCssHueDeg(String token) {
    final match = _cssHueRegex.firstMatch(token);
    if (match == null) return null;
    final num = double.tryParse(match.group(1)!);
    if (num == null || !num.isFinite) return null;
    final unit = (match.group(2) ?? 'deg').toLowerCase();
    final deg = switch (unit) {
      'rad' => num * 180.0 / math.pi,
      'grad' => num * 0.9,
      'turn' => num * 360.0,
      _ => num,
    };
    final wrapped = ((deg % 360.0) + 360.0) % 360.0;
    return wrapped >= 360.0 ? 0.0 : wrapped;
  }

  double? _parseCssHslPercent(String token) {
    final match = _cssPercentRegex.firstMatch(token);
    if (match == null) return null;
    final num = double.tryParse(match.group(1)!);
    if (num == null || !num.isFinite) return null;
    return num.clamp(0.0, 100.0) / 100.0;
  }

  (int, int, int) _hslToRgb(double h, double s, double l) {
    final c = (1.0 - (2.0 * l - 1.0).abs()) * s;
    final hp = h / 60.0;
    final x = c * (1.0 - ((hp % 2.0) - 1.0).abs());
    final m = l - c / 2.0;
    var r1 = 0.0;
    var g1 = 0.0;
    var b1 = 0.0;
    if (hp < 1.0) {
      r1 = c;
      g1 = x;
    } else if (hp < 2.0) {
      r1 = x;
      g1 = c;
    } else if (hp < 3.0) {
      g1 = c;
      b1 = x;
    } else if (hp < 4.0) {
      g1 = x;
      b1 = c;
    } else if (hp < 5.0) {
      r1 = x;
      b1 = c;
    } else {
      r1 = c;
      b1 = x;
    }
    int toByte(double v) => ((v + m) * 255.0).round().clamp(0, 255);
    return (toByte(r1), toByte(g1), toByte(b1));
  }

  Color? _parseCssColor(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase() == 'transparent') return Colors.transparent;
    if (trimmed.startsWith('#')) {
      var hex = trimmed.substring(1);
      if (!_cssHexBodyRegex.hasMatch(hex)) return null;
      if (hex.length == 3 || hex.length == 4) {
        hex = hex.split('').map((c) => '$c$c').join();
      }
      if (hex.length != 6 && hex.length != 8) return null;
      final parsed = int.tryParse(hex, radix: 16);
      if (parsed == null) return null;
      if (hex.length == 6) return Color(0xff000000 | parsed);
      // CSS 8-digit hex is #RRGGBBAA; Flutter Color.fromARGB takes (A, R, G, B).
      return Color.fromARGB(
        parsed & 0xff,
        (parsed >> 24) & 0xff,
        (parsed >> 16) & 0xff,
        (parsed >> 8) & 0xff,
      );
    }
    final match = _cssColorFuncRegex.firstMatch(trimmed);
    if (match == null) return null;
    final args = _splitCssColorArgs(match.group(2)!);
    if (args == null) return null;
    final a = _parseCssAlpha(args.$2);
    if (a == null) return null;
    final fn = match.group(1)!.toLowerCase();
    if (fn == 'rgb' || fn == 'rgba') {
      final r = _parseCssRgbChannel(args.$1[0]);
      final g = _parseCssRgbChannel(args.$1[1]);
      final b = _parseCssRgbChannel(args.$1[2]);
      if (r == null || g == null || b == null) return null;
      return Color.fromARGB(a, r, g, b);
    }
    final h = _parseCssHueDeg(args.$1[0]);
    final s = _parseCssHslPercent(args.$1[1]);
    final l = _parseCssHslPercent(args.$1[2]);
    if (h == null || s == null || l == null) return null;
    final rgb = _hslToRgb(h, s, l);
    return Color.fromARGB(a, rgb.$1, rgb.$2, rgb.$3);
  }

  Color _textInputColor(Object? value, Color fallback) {
    if (value is num && value.isFinite) {
      return Color(value.toInt() & 0xffffffff);
    }
    if (value is String) {
      return _parseCssColor(value) ?? fallback;
    }
    return fallback;
  }

  double _textInputDimension(
    Object? value,
    double fallback, {
    double minimum = 0,
    double maximum = 256,
  }) {
    if (value is! num || !value.isFinite) return fallback;
    return value.toDouble().clamp(minimum, maximum);
  }

  double _textInputLineHeight() {
    final fontSize = _textInputFontSize;
    if (!fontSize.isFinite || fontSize <= 0) return 1.2;
    return (fontSize * 1.2).ceilToDouble() / fontSize;
  }

  FontWeight _resolveTextInputFontWeight(Object? value, FontWeight fallback) {
    if (value is num && value.isFinite) {
      final index = (value.toInt() / 100).round() - 1;
      if (index >= 0 && index < FontWeight.values.length) {
        return FontWeight.values[index];
      }
    }
    if (value is String) {
      return switch (value.trim().toLowerCase()) {
        'thin' => FontWeight.w100,
        'extralight' || 'ultralight' => FontWeight.w200,
        'light' => FontWeight.w300,
        'medium' => FontWeight.w500,
        'semibold' || 'demibold' => FontWeight.w600,
        'bold' => FontWeight.w700,
        'extrabold' || 'ultrabold' => FontWeight.w800,
        'black' || 'heavy' => FontWeight.w900,
        'normal' || 'regular' => FontWeight.normal,
        _ => fallback,
      };
    }
    return fallback;
  }

  bool _updateTextInputAppearance(Map<String, dynamic> params) {
    var changed = false;
    if (params.containsKey('placeholder') || params.containsKey('hintText')) {
      final value = params['placeholder'] ?? params['hintText'];
      final next = value == null ? null : '$value';
      if (next != _textInputHintText) {
        _textInputHintText = next;
        changed = true;
      }
    }
    if (params.containsKey('textColor')) {
      final next = _textInputColor(params['textColor'], _textInputTextColor);
      if (next != _textInputTextColor) {
        _textInputTextColor = next;
        changed = true;
      }
    }
    if (params.containsKey('placeholderColor') ||
        params.containsKey('hintColor')) {
      final next = _textInputColor(
        params['placeholderColor'] ?? params['hintColor'],
        _textInputHintColor,
      );
      if (next != _textInputHintColor) {
        _textInputHintColor = next;
        changed = true;
      }
    }
    if (params.containsKey('fillColor')) {
      final next = _textInputColor(params['fillColor'], _textInputFillColor);
      if (next != _textInputFillColor) {
        _textInputFillColor = next;
        changed = true;
      }
    }
    if (params.containsKey('borderColor')) {
      final next = _textInputColor(
        params['borderColor'],
        _textInputBorderColor,
      );
      if (next != _textInputBorderColor) {
        _textInputBorderColor = next;
        changed = true;
      }
    }
    if (params.containsKey('focusedBorderColor')) {
      final next = _textInputColor(
        params['focusedBorderColor'],
        _textInputFocusedBorderColor,
      );
      if (next != _textInputFocusedBorderColor) {
        _textInputFocusedBorderColor = next;
        changed = true;
      }
    }
    if (params.containsKey('caretColor')) {
      final raw = params['caretColor'];
      final next = raw == null
          ? null
          : _textInputColor(raw, _textInputCaretColor ?? _textInputTextColor);
      if (next != _textInputCaretColor) {
        _textInputCaretColor = next;
        changed = true;
      }
    }
    if (params.containsKey('borderRadius') || params.containsKey('radius')) {
      final next = _textInputDimension(
        params['borderRadius'] ?? params['radius'],
        _textInputBorderRadius,
        maximum: 128,
      );
      if (next != _textInputBorderRadius) {
        _textInputBorderRadius = next;
        changed = true;
      }
    }
    final visualScale = params['visualScale'];
    if (visualScale is num &&
        visualScale.isFinite &&
        visualScale > 0 &&
        visualScale != _textInputVisualScale) {
      _textInputVisualScale = visualScale.toDouble();
      changed = true;
    }
    if (params.containsKey('fontSize')) {
      final next = _textInputDimension(
        params['fontSize'],
        _textInputFontSize,
        minimum: 1,
        maximum: 128,
      );
      if (next != _textInputFontSize) {
        _textInputFontSize = next;
        changed = true;
      }
    }
    if (params.containsKey('fontWeight')) {
      final next = _resolveTextInputFontWeight(
        params['fontWeight'],
        _textInputFontWeight,
      );
      if (next != _textInputFontWeight) {
        _textInputFontWeight = next;
        changed = true;
      }
    }
    if (params.containsKey('paddingHorizontal') ||
        params.containsKey('paddingX')) {
      final next = _textInputDimension(
        params['paddingHorizontal'] ?? params['paddingX'],
        _textInputPaddingHorizontal,
        maximum: 128,
      );
      if (next != _textInputPaddingHorizontal) {
        _textInputPaddingHorizontal = next;
        changed = true;
      }
    }
    if (params.containsKey('paddingVertical') ||
        params.containsKey('paddingY')) {
      final next = _textInputDimension(
        params['paddingVertical'] ?? params['paddingY'],
        _textInputPaddingVertical,
        maximum: 128,
      );
      if (next != _textInputPaddingVertical) {
        _textInputPaddingVertical = next;
        changed = true;
      }
    }
    if (params.containsKey('textOffsetY')) {
      final next = _textInputDimension(params['textOffsetY'], 0, maximum: 128);
      if (next != _textInputOffsetY) {
        _textInputOffsetY = next;
        changed = true;
      }
    }
    return changed;
  }

  TextInputType _textInputKeyboardTypeFromParams(
    Map<String, dynamic> params, {
    TextInputType fallback = TextInputType.text,
  }) {
    final raw = params['keyboardType'] ?? params['inputType'];
    if (raw == null) return fallback;
    final type = '$raw'.trim().toLowerCase().replaceAll('-', '');
    return switch (type) {
      'multiline' || 'textarea' => TextInputType.multiline,
      'number' || 'numeric' => TextInputType.number,
      'decimal' => const TextInputType.numberWithOptions(decimal: true),
      'signed' => const TextInputType.numberWithOptions(signed: true),
      'phone' || 'tel' => TextInputType.phone,
      'datetime' || 'date' || 'time' => TextInputType.datetime,
      'email' || 'emailaddress' => TextInputType.emailAddress,
      'url' || 'uri' => TextInputType.url,
      'password' || 'visiblepassword' => TextInputType.visiblePassword,
      'name' || 'namephone' => TextInputType.name,
      _ => fallback,
    };
  }

  TextInputAction _textInputActionFromParams(
    Map<String, dynamic> params, {
    TextInputAction fallback = TextInputAction.done,
  }) {
    final raw = params['action'] ?? params['textInputAction'];
    if (raw == null) return fallback;
    final action = '$raw'.trim().toLowerCase().replaceAll('-', '');
    return switch (action) {
      'none' => TextInputAction.none,
      'unspecified' || 'default' => TextInputAction.unspecified,
      'done' || 'submit' => TextInputAction.done,
      'go' => TextInputAction.go,
      'search' => TextInputAction.search,
      'send' => TextInputAction.send,
      'next' => TextInputAction.next,
      'previous' || 'prev' => TextInputAction.previous,
      'continue' || 'continueaction' => TextInputAction.continueAction,
      'join' => TextInputAction.join,
      'route' => TextInputAction.route,
      'emergencycall' => TextInputAction.emergencyCall,
      'newline' || 'return' => TextInputAction.newline,
      _ => fallback,
    };
  }

  int? _textInputLineCount(
    Map<String, dynamic> params, {
    required bool max,
    int? fallback,
  }) {
    final key = max ? 'maxLines' : 'minLines';
    final value = params[key];
    // An explicit `maxLines: null` means unbounded growth (multi-line). An
    // absent key, or any invalid value, keeps the fallback.
    if (value == null) return params.containsKey(key) && max ? null : fallback;
    if (value is! num || !value.isFinite || value < 1) return fallback;
    return value.toInt();
  }

  /// Flutter asserts `minLines <= maxLines`; a guest-supplied pair must not be
  /// able to crash the host.
  void _clampTextInputLineRange() {
    final min = _textInputMinLines;
    final max = _textInputMaxLines;
    if (min != null && max != null && min > max) _textInputMinLines = max;
  }

  String _textInputActionName(TextInputAction action) {
    return switch (action) {
      TextInputAction.none => 'none',
      TextInputAction.unspecified => 'unspecified',
      TextInputAction.done => 'done',
      TextInputAction.go => 'go',
      TextInputAction.search => 'search',
      TextInputAction.send => 'send',
      TextInputAction.next => 'next',
      TextInputAction.previous => 'previous',
      TextInputAction.continueAction => 'continue',
      TextInputAction.join => 'join',
      TextInputAction.route => 'route',
      TextInputAction.emergencyCall => 'emergencyCall',
      TextInputAction.newline => 'newline',
    };
  }
}
