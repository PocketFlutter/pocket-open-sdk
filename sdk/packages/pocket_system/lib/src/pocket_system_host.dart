// This SDK host intentionally reuses the externally managed guest surface.
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/gestures.dart' show VelocityTracker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, SystemNavigator, rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pocket_audio/pocket_audio.dart' show PocketAudioPlugin;
import 'package:pocket_updates/pocket_updates.dart';
import 'package:pocket_flutter/pocket_flutter.dart'
    show
        PocketDisplayRegion,
        PocketGuestSecurityPolicy,
        PocketHostBaselineIdentity,
        PocketRuntimeDepResolver,
        kPocketHostBytecodeAbi,
        kPocketHostPackageVersions,
        kPocketHostSdkVersion;
import 'package:pocket_flutter/src/pocket_view.dart' show PocketViewCapture;

import 'package:pocket_sdk/src/pocket_app.dart'
    show PocketGuestSession, PocketGuestSessionState, PocketSimulatedDisplay;
import 'pocket_bundled_application_catalog.dart';
import 'package:pocket_sdk/pocket_sdk.dart';
import 'package:pocket_sdk/src/pocket_back_boundary.dart'
    show PocketEdgeBackListener;
import 'package:pocket_sdk/src/pocket_session.dart' show PocketSessionEventListener;
import 'package:pocket_diagnostics/pocket_diagnostics.dart';
import 'pocket_host_config.dart';
import 'pocket_image_store.dart';
import 'package:pocket_sdk/src/pocket_startup_indicator.dart';
import 'pocket_platform_data.dart';
import 'pocket_recordings.dart';
import 'package:pocket_sdk/src/pocket_distribution.dart';


part 'pocket_system_host/catalog_and_models.dart';
part 'pocket_system_host/host_application.dart';
part 'pocket_system_host/host_navigation_and_back.dart';
part 'pocket_system_host/host_launch_and_catalog.dart';
part 'pocket_system_host/host_open_platform.dart';
part 'pocket_system_host/host_platform_catalog.dart';
part 'pocket_system_host/host_platform_permit.dart';
part 'pocket_system_host/host_instances_and_updates.dart';
part 'pocket_system_host/host_runtime_deps.dart';
part 'pocket_system_host/host_media_and_storage.dart';
part 'pocket_system_host/back_and_plugins.dart';

final class PocketSystemHost extends StatefulWidget {
  const PocketSystemHost({
    super.key,
    required this.systemUI,
    required this.applications,
    this.maxInstances = 8,
    this.controller,
    this.recordings,
    this.diagnostics,
    this.openPlatform,
    this.catalogLoader,
    this.platformTrust,
    this.platformCatalogStore,
    this.platformCatalogBaseUrlAllowHttp = false,
    this.platformEnv = 'prod',
    this.platformChannel = 'stable',
    this.onClose,
    this.onCloseWithResult,
    this.initialLaunch,
    this.active = true,
    this.cacheFirst = false,
    this.backgroundColor = const Color(0xFF000000),
    this.viewportReferenceWidth,
    this.nativeEdgeExitEnabled = true,
    this.nativeExitRoute,
    this.enableDefaultAudio = true,
    this.runtimeDepResolver,
    this.hostBaseline,
    this.runtimeDepVersionOverrides,
    @visibleForTesting this.platformUpdateRequestTimeoutForTesting,
    @visibleForTesting this.platformClockForTesting,
  });

  @visibleForTesting
  final Duration? platformUpdateRequestTimeoutForTesting;

  @visibleForTesting
  final DateTime Function()? platformClockForTesting;

