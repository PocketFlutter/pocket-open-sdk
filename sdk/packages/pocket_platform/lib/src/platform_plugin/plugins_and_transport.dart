part of '../platform_plugin.dart';

abstract final class PocketPlatformCapabilities {
  static const String linksInitial = 'platform.links.initial';
  static const String linksLatest = 'platform.links.latest';
  static const String linksEvents = 'platform.links.events';
  static const String systemUiSet = 'platform.systemUi.set';
  static const String hapticsPerform = 'platform.haptics.perform';
  static const String screenshot = 'platform.screenshot';

  static const Set<String> links = <String>{
    linksInitial,
    linksLatest,
    linksEvents,
  };

  static const Set<String> experience = <String>{systemUiSet, hapticsPerform};
}

const String pocketPlatformPluginId = 'flutter.platform';
const String pocketDeepLinkPluginId = 'flutter.links';
const String pocketScreenshotPluginId = 'flutter.screenshot';
const String pocketPlatformMethodChannelName = 'com.pocketnexus.host/platform';

/// Method-channel boundary used by the Dart provider.
///
/// Keeping this boundary injectable makes admission and lifecycle tests use a
/// fake transport without pretending that a platform URL arrived. The default
/// implementation is the ordinary Flutter [MethodChannel].
abstract interface class PocketPlatformTransport {
  Future<Object?> invoke(
    String method, [
    Map<String, dynamic> arguments = const <String, dynamic>{},
  ]);

  void setMethodCallHandler(PocketPlatformMethodCallHandler? handler);
}

typedef PocketPlatformMethodCallHandler =
    FutureOr<Object?> Function(String method, Object? arguments);

/// Production method-channel transport for iOS and Android URL ingress.
final class MethodChannelPocketPlatformTransport
    implements PocketPlatformTransport {
  MethodChannelPocketPlatformTransport({MethodChannel? channel})
    : channel = channel ?? const MethodChannel(pocketPlatformMethodChannelName);

  final MethodChannel channel;

  @override
  Future<Object?> invoke(
    String method, [
    Map<String, dynamic> arguments = const <String, dynamic>{},
  ]) => channel.invokeMethod<Object?>(method, arguments);

  @override
  void setMethodCallHandler(PocketPlatformMethodCallHandler? handler) {
    channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async => handler(call.method, call.arguments),
    );
  }
}

/// Flutter-only side of the platform experience provider.
///
/// System UI and haptics are ordinary Flutter services, so they do not need
/// another native permission or a second native capability channel. Tests and
/// embedders can inject this interface to observe calls without touching the
/// real device services.
abstract interface class PocketPlatformUi {
  Future<void> setSystemUi(SystemUiOverlayStyle style);
  Future<void> performHaptic(String type);
}

final class FlutterPocketPlatformUi implements PocketPlatformUi {
  const FlutterPocketPlatformUi();

  static const MethodChannel _ohosPlatformChannel = MethodChannel(
    pocketPlatformMethodChannelName,
  );

  static bool get _isOhos => !kIsWeb && Platform.operatingSystem == 'ohos';

  @override
  Future<void> setSystemUi(SystemUiOverlayStyle style) async {
    SystemChrome.setSystemUIOverlayStyle(style);
    if (!_isOhos) return;
    try {
      await _ohosPlatformChannel.invokeMethod<Object?>(
        'setSystemUiStyle',
        <String, Object?>{
          if (style.statusBarColor != null)
            'statusBarColor': style.statusBarColor!.toARGB32(),
          if (style.systemNavigationBarColor != null)
            'systemNavigationBarColor':
                style.systemNavigationBarColor!.toARGB32(),
          if (style.systemNavigationBarDividerColor != null)
            'systemNavigationBarDividerColor':
                style.systemNavigationBarDividerColor!.toARGB32(),
          if (style.statusBarBrightness != null)
            'statusBarBrightness': style.statusBarBrightness!.name,
          if (style.statusBarIconBrightness != null)
            'statusBarIconBrightness': style.statusBarIconBrightness!.name,
          if (style.systemNavigationBarIconBrightness != null)
            'systemNavigationBarIconBrightness':
                style.systemNavigationBarIconBrightness!.name,
        },
      );
    } on MissingPluginException {
      // Headless tests or embedders without native OHOS channel rely on SystemChrome.
    } on PlatformException {
      // Preserve SystemChrome fallback if window bar properties cannot be mutated.
    }
  }

