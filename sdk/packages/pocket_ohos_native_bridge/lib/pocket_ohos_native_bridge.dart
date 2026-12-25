/// Optional HarmonyOS NEXT adapter for `pocket_native_bridge`, registering
/// `OhosView` PlatformView slots and direct C/N-API transport on `ohos`.
library;

export 'package:pocket_native_bridge/pocket_native_bridge.dart'
    show
        PocketOhosViewModule,
        PocketOhosViewSlot,
        pocketOhosDefaultNativeViewType,
        pocketOhosViewsChannelName;

/// Canonical Dart package name for the HarmonyOS native bridge plugin.
const String kPocketOhosNativeBridgePackageName = 'pocket_ohos_native_bridge';

/// ArkTS `FlutterPlugin` entry class registered for HarmonyOS native bridge.
const String kPocketOhosNativeBridgePluginClass = 'PocketNativeBridgePlugin';

/// Shared C/N-API direct transport library loaded by `pocket_native_bridge`.
const String kPocketOhosNativeBridgeDirectLibrary =
    'libpocket_native_bridge_direct.so';
