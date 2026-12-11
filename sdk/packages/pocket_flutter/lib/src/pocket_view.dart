import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';

import 'pocket_video_player.dart';

import 'pocket_assets.dart';
import 'pocket_binary_codec.dart';
import 'pocket_compositor.dart';
import 'flutter_frame_monitor.dart';
import 'pocket_display.dart';
import 'pocket_display_geometry.dart';
import 'pocket_duplex.dart';
import 'pocket_host_fonts.dart';
import 'pocket_model.dart';
import 'pocket_native_view.dart';
import 'pocket_package.dart';
import 'pocket_performance.dart';
import 'pocket_raw_text_input.dart';
import 'pocket_startup_progress.dart';
import 'pocket_recording.dart';
import 'pocket_memory_limits.dart';
import 'pocket_guest_security.dart';
import 'pocket_host_sdk_identity.dart';
import 'pocket_runtime.dart';
import 'pocket_runtime_deps.dart';
import 'pocket_semantics.dart';
import 'pocket_text_cache.dart';
import 'pocket_vector.dart';
import 'pocket_worker_runtime.dart';
import 'pocket_offload_runtime.dart';

part 'pocket_view_painter.dart';
part 'pocket_view_painter/canvas_painter.dart';
part 'pocket_view_painter/mesh_span_painter.dart';
part 'pocket_view_painter/rounded_clip_tracker.dart';
part 'pocket_surface.dart';
part 'pocket_surface/squircle_and_progressive.dart';
part 'pocket_view/pocket_view_widget.dart';
part 'pocket_view/view_controller.dart';
part 'pocket_view/state_keyboard_and_layout.dart';
part 'pocket_view/state_startup_and_runtime.dart';
part 'pocket_view/state_performance.dart';
part 'pocket_view/state_frame_and_tick.dart';
part 'pocket_view/state_display_and_safe_area.dart';
part 'pocket_view/state_resources_and_meshes.dart';
part 'pocket_view/state_video_playback.dart';
part 'pocket_view/state_video_diagnostics.dart';
part 'pocket_view/state_css_and_text_style.dart';
part 'pocket_view/state_text_input.dart';
part 'pocket_view/state_events_and_pointer.dart';
part 'pocket_view/state_scene_capture.dart';
part 'pocket_view/state_surface_builders.dart';

@visibleForTesting
PocketFrame? Function(PocketRuntime runtime, double deltaMilliseconds)?
debugPocketFrameDeltaAtOverride;

@visibleForTesting
Duration Function()? debugPocketNativeFrameDurationOverride;

@visibleForTesting
PocketRuntime Function(Size viewport)? debugPocketSelfOwnedRuntimeFactory;

@visibleForTesting
void Function({
  required double nativeMs,
  required double decodeMs,
  required double diffMs,
  PocketNativeStageTimings nativeStages,
})?
debugOnPocketTickAttribution;

@visibleForTesting
void Function({double? buildMs, double? paintMs})?
debugOnPocketFrameStageAttribution;

/// Test-only override for the bounded initial image-resource barrier.
///
/// Production startup uses [_PocketViewState._firstFrameResourceTimeout]. A
/// short override keeps timeout and cancellation behavior deterministic in
/// widget tests without sleeping on a real device.
@visibleForTesting
Duration? debugPocketFirstFrameResourceTimeoutOverride;

@visibleForTesting
Duration? debugPocketSwapResourceBarrierTimeoutOverride;