  @override
  Future<void> performHaptic(String type) async {
    final Future<void> feedback;
    switch (type) {
      case PocketPlatformHaptics.selection:
        feedback = HapticFeedback.selectionClick();
      case PocketPlatformHaptics.light:
        feedback = HapticFeedback.lightImpact();
      case PocketPlatformHaptics.medium:
        feedback = HapticFeedback.mediumImpact();
      case PocketPlatformHaptics.heavy:
        feedback = HapticFeedback.heavyImpact();
      case PocketPlatformHaptics.vibrate:
        feedback = HapticFeedback.vibrate();
      default:
        throw ArgumentError.value(type, 'type', 'unsupported haptic type');
    }
    await feedback;
    if (!_isOhos) return;
    try {
      await _ohosPlatformChannel.invokeMethod<Object?>(
        'performHaptic',
        <String, Object?>{'type': type},
      );
    } on MissingPluginException {
      // Headless tests without native OHOS vibrator channel degrade cleanly.
    } on PlatformException {
      // Ignore missing VIBRATE permission or absent actuator hardware.
    }
  }
}

abstract final class PocketPlatformHaptics {
  static const String selection = 'selection';
  static const String light = 'light';
  static const String medium = 'medium';
  static const String heavy = 'heavy';
  static const String vibrate = 'vibrate';

  static const Set<String> all = <String>{
    selection,
    light,
    medium,
    heavy,
    vibrate,
  };
}

/// Monotonic time source used for haptic throttling and short URL callback
/// coalescing. It is deliberately not wall-clock time: a device clock change
/// must not reopen or extend either window.
abstract interface class PocketPlatformClock {
  int get elapsedMicroseconds;
}

final class StopwatchPocketPlatformClock implements PocketPlatformClock {
  StopwatchPocketPlatformClock() : _stopwatch = Stopwatch()..start();

  final Stopwatch _stopwatch;

  @override
  int get elapsedMicroseconds => _stopwatch.elapsedMicroseconds;
}

const PocketPluginSchema _emptyParamsSchema = PocketPluginSchema.object();

const PocketPluginSchema _linkResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    // A missing link is null while a received link is a string. The schema
    // vocabulary has no union node, so unknown is more honest than claiming
    // either one exclusively.
    'uri': PocketPluginSchema.unknown(),
  },
  required: <String>{'uri'},
);

const PocketPluginSchema _linkEventSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{'uri': PocketPluginSchema.string()},
  required: <String>{'uri'},
);

const PocketPluginSchema _systemUiStyleSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'statusBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarColor': PocketPluginSchema.integer(),
    'navigationBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarDividerColor': PocketPluginSchema.integer(),
    'navigationBarDividerColor': PocketPluginSchema.integer(),
    'statusBarBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'statusBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemNavigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'navigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemStatusBarContrastEnforced': PocketPluginSchema.boolean(),
    'statusBarContrastEnforced': PocketPluginSchema.boolean(),
    'systemNavigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'navigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _systemUiParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'statusBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarColor': PocketPluginSchema.integer(),
    'navigationBarColor': PocketPluginSchema.integer(),
    'systemNavigationBarDividerColor': PocketPluginSchema.integer(),
    'navigationBarDividerColor': PocketPluginSchema.integer(),
    'statusBarBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'statusBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemNavigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'navigationBarIconBrightness': PocketPluginSchema.enumValue(<Object?>[
      'light',
      'dark',
    ]),
    'systemStatusBarContrastEnforced': PocketPluginSchema.boolean(),
    'statusBarContrastEnforced': PocketPluginSchema.boolean(),
    'systemNavigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'navigationBarContrastEnforced': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
    // The flat form above is the canonical generated shape. This optional
    // nested form preserves the provider's existing convenience API without
    // pretending that the schema language can express a union.
    'style': _systemUiStyleSchema,
  },
);