  /// Construct the host from one bootstrap document.
  ///
  /// [PocketHostConfig.load] is intentionally performed before `runApp` (or
  /// by a host-owned loading screen). Once constructed, this is the exact same
  /// SystemHost and signed `downloadOnOpen` flow as the explicit constructor;
  /// the factory only removes duplicate child URL/configuration inputs.
  factory PocketSystemHost.fromHostConfig({
    Key? key,
    required PocketHostConfig config,
    int maxInstances = 8,
    PocketSystemHostController? controller,
    PocketRecordingLibrary? recordings,
    PocketHostDiagnostics? diagnostics,
    PocketOpenPlatformHostConfig? openPlatform,
    PocketSystemHostSystemUIApprover? approveSystemUI,
    PocketSystemHostApplicationApprover? approveApplication,
    Future<PocketHostConfig?> Function(String? rootPayloadSha256)?
    reloadHostConfig,
    PocketTrustPolicy Function()? platformTrust,
    PocketPlatformCatalogStore? platformCatalogStore,
    bool platformCatalogBaseUrlAllowHttp = false,
    String platformEnv = 'prod',
    String platformChannel = 'stable',
    VoidCallback? onClose,
    ValueChanged<PocketSystemLaunchResult?>? onCloseWithResult,
    PocketSystemLaunchRequest? initialLaunch,
    bool active = true,
    bool cacheFirst = false,
    Color backgroundColor = const Color(0xFF000000),
    double? viewportReferenceWidth,
    bool nativeEdgeExitEnabled = true,
    TransitionRoute<dynamic>? nativeExitRoute,
    bool enableDefaultAudio = true,
    PocketRuntimeDepResolver? runtimeDepResolver,
    PocketHostBaselineIdentity? hostBaseline,
    Map<String, String>? runtimeDepVersionOverrides,
  }) {
    PocketAppConfig approveRoot(PocketAppConfig value) =>
        approveSystemUI?.call(value) ?? value;
    PocketAppConfig approveChild(String appId, PocketAppConfig value) =>
        approveApplication?.call(appId, value) ?? value;

    PocketSystemHostCatalog approvedCatalog(PocketHostConfig value) {
      final applications = <String, PocketAppConfig>{};
      for (final entry in value.applications.entries) {
        applications[entry.key] = approveChild(entry.key, entry.value);
      }
      return PocketSystemHostCatalog(
        systemUI: approveRoot(value.systemUI),
        applications: Map<String, PocketAppConfig>.unmodifiable(applications),
        rootPayloadSha256: value.rootPayloadSha256,
      );
    }

    final initial = approvedCatalog(config);
    final allowedHttpHosts = Set<String>.unmodifiable(
      config.systemUI.updates?.debugHttpHosts ?? const <String>[],
    );
    final reload = config.catalog.isEmpty
        ? null
        : (String? rootPayloadSha256) async {
            // Reuse the verified descriptor before invoking any custom IO.
            // Direct host documents have no immutable catalog to refresh.
            if (rootPayloadSha256 != null &&
                config.rootPayloadSha256?.toLowerCase() ==
                    rootPayloadSha256.toLowerCase()) {
              return config;
            }
            if (reloadHostConfig != null) {
              return reloadHostConfig(rootPayloadSha256);
            }
            return PocketHostConfig.load(
              config.source,
              allowInsecureHttpHosts: allowedHttpHosts,
              requiredRootPayloadSha256: rootPayloadSha256,
              cacheFirst: cacheFirst,
            );
          };
    final loader = reload == null
        ? null
        : (String? rootPayloadSha256) async {
            final next = await reload(rootPayloadSha256);
            if (next == null) return null;
            return approvedCatalog(next);
          };
    return PocketSystemHost(
      key: key,
      systemUI: initial.systemUI,
      applications: initial.applications,
      maxInstances: maxInstances,
      controller: controller,
      recordings: recordings,
      diagnostics: diagnostics,
      openPlatform: openPlatform,
      catalogLoader: loader,
      platformTrust: platformTrust,
      platformCatalogStore: platformCatalogStore,
      platformCatalogBaseUrlAllowHttp: platformCatalogBaseUrlAllowHttp,
      platformEnv: platformEnv,
      platformChannel: platformChannel,
      onClose: onClose,
      onCloseWithResult: onCloseWithResult,
      initialLaunch: initialLaunch,
      active: active,
      cacheFirst: cacheFirst,
      backgroundColor: backgroundColor,
      viewportReferenceWidth: viewportReferenceWidth,
      nativeEdgeExitEnabled: nativeEdgeExitEnabled,
      nativeExitRoute: nativeExitRoute,
      enableDefaultAudio: enableDefaultAudio,
      runtimeDepResolver: runtimeDepResolver,
      hostBaseline: hostBaseline,
      runtimeDepVersionOverrides: runtimeDepVersionOverrides,
    );
  }

  /// The trusted host-selected SystemUI package and authorization boundary.
  final PocketAppConfig systemUI;

