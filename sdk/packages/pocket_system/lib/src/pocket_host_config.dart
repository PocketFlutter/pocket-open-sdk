import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pocket_updates/pocket_updates.dart';

import 'package:pocket_sdk/pocket_sdk.dart';
import 'package:pocket_sdk/src/pocket_distribution.dart';

part 'pocket_host_config/bootstrap_and_documents.dart';
part 'pocket_host_config/cache_and_utils.dart';


const _hostConfigMaxBytes = 2 * 1024 * 1024;
const _bootstrapAssetMaxBytes = 16 * 1024 * 1024;
const _bootstrapTotalMaxBytes = 64 * 1024 * 1024;
const _hostCacheMaxEntries = 16;
const _hostCacheMaxFileBytes =
    _bootstrapTotalMaxBytes + (4 * _hostConfigMaxBytes);
const _httpRequestTimeout = Duration(seconds: 10);
const _httpBodyTimeout = Duration(seconds: 10);
int _atomicWriteSequence = 0;

/// Observed bytes while the host bootstrap document and its required assets
/// are read. [totalBytes] is null when the response has no declared length;
/// bootstrap assets use the declared size that is verified after reading.
@immutable
final class PocketHostLoadProgress {
  const PocketHostLoadProgress({
    required this.stage,
    required this.downloadedBytes,
    required this.totalBytes,
  });

  /// `index`, `descriptor`, or `bootstrapAsset`.
  final String stage;

  /// Bytes read from the current HTTP response body.
  final int downloadedBytes;

  /// Known response length, or null when the server did not provide one.
  final int? totalBytes;
}

/// Receives progress facts from actual bootstrap HTTP response chunks.
typedef PocketHostLoadProgressCallback =
    void Function(PocketHostLoadProgress progress);

/// A single host bootstrap document for one Pocket application.
///
/// The document describes the trusted SystemUI package and its mini apps. It
/// does not contain executable code or a second update state machine: each
/// package is converted to the existing [PocketAppConfig] and therefore uses
/// the same signed [PocketUpdateConfig] coordinator when it is opened.
final class PocketHostCatalogEntry {
  const PocketHostCatalogEntry({
    required this.releaseId,
    required this.packageId,
    required this.version,
    required this.build,
    required this.hostConfigUrl,
    required this.rootPayloadSha256,
  });

  final String? releaseId;
  final String? packageId;
  final String? version;
  final int? build;
  final Uri hostConfigUrl;
  final String? rootPayloadSha256;
}

/// Optional LAN remote debug log callback metadata attached to host documents
/// served from local development endpoints.
@immutable
final class PocketHostDebugConfig {
  const PocketHostDebugConfig({
    this.logCallbackUrl,
    this.logToken,
    this.projectId,
  });

  /// Target endpoint where debug log batches should be posted.
  final Uri? logCallbackUrl;

  /// Optional per-session header token (`X-Pocket-Debug-Token`).
  final String? logToken;

  /// Optional Studio project identifier associated with the logs.
  final String? projectId;
}

final class PocketHostConfig {
  const PocketHostConfig({
    required this.source,
    required this.systemUI,
    required this.applications,
    required this.hostVersion,
    required this.packageVersion,
    this.catalog = const <PocketHostCatalogEntry>[],
    this.selectedCatalogEntry,
    this.debug,
  });

  /// The URL from which this bootstrap document was loaded.
  final Uri source;

  /// The trusted root package and its update configuration.
  final PocketAppConfig systemUI;

  /// Host-approved mini apps indexed by their exact app ID.
  final Map<String, PocketAppConfig> applications;

  /// Host version segment used by the canonical update layout.
  final String hostVersion;

  /// Package version segment used by this bootstrap document. The signed
  /// payload remains authoritative for semantic version/build admission.
  final String packageVersion;

  /// Immutable root release records exposed by the fixed package index.
  /// Records are only used to bind a refreshed catalog to the mounted signed
  /// root payload; they do not replace the signed update coordinator.
  final List<PocketHostCatalogEntry> catalog;

  /// The descriptor selected for this host document, normally `latest` or the
  /// version whose root payload hash matched a mounted generation.
  final PocketHostCatalogEntry? selectedCatalogEntry;

