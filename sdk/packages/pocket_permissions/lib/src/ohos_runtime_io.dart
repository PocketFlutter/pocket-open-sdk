import 'dart:io' show Platform;

/// Detects HarmonyOS NEXT (`ohos`) via `Platform.operatingSystem`.
bool get isOhosPermissionHost => Platform.operatingSystem == 'ohos';