const PocketPluginSchema _systemUiResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'applied': PocketPluginSchema.boolean(),
    'reset': PocketPluginSchema.boolean(),
    'queued': PocketPluginSchema.boolean(),
  },
);

const PocketPluginSchema _hapticTypeSchema = PocketPluginSchema.enumValue(
  <Object?>['selection', 'light', 'medium', 'heavy', 'vibrate'],
);

const PocketPluginSchema _hapticParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'type': _hapticTypeSchema,
    'kind': _hapticTypeSchema,
  },
);

const PocketPluginSchema _hapticResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'performed': PocketPluginSchema.boolean(),
    'reason': PocketPluginSchema.enumValue(<Object?>['rate_limited']),
    'type': _hapticTypeSchema,
  },
  required: <String>{'performed', 'type'},
);


final class PocketPlatformPlugin extends PocketPlugin {
  PocketPlatformPlugin({
    PocketPlatformUi? ui,
    PocketPlatformClock? clock,
    Duration hapticMinInterval = const Duration(milliseconds: 80),
  }) : _core = _PocketPlatformPluginCore(
         pluginId: pocketPlatformPluginId,
         includeExperience: true,
         includeLinks: false,
         ui: ui,
         clock: clock,
         hapticMinInterval: hapticMinInterval,
       );

  final _PocketPlatformPluginCore _core;

  @override
  PocketPluginDescriptor get descriptor => _core.descriptor;

  @override
  void register(PocketPluginContext context) => _core.register(context);

  @override
  Future<void> activate(PocketPluginContext context) => _core.activate(context);

  @override
  Future<void> deactivate(PocketPluginContext context) =>
      _core.deactivate(context);

  @override
  Future<void> dispose() => _core.dispose();
}

/// Explicit URL ingress provider.
///
/// URL ingress is background-safe so a foreground-only manager transition
/// revokes UI/haptic capabilities without tearing down this provider's native
/// listener or stream. Full manager disposal still disables and clears it.
final class PocketDeepLinkPlugin extends PocketPlugin {
  PocketDeepLinkPlugin({
    String? deepLinkScheme,
    Iterable<String>? deepLinkSchemes,
    PocketPlatformTransport? transport,
    PocketPlatformClock? clock,
    Duration deepLinkDedupeWindow = const Duration(milliseconds: 250),
    int maxDeepLinkEvents = 32,
  }) : _core = _PocketPlatformPluginCore(
         pluginId: pocketDeepLinkPluginId,
         includeExperience: false,
         includeLinks: true,
         deepLinkScheme: deepLinkScheme,
         deepLinkSchemes: deepLinkSchemes,
         transport: transport,
         clock: clock,
         deepLinkDedupeWindow: deepLinkDedupeWindow,
         maxDeepLinkEvents: maxDeepLinkEvents,
       );

  final _PocketPlatformPluginCore _core;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => _core.descriptor;

  String? get deepLinkScheme => _core.deepLinkScheme;

  /// The bounded diagnostic URL history for this links provider.
  List<String> get recentDeepLinks => _core.recentDeepLinks;

  @override
  void register(PocketPluginContext context) => _core.register(context);

  @override
  Future<void> activate(PocketPluginContext context) => _core.activate(context);

  @override
  Future<void> deactivate(PocketPluginContext context) =>
      _core.deactivate(context);

  @override
  Future<void> dispose() => _core.dispose();
}

final class _SystemUiOwner {
  _SystemUiOwner({required this.token, required this.ui, required this.style});

  final Object token;
  final PocketPlatformUi ui;
  SystemUiOverlayStyle style;
}

