import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'pocket_package.dart';
import 'pocket_trust.dart';
import 'pocket_update.dart';

const bool _appStoreDistribution = bool.fromEnvironment('POCKET_APP_STORE');
const bool _remoteCodeEnabled = bool.fromEnvironment(
  'POCKET_ENABLE_REMOTE_CODE',
  defaultValue: !_appStoreDistribution,
);

void _requireRemoteCode(String feature) {
  if (!_remoteCodeEnabled) {
    throw StateError(
      '$feature is disabled for bundled-code distribution. '
      'Ship QJBC/PAK in the app bundle and update through the App Store.',
    );
  }
}

/// Public-key-only signed update configuration. No signing key enters an app.
final class PocketUpdateConfig implements PocketUpdateSpec {
  const PocketUpdateConfig({
    this.url = '',
    this.indexUrl = '',
    this.baseUrl = '',
    this.hostVersion = '',
    this.packageVersion = '',
    this.keyId = '',
    this.publicKey = '',
    this.namespace = 'default',
    this.trustRootKeyId,
    this.trustRootPublicKey,
    this.trustPolicyUrl,
    List<String> fallbackUrls = const <String>[],
    List<String> debugHttpHosts = const <String>[],
  }) : _fallbackUrls = fallbackUrls,
       _debugHttpHosts = debugHttpHosts;

  const PocketUpdateConfig.fromEnvironment()
    : url = const String.fromEnvironment('POCKET_UPDATE_URL'),
      indexUrl = const String.fromEnvironment('POCKET_UPDATE_INDEX_URL'),
      baseUrl = const String.fromEnvironment('POCKET_UPDATE_BASE_URL'),
      hostVersion = const String.fromEnvironment('POCKET_HOST_VERSION'),
      packageVersion = const String.fromEnvironment('POCKET_PACKAGE_VERSION'),
      keyId = const String.fromEnvironment('POCKET_UPDATE_KEY_ID'),
      publicKey = const String.fromEnvironment('POCKET_UPDATE_PUBLIC_KEY'),
      namespace = const String.fromEnvironment(
        'POCKET_STORE_NAMESPACE',
        defaultValue: 'default',
      ),
      trustRootKeyId = const String.fromEnvironment('POCKET_TRUST_ROOT_KEY_ID'),
      trustRootPublicKey = const String.fromEnvironment(
        'POCKET_TRUST_ROOT_PUBLIC_KEY',
      ),
      trustPolicyUrl = const String.fromEnvironment('POCKET_TRUST_POLICY_URL'),
      _fallbackUrls = const <String>[
        String.fromEnvironment('POCKET_UPDATE_FALLBACK_URL'),
      ],
      _debugHttpHosts = const <String>[
        String.fromEnvironment('POCKET_UPDATE_DEBUG_HTTP_HOST'),
      ];

  @override
  final String url;
  @override
  final String indexUrl;
  @override
  final String baseUrl;
  @override
  final String hostVersion;
  @override
  final String packageVersion;
  @override
  final String keyId;
  @override
  final String publicKey;
  @override
  final String namespace;
  @override
  final String? trustRootKeyId;
  @override
  final String? trustRootPublicKey;
  @override
  final String? trustPolicyUrl;

  @override
  bool get trustPolicyConfigured =>
      _sourceConfigured &&
      trustRootKeyId?.isNotEmpty == true &&
      trustRootPublicKey?.isNotEmpty == true &&
      trustPolicyUrl?.isNotEmpty == true;

  final List<String> _fallbackUrls;
  final List<String> _debugHttpHosts;

  /// Optional mirror manifest URLs tried sequentially if the primary source is
  /// unreachable or times out. Every mirror still undergoes full Ed25519 +
  /// SHA-256 + QuickJS ABI verification.
  List<String> get fallbackUrls =>
      _fallbackUrls.length == 1 && _fallbackUrls.first.isEmpty
      ? const <String>[]
      : _fallbackUrls.where((item) => item.trim().isNotEmpty).toList(growable: false);

  @override
  List<String> get debugHttpHosts =>
      _debugHttpHosts.length == 1 && _debugHttpHosts.first.isEmpty
      ? const <String>[]
      : _debugHttpHosts;

