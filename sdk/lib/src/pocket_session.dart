import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pocket_flutter/pocket_flutter.dart';
import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_bridge/src/package_verification_diagnostics.dart';
import 'package:pocket_bridge/src/pocket_staged_version_listing.dart';

import 'pocket_config.dart';
import 'pocket_distribution.dart';
import 'pocket_open_trace.dart';
import 'pocket_worker.dart';
import 'performance_history.dart';

part 'pocket_session/package_admission.dart';
part 'pocket_session/bridge_and_mounting.dart';
part 'pocket_session/asset_groups.dart';


typedef PocketSessionGenerationMountHook =
    Future<void> Function(String? mountedPayloadSha256, int targetGeneration);
typedef PocketSessionEventListener = void Function(PocketEvent event);

/// Platform orchestration only: package trust, runtime lifetime and capability
/// providers. Pages, routing, UI components and application state live in JS.
final class PocketSession extends ChangeNotifier {
  static const Duration _downloadOnOpenIdleTimeout = Duration(seconds: 20);
  static const Duration _downloadOnOpenPreparationTimeout = Duration(
    seconds: 120,
  );
  static const Duration _downloadOnOpenCleanupTimeout = Duration(seconds: 2);

  PocketSession({required this.config, this.beforeGenerationMount})
    : performance = PerformanceHistory(namespace: config.appId) {
    config.validate();
    _sessionsByController[controller] = this;
    controller.setLocalAssetPathResolver(_resolveSessionPackageAssetPath);
  }

  static final Expando<PocketSession> _sessionsByController =
      Expando<PocketSession>('PocketSession.controller');

  /// Schedules a recorded runtime generation remount when the client starts
  /// recording through `diagnostics.recording.start`.
  static void restartControllerForRecording(
    PocketViewController controller,
    Map<String, dynamic> Function() statusProvider,
  ) {
    _sessionsByController[controller]?._restartForRecording(statusProvider);
  }

  final PocketAppConfig config;

  /// Runs after a signed package is admitted and before that generation is
  /// published to Flutter. A host can use this official mount boundary to
  /// prepare generation-bound native facts before PocketView performs its
  /// pre-evaluation compositor registration.
  final PocketSessionGenerationMountHook? beforeGenerationMount;
  PocketMemoryLimits? _memoryLimits;
  PocketMemoryLimits get memoryLimits => _memoryLimits ?? config.memoryLimits;
  String get appId => config.appId;

  /// Whether [capability] was requested by the mounted guest and is available
  /// from its configured native providers. This admission snapshot is stable
  /// for the session generation, including while foreground-only providers are
  /// temporarily revoked during lifecycle suspension.
  bool hasConfiguredCapability(String capability) =>
      _negotiatedCapabilities?.granted.contains(capability) ?? false;
  Set<String> get _builtInCapabilities => {
    'text.glyphs.baked',
    'text.layout.native',
    'runtime.worker',
    'input.touch',
    'display.viewport.live',
    if (config.keyboardInputEnabled) 'input.buttons',
    if (config.offloadProviderFactory != null) 'io.offload',
    if (config.workerHttpOrigins.isNotEmpty) 'net.http',
    if (config.additionalCapabilities.contains('ui.compositor-surfaces'))
      'ui.compositor-surfaces',
  };

  Set<String> get capabilities => {
    ..._builtInCapabilities,
    'runtime.info',
    'runtime.performance',
    'plugins.list',
    'updates.status',
    ..._pocketSessionAssetGroupCapabilities,
    if (pocketRemoteCodeEnabled) ...{
      'updates.check',
      'updates.apply',
      'updates.rollback',
    },
    ...config.additionalCapabilities,
  }.where(_permitsSessionCapability).toSet();

  bool _permitsSessionCapability(String capability) {
    if (config.disallowWorker &&
        (capability == 'runtime.worker' || capability == 'net.http')) {
      return false;
    }
    return config.capabilityCeiling?.contains(capability) ?? true;
  }

  final controller = PocketViewController();
  final PerformanceHistory performance;
  PocketAdmittedPackage? active;
  PocketAdmittedPackage? _candidate;
  PocketUpdateDriver? _updates;
  PocketHost? _host;
  PocketPluginManager? _plugins;
  final Set<PocketSessionEventListener> _eventListeners =
      <PocketSessionEventListener>{};
  final Map<String, _PocketAssetGroupSessionTask> _assetGroupTasks =
      <String, _PocketAssetGroupSessionTask>{};
  int _nextAssetGroupTaskSeq = 1;
  PocketCapabilityAvailability? _negotiatedCapabilities;
  Future<void> _bridgeOperation = Future<void>.value();
  bool _foreground = true;
  bool _foregroundRequested = true;
  bool _firstFrameReady = false;