/// Validated crop rectangle (logical coordinates) for [PocketScreenshotPlugin].
final class PocketScreenshotClip {
  const PocketScreenshotClip({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;
}

/// Normalized parameters received from `platform.screenshot` requests.
final class PocketScreenshotRequest {
  const PocketScreenshotRequest({
    this.scale = 1.0,
    this.clip,
    this.maxWidth = maxDimension,
    this.maxHeight = maxDimension,
    this.maxPixels = defaultMaxPixels,
  });

  static const int maxDimension = 4096;
  static const int defaultMaxPixels = 1024 * 1024;

  final double scale;
  final PocketScreenshotClip? clip;
  final int maxWidth;
  final int maxHeight;
  final int maxPixels;
}

/// PNG capture payload returned by [PocketScreenshotCaptureHandler].
final class PocketScreenshotPayload {
  const PocketScreenshotPayload({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.logicalWidth,
    required this.logicalHeight,
    required this.scale,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final double logicalWidth;
  final double logicalHeight;
  final double scale;
}

typedef PocketScreenshotCaptureHandler =
    Future<PocketScreenshotPayload?> Function(PocketScreenshotRequest request);

const PocketPluginSchema _screenshotClipSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'x': PocketPluginSchema.number(),
    'y': PocketPluginSchema.number(),
    'width': PocketPluginSchema.number(),
    'height': PocketPluginSchema.number(),
  },
  required: <String>{'x', 'y', 'width', 'height'},
);

const PocketPluginSchema _screenshotParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'scale': PocketPluginSchema.number(),
    'clip': _screenshotClipSchema,
    'maxWidth': PocketPluginSchema.integer(),
    'maxHeight': PocketPluginSchema.integer(),
    'maxPixels': PocketPluginSchema.integer(),
  },
);

const PocketPluginSchema _screenshotResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'mimeType': PocketPluginSchema.enumValue(<Object?>['image/png']),
    'width': PocketPluginSchema.integer(),
    'height': PocketPluginSchema.integer(),
    'logicalWidth': PocketPluginSchema.number(),
    'logicalHeight': PocketPluginSchema.number(),
    'scale': PocketPluginSchema.number(),
    'bytes': PocketPluginSchema.integer(),
    'pngBase64': PocketPluginSchema.string(),
  },
  required: <String>{
    'mimeType',
    'width',
    'height',
    'logicalWidth',
    'logicalHeight',
    'scale',
    'bytes',
    'pngBase64',
  },
);

