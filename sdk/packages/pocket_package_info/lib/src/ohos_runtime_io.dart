import 'dart:io' show Platform;

/// Detects HarmonyOS NEXT (`ohos`) via `Platform.operatingSystem`.
bool get isOhosPackageInfoHost => Platform.operatingSystem == 'ohos';