  /// Inspects deduplicated readiness across [groupIds] and their `deps` closure.
  Future<PocketAssetGroupStatus> inspectAssetGroups(List<String> groupIds) =>
      _inspectAssetGroupsImpl(groupIds);

  /// Downloads, verifies, and hot-materializes [groupIds] for the active session.
  Future<PocketAssetGroupsFetchResult> ensureAssetGroups(
    List<String> groupIds, {
    PocketAssetGroupPriority priority = PocketAssetGroupPriority.high,
    String? requestId,
    PocketCancellationToken? cancellation,
    PocketAssetGroupsProgressCallback? onProgress,
  }) => _ensureAssetGroupsImpl(
    groupIds,
    priority: priority,
    requestId: requestId,
    cancellation: cancellation,
    onProgress: onProgress,
  );

  /// Cancels an in-flight asset group `ensureReady` or `prefetch` task by [requestId].
  bool cancelAssetGroupTask(String requestId) =>
      _cancelAssetGroupTaskImpl(requestId);

  bool get _downloadOnOpen => config.downloadOnOpen;

  /// Hash of the signed payload currently mounted in this session. Embedded
  /// bytes have no signed package identity and therefore return null; a host
  /// catalog may only be refreshed after the official update mount boundary.
  String? get mountedPayloadSha256 {
    final bytes = active?.manifestPayloadBytes;
    if (bytes == null) return null;
    return sha256.convert(bytes).toString();
  }

  /// App visibility, distinct from the Flutter process lifecycle. Hidden apps
  /// retain their realm but stop their clock and release active capabilities.
  bool get foreground => _foreground;

  Future<void> _serializeBridge(Future<void> Function() operation) {
    final next = _bridgeOperation.then((_) => operation());
    // A failed operation must reach its caller without poisoning later close,
    // recovery or activation work.
    _bridgeOperation = next.catchError((Object _) {});
    return next;
  }

  Future<void> setForeground(bool value) {
    if (_disposed) return Future<void>.error(StateError('Session is closed'));
    _foregroundRequested = value;
    if (!value) {
      _foreground = false;
      controller.setAppActive(false);
      _healthTimer?.cancel();
      _startupTimer?.cancel();
      notifyListeners();
    }
    return _serializeBridge(() async {
      if (_disposed) return;
      final plugins = _plugins;
      if (!value) {
        await plugins?.deactivate(foregroundOnly: true);
        return;
      }
      if (!_foregroundRequested) return;
      final negotiated = _negotiatedCapabilities;
      if (plugins != null && negotiated != null && !_foreground) {
        final granted = await plugins.activate(negotiated);
        if (!granted.satisfied) {
          throw StateError(
            'Missing capabilities on resume: '
            '${granted.missingRequired.join(', ')}',
          );
        }
      }
      if (_disposed || !_foregroundRequested) return;
      _foreground = true;
      controller.setAppActive(true);
      if (_firstFrameReady) {
        onReady(controller);
      } else if (ready && failure == null) {
        _watchStartup();
      }
      notifyListeners();
    });
  }

  PocketGuestManifest _embeddedManifest = const PocketGuestManifest();
  Map<String, dynamic> _metadata = {};
  PocketWorkerProgram? workerProgram;
  int get tickHz => (_metadata['tickHz'] as num?)?.toInt() ?? 60;
  int _embeddedBuild = 0;
  String _embeddedVersion = 'embedded';
  PocketCancellationToken? _download;
  bool ready = false;
  bool _disposed = false;
  bool _busy = true;
  bool _packageAdmissionInFlight = false;
  bool _recovering = false;
  bool _remotePackagePreparationInProgress = false;
  Object? failure;
  PocketUpdateProgress? _transferProgress;
  Future<void>? _promotion;
  int? _healthyGeneration;
  bool _runtimeInterrupted = false;
  int? _runtimeRetryGeneration;
  Future<void>? _runtimeRetry;
  int generation = 0;
  String stage = 'initializing';
  String? lastError;
  List<Map<String, dynamic>> _initialEvents = const <Map<String, dynamic>>[];

  /// Opaque host events delivered to each fresh [PocketView] generation at zero
  /// elapsed time before [onReady] admits the first frame.
  List<Map<String, dynamic>> get initialEvents => _initialEvents;

