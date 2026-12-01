/// Optional multi-app Pocket System host, remote bootstrap, catalog, and recording library.
library;

export 'src/pocket_bundled_application_catalog.dart';
export 'src/pocket_host_config.dart';
export 'src/pocket_image_store.dart';
export 'src/pocket_platform_data.dart';
export 'src/pocket_platform_endpoints.dart'
    show PocketEndpointRoute, PocketPlatformEndpoints;
export 'src/pocket_recordings.dart';
export 'src/pocket_system_host.dart'
    show
        PocketSystemHost,
        PocketSystemHostAppBuilder,
        PocketSystemHostApplication,
        PocketSystemHostApplicationApprover,
        PocketSystemHostApplicationCatalogLoader,
        PocketSystemHostApplicationsBuilder,
        PocketSystemHostCatalog,
        PocketSystemHostCatalogLoader,
        PocketSystemHostController,
        PocketSystemHostSystemUIApprover,
        PocketSystemHostSystemUIBuilder,
        PocketSystemInstanceSnapshot,
        PocketSystemLaunchRequest,
        PocketSystemLaunchResult;