/// Trusted host capability provider for guest `platform.screenshot` requests.
///
/// Hosts typically delegate [onCapture] to
/// `PocketViewController.captureOffscreenScene`, translating external-texture
/// [UnsupportedError] and concurrent-capture [StateError] into standard
/// `PocketCapabilityException` codes (`unsupported`, `busy`, `unavailable`).
final class PocketScreenshotPlugin extends PocketPlugin {
  PocketScreenshotPlugin({
    required PocketScreenshotCaptureHandler onCapture,
    this.maxResponseBytes = 12 * 1024 * 1024,
  }) : _onCapture = onCapture {
    if (maxResponseBytes <= 0) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        'must be positive',
      );
    }
  }

  final PocketScreenshotCaptureHandler _onCapture;
  final int maxResponseBytes;
  bool _disposed = false;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: pocketScreenshotPluginId,
    version: '1.0.0',
    description: 'Trusted Flutter offscreen screenshot capture provider',
    limits: PocketPluginLimits(
      maxConcurrentRequests: 1,
      maxResponseBytes: maxResponseBytes,
    ),
    capabilities: <String, PocketPluginCapability>{
      PocketPlatformCapabilities.screenshot: const PocketPluginCapability(
        name: PocketPlatformCapabilities.screenshot,
        kind: PocketCapabilityKind.request,
        description: 'Capture the PocketView scene into a bounded PNG payload',
        schema: PocketPluginCapabilitySchema(
          parameters: _screenshotParamsSchema,
          result: _screenshotResultSchema,
        ),
      ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest(
      PocketPlatformCapabilities.screenshot,
      _handleCapture,
    );
  }

  @override
  Future<void> activate(PocketPluginContext context) {
    if (_disposed) {
      return Future<void>.error(StateError('$pocketScreenshotPluginId is disposed'));
    }
    return Future<void>.value();
  }

  @override
  Future<void> deactivate(PocketPluginContext context) => Future<void>.value();

  @override
  Future<void> dispose() async {
    _disposed = true;
  }

  Future<Object?> _handleCapture(Map<String, dynamic> params) async {
    if (_disposed) {
      throw const PocketCapabilityException(
        'unavailable',
        'Screenshot plugin is disposed',
      );
    }
    final request = _parseRequest(params);
    final PocketScreenshotPayload? payload;
    try {
      payload = await _onCapture(request);
    } on UnsupportedError catch (error) {
      throw PocketCapabilityException(
        'unsupported',
        error.message ?? 'Screenshot capture unsupported for active surfaces',
      );
    } on StateError catch (error) {
      throw PocketCapabilityException('busy', error.message);
    }
    if (payload == null || payload.pngBytes.isEmpty) {
      throw const PocketCapabilityException(
        'unavailable',
        'Screenshot capture returned no active frame',
      );
    }
    final encoded = base64Encode(payload.pngBytes);
    return <String, dynamic>{
      'mimeType': 'image/png',
      'width': payload.width,
      'height': payload.height,
      'logicalWidth': payload.logicalWidth,
      'logicalHeight': payload.logicalHeight,
      'scale': payload.scale,
      'bytes': payload.pngBytes.lengthInBytes,
      'pngBase64': encoded,
    };
  }

  static int _readPositiveInt(
    Object? raw,
    int fallback,
    int max,
    String name,
  ) {
    if (raw == null) return fallback;
    if (raw is! num || !raw.isFinite || raw != raw.round()) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be an integer in 1..$max',
      );
    }
    final value = raw.toInt();
    if (value <= 0 || value > max) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be an integer in 1..$max',
      );
    }
    return value;
  }

  static PocketScreenshotRequest _parseRequest(Map<String, dynamic> params) {
    var scale = 1.0;
    final rawScale = params['scale'];
    if (rawScale != null) {
      if (rawScale is! num || !rawScale.isFinite || rawScale <= 0 || rawScale > 4.0) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'scale must be a finite number in (0, 4]',
        );
      }
      scale = rawScale.toDouble();
    }
    PocketScreenshotClip? clip;
    final rawClip = params['clip'];
    if (rawClip != null) {
      if (rawClip is! Map) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'clip must be an object with x, y, width, height',
        );
      }
      final x = rawClip['x'];
      final y = rawClip['y'];
      final width = rawClip['width'];
      final height = rawClip['height'];
      if (x is! num ||
          y is! num ||
          width is! num ||
          height is! num ||
          !x.isFinite ||
          !y.isFinite ||
          !width.isFinite ||
          !height.isFinite ||
          width <= 0 ||
          height <= 0) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'clip must contain finite coordinates with positive width and height',
        );
      }
      clip = PocketScreenshotClip(
        x: x.toDouble(),
        y: y.toDouble(),
        width: width.toDouble(),
        height: height.toDouble(),
      );
    }
    final maxWidth = _readPositiveInt(
      params['maxWidth'],
      PocketScreenshotRequest.maxDimension,
      PocketScreenshotRequest.maxDimension,
      'maxWidth',
    );
    final maxHeight = _readPositiveInt(
      params['maxHeight'],
      PocketScreenshotRequest.maxDimension,
      PocketScreenshotRequest.maxDimension,
      'maxHeight',
    );
    final maxPixels = _readPositiveInt(
      params['maxPixels'],
      PocketScreenshotRequest.defaultMaxPixels,
      PocketScreenshotRequest.defaultMaxPixels,
      'maxPixels',
    );
    return PocketScreenshotRequest(
      scale: scale,
      clip: clip,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
  }
}
