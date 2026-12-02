/// Minimal PocketJS host capability, plugin, and stream bridge for Flutter.
library;

export 'src/pocket_guest_manifest.dart';
export 'src/pocket_host.dart';
export 'src/pocket_open_platform_host.dart';
export 'src/pocket_open_platform_plugin.dart';
export 'src/pocket_plugin.dart';
export 'src/pocket_runtime_contracts.dart';
export 'src/pocket_stream.dart';
export 'package:pocket_flutter/pocket_flutter.dart'
    show
        PocketHostBaselineIdentity,
        PocketResolvedRuntimeDep,
        PocketResolvedRuntimeDeps,
        PocketRuntimeDepResolver;
