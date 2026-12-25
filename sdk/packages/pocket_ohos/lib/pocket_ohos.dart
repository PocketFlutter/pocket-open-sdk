/// Optional HarmonyOS NEXT host adapter bundling `libpocket_flutter.so` and
/// P0/P1 native platform channels for PocketJS consumers targeting `ohos`.
library;

import 'src/ohos_runtime.dart';

/// Canonical Dart package name for the optional HarmonyOS host package.
const String kPocketOhosPackageName = 'pocket_ohos';

/// ArkTS `FlutterPlugin` entry class registered for HarmonyOS hosts.
const String kPocketOhosPluginClass = 'PocketOhosPlugin';

/// Canonical `Platform.operatingSystem` value reported on HarmonyOS NEXT.
const String kPocketOhosOperatingSystem = 'ohos';

/// Packaged shared library filename bundled under `ohos/libs/arm64-v8a/`.
const String kPocketOhosSharedLibrary = 'libpocket_flutter.so';

/// Platform channels registered by [kPocketOhosPluginClass] on HarmonyOS hosts.
const List<String> kPocketOhosBundledChannels = <String>[
  'dev.pocketjs/pocket_archive',
  'com.pocketnexus.host/platform',
  'com.pocketnexus.host/surfaces',
  'dev.pocketjs/pocket_permissions',
  'dev.pocketjs/pocket_package_info',
];

/// Returns whether [operatingSystem] (or the current host runtime when
/// omitted) identifies HarmonyOS NEXT / OpenHarmony (`'ohos'`).
bool isPocketOhosRuntime([String? operatingSystem]) =>
    (operatingSystem ?? currentPocketOhosOperatingSystem()) ==
    kPocketOhosOperatingSystem;