  bool get _structuredEndpointConfigured =>
      baseUrl.isNotEmpty && hostVersion.isNotEmpty && packageVersion.isNotEmpty;
  bool get _sourceConfigured =>
      url.isNotEmpty || indexUrl.isNotEmpty || _structuredEndpointConfigured;

  @override
  bool get configured =>
      (_sourceConfigured && keyId.isNotEmpty && publicKey.isNotEmpty) ||
      trustPolicyConfigured;

  @override
  Uri manifestUri(String packageId) {
    validate();
    if (indexUrl.isNotEmpty) return Uri.parse(indexUrl);
    if (url.isNotEmpty) return Uri.parse(url);
    final base = Uri.parse(baseUrl);
    return base.replace(
      pathSegments: <String>[
        ...base.pathSegments.where((segment) => segment.isNotEmpty),
        'pocket',
        hostVersion,
        packageId,
        'latest.json',
      ],
      query: null,
      fragment: null,
    );
  }

  List<Uri> fallbackManifestUris() {
    validate();
    return <Uri>[
      for (final raw in fallbackUrls) Uri.parse(raw.trim()),
    ];
  }

  @override
  void validate() {
    final endpointFields = <String>[baseUrl, hostVersion, packageVersion];
    final hasEndpoint = endpointFields.any((value) => value.isNotEmpty);
    if (url.isNotEmpty && (indexUrl.isNotEmpty || hasEndpoint)) {
      throw const FormatException(
        'Use either a direct update URL or a package index/structured endpoint',
      );
    }
    if (indexUrl.isNotEmpty) {
      final index = Uri.tryParse(indexUrl);
      if (index == null ||
          !index.hasScheme ||
          index.host.isEmpty ||
          (index.scheme != 'https' && index.scheme != 'http') ||
          index.userInfo.isNotEmpty ||
          index.hasQuery ||
          index.hasFragment ||
          !index.path.endsWith('/latest.json')) {
        throw const FormatException('Invalid package index URL');
      }
    }
    for (final rawFallback in fallbackUrls) {
      final parsed = Uri.tryParse(rawFallback.trim());
      if (parsed == null ||
          !parsed.hasScheme ||
          parsed.host.isEmpty ||
          (parsed.scheme != 'https' && parsed.scheme != 'http') ||
          parsed.userInfo.isNotEmpty ||
          parsed.hasFragment) {
        throw FormatException('Invalid fallback update URL: $rawFallback');
      }
    }
    if (hasEndpoint && !_structuredEndpointConfigured) {
      throw const FormatException(
        'Update base URL, host version, and package version must be configured together',
      );
    }
    if (_structuredEndpointConfigured) {
      final base = Uri.tryParse(baseUrl);
      if (base == null ||
          !base.hasScheme ||
          base.host.isEmpty ||
          (base.scheme != 'https' && base.scheme != 'http') ||
          base.userInfo.isNotEmpty ||
          base.hasQuery ||
          base.hasFragment) {
        throw const FormatException('Invalid update base URL');
      }
      final segment = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
      if (!segment.hasMatch(hostVersion) || !segment.hasMatch(packageVersion)) {
        throw const FormatException('Invalid update host/package version');
      }
    }
    final hasLegacy = keyId.isNotEmpty || publicKey.isNotEmpty;
    final hasTrust =
        trustRootKeyId?.isNotEmpty == true ||
        trustRootPublicKey?.isNotEmpty == true ||
        trustPolicyUrl?.isNotEmpty == true;
    final legacyComplete =
        _sourceConfigured && keyId.isNotEmpty && publicKey.isNotEmpty;
    if ((hasLegacy && !legacyComplete) ||
        (hasTrust && !trustPolicyConfigured) ||
        (_sourceConfigured && !legacyComplete && !trustPolicyConfigured)) {
      throw const FormatException(
        'Update URL/key ID/public key or trust root/policy must be configured together',
      );
    }
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(namespace)) {
      throw const FormatException('Invalid package store namespace');
    }
  }

  @override
  Future<PocketUpdateDriver?> createUpdateDriver({
    required String appId,
    required Map<String, dynamic> metadata,
    required Object? manifest,
  }) => createPocketUpdateCoordinatorFromSpec(
    appId: appId,
    updateConfig: this,
    metadata: metadata,
    manifest: manifest,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PocketUpdateConfig &&
          runtimeType == other.runtimeType &&
          url == other.url &&
          indexUrl == other.indexUrl &&
          baseUrl == other.baseUrl &&
          hostVersion == other.hostVersion &&
          packageVersion == other.packageVersion &&
          keyId == other.keyId &&
          publicKey == other.publicKey &&
          namespace == other.namespace &&
          trustRootKeyId == other.trustRootKeyId &&
          trustRootPublicKey == other.trustRootPublicKey &&
          trustPolicyUrl == other.trustPolicyUrl &&
          listEquals(fallbackUrls, other.fallbackUrls) &&
          listEquals(debugHttpHosts, other.debugHttpHosts);

  @override
  int get hashCode => Object.hash(
    url,
    indexUrl,
    baseUrl,
    hostVersion,
    packageVersion,
    keyId,
    publicKey,
    namespace,
    trustRootKeyId,
    trustRootPublicKey,
    trustPolicyUrl,
    Object.hashAll(fallbackUrls),
    Object.hashAll(debugHttpHosts),
  );
}

