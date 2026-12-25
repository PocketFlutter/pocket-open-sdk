import 'ohos_runtime_stub.dart' if (dart.library.io) 'ohos_runtime_io.dart';

/// Current operating system name using standard `Platform.operatingSystem`
/// detection (web returns `'web'`).
String currentPocketOhosOperatingSystem() => currentOhosOperatingSystem();
