part of '../pocket_system_host.dart';

final class _RuntimeInstance {
  _RuntimeInstance({
    required this.instanceId,
    required this.appId,
    required this.config,
    required this.isSystemUI,
    required this.ownerGeneration,
  });

  final String instanceId;
  final String appId;
  PocketAppConfig config;
  final bool isSystemUI;
  final int ownerGeneration;
  late PocketSession session;
  Completer<void>? firstFrame;
  Completer<void>? firstVisibleFrame;
  int observedGeneration = 0;
  int? backGestureGeneration;
  int announcedGeneration = 0;
  int? reportedFailureGeneration;
  bool firstFrameReady = false;
  bool hasEverProducedFrame = false;
  bool compositorVisible = false;
  bool compositorFocused = false;
  int compositorGeometryRevision = 0;
  Rect? compositorBounds;
  Rect? compositorVisibleClip;
  Size? compositorLogicalViewport;
  final ValueNotifier<PocketSimulatedDisplay?> simulatedDisplay =
      ValueNotifier<PocketSimulatedDisplay?>(null);
  bool get isFirstVisibleFrameReady =>
      firstFrameReady &&
      session.failure == null &&
      (isSystemUI || compositorVisible);
  PocketLaunchPermit? admittedLaunchPermit;
  Timer? launchPermitExpiryTimer;
  bool closing = false;
  Future<void>? closeFuture;
  Object? startupError;
  late VoidCallback changeListener;
  final GlobalKey<PocketGuestSessionState> guestKey =
      GlobalKey<PocketGuestSessionState>();
}

final class _MiniAppBootstrapFacts {
  const _MiniAppBootstrapFacts({
    required this.metadata,
    required this.manifest,
    required this.version,
    required this.build,
  });

  final Map<String, dynamic> metadata;
  final Object? manifest;
  final String? version;
  final int? build;
}

final class _PocketBackInputBoundary extends StatefulWidget {
  const _PocketBackInputBoundary({
    required this.controller,
    this.enabled = true,
    required this.nativeEdgeExitEnabled,
    required this.nativeExitRoute,
    required this.onUnhandled,
    required this.child,
  });

  final PocketSystemHostController controller;
  final bool enabled;
  final bool nativeEdgeExitEnabled;
  final TransitionRoute<dynamic>? nativeExitRoute;
  final VoidCallback onUnhandled;
  final Widget child;

  @override
  State<_PocketBackInputBoundary> createState() =>
      _PocketBackInputBoundaryState();
}

