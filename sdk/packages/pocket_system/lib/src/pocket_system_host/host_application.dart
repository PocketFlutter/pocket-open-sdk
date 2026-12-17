part of '../pocket_system_host.dart';

final class PocketSystemHostApplication extends StatefulWidget {
  const PocketSystemHostApplication({
    super.key,
    required this.loadBundledApplications,
    required this.buildSystemUI,
    required this.buildApplications,
    this.loadHostConfig,
    this.hostConfigUrl,
    this.initialHostConfig,
    this.initialHostConfigError,
    this.initialBundledApplications,
    this.initialCatalogError,
    this.controller,
    this.recordings,
    this.diagnostics,
    this.openPlatform,
    this.platformTrust,
    this.platformCatalogStore,
    this.platformCatalogBaseUrlAllowHttp = false,
    this.platformEnv = 'prod',
    this.platformChannel = 'stable',
    this.approveSystemUI,
    this.approveApplication,
    this.appBuilder,
    this.onStartupError,
    this.onExit,
    this.onCloseWithResult,
    this.initialLaunch,
    this.active = true,
    this.showPerformanceOverlay = false,
    this.backgroundColor = const Color(0xFF000000),
    this.viewportReferenceWidth,
    this.nativeEdgeExitEnabled = true,
    this.enableDefaultAudio = true,
  }) : _bundledCatalogAssetSource = null;

  /// Builds the standard shell configuration from one embedded app catalog.
  /// Native grants and host-selected input namespaces remain caller-owned.
  factory PocketSystemHostApplication.fromBundledAssets({
    Key? key,
    required String catalogAsset,
    required String assetPrefix,
    required int firstCompositorHandle,
    required int lastCompositorHandle,
    Set<String> reservedAppIds = const <String>{},
    AssetBundle? bundle,
    required PocketAppConfig systemUI,
    Map<String, PocketAppConfig> nativePolicies =
        const <String, PocketAppConfig>{},
    Set<String> keyboardInputAppIdPrefixes = const <String>{},
    Future<PocketHostConfig?> Function()? loadHostConfig,
    Uri? hostConfigUrl,
    PocketHostConfig? initialHostConfig,
    Object? initialHostConfigError,
    PocketBundledApplicationCatalog? initialBundledApplications,
    Object? initialCatalogError,
    PocketSystemHostController? controller,
    PocketRecordingLibrary? recordings,
    PocketHostDiagnostics? diagnostics,
    PocketOpenPlatformHostConfig? openPlatform,
    PocketTrustPolicy Function()? platformTrust,
    PocketPlatformCatalogStore? platformCatalogStore,
    bool platformCatalogBaseUrlAllowHttp = false,
    String platformEnv = 'prod',
    String platformChannel = 'stable',
    PocketSystemHostSystemUIApprover? approveSystemUI,
    PocketSystemHostApplicationApprover? approveApplication,
    PocketSystemHostAppBuilder? appBuilder,
    ValueChanged<Object>? onStartupError,
    VoidCallback? onExit,
    ValueChanged<PocketSystemLaunchResult?>? onCloseWithResult,
    PocketSystemLaunchRequest? initialLaunch,
    bool active = true,
    bool showPerformanceOverlay = false,
    Color backgroundColor = const Color(0xFF000000),
    double? viewportReferenceWidth,
    bool nativeEdgeExitEnabled = true,
    bool enableDefaultAudio = true,
  }) {
    final source = _BundledCatalogAssetSource(
      catalogAsset: catalogAsset,
      assetPrefix: assetPrefix,
      firstCompositorHandle: firstCompositorHandle,
      lastCompositorHandle: lastCompositorHandle,
      bundle: bundle,
      reservedAppIds: <String>{...reservedAppIds, systemUI.appId},
    );
    final inputPrefixes = Set<String>.unmodifiable(keyboardInputAppIdPrefixes);
    final policies = Map<String, PocketAppConfig>.unmodifiable(nativePolicies);
    PocketAppConfig buildSystemUI(PocketBundledApplicationCatalog catalog) =>
        systemUI.copyWith(
          compositorSurfaces: <String, int>{
            ...systemUI.compositorSurfaces,
            ...catalog.compositorSurfaces,
          },
        );
    Map<String, PocketAppConfig> buildApplications(
      PocketBundledApplicationCatalog catalog,
    ) {
      final configured = catalog.applicationsWithNativePolicies(
        nativePolicies: policies,
      );
      if (inputPrefixes.isEmpty) return configured;
      return Map<String, PocketAppConfig>.unmodifiable({
        for (final entry in configured.entries)
          entry.key: inputPrefixes.any(entry.key.startsWith)
              ? entry.value.copyWith(keyboardInputEnabled: true)
              : entry.value,
      });
    }

    return PocketSystemHostApplication._fromBundledAssets(
      key: key,
      source: source,
      buildSystemUI: buildSystemUI,
      buildApplications: buildApplications,
      loadHostConfig: loadHostConfig,
      hostConfigUrl: hostConfigUrl,
      initialHostConfig: initialHostConfig,
      initialHostConfigError: initialHostConfigError,
      initialBundledApplications: initialBundledApplications,
      initialCatalogError: initialCatalogError,
      controller: controller,
      recordings: recordings,
      diagnostics: diagnostics,
      openPlatform: openPlatform,
      platformTrust: platformTrust,
      platformCatalogStore: platformCatalogStore,
      platformCatalogBaseUrlAllowHttp: platformCatalogBaseUrlAllowHttp,
      platformEnv: platformEnv,
      platformChannel: platformChannel,
      approveSystemUI: approveSystemUI,
      approveApplication: approveApplication,
      appBuilder: appBuilder,
      onStartupError: onStartupError,
      onExit: onExit,
      onCloseWithResult: onCloseWithResult,
      initialLaunch: initialLaunch,
      active: active,
      showPerformanceOverlay: showPerformanceOverlay,
      backgroundColor: backgroundColor,
      viewportReferenceWidth: viewportReferenceWidth,
      nativeEdgeExitEnabled: nativeEdgeExitEnabled,
      enableDefaultAudio: enableDefaultAudio,
    );
  }

