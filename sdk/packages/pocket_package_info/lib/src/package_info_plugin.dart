import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'ohos_runtime_stub.dart'
    if (dart.library.io) 'ohos_runtime_io.dart';

const String _ohosPackageInfoChannelName = 'dev.pocketjs/pocket_package_info';

/// Adapter for a real Flutter plugin. JS only sees its declared capability.
final class PackageInfoPlugin extends PocketPlugin {
  static const MethodChannel _ohosChannel = MethodChannel(
    _ohosPackageInfoChannelName,
  );

  @override
  PocketPluginDescriptor get descriptor => const PocketPluginDescriptor(
    id: 'flutter.package_info_plus',
    version: '8.3.0',
    description: 'Native application metadata via package_info_plus',
    capabilities: {
      'plugins.packageInfo': PocketPluginCapability(
        name: 'plugins.packageInfo',
        kind: PocketCapabilityKind.request,
      ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest('plugins.packageInfo', (_) async {
      if (isOhosPackageInfoHost) {
        final ohosMetadata = await _readOhosBundleMetadata();
        if (ohosMetadata != null) {
          return <String, dynamic>{
            'provider': descriptor.id,
            ...ohosMetadata,
          };
        }
      }
      try {
        final info = await PackageInfo.fromPlatform();
        return <String, dynamic>{
          'provider': descriptor.id,
          'appName': info.appName,
          'packageName': info.packageName,
          'version': info.version,
          'buildNumber': info.buildNumber,
        };
      } on MissingPluginException {
        throw const PocketCapabilityException(
          'capability_unavailable',
          'Package metadata provider is unavailable on this host',
        );
      }
    });
  }

  static Future<Map<String, String>?> _readOhosBundleMetadata() async {
    try {
      final raw = await _ohosChannel.invokeMethod<Object?>('getAll');
      if (raw is! Map) return null;
      final packageName = '${raw['packageName'] ?? ''}'.trim();
      final version = '${raw['version'] ?? ''}'.trim();
      if (packageName.isEmpty && version.isEmpty) return null;
      return <String, String>{
        'appName': '${raw['appName'] ?? packageName}',
        'packageName': packageName,
        'version': version,
        'buildNumber': '${raw['buildNumber'] ?? ''}',
      };
    } on MissingPluginException {
      // Allow fallback to PackageInfo.fromPlatform() when package_info_plus_ohos
      // or PackageInfo.setMockInitialValues is registered by the host/test.
      return null;
    } on PlatformException catch (error) {
      throw PocketCapabilityException(
        error.code.isEmpty ? 'capability_unavailable' : error.code,
        error.message ?? 'Failed to read HarmonyOS bundle metadata',
      );
    }
  }
}