  /// Host-approved package configurations indexed by their exact app ID.
  /// Guest input can select an app ID from this map, never an asset path.
  final Map<String, PocketAppConfig> applications;

  /// Maximum live sessions, including the fixed SystemUI session.
  /// This is a hard resource bound; it never evicts an instance.
  final int maxInstances;

  /// Optional fact-only view of the runtime instances for host integrations.
  final PocketSystemHostController? controller;

  /// Explicit bounded debug recording for every native guest generation.
  /// Only SystemUI receives the optional export/replay diagnostic controls.
  final PocketRecordingLibrary? recordings;

  /// Persistent crash and session boundary diagnostics collector shared across
  /// SystemUI and child runtimes. When omitted, the host automatically owns a
  /// default app-support diagnostics instance.
  final PocketHostDiagnostics? diagnostics;

  /// Optional Open Platform HTTP transport configuration owned by this host.
  ///
  /// When supplied, [PocketSystemHost] attaches a privileged transport plugin
  /// to SystemUI and session-scoped transport plugins to child runtimes. Do
  /// not also add a duplicate [PocketOpenPlatformTransportPlugin] to
  /// [systemUI] or child `pluginFactories`.
  ///
  /// Because [PocketSystemHost] checks `==` on [openPlatform] during
  /// [State.didUpdateWidget] and throws if it changes, retain the config
  /// instance (or supply stable callbacks rather than inline `build` closures).
  final PocketOpenPlatformHostConfig? openPlatform;

  /// Optional signed-root catalog reload boundary. The loader runs at the
  /// native session's pre-mount boundary and is also reused by the
  /// SystemUI `runtime.configure` gate. It must return a catalog for the
  /// supplied root payload hash; the host installs its child registry
  /// atomically only after that match is verified.
  final PocketSystemHostCatalogLoader? catalogLoader;

  /// Optional platform trust policy provider for third-party (`3p.*`) catalog
  /// commits and online launch permits.
  final PocketTrustPolicy Function()? platformTrust;

  /// Optional persistent monotonic store for third-party platform catalogs
  /// and release revocations. Defaults to an app-support directory store.
  final PocketPlatformCatalogStore? platformCatalogStore;

  /// Whether third-party platform catalog entries may use `http://` base URLs.
  final bool platformCatalogBaseUrlAllowHttp;

  /// Fixed target deployment environment enforced for third-party catalogs and launch permits.
  final String platformEnv;

  /// Fixed target distribution channel enforced for third-party catalogs and launch permits.
  final String platformChannel;

  /// Optional host callback invoked when the trusted SystemUI requests
  /// closure of the current host container via `system.container.close`.
  final VoidCallback? onClose;

  /// Optional structured launch result callback invoked when the trusted
  /// SystemUI closes the host container or an unhandled Back leaves it.
  final ValueChanged<PocketSystemLaunchResult?>? onCloseWithResult;

  /// Optional shared Layer 1-2 runtime dependency resolver passed to SystemUI
  /// and every child mini-app (1P built-in, 3P downloaded, and on-demand).
  final PocketRuntimeDepResolver? runtimeDepResolver;

  /// Optional explicit Layer 3-4 host baseline identity.
  final PocketHostBaselineIdentity? hostBaseline;

  /// Optional global version pins/overrides applied across all mini-apps.
  final Map<String, String>? runtimeDepVersionOverrides;

  /// Optional initial launch request injected into SystemUI at t=0 before its
  /// first frame.
  final PocketSystemLaunchRequest? initialLaunch;

  /// Whether this host surface is active in its embedding Flutter route/tab.
  /// When false (or when an ancestor [TickerMode] is disabled), both SystemUI
  /// and child sessions are suspended (`foreground == false`) and back input
  /// interception is disabled.
  final bool active;

  /// Reuse a healthy, verified SystemUI package before checking remote updates.
  /// Cache misses still await the signed download; updates are staged for the
  /// next open without hiding the current cached UI.
  final bool cacheFirst;

  /// Opaque root fill for the SystemUI surface, including startup and error
  /// states. Child compositor sessions stay transparent and reveal this fill.
  final Color backgroundColor;

  /// Optional reference logical width for the entire SystemUI container.
  /// SystemUI derives its logical height from the host aspect ratio and
  /// child compositor surfaces inherit the same projection scale.
  /// When omitted, each runtime uses the existing host-sized viewport.
  final double? viewportReferenceWidth;