final class _PocketBackInputBoundaryState
    extends State<_PocketBackInputBoundary> {
  bool _backPending = false;
  String? _gestureId;
  Future<bool>? _gestureAcceptance;
  bool? _gestureHandled;
  Map<String, dynamic>? _latestGesture;
  TransitionRoute<dynamic>? _gestureExitRoute;
  TransitionRoute<dynamic>? _nativePreviewRoute;

  @override
  void didUpdateWidget(covariant _PocketBackInputBoundary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      final id = _gestureId;
      if (id != null) {
        widget.controller._updateBackGesture(<String, dynamic>{
          'gestureId': id,
          'phase': 'cancel',
        });
      }
      _gestureId = null;
      _gestureAcceptance = null;
      _gestureHandled = null;
      _latestGesture = null;
      _gestureExitRoute = null;
      _cancelNativePreview();
      widget.controller._cancelForwardedPointerGesture();
    } else if ((oldWidget.nativeEdgeExitEnabled &&
            !widget.nativeEdgeExitEnabled) ||
        oldWidget.nativeExitRoute != widget.nativeExitRoute) {
      _cancelNativePreview();
    }
  }

  void _onGesture(Map<String, dynamic> input) {
    final id = input['gestureId'] as String;
    final phase = input['phase'];
    if (phase == 'start') {
      if (_backPending) return;
      _gestureId = id;
      _gestureHandled = null;
      _gestureExitRoute = widget.nativeExitRoute;
      _latestGesture = Map<String, dynamic>.of(input);
      final acceptance = widget.controller._beginBackGesture(input);
      _gestureAcceptance = acceptance;
      unawaited(_startNativePreviewAfterDecline(id, acceptance));
      return;
    }
    if (_gestureId != id) return;
    _latestGesture = Map<String, dynamic>.of(input);
    widget.controller._updateBackGesture(input);
    if (_gestureHandled == false && (phase == 'update' || phase == 'end')) {
      _updateNativePreview(input);
    }
    if (phase != 'end' && phase != 'cancel') return;
    final acceptance = _gestureAcceptance;
    unawaited(() async {
      final handled = await _resolvedAcceptance(
        acceptance ?? Future<bool>.value(false),
      );
      if (!mounted || _gestureId != id) return;
      _gestureHandled = handled;
      _gestureId = null;
      _gestureAcceptance = null;
      _latestGesture = null;
      if (handled || phase == 'cancel') {
        _cancelNativePreview();
        _gestureExitRoute = null;
        return;
      }
      if (phase == 'end') _updateNativePreview(input);
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (!handled &&
          phase == 'end' &&
          input['fallbackCompleted'] == true &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
        await _requestBack(source: 'edgeGesture');
      } else {
        _cancelNativePreview();
        _gestureExitRoute = null;
      }
    }());
  }

  Future<void> _startNativePreviewAfterDecline(
    String gestureId,
    Future<bool> acceptance,
  ) async {
    final handled = await _resolvedAcceptance(acceptance);
    if (!mounted || _gestureId != gestureId) return;
    _gestureHandled = handled;
    if (handled) return;
    final latest = _latestGesture;
    if (latest != null && latest['phase'] != 'cancel') {
      _updateNativePreview(latest);
    }
  }

  Future<bool> _resolvedAcceptance(Future<bool> acceptance) async {
    try {
      return await acceptance;
    } on Object {
      return false;
    }
  }

  void _updateNativePreview(Map<String, dynamic> input) {
    if (!widget.nativeEdgeExitEnabled || input['phase'] == 'cancel') return;
    final rawProgress = input['progress'];
    final progress = rawProgress is num
        ? rawProgress.toDouble().clamp(0.0, 1.0)
        : 0.0;
    var route = _nativePreviewRoute;
    if (route == null) {
      route = _gestureExitRoute ?? widget.nativeExitRoute;
      if (route == null ||
          !route.isCurrent ||
          route.navigator?.canPop() != true ||
          route.animation?.isCompleted != true) {
        return;
      }
      route.handleStartBackGesture(progress: 1.0 - progress);
      _nativePreviewRoute = route;
      return;
    }
    if (!route.isCurrent) {
      _cancelNativePreview();
      return;
    }
    route.handleUpdateBackGestureProgress(progress: 1.0 - progress);
  }

  void _cancelNativePreview() {
    final route = _nativePreviewRoute;
    _nativePreviewRoute = null;
    // TransitionRoute's cancel path both restores an unpopped route and
    // balances didStartUserGesture after a pop already began.
    route?.handleCancelBackGesture();
  }

  @override
  void dispose() {
    final id = _gestureId;
    if (id != null)
      widget.controller._updateBackGesture(<String, dynamic>{
        'gestureId': id,
        'phase': 'cancel',
      });
    _gestureId = null;
    _gestureAcceptance = null;
    _gestureHandled = null;
    _latestGesture = null;
    _gestureExitRoute = null;
    _cancelNativePreview();
    super.dispose();
  }

  Future<void> _requestBack({required String source}) async {
    if (_backPending) return;
    _backPending = true;
    try {
      var handled = false;
      try {
        handled = await widget.controller.requestBack();
      } catch (_) {
        handled = false;
      }
      debugPrint('[PocketBack] boundary($source): handled=$handled');
      if (source == 'edgeGesture') {
        try {
          final exitRoute = _gestureExitRoute;
          if (mounted &&
              !handled &&
              widget.nativeEdgeExitEnabled &&
              (exitRoute == null || exitRoute.isCurrent)) {
            widget.onUnhandled();
          }
        } finally {
          _cancelNativePreview();
          _gestureExitRoute = null;
        }
      } else if (mounted && !handled) {
        widget.onUnhandled();
      }
    } finally {
      _backPending = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    double hostWidth() =>
        (context.size?.width ?? MediaQuery.sizeOf(context).width).clamp(
          1.0,
          double.infinity,
        );
    return PopScope<Object?>(
      canPop: !widget.enabled,
      onPopInvokedWithResult: (didPop, _) {
        if (widget.enabled && !didPop) {
          unawaited(_requestBack(source: 'popScope'));
        }
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: widget.enabled
            ? (event) => widget.controller._handleHostPointerDown(
                event,
                hostWidth: hostWidth(),
              )
            : null,
        onPointerMove: widget.enabled
            ? widget.controller._handleHostPointerMove
            : null,
        onPointerUp: widget.controller._handleHostPointerUp,
        onPointerCancel: widget.controller._handleHostPointerCancel,
        child: PocketEdgeBackListener(
          onGesture: widget.enabled ? _onGesture : null,
          child: widget.child,
        ),
      ),
    );
  }
}

