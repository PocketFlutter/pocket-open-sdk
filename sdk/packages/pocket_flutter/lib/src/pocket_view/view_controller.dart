part of '../pocket_view.dart';

typedef PocketEventCallback = void Function(PocketEvent event);
typedef PocketDuplexEventCallback = void Function(PocketDuplexEvent event);
typedef _PocketSceneCaptureCallback =
    Future<PocketViewCapture?> Function({
      required int maxWidth,
      required int maxHeight,
      required int maxPixels,
    });
typedef _PocketOffscreenSceneCaptureCallback =
    Future<PocketViewCapture?> Function({
      required double scale,
      required Rect? clip,
      required int maxWidth,
      required int maxHeight,
      required int maxPixels,
    });

/// A bounded PNG readback of the PocketView subtree, excluding its host app.
///
/// The returned bytes own the encoded PNG buffer. [width] and [height] report
/// the PNG's actual pixel dimensions after [scale] (or Flutter's device-pixel
/// ratio) and the caller's requested bounds have been applied.
final class PocketViewCapture {
  const PocketViewCapture._({
    required this.pngBytes,
    required this.width,
    required this.height,
    this.logicalWidth = 0,
    this.logicalHeight = 0,
    this.scale = 1.0,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final double logicalWidth;
  final double logicalHeight;
  final double scale;
}

final class _PocketQueuedMessage {
  const _PocketQueuedMessage(this.generation, this.message, this.byteLength);

  final int generation;
  final Map<String, dynamic> message;
  final int byteLength;
}

/// Optional test seam for delaying a native texture decode.
///
/// Production native callers leave this null and decode the resource exported
/// from the core texture table. Keeping the seam at the resource boundary
/// lets widget tests deterministically exercise release/reuse races without
/// sleeping or depending on a particular image codec implementation.
typedef PocketImageResourceDecoder =
    Future<ui.Image> Function(PocketImageResource resource);

/// Controller exposed to the surrounding Flutter app.
///
/// Messages are serialized once by the native PocketJS runtime. This is the
/// App -> JS half of the bridge; JS -> App messages arrive through
/// [PocketView.onEvent].
final class PocketViewController {
  static const int maxPendingMessages = 64;
  static const int maxPendingMessageBytes = 1024 * 1024;
  static const int maxSceneCaptureDimension = 4096;
  static const int maxSceneCapturePixels = 1024 * 1024;
  static const int maxSceneCapturePngBytes = 8 * 1024 * 1024;

  PocketRuntime? _runtime;
  PocketDuplexChannel? _duplexChannel;
  final Set<int> _platformTextures = <int>{};
  final PocketNativeViewRegistry _nativeViews = PocketNativeViewRegistry();
  VoidCallback? _surfacesChanged;
  final Set<PocketDuplexEventCallback> _duplexListeners =
      <PocketDuplexEventCallback>{};
  _PocketSceneCaptureCallback? _captureScene;
  _PocketOffscreenSceneCaptureCallback? _captureOffscreenScene;
  bool Function()? _refreshHostFonts;
  PocketTextLayoutCacheStats Function()? _textLayoutCacheStats;
  List<Map<String, dynamic>> Function()? _videoDiagnosticsSnapshot;
  String? Function()? _lastVideoErrorSummary;
  bool _sceneCaptureInFlight = false;

  /// Read-only counters of the attached [PocketView]'s text layout cache, or
  /// null while no view is attached. Intended for profiling (hit rate,
  /// evictions) when tuning [PocketView.textLayoutCacheCapacity].
  PocketTextLayoutCacheStats? get textLayoutCacheStats =>
      _textLayoutCacheStats?.call();

  /// Read-only snapshot of all video surface diagnostics on the attached
  /// [PocketView], sorted by video id.
  List<Map<String, dynamic>> get videoDiagnosticsSnapshot =>
      _videoDiagnosticsSnapshot?.call() ?? const <Map<String, dynamic>>[];

  /// Read-only summary of the most recent video error (`video=<id>:<state>:<error>`),
  /// or null when no video error is recorded.
  String? get lastVideoErrorSummary => _lastVideoErrorSummary?.call();

  /// Only trusted, compiled host providers can authorize a platform texture.
  /// A downloaded guest cannot render an arbitrary Flutter texture handle.
  void authorizePlatformTexture(int textureId) {
    if (textureId >= 0 && _platformTextures.add(textureId))
      _surfacesChanged?.call();
  }

  void revokePlatformTexture(int textureId) {
    if (_platformTextures.remove(textureId)) _surfacesChanged?.call();
  }

  /// Registers an opt-in native view builder for `<NativeView />` surfaces.
  void registerNativeView(String viewType, PocketNativeViewBuilder builder) {
    _nativeViews.register(viewType, builder);
    _surfacesChanged?.call();
  }

  /// Unregisters a previously registered native view builder.
  void unregisterNativeView(String viewType) {
    if (_nativeViews.unregister(viewType)) _surfacesChanged?.call();
  }

  /// Whether a native view builder is currently registered for [viewType].
  bool hasNativeView(String viewType) => _nativeViews.contains(viewType);

  /// Unmodifiable set of registered native view type names.
  Set<String> get registeredNativeViewTypes => _nativeViews.registeredTypes;

  /// Clears cached host font metrics and [PocketTextLayoutCache] entries, then
  /// resynchronizes 21-slot host metrics into the attached native runtime.
  /// Call this after dynamically loading fonts (e.g., `FontLoader.load()`).
  bool refreshHostFonts() => _refreshHostFonts?.call() ?? false;

  String? Function(String asset)? _localAssetPathResolver;
  String? Function(String asset)? _attachedPackageAssetResolver;

  /// Updates the live local asset path resolver consulted by capability
  /// plugins (such as `PocketAudioPlugin`) attached to this controller.
  void setLocalAssetPathResolver(String? Function(String asset)? resolver) {
    _localAssetPathResolver = resolver;
  }

  /// Resolves a verified on-disk file path for [asset] from the active
  /// package source attached to this controller, or null when unavailable.
  String? resolveLocalAssetPath(String asset) =>
      _localAssetPathResolver?.call(asset) ??
      _attachedPackageAssetResolver?.call(asset);

  void _setAttachedPackageAssetResolver(
    String? Function(String asset)? resolver,
  ) {
    _attachedPackageAssetResolver = resolver;
  }

  bool get isReady => _runtime != null;

  static void _validateCaptureBounds({
    required int maxWidth,
    required int maxHeight,
    required int maxPixels,
  }) {
    if (maxWidth <= 0 || maxWidth > maxSceneCaptureDimension) {
      throw ArgumentError.value(
        maxWidth,
        'maxWidth',
        'must be in 1..$maxSceneCaptureDimension',
      );
    }
    if (maxHeight <= 0 || maxHeight > maxSceneCaptureDimension) {
      throw ArgumentError.value(
        maxHeight,
        'maxHeight',
        'must be in 1..$maxSceneCaptureDimension',
      );
    }
    if (maxPixels <= 0 || maxPixels > maxSceneCapturePixels) {
      throw ArgumentError.value(
        maxPixels,
        'maxPixels',
        'must be in 1..$maxSceneCapturePixels',
      );
    }
  }

  /// Captures only the currently rendered [PocketView] subtree as PNG.
  ///
  /// The owning [PocketView] must have `enableSceneCapture: true` from its
  /// first build. [maxWidth], [maxHeight], and [maxPixels] bound the output;
  /// the hard ceilings are [maxSceneCaptureDimension] per side and
  /// [maxSceneCapturePixels] total pixels. Returns null when no capture-ready
  /// view is attached, the view is still loading, or the view detaches before
  /// readback completes. Unsupported external textures and host application
  /// surfaces throw [UnsupportedError] so a caller never mistakes a partial
  /// image for a complete scene. Calls are single-flight; a concurrent call
  /// throws [StateError].
  Future<PocketViewCapture?> captureScene({
    required int maxWidth,
    required int maxHeight,
    int maxPixels = 256 * 1024,
  }) async {
    _validateCaptureBounds(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
    final capture = _captureScene;
    if (capture == null) return null;
    return _runSingleFlightCapture(
      () => capture(
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxPixels: maxPixels,
      ),
      isSameAttachment: () => identical(capture, _captureScene),
    );
  }

  /// Offscreen PNG readback of the current primary guest surface ([_frame.ops]) via [ui.PictureRecorder].
  ///
  /// Unlike [captureScene], this paints only the primary surface directly
  /// through [PocketCanvasPainter] without requiring `enableSceneCapture: true`
  /// or a [RepaintBoundary] layer (and does not include any auxiliary preview
  /// surface), while supporting optional [scale] (`0 < scale <= 4`) and
  /// guest-coordinate [clip] cropping. Enforces the same
  /// [maxSceneCaptureDimension], [maxSceneCapturePixels], single-flight, and
  /// external-surface honesty guards as [captureScene].
  Future<PocketViewCapture?> captureOffscreenScene({
    double scale = 1.0,
    Rect? clip,
    int maxWidth = maxSceneCaptureDimension,
    int maxHeight = maxSceneCaptureDimension,
    int maxPixels = maxSceneCapturePixels,
  }) async {
    if (!scale.isFinite || scale <= 0 || scale > 4.0) {
      throw ArgumentError.value(scale, 'scale', 'must be finite in (0, 4.0]');
    }
    if (clip != null &&
        (!clip.left.isFinite ||
            !clip.top.isFinite ||
            !clip.width.isFinite ||
            !clip.height.isFinite ||
            clip.width <= 0 ||
            clip.height <= 0)) {
      throw ArgumentError.value(
        clip,
        'clip',
        'must have finite bounds with positive width and height',
      );
    }
    _validateCaptureBounds(
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
    final capture = _captureOffscreenScene;
    if (capture == null) return null;
    return _runSingleFlightCapture(
      () => capture(
        scale: scale,
        clip: clip,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxPixels: maxPixels,
      ),
      isSameAttachment: () => identical(capture, _captureOffscreenScene),
    );
  }

  Future<PocketViewCapture?> _runSingleFlightCapture(
    Future<PocketViewCapture?> Function() action, {
    required bool Function() isSameAttachment,
  }) async {
    if (_sceneCaptureInFlight) {
      throw StateError('a PocketView scene capture is already in progress');
    }
    _sceneCaptureInFlight = true;
    final generation = _generation;
    try {
      final result = await action();
      // A byte readback may finish after a guest reload or widget detach. Do
      // not hand a stale generation's pixels to a caller.
      if (generation != _generation || !isSameAttachment()) {
        return null;
      }
      return result;
    } finally {
      _sceneCaptureInFlight = false;
    }
  }

  bool _appActive = true;

  /// Imperative owner-side visibility gate. This composes with
  /// [PocketView.active] and the OS lifecycle; setting it false immediately
  /// makes controller messages queue instead of entering QuickJS.
  bool get appActive => _appActive;

  void setAppActive(bool active) {
    if (_appActive == active) return;
    _appActive = active;
    _onAppActiveChanged?.call();
  }

  /// ABI of the linked native QuickJS runtime, when the attached runtime
  /// exposes bytecode admission. Hosts can include this in runtime.info.
  String? get runtimeAbi => _runtime?.actualAbi;

  /// The lock-free binary channel attached to the current guest generation.
  ///
  /// The channel is owned by [PocketView] and is closed before the runtime is
  /// reloaded or disposed. Hosts may use it for scalar capability messages,
  /// but must not retain it across a guest generation change.
  PocketDuplexChannel? get duplexChannel => _duplexChannel;

  void addDuplexListener(PocketDuplexEventCallback listener) {
    _duplexListeners.add(listener);
  }

  void removeDuplexListener(PocketDuplexEventCallback listener) {
    _duplexListeners.remove(listener);
  }

  VoidCallback? _onMessageSent;
  VoidCallback? _onImmediateWork;
  VoidCallback? _onAppActiveChanged;
  bool Function()? _canSendImmediately;
  final List<_PocketQueuedMessage> _pendingMessages = <_PocketQueuedMessage>[];
  int _pendingMessageBytes = 0;
  int _generation = 0;
  // Button input has two host-owned sources. The keyboard source is updated
  // only by PocketView's Focus bridge; callers of sendButtons own the
  // external source. The guest receives their OR, so one source cannot clear
  // a bit that is still held by the other.
  int _keyboardButtons = 0;
  int _externalButtons = 0;
  int _publishedButtons = 0;
  bool _hasPublishedButtons = false;

  bool send({
    required String method,
    Map<String, dynamic> params = const {},
    bool wake = true,
  }) {
    return _sendEvent(method: method, params: params, wake: wake);
  }

  /// Deliver a raw PocketJS onTextEvent record. This is separate from the
  /// normal Flutter TextField IME bridge; never send the same edit to both.
  bool sendTextEvent({
    required String kind,
    String? text,
    String? key,
    int? selectionStart,
    int? selectionEnd,
    bool repeat = false,
    int modifiers = 0,
  }) => send(
    method: 'input.text',
    params: <String, dynamic>{
      'kind': kind,
      if (text != null) 'text': text,
      if (key != null) 'key': key,
      if (repeat) 'repeat': true,
      // Optional bitmask: shift=1, control=2, alt=4, meta=8 (absent = 0).
      if (modifiers != 0) 'modifiers': modifiers,
      if (selectionStart != null) 'selectionStart': selectionStart,
      if (selectionEnd != null) 'selectionEnd': selectionEnd,
    },
  );

  /// Publishes the official `input.buttons` frame sample.
  ///
  /// [buttons] replaces the external-provider source of the PocketJS BTN
  /// bitmask. When keyboard input is enabled on the owning [PocketView], the
  /// published sample is the OR of this external source and the currently
  /// held keyboard source; clearing this source with zero therefore does not
  /// release a button still held by the keyboard.
  ///
  /// The optional analog values use
  /// the upstream packed representation: each stick is `(x << 8) | y`, with
  /// each component in 0..255 and 128 at rest. This is an input sample, not a
  /// second host-side input state machine; the native runtime latches it for
  /// the next guest frame and preserves held buttons until the next sample.
  bool sendButtons({required int buttons, int? analog, int? rightAnalog}) {
    if (buttons < 0 || buttons > 0xffffffff) return false;
    if (analog != null && (analog < 0 || analog > 0xffff)) return false;
    if (rightAnalog != null && (rightAnalog < 0 || rightAnalog > 0xffff)) {
      return false;
    }
    _externalButtons = buttons;
    return _publishButtonSources(
      analog: analog,
      rightAnalog: rightAnalog,
      force: true,
    );
  }

  /// Updates the keyboard-owned button source without replacing an external
  /// provider's held bits. This is intentionally private: the keyboard Focus
  /// bridge is the only owner of this source.
  bool _setKeyboardButtons(int buttons) {
    if (buttons < 0 || buttons > 0xffffffff) return false;
    _keyboardButtons = buttons;
    return _publishButtonSources();
  }

  bool _publishButtonSources({
    int? analog,
    int? rightAnalog,
    bool force = false,
  }) {
    final buttons = _keyboardButtons | _externalButtons;
    // A source may be updated before the runtime is attached. Do not emit an
    // unsolicited neutral sample at attach time, but do preserve a non-zero
    // source for the first real frame.
    if (!force &&
        !_hasPublishedButtons &&
        buttons == 0 &&
        analog == null &&
        rightAnalog == null) {
      return true;
    }
    if (!force &&
        analog == null &&
        rightAnalog == null &&
        _hasPublishedButtons &&
        buttons == _publishedButtons) {
      return true;
    }
    final sent = send(
      method: 'input.buttons',
      params: <String, dynamic>{
        'buttons': buttons,
        if (analog != null) 'analog': analog,
        if (rightAnalog != null) 'rightAnalog': rightAnalog,
      },
    );
    if (sent) {
      _publishedButtons = buttons;
      _hasPublishedButtons = true;
    }
    return sent;
  }

  /// Publishes absolute stick samples using the upstream 0..255 wire range.
  /// Axis ids are 0/1 for the left stick and 2/3 for the right stick. Hosts
  /// that have a real gamepad should translate its platform values here;
  /// PocketView does not pretend that a touch or keyboard is a gamepad.
  bool sendAxes(Map<int, double> axes) {
    final entries = <Map<String, dynamic>>[];
    for (final entry in axes.entries) {
      if (entry.key < 0 || entry.key > 3 || !entry.value.isFinite) {
        return false;
      }
      entries.add(<String, dynamic>{
        'id': entry.key,
        'value': entry.value.clamp(0.0, 255.0),
      });
    }
    if (entries.isEmpty) return false;
    return send(
      method: 'input.axes',
      params: <String, dynamic>{'axes': entries},
    );
  }

  bool _sendEvent({
    required String method,
    Map<String, dynamic> params = const {},
    bool wake = true,
    bool enqueueWhenDontWake = true,
  }) {
    final immediate =
        wake &&
        (method.startsWith('system.') || method.startsWith('platform.'));
    return _sendMessage(
      <String, dynamic>{
        'type': 'event',
        'id': 'dart-${DateTime.now().microsecondsSinceEpoch}',
        'name': method,
        'payload': params,
      },
      wake: wake,
      enqueueWhenDontWake: enqueueWhenDontWake,
      immediate: immediate,
    );
  }

  /// Sends a protocol message without wrapping it in the normal App event
  /// envelope. PocketAppBridge request promises use the native runtime's
  /// `{type: response, id, result|error}` packet, so capability hosts can
  /// answer a request without inventing a second event spelling.
  bool sendRaw(Map<String, dynamic> message) {
    return _sendMessage(
      Map<String, dynamic>.from(message),
      wake: true,
      immediate: true,
    );
  }

  bool _sendMessage(
    Map<String, dynamic> message, {
    required bool wake,
    bool enqueueWhenDontWake = true,
    bool immediate = false,
  }) {
    final runtime = _runtime;
    if (runtime == null) return false;
    final canSendImmediately = _canSendImmediately;
    if ((!wake && enqueueWhenDontWake) ||
        (canSendImmediately != null && !canSendImmediately())) {
      return _enqueueMessage(message);
    }
    if (_pendingMessages.isNotEmpty) {
      _flushPendingMessages();
    }
    runtime.send(message);
    if (wake) {
      notifyWork();
      if (immediate) _onImmediateWork?.call();
    }
    return true;
  }

  /// Captures a binary-safe message only while the guest is hidden. The normal active
  /// path above forwards the existing map directly, avoiding a second encode /
  /// decode on every controller message.
  bool _enqueueMessage(Map<String, dynamic> message) {
    try {
      final encoded = PocketBinaryCodec.encodeMessage(
        message,
        maxBytes: maxPendingMessageBytes,
      );
      final byteLength = encoded.length;
      if (byteLength > maxPendingMessageBytes ||
          _pendingMessages.length >= maxPendingMessages ||
          _pendingMessageBytes + byteLength > maxPendingMessageBytes) {
        return false;
      }
      final snapshot = PocketBinaryCodec.decodeMessage(
        encoded,
        maxBytes: maxPendingMessageBytes,
      );
      _pendingMessages.add(
        _PocketQueuedMessage(_generation, snapshot, byteLength),
      );
      _pendingMessageBytes += byteLength;
      return true;
    } on Object {
      // Non-serializable payloads cannot be retained safely across a visibility
      // transition. Match the bounded-queue contract by rejecting them.
      return false;
    }
  }

  /// Delivers hidden messages in publication order on the runtime owner
  /// isolate, immediately before the first resumed guest turn.
  void _flushPendingMessages() {
    final runtime = _runtime;
    final canSendImmediately = _canSendImmediately;
    if (runtime == null ||
        (canSendImmediately != null && !canSendImmediately())) {
      return;
    }
    while (_pendingMessages.isNotEmpty) {
      final queued = _pendingMessages.removeAt(0);
      _pendingMessageBytes -= queued.byteLength;
      if (queued.generation != _generation) continue;
      try {
        runtime.send(queued.message);
      } catch (_) {
        _pendingMessages.insert(0, queued);
        _pendingMessageBytes += queued.byteLength;
        rethrow;
      }
    }
  }

  void _clearPendingMessages() {
    _pendingMessages.clear();
    _pendingMessageBytes = 0;
  }

  @visibleForTesting
  int get pendingMessageCount => _pendingMessages.length;

  @visibleForTesting
  int get pendingMessageBytes => _pendingMessageBytes;

  /// Wakes the guest after work was published directly to its native duplex
  /// endpoint. Call this on the runtime owner isolate. A background producer
  /// must schedule this notification on the owner isolate after publishing;
  /// it must never call QuickJS itself.
  void notifyWork() => _onMessageSent?.call();

  void _attach(
    PocketRuntime runtime,
    VoidCallback surfacesChanged, {
    VoidCallback? onMessageSent,
    VoidCallback? onImmediateWork,
    PocketDuplexChannel? duplexChannel,
    bool Function()? canSendImmediately,
    VoidCallback? onAppActiveChanged,
    _PocketSceneCaptureCallback? captureScene,
    _PocketOffscreenSceneCaptureCallback? captureOffscreenScene,
    bool Function()? refreshHostFonts,
    PocketTextLayoutCacheStats Function()? textLayoutCacheStats,
    List<Map<String, dynamic>> Function()? videoDiagnosticsSnapshot,
    String? Function()? lastVideoErrorSummary,
  }) {
    _clearPendingMessages();
    _generation++;
    _hasPublishedButtons = false;
    _runtime = runtime;
    _duplexChannel = duplexChannel;
    _surfacesChanged = surfacesChanged;
    _onMessageSent = onMessageSent;
    _onImmediateWork = onImmediateWork;
    _canSendImmediately = canSendImmediately;
    _onAppActiveChanged = onAppActiveChanged;
    _captureScene = captureScene;
    _captureOffscreenScene = captureOffscreenScene;
    _refreshHostFonts = refreshHostFonts;
    _textLayoutCacheStats = textLayoutCacheStats;
    _videoDiagnosticsSnapshot = videoDiagnosticsSnapshot;
    _lastVideoErrorSummary = lastVideoErrorSummary;
  }

  void _detach(PocketRuntime runtime) {
    // A load can be cancelled before _attach runs. Clear pre-attach source
    // state in that case too, but never let a stale fallback detach a newer
    // runtime generation.
    if (_runtime != null && !identical(_runtime, runtime)) return;
    _keyboardButtons = 0;
    _externalButtons = 0;
    _publishedButtons = 0;
    _hasPublishedButtons = false;
    if (_runtime == null) {
      _generation++;
      _onImmediateWork = null;
      _captureScene = null;
      _captureOffscreenScene = null;
      _refreshHostFonts = null;
      _textLayoutCacheStats = null;
      _videoDiagnosticsSnapshot = null;
      _lastVideoErrorSummary = null;
      return;
    }
    _generation++;
    _runtime = null;
    _duplexChannel = null;
    _platformTextures.clear();
    _surfacesChanged = null;
    _onMessageSent = null;
    _onImmediateWork = null;
    _canSendImmediately = null;
    _onAppActiveChanged = null;
    _captureScene = null;
    _captureOffscreenScene = null;
    _refreshHostFonts = null;
    _textLayoutCacheStats = null;
    _videoDiagnosticsSnapshot = null;
    _lastVideoErrorSummary = null;
    _clearPendingMessages();
  }

  void _clearDuplexChannel(PocketDuplexChannel channel) {
    if (identical(_duplexChannel, channel)) _duplexChannel = null;
  }

  void _dispatchDuplexEvent(PocketDuplexEvent event) {
    for (final listener in List<PocketDuplexEventCallback>.of(
      _duplexListeners,
    )) {
      try {
        listener(event);
      } catch (error, stackTrace) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stackTrace,
            library: 'pocket_flutter',
            context: ErrorDescription('while delivering a duplex event'),
          ),
        );
      }
    }
  }

  /// Clears controller-owned native view registrations.
  void dispose() {
    _nativeViews.clear();
    _localAssetPathResolver = null;
    _attachedPackageAssetResolver = null;
  }
}

/// A Flutter-only PocketJS surface.
///
/// PocketJS is evaluated through FFI, but no AndroidView, UiKitView or
/// WebView is created. The guest emits typed binary draw frames. Flutter paints
/// rects, text and images through [CustomPainter]; videos are Flutter texture
/// widgets placed into the same stack and covered by the canvas painter.

final class _PocketCanvasGeometry {
  const _PocketCanvasGeometry({required this.size, required this.origin});

  final Size size;
  final Offset origin;
}

final class _PocketPerformanceFrameContext {
  const _PocketPerformanceFrameContext({
    required this.vsyncTimestamp,
    required this.wallClock,
    required this.refreshHz,
    required this.nativeMs,
    this.activeGapMs,
  });

  final Duration vsyncTimestamp;
  final DateTime wallClock;
  final double refreshHz;
  final double nativeMs;
  final double? activeGapMs;
}
