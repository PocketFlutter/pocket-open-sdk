import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pocket_flutter/pocket_flutter.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'pocket_config.dart';
import 'pocket_distribution.dart';
import 'pocket_worker.dart';
import 'performance_history.dart';

part 'pocket_session/package_admission.dart';
part 'pocket_session/bridge_and_mounting.dart';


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
  PocketCapabilityAvailability? _negotiatedCapabilities;
  Future<void> _bridgeOperation = Future<void>.value();
  bool _foreground = true;
  bool _foregroundRequested = true;
  bool _firstFrameReady = false;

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
      } else if (ready) {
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
  }) {
    if (_disposed) return Future<void>.error(StateError('Session is closed'));
    final existing = _initializeFuture;
    if (existing != null) return existing;
    final future = _initialize(
      prepareForOpen: prepareForOpen,
      cacheFirst: cacheFirst,
    );
    _initializeFuture = future;
    return future;
  }

  Future<void> _initialize({
    bool prepareForOpen = false,
    bool cacheFirst = false,
  }) async {
    var scheduleCacheFirstPreparation = false;
    // History restoration and bootstrap assets are independent. Drain every
    // operation, including on failure, before admission or close completes.
    late final List<String> sources;
    await Future.wait<void>([
      performance.initialize(),
      if (config.diagnostics != null)
        config.diagnostics!.ensureCollector().then<void>((_) {}),
      Future.wait<String>([
        config.bootstrapMetadataJson != null
            ? Future.value(config.bootstrapMetadataJson!)
            : rootBundle.loadString(config.metadataAsset),
        config.bootstrapManifestJson != null
            ? Future.value(config.bootstrapManifestJson!)
            : rootBundle.loadString(config.manifestAsset),
      ]).then<void>((loaded) {
        sources = loaded;
      }),
    ]);
    final metadataSource = sources[0];
    _metadata = Map<String, dynamic>.from(jsonDecode(metadataSource) as Map);
    final manifestSource = sources[1];
    final manifestJson = jsonDecode(manifestSource);
    _embeddedManifest = PocketGuestManifest.fromJson(manifestJson);
    final updateConfig = config.updates;
    final embeddedBuild = resolvePocketEmbeddedBuild(
      _metadata,
      manifestJson,
      // Remote-only bootstrap metadata also pins the oldest allowed release.
      // Requiring a build prevents first-install replay of older signed code.
      requireBuild: updateConfig?.configured == true,
    );
    _embeddedBuild = embeddedBuild;
    if (!_downloadOnOpen) {
      final manifestVersion = manifestJson is Map
          ? manifestJson['version']
          : null;
      _embeddedVersion =
          _metadata['version'] as String? ??
          (manifestVersion is String ? manifestVersion : null) ??
          'embedded';
    }
    if (updateConfig != null && updateConfig.configured) {
      final updates = await updateConfig.createUpdateDriver(
        appId: appId,
        metadata: _downloadOnOpen
            ? (Map<String, dynamic>.from(_metadata)..remove('bytecodeBytes'))
            : _metadata,
        manifest: manifestJson,
      );
      if (updates == null) {
        throw StateError('configured app updates did not create a coordinator');
      }
      // The coordinator owns an HTTP client. If the widget was disposed while
      // assets/path resolution was in flight, no session field existed yet for
      // dispose() to close, so close this local coordinator before returning.
      if (_disposed) {
        updates.dispose();
        return;
      }
      _updates = updates;
      if (_downloadOnOpen || prepareForOpen || cacheFirst) {
        // Opening a remote mini-app first reuses only a verified healthy
        // package. With no healthy cache, the coordinator performs the full
        // signed-manifest/blob admission path and stages a candidate; no
        // local qjbc/PAK fallback is available in downloadOnOpen mode. The
        // explicit cacheFirst path starts from a verified local package (or
        // the validated bundle) and stages remote updates without switching
        // this generation. The strict default checks and mounts before entry.
        try {
          if (cacheFirst) {
            active = await updates.lastGood(allowActiveFallback: false);
            if (_disposed) return;
            if (active != null && active!.build < _embeddedBuild) {
              // Keep stale healthy pointers as anti-downgrade baselines, but
              // never run them below the current bundled executable floor.
              active = null;
            }
            final staged = await _verifiedStagedCandidate(
              updates,
              mountedPackage: active,
            );
            if (_disposed) return;
            if (staged != null) active = staged;
            if (active == null && _downloadOnOpen) {
              // Remote-only cold start: there is no local runtime to show, so
              // retain the original bounded signed download/verification gate.
              active = await _prepareOnOpen(updates);
            } else {
              // A trusted bundled package is local runtime data even before
              // a signed package has reached lastGood.
              scheduleCacheFirstPreparation = true;
            }
          } else if (prepareForOpen) {
            active = await _prepareOnOpen(
              updates,
              mountedPackage: active,
            );
          } else {
            active = await updates.lastGood(allowActiveFallback: false);
            if (_disposed) return;
            if (active != null && active!.build < _embeddedBuild) {
              // Keep the old pointers as a downgrade baseline. A stale healthy
              // cache must not run, but prepare() can still use it to enforce
              // the bootstrap floor while fetching the current release.
              active = null;
            }
            if (active == null) {
              active = await _prepareOnOpen(
                updates,
                mountedPackage: active,
              );
            }
          }
        } catch (error) {
          if (_disposed) return;
          _failWithoutEmbedded(error);
          rethrow;
        }
      } else {
        try {
          active = await updates.lastGood();
          if (active != null && embeddedBuild > active!.build) {
            await updates.resetToEmbedded();
            active = null;
          }
        } catch (error) {
          lastError = 'Cached package rejected: $error';
        }
      }
    }
    if (_disposed) return;
    if (_downloadOnOpen && active == null) {
      throw StateError('downloadOnOpen did not produce a verified package');
    }
    void publishInitial() {
      if (_disposed) return;
      stage = 'loading';
      ready = true;
      config.diagnostics?.recordSessionLog(
        appId: appId,
        generation: generation,
        tag: 'session.ready',
        message:
            'Session generation $generation initialized (${active?.version ?? _embeddedVersion})',
        revision: active?.build ?? _embeddedBuild,
      );
      notifyListeners();
      _watchStartup();
    }

    try {
      await _withAdmittedPackage(active, () {});
      await _configureBridge(active);
      await _prepareBeforeGenerationMount(active, generation);
      await _withAdmittedPackage(active, publishInitial);
      if (scheduleCacheFirstPreparation) {
        _scheduleCacheFirstPreparation();
      }
    } catch (error, stackTrace) {
      _logCandidateFailure(
        'initialize-admission-failure',
        active,
        error,
        targetGeneration: generation,
        stackTrace: stackTrace,
      );
      if (_downloadOnOpen || prepareForOpen || cacheFirst) {
        final failed = active;
        if (cacheFirst && failed?.needsActivation == true) {
          final fallback = _downloadOnOpen
              ? await _verifiedFallback(failed!)
              : null;
          if (!_downloadOnOpen) {
            await _discardFailedStagedCandidate(failed!);
            active = null;
            _candidate = null;
            _resetCacheOnHealth = true;
            try {
              await _configureBridge(null);
              await _prepareBeforeGenerationMount(null, generation);
              await _withAdmittedPackage(null, publishInitial);
              return;
            } catch (_) {}
          }
          if (fallback != null && !_disposed) {
            active = fallback;
            _candidate = null;
            try {
              await _configureBridge(fallback);
              await _prepareBeforeGenerationMount(fallback, generation);
              await _withAdmittedPackage(fallback, publishInitial);
              return;
            } catch (_) {}
          }
        } else if (_downloadOnOpen && !prepareForOpen) {
          final fallback = failed == null
              ? null
              : await _verifiedFallback(failed);
          if (fallback != null && !_disposed) {
            active = fallback;
            try {
              await _configureBridge(fallback);
              await _prepareBeforeGenerationMount(fallback, generation);
              await _withAdmittedPackage(fallback, publishInitial);
              return;
            } catch (_) {}
          }
        }
        _failWithoutEmbedded(error);
        rethrow;
      }
      if (active == null) rethrow;
      lastError = 'Cached capabilities rejected: $error';
      active = null;
      _resetCacheOnHealth = true;
      await _configureBridge(null);
      publishInitial();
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
    _firstFrameReady = true;
    _startupTimer?.cancel();
    config.diagnostics?.recordSessionLog(
      appId: appId,
      generation: generation,
      tag: 'session.first_frame',
      message: 'First frame ready for generation $generation',
      revision: active?.build ?? _embeddedBuild,
    );
    final recordingStarted = _pendingRecordingStartedStatus;
    _pendingRecordingStartedStatus = null;
    if (recordingStarted != null && !_disposed) {
      _send('diagnostics.recording.started', recordingStarted());
    }
    if (!_disposed) notifyListeners();
    if (!_foreground || _disposed) return;
    final mountedGeneration = generation;
    // A successful first frame and a short live-frame period precede promotion.
    _healthTimer = Timer(const Duration(seconds: 1), () async {
      if (_disposed || !_foreground || generation != mountedGeneration) return;
      try {
        final package = active;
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
        _resetCacheOnHealth = false;
        _embeddedRollbackFallback = null;
        if (_disposed || generation != mountedGeneration) return;
        stage = _updates == null ? 'not_configured' : 'ready';
        _busy = false;
        config.diagnostics?.recordSessionLog(
          appId: appId,
          generation: mountedGeneration,
          tag: 'session.healthy',
          message:
              'Generation $mountedGeneration promoted healthy (${package?.version ?? _embeddedVersion})',
          revision: package?.build ?? _embeddedBuild,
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
    dispose();
    final pending = <Future<void>>[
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
    _eventListeners.clear();
    _foregroundRequested = false;
    _foreground = false;
    _transferProgress = null;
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
