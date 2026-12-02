import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:pocket_flutter/pocket_flutter.dart';

import 'runtime_dep_models.dart';
import 'runtime_dep_semver.dart';
import 'runtime_dep_store.dart';

const String kDefaultR2RegistryOrigin = 'https://registry.pocketflutter.com';
const String kDefaultGithubRegistryOrigin =
    'https://pocketflutter.github.io/pocket-releases';

/// Coordinates Ed25519-verified Layer 1-2 runtime dependency synchronization,
/// Layer 3-4 baseline compatibility gating, dual-origin fallback downloads,
/// 3-tier fallback resolution, and quarantine rollback.
final class PocketRuntimeDepCoordinator implements PocketRuntimeDepResolver {
  PocketRuntimeDepCoordinator({
    required Directory cacheDir,
    this.r2Origin = kDefaultR2RegistryOrigin,
    this.githubOrigin = kDefaultGithubRegistryOrigin,
    this.publicKeyPem,
    this.rawPublicKey,
    this.allowHttpForTesting = false,
    this.requestTimeout = const Duration(seconds: 10),
    this.maxIndexBytes = 8 * 1024 * 1024,
    this.maxArtifactBytes = 32 * 1024 * 1024,
  }) : store = PocketRuntimeDepStore(rootDir: cacheDir);

  final PocketRuntimeDepStore store;
  final String r2Origin;
  final String githubOrigin;
  final String? publicKeyPem;
  final List<int>? rawPublicKey;
  final bool allowHttpForTesting;
  final Duration requestTimeout;
  final int maxIndexBytes;
  final int maxArtifactBytes;

  PocketRuntimeDepIndex? _cachedIndex;

  /// Fetches and verifies `registry/v1/signed-index.json` (R2 primary -> GitHub
  /// fallback) and pre-downloads all compatible Layer 1-2 releases matching
  /// [hostBaseline]. Returns the count of newly downloaded releases.
  Future<int> syncForHostBaseline(
    PocketHostBaselineIdentity hostBaseline, {
    Set<String>? packageAllowlist,
  }) async {
    final indexBytes = await _fetchDualOriginBytes(
      primaryUrl: '$r2Origin/registry/v1/signed-index.json',
      fallbackUrl: '$githubOrigin/registry/v1/signed-index.json',
      maxBytes: maxIndexBytes,
    );
    final verified = await PocketRuntimeDepIndex.verifySignedBytes(
      indexBytes,
      publicKeyPem: publicKeyPem,
      rawPublicKey: rawPublicKey,
    );
    await store.saveSignedIndexBytes(indexBytes);
    _cachedIndex = verified;

    var downloaded = 0;
    for (final entry in verified.releasesByPackage.entries) {
      if (packageAllowlist != null && !packageAllowlist.contains(entry.key)) {
        continue;
      }
      final quarantined = await store.quarantinedVersionsFor(entry.key);
      final compatible = entry.value.where(
        (rel) =>
            !quarantined.contains(rel.version) &&
            rel.hostCompatibility.isCompatibleWithHost(hostBaseline),
      );
      if (compatible.isEmpty) continue;
      final sorted = compatible.toList()
        ..sort(
          (a, b) => PocketSemver.parse(
            b.version,
          ).compareTo(PocketSemver.parse(a.version)),
        );
      final best = sorted.first;
      final changed = await _ensureReleaseCached(best);
      if (changed) downloaded++;
    }
    return downloaded;
  }

