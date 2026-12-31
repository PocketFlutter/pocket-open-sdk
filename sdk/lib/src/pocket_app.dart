import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:pocket_flutter/pocket_flutter.dart';

import 'pocket_back_boundary.dart';
import 'pocket_config.dart';
import 'pocket_session.dart';
import 'pocket_startup_indicator.dart';

/// Builds a host-owned error UI when guest startup or runtime execution fails.
typedef PocketErrorBuilder =
    Widget Function(BuildContext context, Object error, VoidCallback retry);

/// Standalone Flutter entry point. Its only page is the JS rendering surface.
/// Use [PocketGuest] inside an existing MaterialApp instead.
final class PocketApp extends StatelessWidget {
  const PocketApp({
    super.key,
    required this.config,
    this.session,
    this.launchPolicy = PocketLaunchPolicy.cacheFirst,
    this.active = true,
    this.backgroundColor = const Color(0xFF000000),
    this.loadingBuilder,
    this.errorBuilder,
    this.onFirstFrame,
    this.viewportReferenceWidth,
  });
  final PocketAppConfig config;

  /// Optional externally-managed [PocketSession] (for example from
  /// `PocketSessionPool`). When supplied, [PocketApp] attaches without
  /// disposing the session on unmount and renders synchronously when ready.
  final PocketSession? session;

  /// Package admission policy used when this widget initializes a session.
  final PocketLaunchPolicy launchPolicy;
  final bool active;
  final Color backgroundColor;

  /// See [PocketGuest.viewportReferenceWidth].
  final double? viewportReferenceWidth;

  /// Replaces Pocket's startup presentation with host-owned rendering of the
  /// observed package/runtime progress. The default UI shows a loader only
  /// while a signed remote package is being prepared; local startup stays
  /// quiet until its first PocketView frame. Errors remain visible.
  final PocketLoadingBuilder? loadingBuilder;

  /// Optional host-owned error surface receiving the failure and a `retry`
  /// callback that clears failure state and re-runs initialization.
  final PocketErrorBuilder? errorBuilder;

  /// Called after the real [PocketView] reports its first ready frame.
  final VoidCallback? onFirstFrame;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      // PocketGuest/PocketView owns the only effective root fill. Keep the
      // scaffold transparent so a standalone surface does not paint a second
      // retained layer beneath it while preserving Scaffold's IME/layout role.
      backgroundColor: Colors.transparent,
      body: PocketGuest(
        config: config,
        session: session,
        launchPolicy: launchPolicy,
        active: active,
        backgroundColor: backgroundColor,
        loadingBuilder: loadingBuilder,
        errorBuilder: errorBuilder,
        onFirstFrame: onFirstFrame,
        viewportReferenceWidth: viewportReferenceWidth,
      ),
    ),
  );
}

/// Embeddable SDK surface with verified bytecode/update/plugin lifetime.
///
/// Layout follows the parent constraints. Safe areas and reserved system
/// regions are sent to JS, which owns component layout and navigation.
final class PocketGuest extends StatelessWidget {
  const PocketGuest({
    super.key,
    required this.config,
    this.session,
    this.launchPolicy = PocketLaunchPolicy.cacheFirst,
    this.active = true,
    this.backgroundColor,
    this.loadingBuilder,
    this.errorBuilder,
    this.onFirstFrame,
    this.viewportReferenceWidth,
  });
  final PocketAppConfig config;

  /// Optional externally-managed [PocketSession] (for example from
  /// `PocketSessionPool`). When supplied, [PocketGuest] attaches without
  /// disposing the session on unmount and mounts [PocketView] synchronously on
  /// Frame 0 whenever `session.ready == true`.
  final PocketSession? session;

  /// Package admission policy used when this widget initializes a session.
  final PocketLaunchPolicy launchPolicy;
  final bool active;
  final Color? backgroundColor;

  /// A positive, finite guest layout width in logical pixels. The host aspect
  /// ratio determines the guest height. By default, layout follows the host
  /// constraints directly.
  final double? viewportReferenceWidth;

  /// Replaces Pocket's startup presentation with host-owned rendering of the
  /// observed package/runtime progress. The default UI shows a loader only
  /// while a signed remote package is being prepared; local startup stays
  /// quiet until its first PocketView frame. Errors remain visible.
  final PocketLoadingBuilder? loadingBuilder;

  /// Optional host-owned error surface receiving the failure and a `retry`
  /// callback that clears failure state and re-runs initialization.
  final PocketErrorBuilder? errorBuilder;