  /// Whether an unhandled native edge swipe may leave this host container.
  /// Pocket guest back gestures are still delivered when this is false.
  final bool nativeEdgeExitEnabled;

  /// Optional enclosing route to preview when this host is below a nested
  /// Navigator. Usually supplied automatically by PocketSystemHostApplication.
  final TransitionRoute<dynamic>? nativeExitRoute;

  /// Whether to attach [PocketAudioPlugin.forPocketViewController] as a
  /// fallback audio provider when neither caller [pluginFactories] nor
  /// [capabilityCeiling] overrides or excludes audio.
  final bool enableDefaultAudio;

  @override
  State<PocketSystemHost> createState() => _PocketSystemHostState();
}

/// Read-only runtime facts for embedding apps and integration tests.
///
/// It deliberately exposes no app selection, stack, result-token, or eviction
/// policy. Those decisions belong to SystemUI JavaScript.
final class PocketSystemHostController extends ChangeNotifier {
  PocketSystemHostController();

  _PocketSystemHostState? _owner;
  List<PocketSystemInstanceSnapshot> _instances =
      const <PocketSystemInstanceSnapshot>[];

  List<PocketSystemInstanceSnapshot> get instances => _instances;

  /// Whether the host route is currently occluded by an above Flutter route
  /// while remaining resident in the foreground.
  bool get isOccluded => _owner?._routeOccluded ?? false;

  /// Active per-host-session challenge bound to third-party launch permits.
  String? get platformSessionNonce => _owner?._platformSessionNonce;

  /// Fixed deployment environment enforced by the mounted host.
  String? get platformEnv => _owner?.widget.platformEnv;

  /// Fixed distribution channel enforced by the mounted host.
  String? get platformChannel => _owner?.widget.platformChannel;

  /// Ask the active guest to handle one native back action. Returns false when
  /// no guest accepts the request so the embedding route can apply its fallback.
  Future<bool> requestBack() =>
      _owner?._requestBack() ?? Future<bool>.value(false);

  /// Sends a host-originated launch intent to the resident SystemUI.
  /// Returns true when the attached SystemUI controller accepted the event.
  bool requestLaunchApp(PocketSystemLaunchRequest request) {
    request.validate();
    return _owner?._requestLaunchApp(request) ?? false;
  }

  Future<bool> _beginBackGesture(Map<String, dynamic> input) =>
      _owner?._beginBackGesture(input) ?? Future<bool>.value(false);

  void _updateBackGesture(Map<String, dynamic> input) =>
      _owner?._updateBackGesture(input);

  void _handleHostPointerDown(
    PointerDownEvent event, {
    required double hostWidth,
  }) => _owner?._onHostPointerDown(event, hostWidth: hostWidth);

  void _handleHostPointerMove(PointerMoveEvent event) =>
      _owner?._onHostPointerMove(event);

  void _handleHostPointerUp(PointerUpEvent event) =>
      _owner?._onHostPointerUp(event);

  void _handleHostPointerCancel(PointerCancelEvent event) =>
      _owner?._onHostPointerCancel(event);

  void _cancelForwardedPointerGesture() =>
      _owner?._cancelForwardedPointerGesture();

  void _attach(_PocketSystemHostState owner) {
    if (_owner != null && !identical(_owner, owner)) {
      throw StateError('PocketSystemHostController is already attached');
    }
    _owner = owner;
  }

  void _detach(_PocketSystemHostState owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _publish(const <PocketSystemInstanceSnapshot>[]);
  }

  void _publish(
    List<PocketSystemInstanceSnapshot> next, {
    bool sessionChanged = false,
  }) {
    // The session reference also exposes live failure/update facts. Preserve
    // its notifications even when the immutable snapshot fields are equal.
    if (!sessionChanged && _instances.length == next.length) {
      var unchanged = true;
      for (var index = 0; index < next.length; index++) {
        if (!_instances[index]._sameFacts(next[index])) {
          unchanged = false;
          break;
        }
      }
      if (unchanged) return;
    }
    _instances = List<PocketSystemInstanceSnapshot>.unmodifiable(next);
    notifyListeners();
  }
}