Future<PocketUpdateCoordinator?> createPocketUpdateCoordinatorFromSpec({
  required String appId,
  required PocketUpdateSpec? updateConfig,
  required Map<String, dynamic> metadata,
  required Object? manifest,
  PocketEmbeddedBaseline? embeddedBaseline,
}) async {
  if (updateConfig == null || !updateConfig.configured) return null;
  _requireRemoteCode('Signed package updates');
  final embeddedBuild = resolvePocketEmbeddedBuild(
    metadata,
    manifest,
    requireBuild: true,
  );
  final directory = await getApplicationSupportDirectory();
  final packageRoot = Directory(
    '${directory.path}/pocket-packages/$appId/${updateConfig.namespace}',
  );
  final trustStore = updateConfig.trustPolicyConfigured
      ? PocketTrustStore(
          directory: packageRoot,
          appId: appId,
          rootKeyId: updateConfig.trustRootKeyId!,
          rootPublicKey: base64Decode(updateConfig.trustRootPublicKey!),
        )
      : null;
  final fallbackUris = updateConfig is PocketUpdateConfig
      ? updateConfig.fallbackManifestUris()
      : const <Uri>[];
  final rawBytecodeBytes = metadata['bytecodeBytes'];
  final hasEmbeddedBytecode = rawBytecodeBytes is num && rawBytecodeBytes > 0;
  final resolvedEmbedded =
      embeddedBaseline ??
      (hasEmbeddedBytecode
          ? PocketEmbeddedBaseline(
              metadata: metadata,
              guestManifest: manifest,
              loadAsset: (assetKey) async {
                try {
                  final data = await rootBundle.load(assetKey);
                  return data.buffer.asUint8List(
                    data.offsetInBytes,
                    data.lengthInBytes,
                  );
                } on Object {
                  return null;
                }
              },
            )
          : null);
  return PocketUpdateCoordinator(
    manifestUri: updateConfig.manifestUri(appId),
    fallbackManifestUris: fallbackUris,
    embeddedBaseline: resolvedEmbedded,
    appId: appId,
    trustedKeys: updateConfig.trustPolicyConfigured
        ? const <String, List<int>>{}
        : <String, List<int>>{
            updateConfig.keyId: base64Decode(updateConfig.publicKey),
          },
    store: PocketPackageStore(
      packageRoot,
      archiveExtractor: extractPocketNativeArchive,
    ),
    expectedRuntimeAbi: metadata['runtimeAbi'] as String,
    requireBytecode: true,
    minimumBuild: embeddedBuild - 1,
    trustStore: trustStore,
    trustPolicyUri: updateConfig.trustPolicyConfigured
        ? Uri.parse(updateConfig.trustPolicyUrl!)
        : null,
    debugHttpHosts: <String>{
      if (kDebugMode) ...const <String>['127.0.0.1', 'localhost', '10.0.2.2'],
      ...updateConfig.debugHttpHosts,
    },
  );
}