  /// Called after the real [PocketView] reports its first ready frame.
  final VoidCallback? onFirstFrame;

  @override
  Widget build(BuildContext context) => _PocketGuestSession(
    key: ValueKey<String>(config.appId),
    config: config,
    session: session,
    launchPolicy: launchPolicy,
    active: active,
    backgroundColor: backgroundColor,
    loadingBuilder: loadingBuilder,
    errorBuilder: errorBuilder,
    onFirstFrame: onFirstFrame,
    viewportReferenceWidth: viewportReferenceWidth,
  );
}

@visibleForTesting
@immutable
final class PocketSimulatedDisplay {
  const PocketSimulatedDisplay({
    required this.viewport,
    this.safeArea,
    this.reservedRegions,
  });

  final Size viewport;
  final EdgeInsets? safeArea;
  final List<PocketDisplayRegion>? reservedRegions;
}

@visibleForTesting
final class PocketGuestSession extends StatefulWidget {
  const PocketGuestSession({
    super.key,
    required this.config,
    this.session,
    this.onFirstFrame,
    this.hostSurfaceBuilder,
    this.hostSurfaceResidents = const {},
    this.active = true,
    this.inputEnabled = true,
    this.viewport,
    this.viewportReferenceWidth,
    this.viewportScale,
    this.simulatedSafeArea,
    this.simulatedReservedRegions,
    this.simulatedDisplayListenable,
    this.geometryRevision = 0,
    this.backgroundColor,
    this.compositorBounds,
    this.compositorViewport,
    this.preserveCompositorDisplayGeometry = false,
    this.enableSceneCapture = false,
    this.loadingBuilder,
    this.launchPolicy,
    this.errorBuilder,
  });
  final PocketAppConfig config;
  final PocketHostSurfaceBuilder? hostSurfaceBuilder;
  final Set<int> hostSurfaceResidents;
  final bool active;
  final bool inputEnabled;
  final Size? viewport;
  final double? viewportReferenceWidth;
  final double? viewportScale;
  final EdgeInsets? simulatedSafeArea;
  final List<PocketDisplayRegion>? simulatedReservedRegions;
  final ValueListenable<PocketSimulatedDisplay?>? simulatedDisplayListenable;
  final Color? backgroundColor;

  /// Increments when a compositor host surface moves or changes clip. The
  /// child PocketView uses this as a post-layout safe-area invalidation token;
  /// it is deliberately not a copied root inset or a second geometry state.
  final int geometryRevision;

  /// Parent compositor geometry used only for the child's environmental
  /// display reference. Physical slot bounds still control clipping/input.
  final Rect? compositorBounds;
  final Size? compositorViewport;
  final bool preserveCompositorDisplayGeometry;

  /// Adds PocketView's bounded capture boundary when an admitted capability
  /// needs the current rendered guest surface. Keep this off for ordinary
  /// surfaces so they do not allocate the extra render layer.
  final bool enableSceneCapture;

  /// Optional host-owned Flutter presentation for startup work. A supplied
  /// builder receives local and remote startup facts; the default UI only
  /// shows a loader during signed remote package preparation. Business state
  /// and app navigation remain in the guest.
  final PocketLoadingBuilder? loadingBuilder;

  /// Optional host-owned Session.  When supplied, this widget only attaches
  /// its PocketView and never disposes the Session.
  final PocketSession? session;

  /// Optional package admission policy forwarded to `session.initialize`.
  final PocketLaunchPolicy? launchPolicy;

  /// Optional custom error builder receiving `(context, error, retry)`.
  final PocketErrorBuilder? errorBuilder;

  /// Called after the real PocketView reports its first ready frame.
  final VoidCallback? onFirstFrame;

  @override
  State<PocketGuestSession> createState() => PocketGuestSessionState();
}

typedef _PocketGuestSession = PocketGuestSession;

@visibleForTesting
final class PocketGuestSessionState extends State<PocketGuestSession> {
  late PocketSession session;
  bool _ownsSession = false;
  bool _effectiveActive = true;
  int? _firstFrameGeneration;
  Object? startupError;

  @override
  void initState() {
    super.initState();
    widget.simulatedDisplayListenable?.addListener(_changed);
    _startSession();
  }

