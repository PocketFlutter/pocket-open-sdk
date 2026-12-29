/// Optional Ed25519 signed OTA package store, Dio transport, and 7z coordinator.
library;

export 'package:pocket_bridge/pocket_bridge.dart'
    show
        PocketAdmittedPackage,
        PocketAdmittedVersion,
        PocketArchiveExtractor,
        PocketAssetGroupAvailability,
        PocketAssetGroupDetail,
        PocketAssetGroupFetchCode,
        PocketAssetGroupPriority,
        PocketAssetGroupStatus,
        PocketAssetGroupsFetchResult,
        PocketAssetGroupsProgress,
        PocketAssetGroupsProgressCallback,
        PocketAssetMaterializedCallback,
        PocketCancellationToken,
        PocketPackageErrorStage,
        PocketPackageException,
        PocketPackageFormatException,
        PocketPackagePreparationProgress,
        PocketPackagePreparationStage,
        PocketUpdateCancellation,
        PocketUpdateDriver,
        PocketUpdateInspectionView,
        PocketUpdateProgress,
        PocketUpdateProgressCallback,
        PocketUpdateSpec,
        PocketUpdateStage,
        extractPocketNativeArchive,
        resolvePocketEmbeddedBuild;
export 'src/pocket_launch_permit.dart';
export 'src/pocket_package.dart' hide PocketPackageStoreStagedSelection;
export 'src/pocket_platform_catalog.dart';
export 'src/pocket_runtime_deps.dart';
export 'src/pocket_trust.dart';
export 'src/pocket_update.dart';
export 'src/pocket_update_config.dart';