/// An immutable snapshot of one native Pocket session.
@immutable
final class PocketSystemInstanceSnapshot {
  const PocketSystemInstanceSnapshot({
    required this.instanceId,
    required this.appId,
    required this.session,
    required this.firstFrame,
    required this.generation,
    required this.isSystemUI,
    required this.ready,
    required this.firstFrameReady,
    required this.foreground,
    required this.isPresented,
    required this.compositorFocused,
  });

  final String instanceId;
  final String appId;
  final PocketSession session;
  final Future<void>? firstFrame;
  final int generation;
  final bool isSystemUI;
  final bool ready;
  final bool firstFrameReady;
  final bool foreground;

  /// Whether this runtime has a compositor presentation. The resident
  /// SystemUI is the compositor root and remains presented beneath child
  /// surfaces; child runtimes are presented only while their visible slot has
  /// a non-empty clip. This is not a topmost/foreground indicator.
  final bool isPresented;
  final bool compositorFocused;

  bool _sameFacts(PocketSystemInstanceSnapshot other) =>
      instanceId == other.instanceId &&
      appId == other.appId &&
      identical(session, other.session) &&
      identical(firstFrame, other.firstFrame) &&
      generation == other.generation &&
      isSystemUI == other.isSystemUI &&
      ready == other.ready &&
      firstFrameReady == other.firstFrameReady &&
      foreground == other.foreground &&
      isPresented == other.isPresented &&
      compositorFocused == other.compositorFocused;
}