  /// Updates the opaque initial host events forwarded to [PocketView] during
  /// startup or generation remount.
  void setInitialEvents(List<Map<String, dynamic>> events) {
    if (_disposed) return;
    _initialEvents = events.isEmpty
        ? const <Map<String, dynamic>>[]
        : List<Map<String, dynamic>>.unmodifiable(<Map<String, dynamic>>[
            for (final event in events)
              Map<String, dynamic>.unmodifiable(
                Map<String, dynamic>.from(event),
              ),
          ]);
  }

  /// The latest immutable progress fact from the active signed-package
  /// transfer. It is null when no update preparation is currently reporting
  /// progress; consumers should use [stage] for the broader session phase.
  PocketUpdateProgress? get transferProgress => _transferProgress;

  /// Whether startup is currently waiting for signed package preparation.
  /// Embedded and healthy cached starts leave this false.
  bool get remotePackagePreparationInProgress =>
      _remotePackagePreparationInProgress;

  void _setRemotePackagePreparationInProgress(bool value) {
    if (_remotePackagePreparationInProgress == value) return;
    _remotePackagePreparationInProgress = value;
    if (!_disposed && hasListeners) notifyListeners();
  }

  void _recordTransferProgress(
    PocketUpdateProgress progress, {
    bool sendToGuest = false,
    bool updateStage = true,
  }) {
    if (_disposed) return;
    if (updateStage) stage = progress.stage.name;
    _transferProgress = progress;
    if (sendToGuest) {
      _send('updates.progress', {
        'stage': stage,
        'downloadedBytes': progress.downloadedBytes,
        'totalBytes': progress.totalBytes,
      });
    }
    if (hasListeners) notifyListeners();
  }

  void _clearTransferProgress() {
    if (_transferProgress == null) return;
    _transferProgress = null;
    if (!_disposed && hasListeners) notifyListeners();
  }

  Timer? _mountTimer;
  Future<void>? _mountOperation;
  Timer? _healthTimer;
  Timer? _startupTimer;
  Future<void>? _shutdown;
  Future<void>? _initializeFuture;
  Future<void>? _backgroundPreparation;
  Map<String, dynamic> Function()? _pendingRecordingStartedStatus;
  PocketOpenTrace? _activeOpenTrace;
  PocketLaunchPolicy? _launchPolicy;
  bool _launchKindExplicit = false;

  /// Active timing trace for the current open or re-entry lifecycle.
  PocketOpenTrace? get activeOpenTrace => _activeOpenTrace;

  /// Whether initialization has started or completed for this session.
  bool get isInitialized => _initializeFuture != null || ready;

  /// Starts and attaches a new [PocketOpenTrace] for the current open attempt.
  PocketOpenTrace beginOpenTrace({
    String? requestId,
    String environment = 'prod',
    String accountId = '',
    PocketLaunchKind? launchKind,
    String? hostVersion,
    bool cacheHit = false,
  }) => _beginOpenTraceImpl(
    requestId: requestId,
    environment: environment,
    accountId: accountId,
    launchKind: launchKind,
    hostVersion: hostVersion,
    cacheHit: cacheHit,
  );

  /// Records the `session.interactive` milestone on [activeOpenTrace] and emits
  /// a correlated diagnostics log entry under the same `requestId`.
  void markInteractive({String source = 'session.interactive', DateTime? at}) =>
      _markInteractiveImpl(source: source, at: at);

  void _restartForRecording(Map<String, dynamic> Function() statusProvider) {
    if (_disposed) return;
    _pendingRecordingStartedStatus = statusProvider;
    _mountTimer?.cancel();
    // Allow the guest to receive the diagnostics.recording.start response
    // before replacing its runtime generation with a freshly recorded realm.
    _mountTimer = Timer(const Duration(milliseconds: 20), () => _mount(active));
  }

  /// Initializes this session at most once.
  ///
  /// A widget can be removed while the asset bundle or update store is still
  /// loading. Keeping the future lets [close] wait for that work and prevents
  /// a second caller from constructing a second plugin/update generation.
  ///
  /// With [prepareForOpen], signed preparation normally precedes the bridge.
  /// [cacheFirst] instead admits a usable local version and prepares updates
  /// in the background; a remote-only cold start still awaits preparation.
  /// These options must be supplied on the first initialize call.
  Future<void> initialize({
    bool prepareForOpen = false,
    bool cacheFirst = false,
    PocketLaunchPolicy? launchPolicy,
  }) {
    if (_disposed) return Future<void>.error(StateError('Session is closed'));
    final existing = _initializeFuture;
    if (existing != null) return existing;
    _launchPolicy = launchPolicy;
    _activeOpenTrace ??= beginOpenTrace();
    final future = _initialize(
      prepareForOpen: prepareForOpen,
      cacheFirst: cacheFirst,
      launchPolicy: launchPolicy,
    );
    _initializeFuture = future;
    return future;
  }