  PocketSystemHostApplication._fromBundledAssets({
    Key? key,
    required _BundledCatalogAssetSource source,
    required PocketSystemHostSystemUIBuilder buildSystemUI,
    required PocketSystemHostApplicationsBuilder buildApplications,
    Future<PocketHostConfig?> Function()? loadHostConfig,
    Uri? hostConfigUrl,
    PocketHostConfig? initialHostConfig,
    Object? initialHostConfigError,
    PocketBundledApplicationCatalog? initialBundledApplications,
    Object? initialCatalogError,
    PocketSystemHostController? controller,
    PocketRecordingLibrary? recordings,
    PocketHostDiagnostics? diagnostics,
    PocketOpenPlatformHostConfig? openPlatform,
    PocketTrustPolicy Function()? platformTrust,
    PocketPlatformCatalogStore? platformCatalogStore,
    bool platformCatalogBaseUrlAllowHttp = false,
    String platformEnv = 'prod',
    String platformChannel = 'stable',
    PocketSystemHostSystemUIApprover? approveSystemUI,
    PocketSystemHostApplicationApprover? approveApplication,
    PocketSystemHostAppBuilder? appBuilder,
    ValueChanged<Object>? onStartupError,
    VoidCallback? onExit,
    ValueChanged<PocketSystemLaunchResult?>? onCloseWithResult,
    PocketSystemLaunchRequest? initialLaunch,
    bool active = true,
    bool showPerformanceOverlay = false,
    Color backgroundColor = const Color(0xFF000000),
    double? viewportReferenceWidth,
    bool nativeEdgeExitEnabled = true,
    bool enableDefaultAudio = true,
  }) : loadHostConfig = loadHostConfig,
       hostConfigUrl = hostConfigUrl,
       loadBundledApplications = source.load,
       buildSystemUI = buildSystemUI,
       buildApplications = buildApplications,
       initialHostConfig = initialHostConfig,
       initialHostConfigError = initialHostConfigError,
       initialBundledApplications = initialBundledApplications,
       initialCatalogError = initialCatalogError,
       controller = controller,
       recordings = recordings,
       diagnostics = diagnostics,
       openPlatform = openPlatform,
       platformTrust = platformTrust,
       platformCatalogStore = platformCatalogStore,
       platformCatalogBaseUrlAllowHttp = platformCatalogBaseUrlAllowHttp,
       platformEnv = platformEnv,
       platformChannel = platformChannel,
       approveSystemUI = approveSystemUI,
       approveApplication = approveApplication,
       appBuilder = appBuilder,
       onStartupError = onStartupError,
       onExit = onExit,
       onCloseWithResult = onCloseWithResult,
       initialLaunch = initialLaunch,
       active = active,
       showPerformanceOverlay = showPerformanceOverlay,
       backgroundColor = backgroundColor,
       viewportReferenceWidth = viewportReferenceWidth,
       nativeEdgeExitEnabled = nativeEdgeExitEnabled,
       enableDefaultAudio = enableDefaultAudio,
       _bundledCatalogAssetSource = source,
       super(key: key);