  Future<bool> _ensureReleaseCached(PocketRuntimeDepRelease release) async {
    final hasBc = await store.hasVerifiedBlob(
      release.runtimeBytecode.sha256,
      expectedSize: release.runtimeBytecode.size,
    );
    final pak = release.resourcePack;
    final hasPak =
        pak == null ||
        await store.hasVerifiedBlob(pak.sha256, expectedSize: pak.size);
    if (hasBc && hasPak) {
      await store.recordInstalled(
        PocketInstalledRuntimeDepRecord(
          slug: release.slug,
          packageName: release.packageName,
          version: release.version,
          bytecodeSha256: release.runtimeBytecode.sha256,
          resourcePakSha256: pak?.sha256,
          hostCompatibility: release.hostCompatibility,
        ),
      );
      return false;
    }

    if (!hasBc) {
      final bcBytes = await _fetchDualOriginBytes(
        primaryUrl: release.runtimeBytecode.r2Url,
        fallbackUrl: release.runtimeBytecode.githubUrl,
        maxBytes: maxArtifactBytes,
      );
      if (bcBytes.length != release.runtimeBytecode.size) {
        throw PocketRuntimeDepException(
          'Bytecode size mismatch for ${release.packageName}@${release.version}',
          code: 'artifact_size',
        );
      }
      await store.writeVerifiedBlob(
        bcBytes,
        expectedSha256: release.runtimeBytecode.sha256,
      );
    }
    if (pak != null && !hasPak) {
      final pakBytes = await _fetchDualOriginBytes(
        primaryUrl: pak.r2Url,
        fallbackUrl: pak.githubUrl,
        maxBytes: maxArtifactBytes,
      );
      if (pakBytes.length != pak.size) {
        throw PocketRuntimeDepException(
          'Resource PAK size mismatch for ${release.packageName}@${release.version}',
          code: 'artifact_size',
        );
      }
      await store.writeVerifiedBlob(pakBytes, expectedSha256: pak.sha256);
    }

    await store.recordInstalled(
      PocketInstalledRuntimeDepRecord(
        slug: release.slug,
        packageName: release.packageName,
        version: release.version,
        bytecodeSha256: release.runtimeBytecode.sha256,
        resourcePakSha256: pak?.sha256,
        hostCompatibility: release.hostCompatibility,
      ),
    );
    return true;
  }