  /// Clears a previous initialization/runtime failure and re-runs [initialize].
  Future<void> retryInitialize({PocketLaunchPolicy? launchPolicy}) =>
      _retryInitializeImpl(launchPolicy: launchPolicy);

  Future<void> _initialize({
    bool prepareForOpen = false,
    bool cacheFirst = false,
    PocketLaunchPolicy? launchPolicy,
  }) async {
    try {
      Future<void> open() => _initializeBody(
        prepareForOpen: prepareForOpen,
        cacheFirst: cacheFirst,
        launchPolicy: launchPolicy,
      );
      final diagnostics = config.diagnostics;
      final requestId = _activeOpenTrace?.requestId;
      if (diagnostics == null || requestId == null) {
        await open();
      } else {
        await tracePackageVerification(open, (data) {
          diagnostics.recordSessionLog(
            appId: appId,
            generation: generation,
            tag: 'session.packageVerification',
            message: 'Cached package verification completed',
            data: {'requestId': requestId, ...data},
          );
        });
      }
    } on Object catch (error) {
      _recordInitFailure(error);
      rethrow;
    }
  }

  /// Prepares the first remote package with a no-progress timeout.
  ///
  /// Real phase changes, byte advances, artifact changes, and retry attempts
  /// restart the idle budget. A package may therefore take longer than one
  /// timeout interval when it continues making measurable progress. Network

  Future<Map<String, Object?>> prepareForOpen({
    bool cacheFirst = false,
    bool Function()? canMount,
  }) => _prepareForOpenImpl(cacheFirst: cacheFirst, canMount: canMount);

  void _notifySessionChanged() {
    if (hasListeners) notifyListeners();
  }


  Map<String, dynamic> runtimeInfo() {
    final info = <String, dynamic>{
      'appId': appId,
      // The bootstrap metadata still contributes ABI and host-facing facts,
      // but downloadOnOpen must not present its version/bytecode fields as an
      // executable embedded package.
      if (active == null && !_downloadOnOpen) ..._metadata,
      'runtimeAbi': controller.runtimeAbi ?? _metadata['runtimeAbi'],
      if (active != null)
        'entrySha256': active!.entrySha256,
      if (active != null && active!.worker != null)
        'worker': active!.worker,
      'entryFormat': 'quickjs-bytecode',
      'memory': memoryLimits.toJson(),
      'glassRenderer': ui.ImageFilter.isShaderFilterSupported
          ? 'refractive'
          : 'frosted',
      'hostSurfaces': ['glass', 'platformTexture'],
      'features': <String, bool>{
        'recording':
            pocketSessionRecordingEnabled &&
            hasConfiguredCapability('diagnostics.recording.start'),
      },
    };
    if (active != null) {
      info.addAll(<String, dynamic>{
        'version': active!.version,
        'build': active!.build,
        'source': 'verified-cache',
        'entryBytes': active!.entrySize,
      });
    } else if (_downloadOnOpen) {
      info.addAll(const <String, dynamic>{
        'version': null,
        'build': null,
        'source': 'download-on-open',
      });
    } else {
      info.addAll(<String, dynamic>{
        'version': _embeddedVersion,
        'build': _embeddedBuild,
        'source': 'embedded',
        'entryBytes': _metadata['bytecodeBytes'],
      });
    }
    return info;
  }

  Future<Map<String, dynamic>> status() async {
    final versions = <Map<String, dynamic>>[
      if (!_downloadOnOpen)
        <String, dynamic>{
          'version': _embeddedVersion,
          'build': _embeddedBuild,
          'source': 'embedded',
          'active': active == null,
        },
      if (_updates != null)
        for (final version in await _updates!.listAdmittedVersions()) version.toJson(),
    ];
    final canRollback =
        versions.any(
          (v) => v['previous'] == true && v['active'] != true,
        ) ||
        (!_downloadOnOpen && active != null);
    return <String, dynamic>{
      'configured': _updates != null,
      'stage': stage,
      'activeVersion': _downloadOnOpen
          ? active?.version
          : active?.version ?? _embeddedVersion,
      'activeBuild': _downloadOnOpen
          ? active?.build
          : active?.build ?? _embeddedBuild,
      'availableVersion': _candidate?.version,
      'preparedUpdate': _candidate?.toSummaryJson(),
      'canRollback': canRollback,
      'versions': versions,
      'lastError': lastError,
    };
  }

