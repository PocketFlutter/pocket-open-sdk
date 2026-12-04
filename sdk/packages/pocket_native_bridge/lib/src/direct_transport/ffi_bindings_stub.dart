import '../direct_transport.dart';

/// Non-FFI stub returning `null` so web or restricted environments fall back
/// to `MethodChannel` / simulation cleanly.
PocketNativeDirectBindings? tryCreatePlatformDirectBindings() => null;