final class _ForwardedPointerGesture {
  _ForwardedPointerGesture({
    required this.pointerId,
    required this.gestureId,
    required this.origin,
    required this.targetWidth,
    required this.hostWidth,
    required this.startX,
    required this.baseParams,
    required this.peakDx,
    required this.lastDx,
  });

  final int pointerId;
  final String gestureId;
  final String origin;
  final double targetWidth;
  final double hostWidth;
  final double startX;
  final Map<String, dynamic> baseParams;
  double peakDx;
  double lastDx;
}

final class _NativeBackGesture {
  _NativeBackGesture(this.start, this.focused)
    : focusedGeneration = focused?.session.generation;
  final Map<String, dynamic> start;
  final _RuntimeInstance? focused;
  final int? focusedGeneration;
  Map<String, dynamic>? latest;
  _RuntimeInstance? target;
  int? generation;
}

final class _PendingPlatformRequest {
  _PendingPlatformRequest({
    required this.requestId,
    required this.capability,
    required this.targetAppId,
    required this.source,
    required this.sourceGeneration,
    required this.systemGeneration,
    required this.completer,
    required this.timer,
  });

  final String requestId;
  final String capability;
  final String? targetAppId;
  final _RuntimeInstance source;
  final int sourceGeneration;
  final int systemGeneration;
  final Completer<Object?> completer;
  final Timer timer;
  PocketCancellationToken? cancellation;
}

PocketAppConfig _ensureSystemCaps(
  PocketAppConfig config, {
  String? openPlatformCapability,
}) {
  final requiredCaps = <String>{
    _compositorSurfacesCapability,
    'system.runtime.renewPermit',
    if (openPlatformCapability != null && openPlatformCapability.isNotEmpty)
      openPlatformCapability,
  };
  if (requiredCaps.every(config.additionalCapabilities.contains)) {
    return config;
  }
  return config.copyWith(
    additionalCapabilities: <String>{
      ...config.additionalCapabilities,
      ...requiredCaps,
    },
  );
}

final class _SystemRuntimePlugin extends PocketPlugin {
  _SystemRuntimePlugin(
    this.host,
    this.trustedSystemAppId,
    this.ownerGeneration,
  );

  final _PocketSystemHostState host;
  final String trustedSystemAppId;
  final int ownerGeneration;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: 'pocket.system.runtime',
    version: '1.0.0',
    capabilities: <String, PocketPluginCapability>{
      for (final capability in _systemRequestCapabilities)
        capability: PocketPluginCapability(
          name: capability,
          kind: PocketCapabilityKind.request,
        ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    if (context.appId != trustedSystemAppId) {
      throw const PocketCapabilityException(
        'system_context_denied',
        'System runtime provider was attached to a non-SystemUI session',
      );
    }
    for (final capability in _systemRequestCapabilities) {
      context.registerRequest(
        capability,
        (params) => host._handleSystemCapability(
          trustedSystemAppId,
          ownerGeneration,
          capability,
          Map<String, dynamic>.from(params),
        ),
      );
    }
  }
}

final class _PlatformProxyPlugin extends PocketPlugin {
  _PlatformProxyPlugin(this.host, this.source, this.ownerGeneration);

  final _PocketSystemHostState host;
  final _RuntimeInstance source;
  final int ownerGeneration;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: 'pocket.system.platform-proxy',
    version: '1.0.0',
    capabilities: <String, PocketPluginCapability>{
      for (final capability in _platformRequestCapabilities)
        capability: PocketPluginCapability(
          name: capability,
          kind: PocketCapabilityKind.request,
        ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    if (context.appId != source.appId) {
      throw const PocketCapabilityException(
        'platform_context_denied',
        'Platform proxy identity does not match its host runtime',
      );
    }
    for (final capability in _platformRequestCapabilities) {
      context.registerRequest(
        capability,
        (params) => host._forwardPlatformRequest(
          source,
          ownerGeneration,
          capability,
          Map<String, dynamic>.from(params),
        ),
      );
    }
  }
}

/// Filesystem and current-scene IO stays bound to one child runtime. These
/// requests intentionally bypass SystemUI's `system.request` router: the
/// caller's controller and generation are the authority for capture.
final class _PlatformImagesPlugin extends PocketPlugin {
  _PlatformImagesPlugin(
    this.host,
    this.source,
    this.ownerGeneration,
    this.sessionGeneration,
    this.captureController,
  );

