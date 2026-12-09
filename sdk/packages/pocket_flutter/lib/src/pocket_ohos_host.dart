import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// Canonical `Platform.operatingSystem` value reported on HarmonyOS NEXT /
/// OpenHarmony runtimes.
const String kPocketOhosOperatingSystem = 'ohos';

/// Packaged shared library filename bundled under
/// `pocket_ohos/ohos/libs/arm64-v8a/`.
const String kPocketOhosSharedLibrary = 'libpocket_flutter.so';

/// Test-only override for [currentPocketOperatingSystem] so non-OHOS CI hosts
/// can verify HarmonyOS FFI library selection and font fallback behavior.
@visibleForTesting
String? debugPocketOperatingSystemOverride;

/// Returns the active host operating system identifier using standard
/// `Platform.operatingSystem` string detection.
String currentPocketOperatingSystem() =>
    debugPocketOperatingSystemOverride ?? Platform.operatingSystem;

/// Returns whether [operatingSystem] (or [currentPocketOperatingSystem] when
/// omitted) represents HarmonyOS / OpenHarmony (`'ohos'`).
bool isPocketOhosHost([String? operatingSystem]) =>
    (operatingSystem ?? currentPocketOperatingSystem()) ==
    kPocketOhosOperatingSystem;

/// Maps an [operatingSystem] identifier to its shared library filename, or
/// returns `null` when symbols are linked into the current process (`ios`, `macos`).
@visibleForTesting
String? pocketDynamicLibraryNameForOperatingSystem(String operatingSystem) {
  switch (operatingSystem) {
    case 'android':
    case 'linux':
    case kPocketOhosOperatingSystem:
      return kPocketOhosSharedLibrary;
    case 'windows':
      return 'pocket_flutter.dll';
    case 'ios':
    case 'macos':
      return null;
    default:
      throw UnsupportedError(
        'Pocket Flutter host supports Windows, macOS, Linux, iOS, Android, '
        'and HarmonyOS (ohos); got "$operatingSystem".',
      );
  }
}