  void _startSession() {
    final supplied = widget.session;
    final created = supplied ?? PocketSession(config: widget.config);
    final ownsCreated = supplied == null;
    _ownsSession = ownsCreated;
    session = created;
    if (ownsCreated && !widget.active) {
      _effectiveActive = false;
      unawaited(created.setForeground(false).catchError((Object _) {}));
    } else {
      _effectiveActive = true;
    }
    created.addListener(_changed);
    if (supplied == null || (!supplied.ready && supplied.failure == null)) {
      unawaited(
        created.initialize(launchPolicy: widget.launchPolicy).catchError((
          Object error,
        ) {
          if (ownsCreated) {
            created.removeListener(_changed);
            created.dispose();
          }
          if (mounted && identical(session, created)) {
            setState(() => startupError = error);
          }
        }),
      );
    }
  }

  void _retry() {
    if (!mounted) return;
    final retryExisting = startupError == null && session.ready;
    setState(() {
      startupError = null;
      _firstFrameGeneration = null;
    });
    if (_ownsSession && !retryExisting) {
      session.removeListener(_changed);
      session.dispose();
      _startSession();
    } else {
      unawaited(
        session.retryInitialize(launchPolicy: widget.launchPolicy).catchError((
          Object error,
        ) {
          if (mounted) {
            setState(() => startupError = error);
          }
        }),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncOwnedActivity();
  }

  @override
  void didUpdateWidget(covariant PocketGuestSession oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.simulatedDisplayListenable,
      widget.simulatedDisplayListenable,
    )) {
      oldWidget.simulatedDisplayListenable?.removeListener(_changed);
      widget.simulatedDisplayListenable?.addListener(_changed);
    }
    if (!identical(oldWidget.session, widget.session)) {
      session.removeListener(_changed);
      if (_ownsSession) session.dispose();
      _firstFrameGeneration = null;
      startupError = null;
      _startSession();
    } else if (oldWidget.config != widget.config) {
      if (_ownsSession) {
        session.removeListener(_changed);
        session.dispose();
        startupError = null;
        _startSession();
      } else {
        _syncOwnedActivity();
      }
    } else if (oldWidget.active != widget.active) {
      _syncOwnedActivity();
    }
  }