  String _normalizeDepPackageName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.startsWith('@pocket/')) return trimmed;
    if (trimmed == 'pocket_runtime_core') return '@pocket/runtime-core';
    if (trimmed == 'pocket_open_sdk') return '@pocket/open-sdk';
    if (trimmed.startsWith('pocket_')) {
      return '@pocket/${trimmed.substring('pocket_'.length)}';
    }
    return trimmed;
  }

  @override
  Future<PocketResolvedRuntimeDeps> resolveForDependencies(
    Map<String, String> runtimeDependencies, {
    Map<String, String> resourceDependencies = const <String, String>{},
    required PocketHostBaselineIdentity hostBaseline,
    Map<String, String>? versionOverrides,
    bool forceBaselineOnly = false,
  }) async {
    if (runtimeDependencies.isEmpty && resourceDependencies.isEmpty) {
      return const PocketResolvedRuntimeDeps();
    }
    final index = await _loadCachedVerifiedIndex();
    final closure = <String, String>{...runtimeDependencies};
    for (final entry in resourceDependencies.entries) {
      final normalized = _normalizeDepPackageName(entry.key);
      closure.putIfAbsent(normalized, () => entry.value);
    }
    if (runtimeDependencies.isNotEmpty &&
        !closure.containsKey('@pocket/runtime-core')) {
      closure['@pocket/runtime-core'] = '*';
    }
    if (index != null) {
      var changed = true;
      while (changed) {
        changed = false;
        for (final pkgName in closure.keys.toList(growable: false)) {
          final releases = index.releasesByPackage[pkgName];
          if (releases == null || releases.isEmpty) continue;
          final range = closure[pkgName]!;
          final pinned = versionOverrides?[pkgName];
          final quarantined = forceBaselineOnly
              ? const <String>{}
              : await store.quarantinedVersionsFor(pkgName);
          final matching = releases
              .where(
                (rel) =>
                    !quarantined.contains(rel.version) &&
                    (pinned == null || rel.version == pinned) &&
                    PocketSemver.satisfiesRange(rel.version, range) &&
                    rel.hostCompatibility.isCompatibleWithHost(hostBaseline),
              )
              .toList();
          if (matching.isEmpty) continue;
          matching.sort(
            (a, b) => PocketSemver.parse(
              b.version,
            ).compareTo(PocketSemver.parse(a.version)),
          );
          for (final dep in matching.first.dependencies.entries) {
            if (!closure.containsKey(dep.key)) {
              closure[dep.key] = dep.value;
              changed = true;
            }
          }
        }
      }
    }

    final orderedNames = <String>[
      for (final known in kLayer1RuntimePackageOrder)
        if (closure.containsKey(known)) known,
      for (final extra in closure.keys.toList()..sort())
        if (!kLayer1RuntimePackageOrder.contains(extra)) extra,
    ];

    final resolved = <PocketResolvedRuntimeDep>[];
    for (final pkgName in orderedNames) {
      final range = closure[pkgName]!;
      final pinned = versionOverrides?[pkgName];
      final chosen = await store.selectBestLocal(
        packageName: pkgName,
        semverRange: range,
        hostBaseline: hostBaseline,
        pinnedVersion: pinned,
        baselineOnly: forceBaselineOnly,
      );
      if (chosen == null) {
        throw PocketRuntimeDepException(
          'Missing compatible runtime dependency $pkgName ($range) for host ${hostBaseline.hostSdkVersion}',
          code: 'missing_runtime_dep',
        );
      }
      resolved.add(chosen);
    }
    return PocketResolvedRuntimeDeps(dependencies: resolved);
  }

  @override
  Future<void> reportFailure(
    PocketResolvedRuntimeDeps resolved,
    Object error,
  ) async {
    final reason = error.toString();
    for (final dep in resolved.dependencies) {
      if (!dep.fromBaseline) {
        await store.quarantine(dep.packageName, dep.version, reason);
      }
    }
  }

  Future<PocketRuntimeDepIndex?> _loadCachedVerifiedIndex() async {
    if (_cachedIndex != null) return _cachedIndex;
    final bytes = await store.readSignedIndexBytes();
    if (bytes == null) return null;
    try {
      _cachedIndex = await PocketRuntimeDepIndex.verifySignedBytes(
        bytes,
        publicKeyPem: publicKeyPem,
        rawPublicKey: rawPublicKey,
      );
      return _cachedIndex;
    } on Object {
      return null;
    }
  }

  Future<Uint8List> _fetchDualOriginBytes({
    required String primaryUrl,
    required String fallbackUrl,
    required int maxBytes,
  }) async {
    try {
      return await _httpGetBytes(primaryUrl, maxBytes: maxBytes);
    } on Object {
      return _httpGetBytes(fallbackUrl, maxBytes: maxBytes);
    }
  }

  Future<Uint8List> _httpGetBytes(
    String rawUrl, {
    required int maxBytes,
  }) async {
    final uri = Uri.parse(rawUrl);
    if (uri.scheme != 'https' &&
        !(allowHttpForTesting && uri.scheme == 'http')) {
      throw PocketRuntimeDepException(
        'Refusing insecure runtime dependency URI: $rawUrl',
        code: 'insecure_uri',
      );
    }
    final client = HttpClient()..connectionTimeout = requestTimeout;
    try {
      final request = await client.getUrl(uri).timeout(requestTimeout);
      final response = await request.close().timeout(requestTimeout);
      if (response.statusCode != HttpStatus.ok) {
        throw PocketRuntimeDepException(
          'HTTP ${response.statusCode} fetching $rawUrl',
          code: 'http_status',
        );
      }
      if (response.contentLength > maxBytes) {
        throw PocketRuntimeDepException(
          'Response exceeds $maxBytes bytes for $rawUrl',
          code: 'max_bytes',
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(requestTimeout)) {
        if (builder.length + chunk.length > maxBytes) {
          throw PocketRuntimeDepException(
            'Stream exceeded $maxBytes bytes for $rawUrl',
            code: 'max_bytes',
          );
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      client.close(force: true);
    }
  }
}