  /// Optional LAN debug log callback metadata parsed from `debug`.
  final PocketHostDebugConfig? debug;

  String? get rootPayloadSha256 => selectedCatalogEntry?.rootPayloadSha256;

  /// Parse the SDK host bootstrap schema emitted by the Editor.
  ///
  /// The stable fields are intentionally small:
  ///
  /// ```json
  /// {
  ///   "schemaVersion": 1,
  ///   "kind": "pocket-editor-app-host",
  ///   "updates": {"baseUrl": "http://192.168.1.2:8791/test",
  ///     "hostVersion": "0.1.0", "packageVersion": "0.1.0",
  ///     "keyId": "...", "publicKey": "..."},
  ///   "release": {"routeVersion": "0.1.0-test.3"},
  ///   "systemUI": "pocket.host.demo",
  ///   "applications": {"pocket.host.demo": {...}, "mini.app": {...}}
  /// }
  /// ```
  ///
  /// The Editor's `updates.packageVersion` is signed compatibility/admission
  /// metadata used by the existing updater; it is not a URL segment. The
  /// fixed `latest.json` package index selects the current immutable signed
  /// manifest on every check. `release.routeVersion` is only the immutable
  /// historical host descriptor identifier. No child URL is supplied by the
  /// caller: every package derives its own fixed index endpoint from the same
  /// update tuple.
  factory PocketHostConfig.fromJson(
    Map<String, dynamic> json, {
    Uri? source,
    Set<String> allowInsecureHttpHosts = const <String>{},
    List<PocketHostCatalogEntry> catalog = const <PocketHostCatalogEntry>[],
    PocketHostCatalogEntry? selectedCatalogEntry,
    Uri? packageIndexSource,
  }) {
    requirePocketRemoteCode('Remote host configuration');
    final normalizedAllowedHosts = _normalizeHosts(allowInsecureHttpHosts);
    final schema = _integer(json, 'schemaVersion', required: false) ?? 1;
    if (schema != 1 || json['kind'] != 'pocket-editor-app-host') {
      throw const FormatException('Unsupported Pocket host config schema');
    }
    final sourceUri = source ?? _uri(json['source']);
    final updates = _object(json['updates'], 'updates');
    final baseUrl =
        _string(updates, 'baseUrl') ??
        (sourceUri == null ? null : _origin(sourceUri));
    final hostVersion = _string(updates, 'hostVersion');
    final updatePackageVersion = _string(updates, 'packageVersion');
    final release = _object(json['release'], 'release');
    // `release.routeVersion` identifies this immutable host.json history
    // entry. It must not leak into update manifests: the public package slot
    // is the compatibility branch declared by `updates.packageVersion`.
    if (_string(release, 'routeVersion') == null) {
      throw const FormatException(
        'Pocket host config requires release.routeVersion',
      );
    }
    final packageVersion = updatePackageVersion;
    if (baseUrl == null || hostVersion == null || packageVersion == null) {
      throw const FormatException(
        'Pocket host config requires baseUrl, hostVersion and packageVersion',
      );
    }
    final base = Uri.tryParse(baseUrl);
    if (base == null ||
        !base.hasScheme ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        (base.scheme != 'https' && !_allowHttp(base, normalizedAllowedHosts))) {
      throw const FormatException('Pocket host config has an unsafe baseUrl');
    }
    if (sourceUri != null &&
        (base.scheme != sourceUri.scheme ||
            base.host != sourceUri.host ||
            base.port != sourceUri.port)) {
      throw const FormatException(
        'Pocket host config baseUrl must use the host config origin',
      );
    }
    final keyId = _string(updates, 'keyId') ?? '';
    final publicKey = _string(updates, 'publicKey') ?? '';
    final namespace = _string(updates, 'namespace') ?? 'default';
    final debugHosts = _approvedDebugHosts(
      _stringSet(updates['debugHttpHosts']),
      normalizedAllowedHosts,
    );
    if (base.scheme == 'http' && normalizedAllowedHosts.contains(base.host)) {
      debugHosts.add(base.host);
    }
    final rootIdHint = _string(json, 'systemUI');
    if (rootIdHint == null) {
      throw const FormatException('Pocket host config is missing systemUI');
    }
    final applications = _object(json['applications'], 'applications');
    final root = _packageMap(applications[rootIdHint]);
    if (root == null) {
      throw const FormatException(
        'Pocket host config is missing its root package',
      );
    }
    final rootId = rootIdHint;
    final common = _updateConfig(
      json,
      updates: updates,
      baseUrl: base.toString(),
      hostVersion: hostVersion,
      packageVersion: packageVersion,
      keyId: keyId,
      publicKey: publicKey,
      namespace: namespace,
      debugHosts: debugHosts,
      indexUrl: packageIndexSource == null
          ? ''
          : _fixedIndexUri(packageIndexSource, rootId).toString(),
    );
    final system = _toAppConfig(root, rootId, common, root: true);
    final apps = <String, PocketAppConfig>{};
    for (final entry in applications.entries) {
      final package = _packageMap(entry.value);
      if (package == null) {
        throw FormatException(
          'Pocket host application ${entry.key} is invalid',
        );
      }
      final appId = _string(package, 'appId') ?? entry.key;
      if (appId.isEmpty) {
        throw const FormatException('Pocket host application is missing appId');
      }
      if (appId == rootId) continue;
      if (apps.containsKey(appId)) {
        throw FormatException('Duplicate Pocket host package: $appId');
      }
      apps[appId] = _toAppConfig(package, appId, common);
    }
    final configuredSurfaces = _integerMap(json['compositorSurfaces']);
    final decoratedSystem = configuredSurfaces.isEmpty
        ? system
        : PocketAppConfig(
            appId: system.appId,
            bytecodeAsset: system.bytecodeAsset,
            pakAsset: system.pakAsset,
            metadataAsset: system.metadataAsset,
            manifestAsset: system.manifestAsset,
            updates: system.updates,
            downloadOnOpen: system.downloadOnOpen,
            showFps: system.showFps,
            allowedPermissions: system.allowedPermissions,
            pluginFactories: system.pluginFactories,
            defaultPluginFactories: system.defaultPluginFactories,
            additionalCapabilities: system.additionalCapabilities,
            recordingFactory: system.recordingFactory,
            compositorSurfaces: configuredSurfaces,
            workerHttpOrigins: system.workerHttpOrigins,
            offloadProviderFactory: system.offloadProviderFactory,
            memoryLimits: system.memoryLimits,
            bootstrapMetadataJson: system.bootstrapMetadataJson,
            bootstrapManifestJson: system.bootstrapManifestJson,
          );
    decoratedSystem.validate();
    for (final config in apps.values) {
      config.validate();
    }
    final debugConfig = _parseDebugConfig(
      json,
      base: base,
      normalizedAllowedHosts: normalizedAllowedHosts,
    );
    return PocketHostConfig(
      source: sourceUri ?? base,
      systemUI: decoratedSystem,
      applications: Map<String, PocketAppConfig>.unmodifiable(apps),
      hostVersion: hostVersion,
      packageVersion: packageVersion,
      catalog: List<PocketHostCatalogEntry>.unmodifiable(catalog),
      selectedCatalogEntry: selectedCatalogEntry,
      debug: debugConfig,
    );
  }