  /// Reads the existing coordinator without changing package pointers. Hosts
  /// use this for SystemUI's MiniApp version list; JS owns the management UI.
  Future<PocketUpdateInspectionView?> inspectUpdate({
    bool checkLatest = false,
    PocketCancellationToken? cancellation,
  }) async {
    final initialization = _initializeFuture;
    if (initialization != null) await initialization;
    final pending = _backgroundPreparation;
    if (pending != null) await pending;
    final updates = _updates;
    if (updates == null) return null;
    if (_busy || _packageAdmissionInFlight || _download != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }
    cancellation?.throwIfCancelled();
    return updates.inspectLatestView(
      checkLatest: checkLatest,
      cancellation: cancellation,
      mountedPackage: active,
    );
  }

  /// Stages a signed candidate through this session's coordinator. The
  /// candidate remains unpointed until the regular open/visible-health path.
  Future<void> prepareUpdate({PocketCancellationToken? cancellation}) async {
    final initialization = _initializeFuture;
    if (initialization != null) await initialization;
    final pending = _backgroundPreparation;
    if (pending != null) await pending;
    cancellation?.throwIfCancelled();
    await _checkWithCancellation(
      const <String, dynamic>{},
      cancellation: cancellation,
    );
  }

  Future<void> _configureBridge(PocketAdmittedPackage? package) =>
      _serializeBridge(() => _configureBridgeUnlocked(package));


  bool _send(String method, Map<String, dynamic> params, {bool wake = true}) =>
      !_disposed && controller.send(method: method, params: params, wake: wake);

  void onEvent(PocketEvent event) {
    if (event.method == 'session.interactive' || event.method == 'ui.ready') {
      markInteractive(source: event.method);
    } else if (event.method == 'host.request') {
      final capability = event.params['capability'];
      if (capability == 'session.interactive' || capability == 'ui.ready') {
        markInteractive(source: capability as String);
      }
    }
    for (final listener in List<PocketSessionEventListener>.of(
      _eventListeners,
    )) {
      try {
        listener(event);
      } catch (_) {
        // Host observers must not prevent configured capability handling.
      }
    }
    final host = _host;
    if (host != null) unawaited(host.handle(event));
  }

  /// Observe opaque guest events at the native ingress without adding a
  /// second event channel or intercepting configured plugin requests.
  void addEventListener(PocketSessionEventListener listener) =>
      _eventListeners.add(listener);

  void removeEventListener(PocketSessionEventListener listener) =>
      _eventListeners.remove(listener);

  void onPerformanceSample(PocketPerformanceSample sample) {
    if (_disposed) return;
    final json = sample.toJson();
    final longFrameEvents = performance.add(json);
    final snapshot = performance.snapshot();
    final eventOnly = sample.frames <= 0 || sample.durationMs <= 0;
    _send('runtime.performance.sample', {
      'sample': {...json, 'longFrameEvents': longFrameEvents},
      'eventOnly': eventOnly,
      'minFps': (snapshot['latest'] as Map?)?['minFps'],
      'recording': true,
    }, wake: !eventOnly);
  }

