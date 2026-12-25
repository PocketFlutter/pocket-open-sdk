/// Minimal official L0 PocketJS Flutter SDK core.
///
/// Optional multi-app container (`package:pocket_system`), signed OTA hot updates
/// (`package:pocket_updates` + `package:pocket_archive`), crash diagnostics
/// (`package:pocket_diagnostics`), and native capability plugins are opt-in.
library;

export 'package:pocket_flutter/pocket_flutter.dart'
    show
        PocketViewController,
        PocketLoadingBuilder,
        PocketStartupProgress,
        PocketStartupStage,
        PocketCompositorSlot,
        PocketHostSurfaceBuilder,
        PocketNativeViewSlot,
        PocketNativeViewBuilder,
        PocketNativeViewEventCallback,
        PocketExternalTextureBackend,
        PocketExternalTextureDescriptor,
        PocketExternalTextureHandle,
        PocketExternalTextureFrameResult,
        PocketExternalTextureHost,
        UnsupportedPocketExternalTextureHost,
        PocketMethodChannelExternalTextureHost,
        PocketExternalTextureController,
        PocketRenderQualityTier,
        PocketRenderQualityProfile,
        PocketAdaptiveQualityController,
        listPocketRenderQualityPresets,
        PocketWorkerProgram,
        PocketWorkerLimits,
        PocketMemoryLimits,
        PocketOffloadProvider,
        PocketBoundedOffloadProvider,
        PocketOffloadKey,
        PocketOffloadRequest,
        PocketOffloadCompletion,
        PocketOffloadCancellationToken,
        PocketEvent,
        PocketLongFrameEvent,
        PocketPerformanceSample,
        PocketDuplexMessage,
        PocketDuplexEvent,
        PocketDuplexChannel,
        PocketDuplexEventCallback,
        PocketDuplexEndpoint,
        PocketRecordingController,
        PocketRecording,
        PocketRecordingEntry,
        PocketRecordingMetadata,
        PocketReplayAssets,
        PocketReplayResult,
        PocketReplayMismatch,
        PocketReplayRunner,
        PocketRecordingReplay,
        PocketRecordingFormatException,
        replayPocketRecording,
        PocketHostBaselineIdentity,
        PocketResolvedRuntimeDep,
        PocketResolvedRuntimeDeps,
        PocketRuntimeDepResolver;
export 'package:pocket_bridge/pocket_bridge.dart'
    show
        PocketOpenPlatformHostConfig,
        PocketOpenPlatformSessionStore,
        PocketOpenPlatformTransportPlugin,
        PocketPlugin,
        PocketLazyPlugin,
        PocketPluginContext,
        PocketPluginDescriptor,
        PocketPluginCapability,
        PocketPluginMethod,
        PocketPluginLimits,
        PocketPermissionRequest,
        PocketPermissionRequestHandler,
        PocketUpdateProgress,
        PocketUpdateStage,
        PocketPackagePreparationStage,
        PocketPackagePreparationProgress,
        PocketAssetGroupAvailability,
        PocketAssetGroupPriority,
        PocketAssetGroupFetchCode,
        PocketAssetGroupDetail,
        PocketAssetGroupStatus,
        PocketAssetGroupsProgress,
        PocketAssetGroupsProgressCallback,
        PocketAssetGroupsFetchResult,
        PocketCancellationToken,
        PocketUpdateCancellation,
        PocketCapabilityKind,
        PocketCapabilityException,
        PocketHostStreamContext,
        PocketDiagnosticsSink,
        PocketUpdateSpec;
export 'src/performance_history.dart' show PerformanceHistory;
export 'src/pocket_app.dart' show PocketApp, PocketErrorBuilder, PocketGuest;
export 'src/pocket_config.dart';
export 'src/pocket_distribution.dart'
    show
        pocketAppStoreDistribution,
        pocketRemoteCodeEnabled,
        pocketSessionRecordingEnabled;
export 'src/pocket_open_trace.dart';
export 'src/pocket_session.dart'
    show PocketSession, PocketSessionGenerationMountHook;
export 'src/pocket_session_pool.dart';
export 'src/pocket_worker.dart';