final class _PocketSystemHostState extends State<PocketSystemHost>
    with WidgetsBindingObserver {
  late PocketSystemHostController _controller;

  late final PocketRecordingLibrary? _recordings;

  late final PocketHostDiagnostics? _diagnostics;

  PocketOpenPlatformSessionStore? _openPlatformSessions;

  bool _ownsDiagnostics = false;

  late final _RuntimeInstance _systemUIInstance;

  final LinkedHashMap<String, _RuntimeInstance> _applications =
      LinkedHashMap<String, _RuntimeInstance>();

  final Map<String, PocketAppConfig> _trustedApplications =
      <String, PocketAppConfig>{};

  final Map<String, PocketAppConfig> _platformApplications =
      <String, PocketAppConfig>{};

  final Map<String, PocketPlatformCatalogEntry> _platformCatalogEntries =
      <String, PocketPlatformCatalogEntry>{};

  int _platformCatalogEpoch = 0;

  late String _platformSessionNonce;

  Future<void> _platformCatalogCommitQueue = Future<void>.value();

  Future<PocketPlatformCatalogStore>? _platformCatalogStoreFuture;

  PocketPlatformCatalogStore? _resolvedPlatformCatalogStore;

  final Map<int, String> _surfaceAppIds = <int, String>{};

  final Map<String, int> _surfaceHandles = <String, int>{};

  final Map<String, _PendingPlatformRequest> _pendingRequests =
      <String, _PendingPlatformRequest>{};

  final Set<PocketCancellationToken> _miniAppUpdateCancellations =
      <PocketCancellationToken>{};

  Future<bool>? _activeBackRequest;

  _NativeBackGesture? _backGesture;

  final Set<int> _activeHostPointers = <int>{};

  int? _primaryHostPointer;

  Offset? _primaryHostPointerDown;

  Offset? _primaryHostPointerPos;

  double _primaryHostPointerStartLocalX = 0.0;

  double _primaryHostPointerHostWidth = 390.0;

  VelocityTracker? _primaryHostPointerVelocity;

  _ForwardedPointerGesture? _forwardedPointerGesture;

  String? _completedForwardedGestureId;

  Future<void>? _configurationFuture;

  int? _configurationFutureGeneration;

  String? _configurationSignature;

  Future<void>? _catalogFuture;

  int? _catalogFutureGeneration;

  int? _catalogGeneration;

  _PendingSystemHostCatalog? _pendingCatalog;

  bool _catalogReady = true;

  Future<PocketPlatformData>? _platformDataFuture;

  PocketPlatformData? _platformData;

  Future<PocketImageStore>? _imageStoreFuture;

  PocketImageStore? _imageStore;

  AppLifecycleState? _lifecycleState;

  bool _hostActive = true;

  bool _routeOccluded = false;

  bool? _lastReportedOccludedValue;

  int? _reportedOccludedGeneration;

  TransitionRoute<dynamic>? _observedNativeExitRoute;

  bool _containerCloseDelivered = false;

  int _nextInstanceId = 0;

  int _nextRequestId = 0;

  int _nextBackRequestId = 0;

  int _systemUIGeneration = 0;

  int _systemUiHotDepFailures = 0;

  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _validateHostConfiguration(widget.systemUI, widget.applications);
    _platformSessionNonce = PocketLaunchPermit.generateSessionNonce();
    _catalogReady = widget.catalogLoader == null;
    _trustedApplications.addAll(widget.applications);
    _surfaceAppIds.addEntries(
      widget.systemUI.compositorSurfaces.entries.map(
        (entry) => MapEntry<int, String>(entry.value, entry.key),
      ),
    );
    _surfaceHandles.addAll(widget.systemUI.compositorSurfaces);
    _lifecycleState = WidgetsBinding.instance.lifecycleState;
    WidgetsBinding.instance.addObserver(this);

    _controller = widget.controller ?? PocketSystemHostController();
    _controller._attach(this);

    if (widget.recordings != null) requirePocketSessionRecording();
    _recordings = pocketSessionRecordingEnabled
        ? widget.recordings ??
              (widget.systemUI.recordingFactory == null
                  ? PocketRecordingLibrary()
                  : null)
        : null;

    final explicitDiagnostics = widget.diagnostics ??
        (widget.systemUI.diagnostics is PocketHostDiagnostics
            ? widget.systemUI.diagnostics as PocketHostDiagnostics
            : null);
    _ownsDiagnostics = explicitDiagnostics == null;
    _diagnostics = explicitDiagnostics ?? PocketHostDiagnostics();
    if (_diagnostics case final diagnostics?
        when diagnostics.captureFlutterErrors ||
            diagnostics.capturePlatformDispatcherErrors) {
      unawaited(
        diagnostics
            .ensureCollector()
            .then<void>((_) {})
            .catchError((Object _) {}),
      );
    }

    final openPlatformConfig = widget.openPlatform;
    if (openPlatformConfig != null) {
      _openPlatformSessions = PocketOpenPlatformSessionStore(
        maxEntries: openPlatformConfig.maxCachedAppSessions,
      );
    }

    final recordedRootConfig =
        _recordings?.attach(widget.systemUI, controls: true) ?? widget.systemUI;
    final rootConfig = recordedRootConfig.diagnostics == null
        ? (_diagnostics?.attach(recordedRootConfig, controls: true) ??
              recordedRootConfig)
        : recordedRootConfig;
    final systemConfig = _attachDefaultAudioConfig(
      _attachRuntimeDepsConfig(
        _ensureSystemCaps(
          rootConfig,
          openPlatformCapability: openPlatformConfig?.capability,
        ).withPlugins(<PocketPluginFactory>[
          ...rootConfig.pluginFactories,
          if (openPlatformConfig != null)
            (_) => openPlatformConfig.createSystemUIPlugin(),
          (_) => _SystemRuntimePlugin(
            this,
            widget.systemUI.appId,
            _systemUIInstance.session.generation,
          ),
          (_) => _PlatformProxyPlugin(
            this,
            _systemUIInstance,
            _systemUIInstance.session.generation,
          ),
        ]),
        isSystemUI: true,
      ),
    );
    _systemUIInstance = _RuntimeInstance(
      instanceId: _systemInstanceId,
      appId: widget.systemUI.appId,
      config: systemConfig,
      isSystemUI: true,
      ownerGeneration: 0,
    );
    _systemUIInstance.session = PocketSession(
      config: systemConfig,
      beforeGenerationMount: widget.catalogLoader == null
          ? null
          : _prepareSystemUIGeneration,
    );
    _watchBackGestureRegistration(_systemUIInstance);
    _systemUIGeneration = _systemUIInstance.session.generation;
    // A fixed-index bootstrap may advance between Flutter loading the host
    // document and the signed root mount. Dynamic hosts must therefore resolve
    // the catalog once more at generation 0 against the actually mounted
    // payload. Explicit constructor users keep their historical static map.
    _catalogGeneration = widget.catalogLoader == null
        ? _systemUIGeneration
        : null;
    _systemUIInstance.observedGeneration = _systemUIGeneration;
    _systemUIInstance.firstFrame = Completer<void>();
    unawaited(_systemUIInstance.firstFrame!.future.catchError((Object _) {}));
    if (widget.initialLaunch case final launch?) {
      _systemUIInstance.session.setInitialEvents(<Map<String, dynamic>>[
        <String, dynamic>{
          'method': 'system.host.launch',
          'params': launch.toEventParams(),
        },
      ]);
      if (_trustedApplications[launch.appId] case final targetConfig?
          when targetConfig.updates?.configured == true) {
        unawaited(_prewarmInitialLaunchPackage(targetConfig));
      }
    }
    _systemUIInstance.session.addListener(_systemUIChanged);
    _updateNativeExitRouteListeners(widget.nativeExitRoute);
    unawaited(
      _hydratePersistedPlatformCatalog().catchError((Object _) {}),
    );
    unawaited(
      _systemUIInstance.session
          .initialize(cacheFirst: widget.cacheFirst)
          .catchError((Object error) {
            _recordSystemUiRuntimeDepFailure();
            _systemUIInstance.startupError = error;
            final firstFrame = _systemUIInstance.firstFrame;
            if (firstFrame != null && !firstFrame.isCompleted) {
              firstFrame.completeError(error);
            }
            _publishFacts(sessionChanged: true);
          }),
    );
    _publishFacts();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateNativeExitRouteListeners(widget.nativeExitRoute);
    _syncHostState();
  }

  @override
  void didUpdateWidget(covariant PocketSystemHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    _validateHostConfiguration(widget.systemUI, widget.applications);
    if (oldWidget.systemUI != widget.systemUI ||
        !_sameApplications(oldWidget.applications, widget.applications) ||
        oldWidget.maxInstances != widget.maxInstances ||
        oldWidget.platformEnv != widget.platformEnv ||
        oldWidget.platformChannel != widget.platformChannel) {
      throw StateError(
        'PocketSystemHost trust configuration is fixed for its mounted '
        'lifetime; remount it with a new key to replace it',
      );
    }
    if (!identical(oldWidget.recordings, widget.recordings)) {
      throw StateError(
        'Remount PocketSystemHost to change its recording library',
      );
    }
    if (!identical(oldWidget.diagnostics, widget.diagnostics)) {
      throw StateError(
        'Remount PocketSystemHost to change its diagnostics collector',
      );
    }
    if (oldWidget.openPlatform != widget.openPlatform) {
      throw StateError(
        'Remount PocketSystemHost to change its Open Platform configuration',
      );
    }
    if (oldWidget.enableDefaultAudio != widget.enableDefaultAudio) {
      throw StateError(
        'Remount PocketSystemHost to change its default audio configuration',
      );
    }
    if (!identical(oldWidget.controller, widget.controller)) {
      _controller._detach(this);
      _controller = widget.controller ?? PocketSystemHostController();
      _controller._attach(this);
      _publishFacts();
    }
    _updateNativeExitRouteListeners(widget.nativeExitRoute);
    _syncHostState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleState = state;
    final gesture = _backGesture;
    if (state != AppLifecycleState.resumed && gesture != null) {
      _updateBackGesture(<String, dynamic>{
        'gestureId': gesture.start['gestureId'],
        'phase': 'cancel',
      });
    }
    _evictExpiredPlatformInstances();
    _applyForeground(_systemUIInstance);
    for (final instance in _applications.values.toList(growable: false)) {
      _applyForeground(instance);
    }
    _emitHostLifecycleToSystemUI(state.name);
    _publishFacts();
  }

  @override
  void didHaveMemoryPressure() {
    final root = _systemUIInstance;
    if (!_isCurrent(root) ||
        !root.firstFrameReady ||
        root.session.failure != null ||
        !_catalogMatchesMountedGeneration) {
      return;
    }
    root.session.controller.send(
      method: 'system.runtime.memoryPressure',
      params: <String, dynamic>{'generation': root.session.generation},
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _activeHostPointers.clear();
    _forwardedPointerGesture = null;
    _primaryHostPointer = null;
    _primaryHostPointerDown = null;
    _primaryHostPointerPos = null;
    _primaryHostPointerVelocity = null;
    _openPlatformSessions?.clear();
    _updateNativeExitRouteListeners(null);
    for (final cancellation in _miniAppUpdateCancellations.toList()) {
      cancellation.cancel();
    }
    _miniAppUpdateCancellations.clear();
    WidgetsBinding.instance.removeObserver(this);
    _systemUIInstance.session.removeListener(_systemUIChanged);
    for (final pending in _pendingRequests.values.toList(growable: false)) {
      _finishPendingError(
        pending,
        const PocketCapabilityException('host_closed', 'System host closed'),
      );
    }
    _pendingRequests.clear();
    for (final instance in _applications.values.toList(growable: false)) {
      unawaited(_closeInstance(instance, removeFromTree: false).catchError((Object _) {}));
    }
    _systemUIInstance.simulatedDisplay.dispose();
    unawaited(_systemUIInstance.session.close().catchError((Object _) {}));
    if (_ownsDiagnostics) {
      unawaited(
        _diagnostics?.close().catchError((Object _) {}) ?? Future<void>.value(),
      );
    } else {
      unawaited(
        _diagnostics?.flush().catchError((Object _) {}) ?? Future<void>.value(),
      );
    }
    final dataFuture = _platformDataFuture;
    if (dataFuture != null) {
      unawaited(
        dataFuture.then<void>((data) => data.close()).catchError((Object _) {}),
      );
    }
    final imageFuture = _imageStoreFuture;
    if (imageFuture != null) {
      unawaited(
        imageFuture
            .then<void>((store) => store.close())
            .catchError((Object _) {}),
      );
    }
    _controller._detach(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (!_catalogMatchesMountedGeneration) {
      final session = _systemUIInstance.session;
      final error = _systemUIInstance.startupError ?? session.failure;
      final foreground = widget.backgroundColor.computeLuminance() > 0.179
          ? Colors.black
          : Colors.white;
      if (error != null) {
        body = ColoredBox(
          color: widget.backgroundColor,
          child: Center(
            child: SelectableText(
              'Pocket 启动失败：$error',
              style: TextStyle(color: foreground),
            ),
          ),
        );
      } else if (!session.remotePackagePreparationInProgress &&
          session.transferProgress == null) {
        body = ColoredBox(
          color: widget.backgroundColor,
          child: const SizedBox.expand(),
        );
      } else {
        final progress = session.transferProgress;
        body = ColoredBox(
          color: widget.backgroundColor,
          child: PocketStartupIndicator(
            stage: session.stage,
            preparationProgress: progress?.preparationProgress,
            downloadedBytes: progress?.downloadedBytes,
            totalBytes: progress?.totalBytes,
            foregroundColor: foreground,
          ),
        );
      }
    } else {
      body = PocketGuestSession(
        key: _systemUIInstance.guestKey,
        config: _systemUIInstance.config,
        session: _systemUIInstance.session,
        inputEnabled: !_routeOccluded,
        backgroundColor: widget.backgroundColor,
        viewportReferenceWidth: widget.viewportReferenceWidth,
        onFirstFrame: () => _onFirstFrame(_systemUIInstance),
        hostSurfaceBuilder: _buildCompositorSurface,
        hostSurfaceResidents: <int>{
          for (final instance in _applications.values)
            if (_surfaceHandles.containsKey(instance.appId))
              _surfaceHandles[instance.appId]!,
        },
      );
    }
    return _PocketBackInputBoundary(
      controller: _controller,
      enabled: _hostActive && !_routeOccluded,
      nativeEdgeExitEnabled: widget.nativeEdgeExitEnabled,
      nativeExitRoute: widget.nativeExitRoute ?? ModalRoute.of(context),
      onUnhandled: () {
        if (widget.onClose != null || widget.onCloseWithResult != null) {
          _deliverContainerClose(
            result: widget.initialLaunch == null
                ? null
                : PocketSystemLaunchResult(
                    appId: widget.initialLaunch!.appId,
                    cancelled: true,
                    reason: 'back',
                  ),
          );
          return;
        }
        final navigator = Navigator.maybeOf(context);
        if (navigator?.canPop() ?? false) {
          navigator!.pop();
        } else {
          unawaited(SystemNavigator.pop());
        }
      },
      child: body,
    );
  }

  void _systemUIChanged() => _systemUIChangedImpl();

  void _setHostState(VoidCallback fn) => setState(fn);
}