  final _PocketSystemHostState host;
  final _RuntimeInstance source;
  final int ownerGeneration;
  final int sessionGeneration;
  final PocketViewController captureController;
  late String _appId;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: 'pocket.platform.images',
    version: '1.0.0',
    description: 'App-private scene capture and image IO',
    limits: const PocketPluginLimits(maxResponseBytes: 512 * 1024),
    capabilities: <String, PocketPluginCapability>{
      for (final capability in _platformImageCapabilities)
        capability: PocketPluginCapability(
          name: capability,
          kind: PocketCapabilityKind.request,
        ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    if (source.isSystemUI ||
        context.appId != source.appId ||
        source.session.appId != source.appId ||
        source.session.generation != sessionGeneration) {
      throw const PocketCapabilityException(
        'platform_context_denied',
        'Image provider must be attached to its current child runtime',
      );
    }
    _appId = context.appId;
    context.registerRequest(
      _platformImagesCaptureCapability,
      (params) => host._captureGuestImage(
        source,
        ownerGeneration: ownerGeneration,
        sessionGeneration: sessionGeneration,
        captureController: captureController,
        appId: _appId,
        params: Map<String, dynamic>.from(params),
      ),
    );
    context.registerRequest(
      _platformImagesReadCapability,
      (params) => host._readGuestImage(
        source,
        ownerGeneration: ownerGeneration,
        sessionGeneration: sessionGeneration,
        appId: _appId,
        params: Map<String, dynamic>.from(params),
      ),
    );
    context.registerRequest(
      _platformImagesListCapability,
      (params) => host._listGuestImages(
        source,
        ownerGeneration: ownerGeneration,
        sessionGeneration: sessionGeneration,
        appId: _appId,
        params: Map<String, dynamic>.from(params),
      ),
    );
    context.registerRequest(
      _platformImagesRemoveCapability,
      (params) => host._removeGuestImage(
        source,
        ownerGeneration: ownerGeneration,
        sessionGeneration: sessionGeneration,
        appId: _appId,
        params: Map<String, dynamic>.from(params),
      ),
    );
  }
}

final class _PocketImageEntryData {
  const _PocketImageEntryData({
    required this.bytes,
    required this.width,
    required this.height,
  });

  final Uint8List bytes;
  final int width;
  final int height;
}

int _imageLimit(
  Map<String, dynamic> params,
  String name, {
  required int maximum,
}) {
  if (!params.containsKey(name)) return maximum;
  final value = params[name];
  if (value is! int || value <= 0 || value > maximum) {
    throw PocketCapabilityException(
      'invalid_request',
      '$name must be an integer in 1..$maximum',
    );
  }
  return value;
}

void _ensureOnlyImageFields(Map<String, dynamic> params, Set<String> allowed) {
  final unexpected = params.keys.where((key) => !allowed.contains(key));
  if (unexpected.isNotEmpty) {
    throw PocketCapabilityException(
      'invalid_request',
      'Unsupported image request fields: ${unexpected.join(', ')}',
    );
  }
}

int _nextPowerOfTwo(int value) {
  var next = 1;
  while (next < value) {
    next <<= 1;
  }
  return next;
}

String _requiredString(Map<String, dynamic> params, String name) {
  final value = params[name];
  if (value is! String || value.trim().isEmpty) {
    throw PocketCapabilityException(
      'invalid_request',
      '$name must be a non-empty string',
    );
  }
  return value;
}

String? _optionalString(Map<String, dynamic> params, String name) {
  final value = params[name];
  if (value == null) return null;
  if (value is! String || value.trim().isEmpty) {
    throw PocketCapabilityException(
      'invalid_request',
      '$name must be a non-empty string when provided',
    );
  }
  return value;
}

PocketCapabilityException _readRemoteError(Object? rawError) {
  if (rawError is String && rawError.isNotEmpty) {
    return PocketCapabilityException('system_request_failed', rawError);
  }
  if (rawError is Map) {
    final error = Map<String, dynamic>.from(rawError);
    final code = error['code'];
    final message = error['message'];
    return PocketCapabilityException(
      code is String && code.isNotEmpty ? code : 'system_request_failed',
      message is String && message.isNotEmpty
          ? message
          : 'SystemUI rejected the platform request',
    );
  }
  return const PocketCapabilityException(
    'system_request_failed',
    'SystemUI rejected the platform request',
  );
}

extension _PocketSystemHostDefaultAudio on _PocketSystemHostState {
  PocketAppConfig _attachDefaultAudioConfig(PocketAppConfig config) {
    if (!widget.enableDefaultAudio) return config;
    return config.copyWith(
      defaultPluginFactories: <PocketPluginFactory>[
        ...config.defaultPluginFactories,
        (controller) => PocketAudioPlugin.forPocketViewController(controller),
      ],
    );
  }
}