  final Future<PocketHostConfig?> Function()? loadHostConfig;

  /// Runtime URL for a Debug/container route. The SDK owns this request and
  /// cancels it on exit. A custom [loadHostConfig] takes precedence and owns
  /// its own IO cancellation.
  final Uri? hostConfigUrl;
  final PocketSystemHostApplicationCatalogLoader loadBundledApplications;
  final PocketAppConfig Function(PocketBundledApplicationCatalog catalog)
  buildSystemUI;
  final PocketSystemHostApplicationsBuilder buildApplications;
  final PocketHostConfig? initialHostConfig;
  final Object? initialHostConfigError;
  final PocketBundledApplicationCatalog? initialBundledApplications;
  final Object? initialCatalogError;
  final PocketSystemHostController? controller;
  final PocketRecordingLibrary? recordings;
  final PocketHostDiagnostics? diagnostics;
  final PocketOpenPlatformHostConfig? openPlatform;
  final PocketTrustPolicy Function()? platformTrust;
  final PocketPlatformCatalogStore? platformCatalogStore;
  final bool platformCatalogBaseUrlAllowHttp;
  final String platformEnv;
  final String platformChannel;
  final PocketSystemHostSystemUIApprover? approveSystemUI;
  final PocketSystemHostApplicationApprover? approveApplication;
  final PocketSystemHostAppBuilder? appBuilder;

  /// Reports a bootstrap failure after the frame that builds the error UI.
  /// Use the host controller's session snapshot for guest runtime failures.
  final ValueChanged<Object>? onStartupError;

  /// Leaves the remote container immediately. Cleanup continues in the
  /// background. Without a callback, an enclosing route is popped, or the
  /// bundled host is restored when this application is the root route.
  final VoidCallback? onExit;
  final ValueChanged<PocketSystemLaunchResult?>? onCloseWithResult;
  final PocketSystemLaunchRequest? initialLaunch;
  final bool active;
  final bool showPerformanceOverlay;
  final Color backgroundColor;

  /// Optional logical width shared by SystemUI and its child surfaces.
  /// See [PocketSystemHost.viewportReferenceWidth].
  final double? viewportReferenceWidth;

  /// Whether an unhandled native edge swipe may leave the Pocket container.
  /// Guest-managed page gestures remain enabled when this is false.
  final bool nativeEdgeExitEnabled;

  /// Whether to attach [PocketAudioPlugin.forPocketViewController] as a
  /// fallback audio provider when neither caller policies nor
  /// `capabilityCeiling` overrides or excludes audio.
  final bool enableDefaultAudio;

  final _BundledCatalogAssetSource? _bundledCatalogAssetSource;

  @override
  State<PocketSystemHostApplication> createState() =>
      _PocketSystemHostApplicationState();
}

