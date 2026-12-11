part of '../platform_plugin.dart';

abstract final class PocketPlatformCapabilities {
  static const String linksInitial = 'platform.links.initial';
  static const String linksLatest = 'platform.links.latest';
  static const String linksEvents = 'platform.links.events';
  static const String systemUiSet = 'platform.systemUi.set';
  static const String systemUiSetMode = 'platform.systemUi.setMode';
  static const String orientationSet = 'platform.orientation.set';
  static const String hapticsPerform = 'platform.haptics.perform';
  static const String screenshot = 'platform.screenshot';

  static const Set<String> links = <String>{
    linksInitial,
    linksLatest,
    linksEvents,
  };

  static const Set<String> experience = <String>{
    systemUiSet,
    systemUiSetMode,
    orientationSet,
    hapticsPerform,
  };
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

/// Flutter system chrome, orientation, and haptics provider.
///
/// This provider is foreground-only. It has no URL listener and does not
/// configure the native links channel.
final class PocketPlatformPlugin extends PocketPlugin {
  PocketPlatformPlugin({
    PocketPlatformUi? ui,
    PocketPlatformDisplayUi? displayUi,
    PocketPlatformClock? clock,
    Duration hapticMinInterval = const Duration(milliseconds: 80),
    Duration defaultOrientationTimeout = const Duration(milliseconds: 1500),
    PocketPlatformViewport? Function()? viewportProvider,
    Stream<PocketPlatformViewport>? viewportStream,
    Future<void> Function()? waitNextFrame,
  }) : _core = _PocketPlatformPluginCore(
         pluginId: pocketPlatformPluginId,
         includeExperience: true,
         includeLinks: false,
         ui: ui,
         displayUi: displayUi,
         clock: clock,
         hapticMinInterval: hapticMinInterval,
         defaultOrientationTimeout: defaultOrientationTimeout,
         viewportProvider: viewportProvider,
         viewportStream: viewportStream,
         waitNextFrame: waitNextFrame,
       );

  final _PocketPlatformPluginCore _core;

  /// True while an orientation transition request is awaiting OS rotation and
  /// viewport settlement. Hosts should check this flag to suppress spurious
  /// `onWillDisappear` lifecycle dispatches emitted during window rotation.
  bool get isOrientationTransitionInProgress =>
      _core.isOrientationTransitionInProgress;

  /// Forward the host window's latest logical viewport metrics into the
  /// orientation settle barrier.
  void reportViewportMetrics(
    double width,
    double height, {
    String? orientation,
  }) => _core.reportViewportMetrics(width, height, orientation: orientation);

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