class _PocketViewState extends State<PocketView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static final PocketDisplayGeometrySource _defaultDisplayGeometry =
      PocketDisplayGeometryChannel();

  static const int _maxPointerSlots = 8;
  static const int _duplexPointerMessageType = 1;
  static const int _duplexPointerDown = 1;
  static const int _duplexPointerMove = 2;
  static const int _duplexPointerUp = 3;
  static const int _duplexPointerCancel = 4;
  static const int _maxVideoDiagnostics = 64;
  static const int _maxVideoPlaybackCommands = 128;
  static const int _maxVideoFailureEntries = 128;
  static const int _maxVideoRetiredIds = 128;
  static const int _maxVideoIdLength = 128;
  static const int _maxVideoRequestIdLength = 128;
  static const int _maxVideoTokenLength = 128;
  static const int _canvasBlockSize = 32;
  static const String _defaultSourceAsset = 'assets/app.js';
  static const String _defaultBytecodeAsset = 'assets/app.qjbc';
  static const String _defaultBytecodeMetadataAsset =
      'assets/app.bytecode.json';
  static const String _defaultPakAsset = 'assets/app.pak';

  static final Map<LogicalKeyboardKey, int> _defaultKeyboardButtonMap =
      <LogicalKeyboardKey, int>{
        LogicalKeyboardKey.arrowUp: 0x0010,
        LogicalKeyboardKey.arrowRight: 0x0020,
        LogicalKeyboardKey.arrowDown: 0x0040,
        LogicalKeyboardKey.arrowLeft: 0x0080,
        LogicalKeyboardKey.space: 0x4000,
        LogicalKeyboardKey.enter: 0x0008,
        LogicalKeyboardKey.numpadEnter: 0x0008,
        LogicalKeyboardKey.escape: 0x2000,
        LogicalKeyboardKey.tab: 0x0001,
        LogicalKeyboardKey.keyW: 0x0010,
        LogicalKeyboardKey.keyD: 0x0020,
        LogicalKeyboardKey.keyS: 0x0040,
        LogicalKeyboardKey.keyA: 0x0080,
        LogicalKeyboardKey.keyQ: 0x0100,
        LogicalKeyboardKey.keyE: 0x0200,
        LogicalKeyboardKey.keyJ: 0x8000,
        LogicalKeyboardKey.keyK: 0x1000,
        LogicalKeyboardKey.keyZ: 0x4000,
        LogicalKeyboardKey.keyX: 0x2000,
      };

  late final PocketViewController _controller =
      widget.controller ?? PocketViewController();

  PocketRuntime? _runtime;

  PocketDuplexChannel? _duplexChannel;

  Timer? _idleWakeTimer;

  static const int _maxImmediateControlPumpsPerFrame = 16;

  bool _wakePendingUntilTickerCreated = false;

  bool _deliveringGuestOutput = false;

  bool _workPublishedDuringGuestOutput = false;

  bool _immediateControlPumpScheduled = false;

  bool _immediateControlPumpPendingAfterDelivery = false;

  int _immediateControlPumpsThisFrame = 0;

  bool _immediateControlPumpResetScheduled = false;

  Duration? _idleStartedAt;

  bool _resumedFromIdle = false;

  PocketFrame _frame = PocketFrame.empty();

  PocketSurfaceFrame? _auxiliaryFrame;

  final Map<String, ui.Image> _images = <String, ui.Image>{};

  final Map<String, bool> _imageLinear = <String, bool>{};

  final PocketVectorCache _vectorCache = PocketVectorCache();

  final Map<String, List<ui.Image>> _meshImageLevels =
      <String, List<ui.Image>>{};

  final Map<String, Future<void>> _loadingMeshImageLevels =
      <String, Future<void>>{};

  final Set<String> _activeMeshImageAssets = <String>{};

  late final PocketTextLayoutCache _textLayoutCache = PocketTextLayoutCache(
    capacity: widget.textLayoutCacheCapacity,
  );

  final Map<String, VideoPlayerController> _videos =
      <String, VideoPlayerController>{};

  final ValueNotifier<int> _sceneRevision = ValueNotifier<int>(0);

  final ValueNotifier<int> _editorRevision = ValueNotifier<int>(0);

  double? _renderDevicePixelRatio;

  int _invalidationBatchDepth = 0;

  bool _sceneInvalidationPending = false;

  bool _editorInvalidationPending = false;

  int _sceneBuildCount = 0;

  int _editorBuildCount = 0;

  final Set<String> _loadingImages = <String>{};

  final Map<String, int> _loadingImageRevisions = <String, int>{};

  final Map<String, int> _imageEpochs = <String, int>{};

  final Map<String, int> _imageResourceRevisions = <String, int>{};

  final Set<String> _loadingVideos = <String>{};

  final Set<String> _failedImages = <String>{};

  final LinkedHashSet<({String id, String asset})> _failedVideos =
      LinkedHashSet<({String id, String asset})>();

  final Map<String, String> _videoFailureAssets = <String, String>{};

  final Map<String, String> _videoAssets = <String, String>{};

  final Map<String, String> _videoSourceKinds = <String, String>{};

  int _swapFrameGeneration = 0;

  final Set<String> _deferredReleasedImages = <String>{};

  final Map<String, String> _loadingVideoAssets = <String, String>{};

  final Map<String, String> _videoTokens = <String, String>{};

  final Map<String, bool> _videoLooping = <String, bool>{};

  final Map<String, int> _videoEpochs = <String, int>{};

  int _nextVideoEpoch = 1;

  final Map<String, bool> _videoVisibility = <String, bool>{};

  final LinkedHashSet<String> _videoKnownIds = LinkedHashSet<String>();

  final LinkedHashSet<String> _videoReleasedIds = LinkedHashSet<String>();

  final Set<String> _videoFrameIds = <String>{};

  final Map<String, _PocketVideoDiagnostic> _videoDiagnostics =
      <String, _PocketVideoDiagnostic>{};

  final Map<String, VoidCallback> _videoDiagnosticListeners =
      <String, VoidCallback>{};

  final Map<String, Future<void>> _videoPlaybackPumps =
      <String, Future<void>>{};

  final Map<String, VideoPlayerController> _videoPlaybackPumpVideos =
      <String, VideoPlayerController>{};

  final Map<int, int> _pointerSlots = <int, int>{};

  final Map<int, int> _pointerSurfaceIds = <int, int>{};

  final FocusNode _keyboardFocusNode = FocusNode(
    debugLabel: 'pocket-keyboard-input',
  );

  final Set<LogicalKeyboardKey> _pressedKeyboardKeys = <LogicalKeyboardKey>{};

  final Map<int, PocketCompositorSlot> _lastCompositorSlots =
      <int, PocketCompositorSlot>{};

  final GlobalKey _sceneCaptureBoundaryKey = GlobalKey(
    debugLabel: 'pocket-view-scene-capture',
  );

  final List<Map<String, dynamic>> _pendingPointerMessages =
      <Map<String, dynamic>>[];

  final Map<int, Offset> _outsideTextInputPointerOrigins = <int, Offset>{};

  final Map<int, Offset> _textInputTapRegionDowns = <int, Offset>{};

  final List<_PocketGestureRegion> _guestGestureRegions =
      <_PocketGestureRegion>[];

  final Map<String, bool> _videoDesiredPlayback = <String, bool>{};

  final Map<String, int> _videoSeeking = <String, int>{};

  final Map<String, String?> _videoSeekEndTokens = <String, String?>{};

  final Map<String, String?> _videoEndedTokens = <String, String?>{};

  String? _rawTextInputId;

  final Map<PhysicalKeyboardKey, String> _rawKeyNames =
      <PhysicalKeyboardKey, String>{};

  Rect? _rawTextInputRect;

  PocketRawTextClient? _rawTextClient;

  Size _rawTextScale = const Size(1, 1);

  final GlobalKey _rawTextAnchorKey = GlobalKey(
    debugLabel: 'pocket-raw-text-anchor',
  );

  String? _textInputId;

  String? _textInputEditingSession;

  int _textInputRevision = 0;

  int _textInputJsRevision = 0;

  Rect? _textInputRect;

  Rect? _textInputClipRect;

  TextEditingController? _textInputController;

  FocusNode? _textInputFocusNode;

  TextInputType _textInputKeyboardType = TextInputType.text;

  TextInputAction _textInputAction = TextInputAction.done;

  bool _textInputObscure = false;

  bool _textInputAutocorrect = true;

  bool _textInputDigitsOnly = false;

  int? _textInputMaxLines = 1;

  int? _textInputMinLines;

  String? _textInputHintText;

  Color _textInputTextColor = const Color(0xff283444);

  Color _textInputHintColor = const Color(0xff667485);

  Color _textInputFillColor = Colors.white;

  Color _textInputBorderColor = const Color(0xff9aa5b2);

  Color _textInputFocusedBorderColor = const Color(0xff2676cb);

  Color? _textInputCaretColor;

  double _textInputBorderRadius = 8;

  double _textInputFontSize = 14;

  double _textInputVisualScale = 1;

  FontWeight _textInputFontWeight = FontWeight.normal;

  double _textInputPaddingHorizontal = 12;

  double _textInputPaddingVertical = 8;

  double _textInputOffsetY = 0;

  bool _applyingTextInputValue = false;

  bool _suppressTextInputFocusEvents = false;

  FocusNode? _scheduledTextInputBlurNode;

  String? _scheduledOutsideTextInputId;

  Ticker? _ticker;

  Duration? _lastSchedulerTimestamp;

  int _idleWakeCreditMicroseconds = 0;

  bool _isDisposed = false;

  final Completer<void> _disposeSignal = Completer<void>();

  double _firstFrameDeltaMs = 1000.0 / 60.0;

  Object? _error;

  bool _loading = true;

  PocketStartupProgress _startupProgress = const PocketStartupProgress(
    stage: PocketStartupStage.startingRuntime,
  );

  bool _ownsRuntime = false;

  bool _lifecyclePaused = false;

  bool _started = false;

  Size? _hostConstraints;

  Size? _pendingResize;

  bool _resizeScheduled = false;

  bool _resizeUnavailable = false;

  Duration? _performanceWindowStart;

  Duration? _performanceLastTick;

  int _performanceFrames = 0;

  double _performanceMaxGapMs = 0;

  int _performanceSlowFrames = 0;

  final List<double> _performanceNativeDurationsMs = <double>[];

  final List<double> _performanceDecodeDurationsMs = <double>[];

  final List<double> _performanceDiffDurationsMs = <double>[];

  final List<double> _performanceBuildDurationsMs = <double>[];

  final List<double> _performancePaintDurationsMs = <double>[];

  final List<double> _performanceNativeJsTickDurationsMs = <double>[];

  final List<double> _performanceNativeLive2dUpdateDurationsMs = <double>[];

  final List<double> _performanceNativeLive2dEmitDurationsMs = <double>[];

  final List<double> _performanceNativeRelayoutDurationsMs = <double>[];

  final List<double> _performanceNativeDrawDecodeDurationsMs = <double>[];

  final List<double> _performanceNativeSpliceDurationsMs = <double>[];

  final List<double> _performanceNativeEncodeDurationsMs = <double>[];

  final List<double> _performanceNativeOtherDurationsMs = <double>[];

  int _currentTickDiffMicroseconds = 0;

  int _currentFrameBuildMicroseconds = 0;

  bool _hasCurrentFrameBuild = false;

  int _currentFramePaintMicroseconds = 0;

  bool _hasCurrentFramePaint = false;

  bool _frameStageFlushScheduled = false;

  late final ValueSetter<int> _paintMicrosecondsCallback =
      _onCanvasPaintMicroseconds;

  final List<_PocketPerformanceFrameContext> _performanceFrameContexts =
      <_PocketPerformanceFrameContext>[];

  final List<FrameTiming> _pendingFrameTimings = <FrameTiming>[];

  final Set<int> _pendingFrameTimingKeys = <int>{};

  final Set<int> _handledFrameTimingKeys = <int>{};

  final List<PocketLongFrameEvent> _performanceLongFrameEvents =
      <PocketLongFrameEvent>[];

  final Map<DateTime, PocketLongFrameEvent> _deliveredLongFrameEvents =
      <DateTime, PocketLongFrameEvent>{};

  final Set<DateTime> _dirtyDeliveredLongFrameTimestamps = <DateTime>{};

  DateTime? _lastUnmatchedLongFrameTimestamp;

  bool _frameTimingListenerAttached = false;

  double _refreshHz = 60;

  final GlobalKey _hostKey = GlobalKey(debugLabel: 'pocket-host');

  Widget? _retainedSceneWidget;

  late final PocketDisplayGeometrySource _displayGeometry =
      widget.displayGeometry ?? _defaultDisplayGeometry;

  late final PocketDisplayGeometryUpdate _displayGeometryListener =
      _onDisplayGeometryUpdate;

  PocketDisplayGeometrySnapshot _displayGeometrySnapshot =
      const PocketDisplayGeometrySnapshot.empty();

  bool _displayGeometryStarted = false;

  bool _safeAreaReportScheduled = false;

  Size? _reportedViewport;

  EdgeInsets? _reportedSafeArea;

  double? _reportedKeyboardInset;

  String? _reportedReservedRegionsKey;

  Animation<double>? _observedRouteAnimation;

  Animation<double>? _observedRouteSecondaryAnimation;

  late final AnimationStatusListener _routePrimaryStatusListener =
      _onPrimaryRouteAnimationStatusChanged;

  late final AnimationStatusListener _routeSecondaryStatusListener =
      _onSecondaryRouteAnimationStatusChanged;

  bool _accessibilityPreferencesReportScheduled = false;

  String? _reportedAccessibilityPreferencesKey;

  PocketSemanticsSnapshot _semanticSnapshot = const PocketSemanticsSnapshot(
    generation: 0,
    nodes: <PocketSemanticsNode>[],
  );

  PocketRecordingController? _ownedRecordingController;

  bool _deferredViewHostFontRefresh = false;

  @override
  void initState() {
    super.initState();
    unawaited(_PocketGlassFilterState.prewarmShaders());
    WidgetsBinding.instance.addObserver(this);
    PaintingBinding.instance.systemFonts.addListener(_onSystemFontsChanged);
    _syncFrameTimingListener();
    _startDisplayGeometry();
  }

  @override
  void didUpdateWidget(covariant PocketView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enableSceneCapture != widget.enableSceneCapture) {
      throw StateError(
        'Remount PocketView to change scene capture configuration',
      );
    }
    if (oldWidget.memoryLimits != widget.memoryLimits) {
      throw StateError('Remount PocketView to change memory limits');
    }
    if (!identical(oldWidget.recordingFactory, widget.recordingFactory)) {
      throw StateError('Remount PocketView to change its recording factory');
    }
    if (!mapEquals(oldWidget.compositorSurfaces, widget.compositorSurfaces)) {
      final runtime = _runtime;
      if (runtime != null) {
        if (runtime is! PocketCompositorRuntime) {
          throw StateError('Remount PocketView to change compositor registration');
        }
        (runtime as PocketCompositorRuntime).configureCompositor(
          widget.compositorSurfaces,
        );
      }
      _markSceneNeedsBuild();
    }
    if (oldWidget.textLayoutCacheCapacity != widget.textLayoutCacheCapacity) {
      throw StateError('Remount PocketView to change textLayoutCacheCapacity');
    }
    if (oldWidget.inputEnabled && !widget.inputEnabled) {
      _cancelPointerSequences();
      _clearKeyboardButtons();
      _dismissRawTextInput(reason: 'unavailable', rebuild: false);
      _dismissTextInput(reason: 'focus.lost', rebuild: false);
    }
    if (oldWidget.keyboardInputEnabled && !widget.keyboardInputEnabled) {
      _clearKeyboardButtons();
      _keyboardFocusNode.unfocus();
    }
    if (_rawTextInputId != null &&
        ((oldWidget.rawTextInputEnabled && !widget.rawTextInputEnabled) ||
            (oldWidget.keyboardInputEnabled && !widget.keyboardInputEnabled))) {
      _dismissRawTextInput(reason: 'unavailable', rebuild: false);
    }
    if (!mapEquals(oldWidget.keyboardButtonMap, widget.keyboardButtonMap)) {
      // Recompute from the physical keys still held. This matters when an app
      // changes skins/bindings while a key is down: a removed alias must not
      // leave a stale BTN bit latched in the guest.
      _syncKeyboardButtons();
    }
    final fallbackChanged = !listEquals(
      oldWidget.fontFamilyFallback,
      widget.fontFamilyFallback,
    );
    if (fallbackChanged) {
      final runtime = _runtime;
      if (runtime is FfiPocketRuntime &&
          runtime.isHostFontRefreshDeferredForRecording) {
        _deferredViewHostFontRefresh = true;
        syncPocketHostFonts(
          runtime,
          fontFamilyFallback: widget.fontFamilyFallback,
        );
      } else {
        _textLayoutCache.clear();
        if (runtime != null &&
            syncPocketHostFonts(
              runtime,
              fontFamilyFallback: widget.fontFamilyFallback,
            )) {
          _wakeTicker();
        }
      }
    }
    final viewportProjectionChanged =
        oldWidget.viewportReferenceWidth != widget.viewportReferenceWidth ||
        oldWidget.viewportScale != widget.viewportScale;
    final simulatedGeometryChanged =
        oldWidget.simulatedSafeArea != widget.simulatedSafeArea ||
        !listEquals(
          oldWidget.simulatedReservedRegions,
          widget.simulatedReservedRegions,
        );
    if (_fadeOnlyForTranslatedCompositor(oldWidget) !=
            _fadeOnlyForTranslatedCompositor(widget) ||
        oldWidget.inputEnabled != widget.inputEnabled ||
        viewportProjectionChanged ||
        oldWidget.viewport != widget.viewport ||
        oldWidget.enableDuplexPointerInput != widget.enableDuplexPointerInput ||
        oldWidget.vectorRenderMode != widget.vectorRenderMode ||
        fallbackChanged ||
        !identical(oldWidget.hostSurfaceBuilder, widget.hostSurfaceBuilder) ||
        !setEquals(
          oldWidget.hostSurfaceResidents,
          widget.hostSurfaceResidents,
        )) {
      _markSceneNeedsBuild();
    }
    if (oldWidget.viewport != widget.viewport || viewportProjectionChanged) {
      final viewport = _desiredRuntimeViewport;
      if (_isUsableSize(viewport) &&
          (widget.viewport != null || viewportProjectionChanged)) {
        _scheduleResize(viewport!);
      }
      _scheduleSafeAreaReport();
    } else if (simulatedGeometryChanged) {
      _scheduleSafeAreaReport();
    }
    final oldBounds = oldWidget.compositorBounds;
    final bounds = widget.compositorBounds;
    final compositorViewportChanged =
        oldWidget.compositorViewport != widget.compositorViewport ||
        oldWidget.preserveCompositorDisplayGeometry !=
            widget.preserveCompositorDisplayGeometry;
    // For a fullscreen slot, the reporting reference subtracts the slot
    // origin from the translated RenderBox. A pure translation cancels out.
    // Embedded children still depend on their physical intersection.
    final anchoredTranslation =
        widget.preserveCompositorDisplayGeometry &&
        !compositorViewportChanged &&
        !viewportProjectionChanged &&
        oldBounds != null &&
        bounds != null &&
        oldBounds.topLeft != bounds.topLeft &&
        oldBounds.size == bounds.size;
    if (!anchoredTranslation &&
        (oldWidget.geometryRevision != widget.geometryRevision ||
            oldBounds != bounds ||
            compositorViewportChanged)) {
      _scheduleSafeAreaReport();
    }
    if (oldWidget.active != widget.active) _syncGuestActivity();
    final wasCollecting =
        oldWidget.showDebugFps || oldWidget.onPerformanceSample != null;
    final isCollecting =
        widget.showDebugFps || widget.onPerformanceSample != null;
    if (wasCollecting != isCollecting) {
      _resetPerformanceWindow();
      // The performance window is intentionally restarted when collection is
      // toggled. Do not let an idle interval from the previous window be
      // consumed by the first sample in the new window.
      _resumedFromIdle = false;
      _idleStartedAt = null;
      _markSceneNeedsBuild();
    }
    _syncFrameTimingListener();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Register the inherited dependency explicitly; the actual lookup is
    // performed later from the host RenderBox after layout. Depend on the
    // current ModalRoute as well so route coverage changes wake a sleeping
    // guest when its view becomes visible again.
    MediaQuery.maybeOf(context);
    _observeRouteTransitions(ModalRoute.of(context));
    _syncRenderDevicePixelRatio();
    _wakeTicker();
    _scheduleStartIfReady();
    _scheduleSafeAreaReport();
    _scheduleAccessibilityPreferencesReport();
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    _wakeTicker();
    // MediaQuery updates its inherited data in response to this callback. Read
    // it on the next frame so the payload contains the new official values.
    _scheduleAccessibilityPreferencesReport();
  }

  @override
  void didChangeTextScaleFactor() {
    super.didChangeTextScaleFactor();
    _scheduleAccessibilityPreferencesReport();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _syncRenderDevicePixelRatio();
    // viewPadding can change on rotation, multi-window moves, or a system
    // bar transition. Report it after layout so the host rectangle and its
    // intersection with the FlutterView are current. The report also carries
    // the logical keyboard inset so a guest can reposition its requested rect
    // after the system keyboard changes the available viewport. Do not infer
    // an input-session close from a transient zero inset: iOS can publish a
    // zero while the keyboard is transitioning, and the Flutter focus node or
    // an explicit guest close is the authoritative dismissal signal.
    _wakeTicker();
    _scheduleSafeAreaReport();
  }

  static double _durationMilliseconds(Duration duration) =>
      duration.inMicroseconds / Duration.microsecondsPerMillisecond;

  static double _durationListP95(List<double> values) {
    if (values.isEmpty) return 0;
    final sorted = List<double>.of(values)..sort();
    final index = ((sorted.length - 1) * 0.95).ceil();
    return sorted[index];
  }

  static bool _isVisibleApplicationSurface(
    PocketHostSurfaceOp op,
    PocketFrame frame,
  ) {
    var rect = Rect.fromLTWH(op.x, op.y, op.width, op.height);
    final clip = op.clip;
    if (clip != null) {
      rect = rect.intersect(
        Rect.fromLTWH(clip.x, clip.y, clip.width, clip.height),
      );
    }
    final frameBounds = Rect.fromLTWH(0, 0, frame.width, frame.height);
    rect = rect.intersect(frameBounds);
    return rect.width > 0 && rect.height > 0;
  }

  static const Duration _firstFrameResourceTimeout = Duration(seconds: 5);

  static const List<int> _meshImageLevelDivisors = <int>[2, 4, 8];

  static const int _minMeshImageSourceDimension = 256;

  static const int _minMeshImageLevelDimension = 64;

  static const bool _meshImageLevelsEnabled = bool.fromEnvironment(
    'POCKET_MESH_IMAGE_LEVELS',
    defaultValue: true,
  );

  static final RegExp _cssHexBodyRegex = RegExp(r'^[0-9a-fA-F]+$');

  static final RegExp _cssColorFuncRegex = RegExp(
    r'^(rgba?|hsla?)\(([\s\S]*)\)$',
    caseSensitive: false,
  );

  static final RegExp _cssNumOrPercentRegex = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+))(%?)$',
  );

  static final RegExp _cssHueRegex = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+))(deg|rad|grad|turn)?$',
    caseSensitive: false,
  );

  static final RegExp _cssPercentRegex = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+))%$',
  );

  static final RegExp _cssWhitespaceRegex = RegExp(r'\s+');

  @override
  void dispose() {
    _isDisposed = true;
    if (!_disposeSignal.isCompleted) _disposeSignal.complete();
    PaintingBinding.instance.systemFonts.removeListener(_onSystemFontsChanged);
    WidgetsBinding.instance.removeObserver(this);
    if (_frameTimingListenerAttached) {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
      _frameTimingListenerAttached = false;
    }
    _detachRouteTransitions();
    unawaited(_stopDisplayGeometry());
    _cancelScheduledWake();
    _idleStartedAt = null;
    _resumedFromIdle = false;
    _ticker?.dispose();
    _ticker = null;
    _clearKeyboardButtons();
    _pressedKeyboardKeys.clear();
    _keyboardFocusNode.dispose();
    _pointerSlots.clear();
    _pendingPointerMessages.clear();
    _outsideTextInputPointerOrigins.clear();
    _textInputTapRegionDowns.clear();
    _guestGestureRegions.clear();
    _dismissTextInput(reason: 'runtime.dispose', rebuild: false);
    _closeTextInput(rebuild: false);
    _closeRawTextInput(rebuild: false);
    _sceneRevision.dispose();
    _editorRevision.dispose();
    for (final image in _images.values) {
      image.dispose();
    }
    for (final levels in _meshImageLevels.values) {
      for (final image in levels) {
        image.dispose();
      }
    }
    _meshImageLevels.clear();
    _activeMeshImageAssets.clear();
    for (final asset in <String>{
      ..._loadingImages,
      ..._loadingMeshImageLevels.keys,
    }) {
      _imageEpochs[asset] = (_imageEpochs[asset] ?? 0) + 1;
    }
    _loadingImages.clear();
    _loadingImageRevisions.clear();
    _loadingMeshImageLevels.clear();
    _vectorCache.dispose();
    _textLayoutCache.dispose();
    final retiringVideoIds = <String>{..._loadingVideos, ..._videos.keys};
    final retiringVideoAssets = <String, String>{
      for (final id in retiringVideoIds)
        id: _videoAssets[id] ?? _loadingVideoAssets[id] ?? '',
    };
    for (final id in retiringVideoIds) {
      _videoEpochs[id] = (_videoEpochs[id] ?? 0) + 1;
    }
    for (final entry in _videos.entries) {
      final listener = _videoDiagnosticListeners.remove(entry.key);
      if (listener != null) entry.value.removeListener(listener);
    }
    _loadingVideos.clear();
    _loadingVideoAssets.clear();
    _videoVisibility.clear();
    _videoKnownIds.clear();
    _videoReleasedIds.clear();
    _videoFrameIds.clear();
    _videoDesiredPlayback.clear();
    _videoPlaybackPumps.clear();
    _videoPlaybackPumpVideos.clear();
    _videoAssets.clear();
    _videoSourceKinds.clear();
    _deferredReleasedImages.clear();
    final videos = _videos.values.toList(growable: false);
    _videos.clear();
    for (final id in retiringVideoIds) {
      _emitVideoState(
        id,
        asset: retiringVideoAssets[id] ?? '',
        state: 'disposed',
      );
    }
    for (final video in videos) {
      unawaited(video.dispose());
    }
    _detachRuntime(fallback: widget.runtime);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.inactive:
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _pauseForLifecycle();
      case AppLifecycleState.resumed:
        _resumeFromLifecycle();
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = LayoutBuilder(
      key: _hostKey,
      builder: (context, constraints) {
        _observeConstraints(constraints);
        final content = _buildContent(context);
        final background =
            widget.backgroundColor ??
            (_error != null ? const Color(0xff101827) : null);
        return background == null
            ? content
            : ColoredBox(color: background, child: content);
      },
    );
    final keyboardInput = _wrapKeyboardInput(layout);
    return widget.enableSceneCapture
        ? RepaintBoundary(key: _sceneCaptureBoundaryKey, child: keyboardInput)
        : keyboardInput;
  }

  /// Shared backdrop capture keys per compositor surface, reused by group
  /// ordinal so an unchanged layout keeps identical keys across frames.
  final Map<int, List<BackdropKey>> _glassBackdropKeys =
      <int, List<BackdropKey>>{};

  static bool _fadeOnlyForTranslatedCompositor(PocketView view) {
    if (!view.preserveCompositorDisplayGeometry) return false;
    final x = view.compositorBounds?.left.abs() ?? 0;
    final width = view.compositorViewport?.width ?? 0;
    return x > 0.001 && x < width;
  }

  @visibleForTesting
  int get idleWakeCreditMicroseconds => _idleWakeCreditMicroseconds;

  @visibleForTesting
  bool get isTickerActive => _ticker?.isActive ?? false;

  @visibleForTesting
  bool get hasScheduledWake => _idleWakeTimer != null;

  @visibleForTesting
  int get debugSceneRevision => _sceneRevision.value;

  @visibleForTesting
  int get debugEditorRevision => _editorRevision.value;

  @visibleForTesting
  int get debugSceneBuildCount => _sceneBuildCount;

  @visibleForTesting
  int get debugEditorBuildCount => _editorBuildCount;

  @visibleForTesting
  void debugReportFrameTimings(List<FrameTiming> timings) =>
      _onFrameTimings(timings);

  void _onFrameTimings(List<FrameTiming> timings) =>
      _onFrameTimingsImpl(timings);

  void _onSystemFontsChanged() => _onSystemFontsChangedImpl();

  void _onTextInputChanged() => _onTextInputChangedImpl();

  void _onTextInputFocusChanged() => _onTextInputFocusChangedImpl();

  void _onOwnedRecordingFinished() => _onOwnedRecordingFinishedImpl();

  void _setViewState(VoidCallback fn) => setState(fn);
}
