import '../direct_transport.dart';

/// Web/non-FFI stub returning `null` so `PocketNativeTransportMode.auto`
/// seamlessly selects `MethodChannel` transport.
PocketNativeDirectBindings? tryCreatePlatformDirectBindings() => null;

/// Whether the current IO runtime is HarmonyOS (`ohos`).
bool get isOhosOperatingSystem => false;