  void onReady(PocketViewController _) {
    if (_disposed || !ready || failure != null) return;
    _runtimeRetryGeneration = null;
    if (!_firstFrameReady) {
      _firstFrameReady = true;
      _startupTimer?.cancel();
      _activeOpenTrace?.markFirstFrame();
      config.diagnostics?.recordSessionLog(
        appId: appId,
        generation: generation,
        tag: 'session.first_frame',
        message: 'First frame ready for generation $generation',
        revision: active?.build ?? _embeddedBuild,
        data: _traceLogData(_activeOpenTrace),
      );
      _recordStartupEvent('first-frame', active);
    }
    final recordingStarted = _pendingRecordingStartedStatus;
    _pendingRecordingStartedStatus = null;
    if (recordingStarted != null && !_disposed) {
      _send('diagnostics.recording.started', recordingStarted());
    }
    if (!_disposed) notifyListeners();
    if (!_foreground ||
        !_foregroundRequested ||
        _disposed ||
        _recovering ||
        _healthyGeneration == generation ||
        _promotion != null ||
        _healthTimer?.isActive == true) {
      return;
    }
    final mountedGeneration = generation;
    final package = active;
    // A successful first frame and a short live-frame period precede promotion.
    _healthTimer = Timer(const Duration(seconds: 1), () async {
      if (_disposed ||
          !_foreground ||
          !_foregroundRequested ||
          !ready ||
          failure != null ||
          _recovering ||
          generation != mountedGeneration ||
          !identical(active, package)) {
        return;
      }
      try {
        if (_downloadOnOpen && package == null) {
          throw StateError(
            'downloadOnOpen runtime cannot become healthy without a package',
          );
        }
        _promotion = package != null
            ? _updates!.commitHealthyAdmitted(package)
            : _resetCacheOnHealth
            ? _updates!.resetToEmbedded()
            : Future<void>.value();
        await _promotion;
        _promotion = null;
        if (_disposed ||
            _recovering ||
            failure != null ||
            generation != mountedGeneration ||
            !identical(active, package)) {
          return;
        }
        _resetCacheOnHealth = false;
        _embeddedRollbackFallback = null;
        _healthyGeneration = mountedGeneration;
        stage = _updates == null ? 'not_configured' : 'ready';
        _busy = false;
        _activeOpenTrace?.markHealthy(
          actualBuild: package?.build ?? _embeddedBuild,
        );
        config.diagnostics?.recordSessionLog(
          appId: appId,
          generation: mountedGeneration,
          tag: 'session.healthy',
          message:
              'Generation $mountedGeneration promoted healthy (${package?.version ?? _embeddedVersion})',
          revision: package?.build ?? _embeddedBuild,
          data: _traceLogData(_activeOpenTrace),
        );
        _send('updates.changed', await status());
      } catch (error) {
        await onError(error);
      }
    });
  }

  Future<void> onError(Object error) => _onErrorImpl(error);

  Future<Map<String, dynamic>> _check([
    Map<String, dynamic> params = const <String, dynamic>{},
  ]) => _checkWithCancellation(params);


  bool _resetCacheOnHealth = false;
  // An explicit rollback to the immutable bundle must retain its verified
  // recovery target until the embedded guest completes the health window.
  PocketAdmittedPackage? _embeddedRollbackFallback;


  PocketUpdateDriver _requireUpdates() {
    final updates = _updates;
    if (updates == null) {
      throw const PocketCapabilityException(
        'updates_not_configured',
        'Configure PocketAppConfig.updates with a signed manifest/index URL and trusted public key',
      );
    }
    return updates;
  }

  @visibleForTesting
  static Future<void> extractNativeArchive({
    required String archivePath,
    required String destinationPath,
    required int maxOutputBytes,
  }) => extractPocketNativeArchive(
    archivePath: archivePath,
    destinationPath: destinationPath,
    maxOutputBytes: maxOutputBytes,
  );

  /// Await plugin teardown and performance persistence when managing a
  /// session directly. Widget disposal schedules the same single cleanup.
  Future<void> close() {
    final inFlightTasks = _assetGroupTasks.values
        .map((task) => task.operation)
        .whereType<Future<PocketAssetGroupsFetchResult>>()
        .map((op) => op.then<void>((_) {}, onError: (Object _) {}))
        .toList(growable: false);
    dispose();
    final pending = <Future<void>>[
      ...inFlightTasks,
      _shutdown ?? Future<void>.value(),
      if (_initializeFuture != null) _initializeFuture!,
      if (_backgroundPreparation != null) _backgroundPreparation!,
      if (_promotion != null) _promotion!,
      if (_mountOperation != null) _mountOperation!,
      _bridgeOperation,
      if (config.diagnostics != null) config.diagnostics!.flush(),
    ];
    return Future.wait<void>(pending).then<void>((_) {});
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelAllAssetGroupTasks();
    _eventListeners.clear();
    _foregroundRequested = false;
    _foreground = false;
    _transferProgress = null;
    controller.setLocalAssetPathResolver(null);
    controller.setAppActive(false);
    _mountTimer?.cancel();
    _healthTimer?.cancel();
    _startupTimer?.cancel();
    _download?.cancel();
    final plugins = _plugins;
    _host?.dispose();
    _updates?.dispose();
    _shutdown = _bridgeOperation.then((_) async {
      await Future.wait<void>([
        if (plugins != null) plugins.dispose(),
        performance.dispose(),
      ]);
    });
    unawaited(
      _shutdown!.catchError((Object error) {
        lastError = '$error';
      }),
    );
    super.dispose();
  }
}