  void _syncOwnedActivity() {
    if (!_ownsSession) return;
    final nextActive = widget.active && TickerMode.of(context);
    if (_effectiveActive != nextActive) {
      _effectiveActive = nextActive;
      unawaited(session.setForeground(nextActive).catchError((Object _) {}));
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.simulatedDisplayListenable?.removeListener(_changed);
    session.removeListener(_changed);
    if (_ownsSession) session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final error = startupError ?? session.failure;
    final content = _buildContent(context);
    final backgroundColor = widget.backgroundColor;
    // PocketView owns the single backing layer once its real surface exists.
    // Before that point, keep startup and failure states opaque here as well;
    // otherwise the pre-surface Center would expose the surrounding host scene.
    final body = backgroundColor == null || (session.ready && error == null)
        ? content
        : ColoredBox(color: backgroundColor, child: content);
    if (!_ownsSession) {
      return body;
    }
    final modalRoute = ModalRoute.of(context);
    final routeActive = modalRoute?.isCurrent ?? true;
    return PocketStandaloneBackBoundary(
      session: session,
      enabled: _effectiveActive && routeActive,
      firstFrameReady:
          _firstFrameGeneration == session.generation &&
          session.ready &&
          error == null,
      nativeExitRoute: modalRoute is TransitionRoute<dynamic>
          ? modalRoute
          : null,
      child: body,
    );
  }

  Widget _buildContent(BuildContext context) {
    final config = widget.config;
    final error = startupError ?? session.failure;
    final epoch = session.generation;
    if (error != null) {
      final errorBuilder = widget.errorBuilder;
      if (errorBuilder != null) {
        return errorBuilder(context, error, _retry);
      }
      final background = widget.backgroundColor;
      final isRuntimeFailure =
          startupError == null && (_firstFrameGeneration == epoch || session.ready);
      final errorTitle = isRuntimeFailure ? 'Pocket 运行异常' : 'Pocket 启动失败';
      final foreground = background == null
          ? null
          : background.computeLuminance() > 0.179
          ? Colors.black
          : Colors.white;
      final buttonForeground = foreground ?? Colors.white;
      final buttonBackground = foreground == Colors.black
          ? const Color(0x1F000000)
          : const Color(0xFF1F2937);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                child: SelectableText(
                  '$errorTitle：$error',
                  style: foreground == null
                      ? null
                      : TextStyle(color: foreground),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Semantics(
              button: true,
              label: 'Retry',
              child: GestureDetector(
                key: const ValueKey<String>('pocket-error-retry'),
                onTap: _retry,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: buttonBackground,
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(
                      'Retry',
                      style: TextStyle(
                        color: buttonForeground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (!session.ready) {
      final progress = session.transferProgress;
      final background = widget.backgroundColor;
      final loadingBuilder = widget.loadingBuilder;
      if (loadingBuilder != null) {
        return loadingBuilder(
          context,
          PocketStartupProgress(
            stage: PocketStartupStage.preparingPackage,
            packageStage: session.stage,
            downloadedBytes: progress?.downloadedBytes,
            totalBytes: progress?.totalBytes,
            packagePreparationStage: progress?.preparationProgress?.stage.name,
            packageProcessedBytes:
                progress?.preparationProgress?.processedBytes,
            packageProcessingTotalBytes:
                progress?.preparationProgress?.totalBytes,
            packageProcessedFiles:
                progress?.preparationProgress?.processedFiles,
            packageProcessingTotalFiles:
                progress?.preparationProgress?.totalFiles,
          ),
        );
      }
      if (!session.remotePackagePreparationInProgress) {
        return const SizedBox.expand();
      }
      return PocketStartupIndicator(
        stage: session.stage,
        preparationProgress: progress?.preparationProgress,
        downloadedBytes: progress?.downloadedBytes,
        totalBytes: progress?.totalBytes,
        foregroundColor: background == null
            ? null
            : background.computeLuminance() > 0.179
            ? Colors.black
            : Colors.white,
      );
    }
    return PocketView(
      key: ValueKey<String>('${identityHashCode(session)}-$epoch'),
      controller: session.controller,
      recordingFactory: config.recordingFactory,
      memoryLimits: session.memoryLimits,
      guestSecurity: config.guestSecurity,
      active: session.foreground,
      inputEnabled: widget.inputEnabled,
      enableSceneCapture: widget.enableSceneCapture,
      keyboardInputEnabled: config.keyboardInputEnabled,
      keyboardAutofocus: config.keyboardAutofocus,
      rawTextInputEnabled: config.rawTextInputEnabled,
      textLayoutCacheCapacity: config.textLayoutCacheCapacity,
      keyboardButtonMap: config.keyboardButtonMap,
      backgroundColor: widget.backgroundColor,
      viewport: widget.simulatedDisplayListenable?.value?.viewport ?? widget.viewport,
      viewportReferenceWidth: widget.viewportReferenceWidth,
      viewportScale:
          (widget.simulatedDisplayListenable?.value?.viewport ?? widget.viewport) != null
              ? null
              : widget.viewportScale,
      simulatedSafeArea:
          widget.simulatedDisplayListenable?.value?.safeArea ?? widget.simulatedSafeArea,
      simulatedReservedRegions:
          widget.simulatedDisplayListenable?.value?.reservedRegions ??
          widget.simulatedReservedRegions,
      geometryRevision: widget.geometryRevision,
      compositorBounds: widget.compositorBounds,
      compositorViewport: widget.compositorViewport,
      preserveCompositorDisplayGeometry:
          widget.preserveCompositorDisplayGeometry,
      hostSurfaceBuilder: widget.hostSurfaceBuilder,
      hostSurfaceResidents: widget.hostSurfaceResidents,
      loadingBuilder: widget.loadingBuilder,
      compositorSurfaces: config.compositorSurfaces,
      workerProgram: session.workerProgram,
      offloadProviderFactory: config.offloadProviderFactory,
      tickHz: session.tickHz,
      fontFamilyFallback: config.fontFamilyFallback,
      bytecodeAsset: config.bytecodeAsset,
      bytecodeMetadataAsset: config.metadataAsset,
      pakAsset: config.pakAsset,
      showDebugFps: config.showFps,
      packageSource: session.active?.source,
      runtimeDepResolver: config.runtimeDepResolver,
      hostBaseline: config.hostBaseline,
      runtimeDepVersionOverrides: config.runtimeDepVersionOverrides,
      forceBaselineRuntimeDepsOnly: config.forceBaselineRuntimeDepsOnly,
      initialEvents: session.initialEvents,
      onPerformanceSample: (sample) {
        if (epoch == session.generation) session.onPerformanceSample(sample);
      },
      onReady: (controller) {
        if (epoch == session.generation && session.failure == null) {
          session.onReady(controller);
          if (_firstFrameGeneration != epoch && mounted) {
            setState(() => _firstFrameGeneration = epoch);
          } else {
            _firstFrameGeneration = epoch;
          }
          widget.onFirstFrame?.call();
        }
      },
      onEvent: (event) {
        if (epoch == session.generation) session.onEvent(event);
      },
      onError: (error) {
        if (epoch == session.generation) unawaited(session.onError(error));
      },
    );
  }
}