  /// Fetch and parse one host document before constructing `runApp`.
  ///
  /// Redirects are rejected so a LAN bootstrap URL cannot silently move the
  /// trust boundary to another host. Manifest signatures remain the authority
  /// for every subsequent package update.
  static Future<PocketHostConfig> load(
    Uri uri, {
    HttpClient? client,
    Set<String> allowInsecureHttpHosts = const <String>{},
    Directory? trustAnchorDirectory,
    String? requiredRootPayloadSha256,
    bool cacheFirst = false,
    PocketHostLoadProgressCallback? onProgress,
    PocketCancellationToken? cancellation,
  }) async {
    requirePocketRemoteCode('Remote host loading');
    cancellation?.throwIfCancelled();
    final parsed = uri;
    final effectiveAllowedHosts = _normalizeHosts(<String>{
      ...allowInsecureHttpHosts,
      if (kDebugMode && parsed.scheme == 'http') parsed.host,
    });
    final allowHttp = _allowHttp(parsed, effectiveAllowedHosts);
    if (parsed.scheme != 'https' && !allowHttp) {
      throw const FormatException(
        'Pocket host bootstrap requires HTTPS or an explicitly allowed HTTP host',
      );
    }
    Directory? resolvedTrustDirectory = trustAnchorDirectory;
    Future<Directory> getTrustDirectory() async {
      final existing = resolvedTrustDirectory;
      if (existing != null) return existing;
      final resolved = await _awaitCancellable(
        getApplicationSupportDirectory(),
        cancellation,
      );
      resolvedTrustDirectory = resolved;
      return resolved;
    }

    if (cacheFirst) {
      cancellation?.throwIfCancelled();
      final trustDirectory = await getTrustDirectory();
      cancellation?.throwIfCancelled();
      final cached = await _tryLoadCachedHostConfig(
        parsed,
        allowedHttpHosts: effectiveAllowedHosts,
        trustDirectory: trustDirectory,
        requiredRootPayloadSha256: requiredRootPayloadSha256,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      if (cached != null) return cached;
    }
    final owned = client == null;
    final http = client ?? HttpClient();
    try {
      cancellation?.throwIfCancelled();
      final index = await _fetchJsonObject(
        http,
        parsed,
        errorLabel: 'Pocket host config',
        progressStage: 'index',
        onProgress: onProgress,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      final resolved = await _resolveHostDocument(
        index,
        client: http,
        source: parsed,
        allowedHttpHosts: effectiveAllowedHosts,
        requiredRootPayloadSha256: requiredRootPayloadSha256,
        onProgress: onProgress,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      final document = resolved.document;
      await _hydrateBootstrapAssets(
        document,
        client: http,
        source: parsed,
        baseUri: resolved.baseUri,
        allowedHttpHosts: effectiveAllowedHosts,
        onProgress: onProgress,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      final loaded = PocketHostConfig.fromJson(
        document,
        source: parsed,
        allowInsecureHttpHosts: effectiveAllowedHosts,
        catalog: resolved.catalog,
        selectedCatalogEntry: resolved.selectedCatalogEntry,
        packageIndexSource: resolved.isIndex ? parsed : null,
      );
      cancellation?.throwIfCancelled();
      final trustDirectory = await getTrustDirectory();
      cancellation?.throwIfCancelled();
      await _checkTrustAnchor(
        loaded,
        directory: trustDirectory,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      await _persistCachedHostConfig(
        loaded,
        resolved: resolved,
        trustDirectory: trustDirectory,
        cancellation: cancellation,
      );
      cancellation?.throwIfCancelled();
      return loaded;
    } finally {
      if (owned) http.close(force: true);
    }
  }

  /// Load the single host URL supplied at Flutter build time.
  ///
  /// An empty value returns `null`, allowing existing explicit
  /// `PocketAppConfig` consumers to remain source-compatible. The URL is the
  /// only required input; child package endpoints are derived from the
  /// returned document and are never read from separate environment fields.
  static Future<PocketHostConfig?> loadFromEnvironment({
    String? requiredRootPayloadSha256,
    bool cacheFirst = false,
    PocketHostLoadProgressCallback? onProgress,
    PocketCancellationToken? cancellation,
  }) {
    const raw = String.fromEnvironment('POCKET_HOST_CONFIG_URL');
    if (raw.isEmpty) return Future<PocketHostConfig?>.value(null);
    final uri = Uri.tryParse(raw);
    if (uri == null) {
      return Future<PocketHostConfig?>.error(
        const FormatException('POCKET_HOST_CONFIG_URL is not a valid URL'),
      );
    }
    return load(
      uri,
      requiredRootPayloadSha256: requiredRootPayloadSha256,
      cacheFirst: cacheFirst,
      onProgress: onProgress,
      cancellation: cancellation,
    );
  }

  /// Creates a `PocketSystemHost` using all packages from this document.
  /// The widget remains the existing runtime and update coordinator.
  Map<String, PocketAppConfig> get hostApplications => applications;
}

PocketUpdateConfig _updateConfig(
  Map<String, dynamic> json, {
  required Map<String, dynamic> updates,
  required String baseUrl,
  required String hostVersion,
  required String packageVersion,
  required String keyId,
  required String publicKey,
  required String namespace,
  required Set<String> debugHosts,
  required String indexUrl,
}) {
  final trustRootKeyId =
      _string(updates, 'trustRootKeyId') ?? _string(json, 'trustRootKeyId');
  final trustRootPublicKey =
      _string(updates, 'trustRootPublicKey') ??
      _string(json, 'trustRootPublicKey');
  final trustPolicyUrl =
      _string(updates, 'trustPolicyUrl') ?? _string(json, 'trustPolicyUrl');
  return PocketUpdateConfig(
    baseUrl: baseUrl,
    hostVersion: hostVersion,
    packageVersion: packageVersion,
    keyId: keyId,
    publicKey: publicKey,
    namespace: namespace,
    trustRootKeyId: trustRootKeyId,
    trustRootPublicKey: trustRootPublicKey,
    trustPolicyUrl: trustPolicyUrl,
    indexUrl: indexUrl,
    debugHttpHosts: debugHosts.toList(growable: false),
  );
}

PocketAppConfig _toAppConfig(
  Map<String, dynamic> value,
  String appId,
  PocketUpdateConfig common, {
  bool root = false,
}) {
  // The aggregate document carries one routing tuple, but each signed
  // package may have its own release key/namespace. Keep those package facts
  // from the verified descriptor while retaining the fixed host/package
  // branch from the root `updates` object. In particular, never use a
  // descriptor's immutable release id as the routing packageVersion.
  final updates = _packageUpdateConfig(value, common, appId);
  return PocketAppConfig(
    appId: appId,
    bytecodeAsset: root ? 'assets/app.qjbc' : 'assets/apps/$appId/app.qjbc',
    pakAsset: root ? 'assets/app.pak' : 'assets/apps/$appId/app.pak',
    metadataAsset: root
        ? 'assets/app.bytecode.json'
        : 'assets/apps/$appId/app.bytecode.json',
    manifestAsset: root
        ? 'assets/guest-manifest.json'
        : 'assets/apps/$appId/guest-manifest.json',
    updates: updates,
    // A fixed package index has no valid embedded fallback: the descriptor's
    // signed package is the root identity and must be admitted before the
    // SystemUI starts. Legacy direct host documents retain their historical
    // explicit/default behavior.
    downloadOnOpen: common.indexUrl.isNotEmpty
        ? true
        : (_boolean(value, 'downloadOnOpen') ?? !root),
    // Permissions, capabilities, compositor handles and memory limits are
    // native-approved policy. A remote host document can select package bytes
    // but cannot grant itself new authority.
    memoryLimits: const PocketMemoryLimits(),
    bootstrapMetadataJson: _string(value, 'bootstrapMetadataJson'),
    bootstrapManifestJson: _string(value, 'bootstrapManifestJson'),
  );
}

PocketUpdateConfig _packageUpdateConfig(
  Map<String, dynamic> value,
  PocketUpdateConfig common,
  String appId,
) {
  final declaredKeyId = _string(value, 'keyId');
  final declaredPublicKey = _string(value, 'publicKey');
  if (common.indexUrl.isNotEmpty &&
      ((declaredKeyId != null && declaredKeyId != common.keyId) ||
          (declaredPublicKey != null &&
              declaredPublicKey != common.publicKey))) {
    throw const FormatException(
      'Fixed package index does not permit a child release key different from the pinned root key',
    );
  }
  final namespace = common.indexUrl.isEmpty
      ? (_string(value, 'namespace') ?? common.namespace)
      : _stableIndexNamespace(common.indexUrl, appId);
  return PocketUpdateConfig(
    baseUrl: common.baseUrl,
    hostVersion: common.hostVersion,
    packageVersion: common.packageVersion,
    keyId: common.indexUrl.isEmpty
        ? (declaredKeyId ?? common.keyId)
        : common.keyId,
    publicKey: common.indexUrl.isEmpty
        ? (declaredPublicKey ?? common.publicKey)
        : common.publicKey,
    namespace: namespace,
    trustRootKeyId: common.trustRootKeyId,
    trustRootPublicKey: common.trustRootPublicKey,
    trustPolicyUrl: common.trustPolicyUrl,
    indexUrl: common.indexUrl.isEmpty
        ? ''
        : _fixedIndexUri(Uri.parse(common.indexUrl), appId).toString(),
    debugHttpHosts: common.debugHttpHosts,
  );
}