final class _PocketSystemHostApplicationState
    extends State<PocketSystemHostApplication> {
  final PocketSystemHostController _backController =
      PocketSystemHostController();

  Future<void> _handleBack() async {
    final handled = await (widget.controller ?? _backController).requestBack();
    if (mounted && !handled) _exitRemote();
  }

  late Future<_SystemHostBootstrap> _bootstrap;
  Future<_SystemHostBootstrap>? _reportedStartupError;
  PocketHostLoadProgress? _hostConfigProgress;
  PocketCancellationToken _hostConfigProgressOwner = PocketCancellationToken();
  bool _remoteDismissed = false;
  bool _remoteHostConfigLoading = false;

  bool get _hasRemoteHostConfigEntry =>
      widget.loadHostConfig != null ||
      widget.hostConfigUrl != null ||
      const String.fromEnvironment('POCKET_HOST_CONFIG_URL').isNotEmpty;

  bool get _hasSdkRemoteHostConfigEntry =>
      widget.loadHostConfig == null &&
      (widget.hostConfigUrl != null ||
          const String.fromEnvironment('POCKET_HOST_CONFIG_URL').isNotEmpty);

  @override
  void initState() {
    super.initState();
    _bootstrap = _loadBootstrap();
  }

  @override
  void didUpdateWidget(covariant PocketSystemHostApplication oldWidget) {
    super.didUpdateWidget(oldWidget);
    final catalogSourceChanged =
        oldWidget._bundledCatalogAssetSource != null ||
            widget._bundledCatalogAssetSource != null
        ? oldWidget._bundledCatalogAssetSource !=
              widget._bundledCatalogAssetSource
        : oldWidget.loadBundledApplications != widget.loadBundledApplications;
    if (oldWidget.loadHostConfig != widget.loadHostConfig ||
        oldWidget.hostConfigUrl != widget.hostConfigUrl ||
        catalogSourceChanged ||
        oldWidget.initialHostConfig != widget.initialHostConfig ||
        oldWidget.initialHostConfigError != widget.initialHostConfigError ||
        oldWidget.initialBundledApplications !=
            widget.initialBundledApplications ||
        oldWidget.initialCatalogError != widget.initialCatalogError) {
      _hostConfigProgress = null;
      _remoteDismissed = false;
      _bootstrap = _loadBootstrap();
    }
  }

  Future<_SystemHostBootstrap> _loadBootstrap({bool localOnly = false}) async {
    _hostConfigProgressOwner.cancel();
    final progressOwner = PocketCancellationToken();
    _hostConfigProgressOwner = progressOwner;
    _remoteHostConfigLoading =
        !localOnly &&
        widget.initialHostConfig == null &&
        widget.initialHostConfigError == null &&
        _hasSdkRemoteHostConfigEntry;
    final hostFuture = localOnly
        ? Future.value(
            const _SystemHostLoadResult<PocketHostConfig?>(null, null),
          )
        : _loadHostConfig(progressOwner);
    final catalogFuture = _loadCatalog();
    final host = await hostFuture;
    if (mounted &&
        identical(_hostConfigProgressOwner, progressOwner) &&
        (_remoteHostConfigLoading || _hostConfigProgress != null)) {
      setState(() {
        _remoteHostConfigLoading = false;
        _hostConfigProgress = null;
      });
    }
    final catalog = await catalogFuture;
    return _SystemHostBootstrap(host: host, catalog: catalog);
  }

  void _onHostConfigProgress(
    PocketCancellationToken progressOwner,
    PocketHostLoadProgress progress,
  ) {
    if (!mounted ||
        progressOwner.isCancelled ||
        !identical(_hostConfigProgressOwner, progressOwner)) {
      return;
    }
    setState(() => _hostConfigProgress = progress);
  }

  Future<_SystemHostLoadResult<PocketHostConfig?>> _loadHostConfig(
    PocketCancellationToken progressOwner,
  ) async {
    if (widget.initialHostConfigError != null) {
      return _SystemHostLoadResult<PocketHostConfig?>(
        null,
        widget.initialHostConfigError,
      );
    }
    if (widget.initialHostConfig != null) {
      return _SystemHostLoadResult<PocketHostConfig?>(
        widget.initialHostConfig,
        null,
      );
    }
    try {
      final url = widget.hostConfigUrl;
      final config = widget.loadHostConfig != null
          ? await widget.loadHostConfig!()
          : url != null
          ? await PocketHostConfig.load(
              url,
              cancellation: progressOwner,
              onProgress: (progress) =>
                  _onHostConfigProgress(progressOwner, progress),
            )
          : await PocketHostConfig.loadFromEnvironment(
              cancellation: progressOwner,
              onProgress: (progress) =>
                  _onHostConfigProgress(progressOwner, progress),
            );
      progressOwner.throwIfCancelled();
      return _SystemHostLoadResult<PocketHostConfig?>(config, null);
    } catch (error) {
      return _SystemHostLoadResult<PocketHostConfig?>(null, error);
    }
  }

  void _exitRemote() {
    if (_remoteDismissed) return;
    _remoteDismissed = true;
    _hostConfigProgressOwner.cancel();
    final navigator = Navigator.maybeOf(context);
    final hasOuterExit =
        widget.onExit != null || (navigator?.canPop() ?? false);
    setState(() {
      _hostConfigProgress = null;
      if (!hasOuterExit) _bootstrap = _loadBootstrap(localOnly: true);
    });
    // Navigation must never await network cancellation, verification or
    // native plugin teardown. Removing the remote host disposes its session.
    if (widget.onExit case final exit?) {
      exit();
    } else if (navigator?.canPop() ?? false) {
      navigator!.pop();
    }
  }

  @override
  void dispose() {
    _hostConfigProgressOwner.cancel();
    _backController.dispose();
    super.dispose();
  }

  Future<_SystemHostLoadResult<PocketBundledApplicationCatalog>>
  _loadCatalog() async {
    if (widget.initialCatalogError != null) {
      return _SystemHostLoadResult<PocketBundledApplicationCatalog>(
        null,
        widget.initialCatalogError,
      );
    }
    if (widget.initialBundledApplications != null) {
      return _SystemHostLoadResult<PocketBundledApplicationCatalog>(
        widget.initialBundledApplications,
        null,
      );
    }
    try {
      return _SystemHostLoadResult<PocketBundledApplicationCatalog>(
        await widget.loadBundledApplications(),
        null,
      );
    } catch (error) {
      return _SystemHostLoadResult<PocketBundledApplicationCatalog>(
        null,
        error,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveActive = widget.active && TickerMode.of(context);
    // PocketSystemHostApplication creates an inner MaterialApp. Capture the
    // enclosing route before building that nested Navigator so edge preview
    // animates the route that actually owns the container.
    final nativeExitRoute = ModalRoute.of(context);
    // A popped route can remain mounted during its exit animation. Drop the
    // remote surface now, rather than waiting for that animation to dispose it.
    if (_remoteDismissed && _hostConfigProgressOwner.isCancelled) {
      return const SizedBox.shrink();
    }
    return FutureBuilder<_SystemHostBootstrap>(
      future: _bootstrap,
      builder: (context, snapshot) {
        final bootstrap = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        final catalog =
            bootstrap?.catalog.value ?? PocketBundledApplicationCatalog.empty;
        final error = bootstrap?.host.error ?? bootstrap?.catalog.error;
        final remoteEntry =
            _hasRemoteHostConfigEntry ||
            widget.initialHostConfig != null ||
            widget.initialHostConfigError != null;
        final canExit =
            !_remoteDismissed &&
            (bootstrap?.host.value != null ||
                (bootstrap == null && remoteEntry) ||
                (error != null && remoteEntry));
        var systemHostMounted = false;
        Widget loadingError(Object cause) {
          final bootstrap = _bootstrap;
          if (widget.onStartupError != null &&
              _reportedStartupError != bootstrap) {
            _reportedStartupError = bootstrap;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _bootstrap == bootstrap) {
                widget.onStartupError?.call(cause);
              }
            });
          }
          return Center(
            child: SelectableText(
              'Pocket 宿主配置加载失败：$cause',
              style: TextStyle(
                color: widget.backgroundColor.computeLuminance() > 0.179
                    ? Colors.black
                    : Colors.white,
              ),
            ),
          );
        }

        Widget body;
        if (bootstrap == null) {
          if (_remoteHostConfigLoading) {
            final background = widget.backgroundColor;
            body = PocketStartupIndicator(
              stage: _hostConfigProgress?.stage ?? 'initializing',
              downloadedBytes: _hostConfigProgress?.downloadedBytes,
              totalBytes: _hostConfigProgress?.totalBytes,
              foregroundColor: background.computeLuminance() > 0.179
                  ? Colors.black
                  : Colors.white,
            );
          } else {
            body = const SizedBox.expand();
          }
        } else if (error != null) {
          body = loadingError(error);
        } else {
          try {
            final systemUI = widget.buildSystemUI(catalog);
            final applications = widget.buildApplications(catalog);
            final remote = bootstrap.host.value;
            body = remote == null
                ? PocketSystemHost(
                    key: ObjectKey(_hostConfigProgressOwner),
                    systemUI: systemUI,
                    applications: applications,
                    controller: widget.controller ?? _backController,
                    recordings: widget.recordings,
                    diagnostics: widget.diagnostics,
                    openPlatform: widget.openPlatform,
                    platformTrust: widget.platformTrust,
                    platformCatalogStore: widget.platformCatalogStore,
                    platformCatalogBaseUrlAllowHttp:
                        widget.platformCatalogBaseUrlAllowHttp,
                    platformEnv: widget.platformEnv,
                    platformChannel: widget.platformChannel,
                    onClose: widget.onExit,
                    onCloseWithResult: widget.onCloseWithResult,
                    initialLaunch: widget.initialLaunch,
                    active: widget.active,
                    backgroundColor: widget.backgroundColor,
                    viewportReferenceWidth: widget.viewportReferenceWidth,
                    nativeEdgeExitEnabled: widget.nativeEdgeExitEnabled,
                    enableDefaultAudio: widget.enableDefaultAudio,
                    nativeExitRoute: nativeExitRoute,
                  )
                : PocketSystemHost.fromHostConfig(
                    key: ObjectKey(_hostConfigProgressOwner),
                    config: remote,
                    controller: widget.controller ?? _backController,
                    recordings: widget.recordings,
                    diagnostics: widget.diagnostics,
                    openPlatform: widget.openPlatform,
                    platformTrust: widget.platformTrust,
                    platformCatalogStore: widget.platformCatalogStore,
                    platformCatalogBaseUrlAllowHttp:
                        widget.platformCatalogBaseUrlAllowHttp,
                    platformEnv: widget.platformEnv,
                    platformChannel: widget.platformChannel,
                    onClose: _exitRemote,
                    onCloseWithResult: widget.onCloseWithResult,
                    initialLaunch: widget.initialLaunch,
                    active: widget.active,
                    backgroundColor: widget.backgroundColor,
                    viewportReferenceWidth: widget.viewportReferenceWidth,
                    nativeEdgeExitEnabled: widget.nativeEdgeExitEnabled,
                    enableDefaultAudio: widget.enableDefaultAudio,
                    nativeExitRoute: nativeExitRoute,
                    approveSystemUI:
                        widget.approveSystemUI ??
                        ((app) => app.withNativePolicy(
                          applications[app.appId] ?? systemUI,
                        )),
                    approveApplication:
                        widget.approveApplication ??
                        ((id, app) => app.withNativePolicy(
                          applications[id] ?? PocketAppConfig(appId: id),
                        )),
                  );
            systemHostMounted = true;
          } catch (cause) {
            body = loadingError(cause);
          }
        }
        final scaffold = Scaffold(
          appBar: canExit
              ? AppBar(
                  backgroundColor: widget.backgroundColor,
                  foregroundColor:
                      widget.backgroundColor.computeLuminance() > 0.179
                      ? Colors.black
                      : Colors.white,
                  leading: IconButton(
                    key: const ValueKey('pocket-container-exit'),
                    tooltip: '返回退出',
                    icon: const Icon(Icons.arrow_back),
                    onPressed: _exitRemote,
                  ),
                  title: const Text('远程容器'),
                )
              : null,
          backgroundColor: bootstrap == null || error != null
              ? widget.backgroundColor
              : null,
          body: body,
        );
        final homeContent = !systemHostMounted && canExit
            ? _PocketBackInputBoundary(
                controller: widget.controller ?? _backController,
                enabled: effectiveActive,
                nativeEdgeExitEnabled: widget.nativeEdgeExitEnabled,
                nativeExitRoute: nativeExitRoute,
                onUnhandled: _exitRemote,
                child: scaffold,
              )
            : scaffold;
        // This application owns a nested Navigator. Guard its enclosing route
        // too, so Cupertino's outer edge recognizer cannot remove the entire
        // container before the guest's back-input listener receives the drag.
        return PopScope(
          canPop: !effectiveActive || !canExit,
          onPopInvokedWithResult: (didPop, _) {
            if (effectiveActive && !didPop && canExit) {
              if (systemHostMounted) {
                unawaited(_handleBack());
              } else {
                _exitRemote();
              }
            }
          },
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            showPerformanceOverlay: widget.showPerformanceOverlay,
            builder: (context, child) =>
                widget.appBuilder?.call(
                  context,
                  child ?? const SizedBox.shrink(),
                ) ??
                child ??
                const SizedBox.shrink(),
            home: CallbackShortcuts(
              bindings: {
                if (effectiveActive && canExit)
                  const SingleActivator(LogicalKeyboardKey.escape): _exitRemote,
              },
              child: Focus(
                autofocus: true,
                child: PopScope(
                  canPop: !effectiveActive || systemHostMounted || !canExit,
                  onPopInvokedWithResult: (didPop, _) {
                    // The mounted PocketSystemHost boundary owns guest Back.
                    if (effectiveActive &&
                        !didPop &&
                        canExit &&
                        !systemHostMounted) {
                      _exitRemote();
                    }
                  },
                  child: homeContent,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

