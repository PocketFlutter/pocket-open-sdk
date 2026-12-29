import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

// ignore: invalid_use_of_internal_member
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:pocket_flutter/src/pocket_package.dart'
    show PocketPackageSource;

import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_bridge/src/pocket_staged_version_listing.dart';
import 'pocket_package.dart';
import 'pocket_trust.dart';

part 'pocket_update/transport_and_models.dart';
part 'pocket_update/coordinator_transfer.dart';
part 'pocket_update/coordinator_diff.dart';
part 'pocket_update/asset_group_scheduler.dart';
part 'pocket_update/coordinator_asset_groups.dart';

/// Pure Dart update coordinator. Flutter host wiring decides when a prepared
/// renderer is healthy and calls [commitHealthy]; this package has no widget
/// or business UI dependency.
final class PocketUpdateCoordinator
    implements PocketUpdateDriver, PocketStagedVersionListing {
  PocketUpdateCoordinator({
    required this.manifestUri,
    required this.appId,
    required this.trustedKeys,
    required this.store,
    PocketUpdateTransport? transport,
    Iterable<Uri> fallbackManifestUris = const <Uri>[],
    this.embeddedBaseline,
    this.hostVersion = 1,
    this.expectedProtocol = 1,
    this.maxRetries = 2,
    this.retryDelay = const Duration(milliseconds: 250),
    this.maxManifestBytes = defaultMaxManifestBytes,
    this.maxFileBytes = 256 * 1024 * 1024,
    this.maxEntryBytes = 16 * 1024 * 1024,
    this.maxPakBytes = 256 * 1024 * 1024,
    this.maxTotalBytes = 768 * 1024 * 1024,
    this.expectedRuntimeAbi,
    this.requireBytecode = false,
    this.minimumBuild = 0,
    this.allowDowngrade = false,
    this.trustStore,
    this.trustPolicyUri,
    this.onBundleFallback,
    this.assetGroupHighConcurrency = 4,
    this.assetGroupLowConcurrency = 2,
    Iterable<String> debugHttpHosts = const <String>[],
  }) : transport = transport ?? HttpPocketUpdateTransport(),
       fallbackManifestUris = List<Uri>.unmodifiable(fallbackManifestUris),
       debugHttpHosts = Set<String>.unmodifiable(
         debugHttpHosts.map((host) => host.toLowerCase()),
       );

  /// Default maximum signed manifest / index envelope size (`4 MiB`).
  static const int defaultMaxManifestBytes = 4 * 1024 * 1024;

  final Uri manifestUri;
  final List<Uri> fallbackManifestUris;
  final PocketEmbeddedBaseline? embeddedBaseline;
  final String appId;
  final Map<String, List<int>> trustedKeys;
  final PocketPackageStore store;
  final PocketUpdateTransport transport;
  final int hostVersion;
  final int expectedProtocol;
  final int maxRetries;
  final Duration retryDelay;
  final int maxManifestBytes;
  final int maxFileBytes;
  final int maxEntryBytes;
  final int maxPakBytes;
  final int maxTotalBytes;
  final String? expectedRuntimeAbi;
  final bool requireBytecode;
  final int minimumBuild;
  final bool allowDowngrade;

  /// Explicit root-policy mode.  When present, release keys come only from
  /// the persisted host-owned policy and the legacy [trustedKeys] map is not a
  /// bypass.
  final PocketTrustStore? trustStore;
  final Uri? trustPolicyUri;
  final PocketBundleFallbackCallback? onBundleFallback;
  final int assetGroupHighConcurrency;
  final int assetGroupLowConcurrency;
  final Set<String> debugHttpHosts;

  late final _PocketAssetGroupScheduler _assetGroupScheduler =
      _PocketAssetGroupScheduler(this);

  PocketPackageStore get _store => store.scoped(appId);

  PocketManifestVerifier get verifier => PocketManifestVerifier(
    trustedKeys: trustedKeys,
    appId: appId,
    hostVersion: hostVersion,
    expectedProtocol: expectedProtocol,
    maxFileBytes: maxFileBytes,
    maxEntryBytes: maxEntryBytes,
    maxPakBytes: maxPakBytes,
    maxTotalBytes: maxTotalBytes,
    expectedRuntimeAbi: expectedRuntimeAbi,
    requireBytecode: requireBytecode,
    trustStore: trustStore,
  );

  PocketPackage _extractPackage(PocketAdmittedPackage admitted) =>
      admitted.package;

  @override
  Future<PocketAdmittedPackage> prepareFromParams({
    PocketCancellationToken? cancellation,
    PocketUpdateProgressCallback? onProgress,
    Object? rawMode,
    Object? rawScope,
    Object? rawResource,
    PocketAdmittedPackage? mountedPackage,
  }) {
    final mode = switch (rawMode) {
      null || 'auto' => PocketUpdateMode.auto,
      'zip' || 'bundle' => PocketUpdateMode.zip,
      'granular' => PocketUpdateMode.granular,
      _ => throw PocketCapabilityException(
        'invalid_params',
        'Unsupported update mode: $rawMode',
      ),
    };
    final target = switch (rawScope) {
      null || 'all' => const PocketUpdateTarget.all(),
      'code' => const PocketUpdateTarget.codeOnly(),
      'resource' =>
        rawResource is String && rawResource.trim().isNotEmpty
            ? PocketUpdateTarget.singleResource(rawResource)
            : throw const PocketCapabilityException(
                'invalid_params',
                'Resource update scope requires a non-empty resource parameter',
              ),
      _ => throw PocketCapabilityException(
        'invalid_params',
        'Unsupported update scope: $rawScope',
      ),
    };
    return prepare(
      cancellation: cancellation,
      onProgress: onProgress,
      mode: mode,
      target: target,
      mountedPackage: mountedPackage is PocketPackageBackedAdmitted
          ? mountedPackage.package
          : null,
    );
  }

  @override
  Future<List<PocketAdmittedVersion>> listAdmittedVersions() => listVersions();

  @override
  Future<List<PocketAdmittedVersion>> listStagedVersionCandidates() =>
      _store.listStagedVersionCandidates(verifier: verifier);

  @override
  Future<T> withVerifiedAdmitted<T>(
    PocketAdmittedPackage prepared,
    FutureOr<T> Function() use,
  ) => _store.withVerifiedPackage(
    _extractPackage(prepared),
    verifier: verifier,
    use: use,
  );

  @override
  Future<PocketAdmittedPackage?> fallbackForAdmitted(
    PocketAdmittedPackage failed,
  ) async {
    final pkg = await _store.fallbackFor(
      failed.versionId,
      verifier: verifier,
    );
    return pkg == null
        ? null
        : PocketPreparedPackage(package: pkg, needsActivation: false);
  }

  @override
  Future<void> commitHealthyAdmitted(PocketAdmittedPackage prepared) {
    final pkg = _extractPackage(prepared);
    if (prepared.isRollback) {
      return _store.rollback(versionId: pkg.versionId, verifier: verifier);
    }
    return _store.commitHealthy(
      pkg,
      verifier: verifier,
      minimumBuild: minimumBuild,
      allowDowngrade: allowDowngrade,
    );
  }

  @override
  Future<PocketUpdateInspectionView> inspectLatestView({
    bool checkLatest = true,
    PocketCancellationToken? cancellation,
    PocketAdmittedPackage? mountedPackage,
  }) => inspectLatest(
    checkLatest: checkLatest,
    cancellation: cancellation,
    mountedPackage: mountedPackage is PocketPackageBackedAdmitted
        ? mountedPackage.package
        : null,
  );

  @override
  Future<PocketAssetGroupStatus> inspectAssetGroups({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
  }) => _inspectAssetGroupsImpl(
    mountedPackage: mountedPackage,
    groupIds: groupIds,
  );

  @override
  Future<PocketAssetGroupsFetchResult> ensureAssetGroups({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
    PocketAssetGroupPriority priority = PocketAssetGroupPriority.high,
    PocketCancellationToken? cancellation,
    PocketAssetGroupsProgressCallback? onProgress,
    PocketAssetMaterializedCallback? onAssetsMaterialized,
  }) => _ensureAssetGroupsImpl(
    mountedPackage: mountedPackage,
    groupIds: groupIds,
    priority: priority,
    cancellation: cancellation,
    onProgress: onProgress,
    onAssetsMaterialized: onAssetsMaterialized,
  );

  @override
  void dispose() {
    _assetGroupScheduler.dispose();
    transport.close();
  }

  Future<PocketPackageManifest?> _seedAndBuildEmbeddedBaseline(
    PocketCancellationToken token,
  ) async {
    final embedded = embeddedBaseline;
    if (embedded == null) return null;
    try {
      final entryBytes = await embedded.loadAsset(embedded.bytecodeAsset);
      final pakBytes = await embedded.loadAsset(embedded.pakAsset);
      if (entryBytes == null ||
          entryBytes.isEmpty ||
          pakBytes == null ||
          pakBytes.isEmpty) {
        return null;
      }
      final filesBySha = <String, PocketManifestFile>{};
      final entryFile = await _store.seedMemoryBlob(
        entryBytes,
        cancellation: token,
      );
      filesBySha[entryFile.sha256] = entryFile;

      // Seed both whole-PAK blob (for legacy monolithic PAK manifests) and
      // individual named entry/metadata slices (for granular PAK manifests).
      final wholePakFile = await _store.seedMemoryBlob(
        pakBytes,
        cancellation: token,
      );
      List<PocketPakPart> pakParts;
      try {
        pakParts = parsePocketPakLayout(pakBytes);
        for (final part in pakParts) {
          final slice = Uint8List.sublistView(
            pakBytes,
            part.offset,
            part.offset + part.size,
          );
          final seeded = await _store.seedMemoryBlob(
            slice,
            cancellation: token,
          );
          filesBySha[seeded.sha256] = seeded;
        }
      } on PocketPackageException {
        pakParts = <PocketPakPart>[
          PocketPakPart(
            offset: 0,
            sha256: wholePakFile.sha256,
            size: pakBytes.length,
          ),
        ];
        filesBySha[wholePakFile.sha256] = wholePakFile;
      }

      final assets = <String, PocketManifestAsset>{};
      Map<String, dynamic>? workerDesc;
      final rawWorker = embedded.metadata['worker'];
      if (rawWorker is Map) {
        final workerMap = Map<String, dynamic>.from(rawWorker);
        final rawBc = workerMap['bytecode'];
        if (rawBc is Map && rawBc['path'] is String) {
          final relPath = rawBc['path'] as String;
          final workerBytes = await embedded.loadAsset(
            embedded.resolveSiblingAsset(relPath),
          );
          if (workerBytes != null && workerBytes.isNotEmpty) {
            final workerFile = await _store.seedMemoryBlob(
              workerBytes,
              cancellation: token,
            );
            filesBySha[workerFile.sha256] = workerFile;
            assets[relPath] = PocketManifestAsset(
              sha256: workerFile.sha256,
              size: workerFile.size,
            );
            workerDesc = workerMap;
          }
        }
      }

      final guestManifest = PocketGuestManifest.fromJson(
        embedded.guestManifest,
      );
      final guestManifestRaw = embedded.guestManifest;
      final rawVersion =
          embedded.metadata['version'] ??
          (guestManifestRaw is Map ? guestManifestRaw['version'] : null);
      final version = rawVersion is String && rawVersion.isNotEmpty
          ? rawVersion
          : '0.0.0';
      final build = resolvePocketEmbeddedBuild(
        embedded.metadata,
        embedded.guestManifest,
        requireBuild: false,
      );
      final runtimeAbi = embedded.metadata['runtimeAbi'] is String
          ? embedded.metadata['runtimeAbi'] as String
          : expectedRuntimeAbi;
      final entryFormat = embedded.metadata['entryFormat'] is String
          ? embedded.metadata['entryFormat'] as String
          : 'quickjs-bytecode';

      final sortedFiles = filesBySha.values.toList()
        ..sort((a, b) => a.sha256.compareTo(b.sha256));
      return PocketPackageManifest(
        schemaVersion: 1,
        appId: appId,
        version: version,
        build: math.max(1, build),
        protocol: expectedProtocol,
        minHostVersion: 1,
        entry: PocketManifestEntry(
          sha256: entryFile.sha256,
          size: entryFile.size,
        ),
        entryFormat: entryFormat,
        runtimeAbi: runtimeAbi,
        pak: PocketPakManifest(
          sha256: wholePakFile.sha256,
          size: pakBytes.length,
          parts: pakParts,
        ),
        files: List<PocketManifestFile>.unmodifiable(sortedFiles),
        assets: Map<String, PocketManifestAsset>.unmodifiable(assets),
        guestManifest: guestManifest,
        worker: workerDesc == null
            ? null
            : Map<String, dynamic>.unmodifiable(workerDesc),
      );
    } on PocketUpdateCancellation {
      rethrow;
    } on Object {
      return null;
    }
  }

  Future<PocketPreparedPackage> prepare({
    PocketCancellationToken? cancellation,
    PocketUpdateProgressCallback? onProgress,
    PocketBundleFallbackCallback? onBundleFallback,
    PocketUpdateMode mode = PocketUpdateMode.auto,
    PocketUpdateTarget target = const PocketUpdateTarget.all(),

    /// A package that the host has already mounted in memory but has not yet
    /// promoted to the store's healthy pointer. This is a trusted runtime
    /// fact, not a new store pointer: it participates in baseline reuse and
    /// downgrade/replay admission without changing disk promotion semantics.
    PocketPackage? mountedPackage,
  }) async {
    final token = cancellation ?? PocketCancellationToken();
    _validateManifestUri();
    _validateTrustPolicyUri();
    if (target.scope != PocketUpdateScope.all && mode == PocketUpdateMode.zip) {
      throw PocketPackageException(
        'granular target scope ${target.scope.name} cannot use zip mode',
        code: 'update-mode-conflict',
      );
    }
    _report(
      onProgress,
      const PocketUpdateProgress(stage: PocketUpdateStage.checking),
    );
    await _refreshTrustPolicy(token, onProgress);
    final fetched = await _fetchManifest(token, onProgress);
    final signed = fetched.signed;
    final artifactManifestUri = fetched.uri;
    final originManifestUri = fetched.originUri;
    try {
      await verifier.verify(signed);
    } on PocketPackageException catch (error) {
      throw error.withContext(
        stage: PocketPackageErrorStage.verify,
        failedUrl: _redactUpdateUri(artifactManifestUri),
      );
    }
    final currentGood = await _store.lastGood(verifier: verifier);
    final currentActive = await _store.active(verifier: verifier);
    // A hidden prewarm can have a fully admitted package in memory while both
    // disk pointers are still empty. Diff against the package this session is
    // actually running; the disk pointers still contribute independently to
    // the anti-downgrade floor below. Never write this fact back to the store.
    final effectiveActive = mountedPackage ?? currentActive;
    final baselinePackage = effectiveActive ?? currentGood;
    final embeddedManifest = baselinePackage == null
        ? await _seedAndBuildEmbeddedBaseline(token)
        : null;
    final baselineManifest =
        baselinePackage?.manifest.payload ?? embeddedManifest;
    final hasLocalBaseline = baselineManifest != null;
    if (target.scope != PocketUpdateScope.all && !hasLocalBaseline) {
      throw PocketPackageException(
        'granular ${target.scope.name} update requires an already-downloaded package baseline',
        code: 'update-baseline-missing',
      );
    }
    final hasBaseline = minimumBuild > 0 || hasLocalBaseline;
    _enforceReleaseAdmission(signed.payload, <PocketPackage?>[
      currentGood,
      currentActive,
      mountedPackage,
    ], hasBaseline: hasBaseline);
    if (baselinePackage != null) {
      await _store.seedBlobsFromPackage(baselinePackage, cancellation: token);
    }
    final diff = _computeManifestDiff(
      baselineManifest,
      signed.payload,
    );
    _enforceTargetScope(
      target: target,
      baseline: baselineManifest,
      candidate: signed.payload,
      diff: diff,
    );
    if (effectiveActive != null &&
        effectiveActive.manifest.payload.contentHash ==
            signed.payload.contentHash) {
      await _store
          .writeArtifactOrigin(
            effectiveActive,
            originManifestUri: originManifestUri,
            artifactManifestUri: artifactManifestUri,
          )
          .catchError((Object _) {});
      _report(
        onProgress,
        const PocketUpdateProgress(stage: PocketUpdateStage.loading),
      );
      return PocketPreparedPackage(
        package: effectiveActive,
        needsActivation: false,
        deliveryMode: PocketUpdateMode.granular,
        target: target,
        downloadedFiles: 0,
        reusedFiles: signed.payload.files.length,
        downloadedBytes: 0,
        reusedBytes: signed.payload.files.fold<int>(
          0,
          (sum, file) => sum + file.size,
        ),
        updatedComponents: const <String>[],
      );
    }
    final files = signed.payload.files;
    final total = files.fold<int>(0, (sum, file) => sum + file.size);
    if (total > maxTotalBytes)
      throw const PocketPackageException(
        'manifest total exceeds limit',
        code: 'manifest-size',
      );
    final PocketUpdateMode resolvedMode;
    if (mode == PocketUpdateMode.zip) {
      if (signed.payload.bundle == null) {
        throw const PocketPackageException(
          'zip mode requested, but manifest does not declare a bundle',
          code: 'update-bundle-missing',
        );
      }
      resolvedMode = PocketUpdateMode.zip;
    } else if (mode == PocketUpdateMode.granular ||
        target.scope != PocketUpdateScope.all) {
      resolvedMode = PocketUpdateMode.granular;
    } else {
      final embeddedShas = embeddedManifest?.files
          .map((file) => file.sha256)
          .toSet();
      final embeddedReusesAnyBlob =
          embeddedShas != null &&
          files.any((file) => embeddedShas.contains(file.sha256));
      final hasEffectiveBaseline =
          baselinePackage != null || embeddedReusesAnyBlob;
      resolvedMode = (!hasEffectiveBaseline && signed.payload.bundle != null)
          ? PocketUpdateMode.zip
          : PocketUpdateMode.granular;
    }

    final blobs = <String, File>{};
    var downloadedFiles = 0;
    var reusedFiles = 0;
    var downloadedBytes = 0;
    var reusedBytes = 0;

    var effectiveMode = resolvedMode;
    if (effectiveMode == PocketUpdateMode.zip) {
      final bundle = signed.payload.bundle!;
      final redactedBundleUrl = _redactUpdateUri(
        _resolveBundleUri(originManifestUri, artifactManifestUri, bundle),
      );
      _report(
        onProgress,
        PocketUpdateProgress(
          stage: PocketUpdateStage.downloading,
          totalBytes: bundle.size,
          fileSha256: bundle.sha256,
        ),
      );
      final included = bundle.blobs?.toSet();
      try {
        blobs.addAll(
          await _downloadBundleZip(
            originManifestUri: originManifestUri,
            artifactManifestUri: artifactManifestUri,
            bundle: bundle,
            expectedFiles: included == null
                ? files
                : files
                      .where((file) => included.contains(file.sha256))
                      .toList(),
            token: token,
            callback: onProgress,
            onArchiveVerified: () {
              _report(
                onProgress,
                PocketUpdateProgress(
                  stage: PocketUpdateStage.verifying,
                  downloadedBytes: bundle.size,
                  totalBytes: bundle.size,
                  fileSha256: bundle.sha256,
                ),
              );
            },
            onPreparationProgress: (progress) => _report(
              onProgress,
              PocketUpdateProgress(
                stage: PocketUpdateStage.verifying,
                downloadedBytes: bundle.size,
                totalBytes: bundle.size,
                fileSha256: bundle.sha256,
                preparationProgress: progress,
              ),
            ),
          ),
        );
        downloadedFiles = 1;
        reusedFiles = 0;
        downloadedBytes = bundle.size;
        reusedBytes = 0;
      } on PocketUpdateCancellation {
        rethrow;
      } catch (error) {
        if (mode != PocketUpdateMode.auto ||
            !_isBundleFallbackEligibleError(error)) {
          rethrow;
        }
        effectiveMode = PocketUpdateMode.granular;
        blobs.clear();
        downloadedFiles = 0;
        reusedFiles = 0;
        downloadedBytes = 0;
        reusedBytes = 0;
        final pkgError = error is PocketPackageException ? error : null;
        final fallbackHandler = onBundleFallback ?? this.onBundleFallback;
        fallbackHandler?.call(
          PocketBundleFallbackEvent(
            bundleUrl: redactedBundleUrl,
            httpStatus: _extractHttpStatus(error),
            errorCode: pkgError?.code ?? 'download',
            reason: _sanitizeUpdateText(
              pkgError?.message ?? error.toString(),
            ),
            appId: signed.payload.appId,
            version: signed.payload.version,
            build: signed.payload.build,
          ),
        );
      }
    }
    // A partial base archive is an explicitly signed subset, never an excuse
    // to accept an incomplete archive. Fetch only required boot blobs (or all
    // declared blobs for legacy packages without `assetGroups`), then stage.
    if (effectiveMode != PocketUpdateMode.zip ||
        signed.payload.bundle!.blobs != null) {
      final requiredHashes = <String>{...requiredBootFileHashes(signed.payload)};
      if (target.scope == PocketUpdateScope.resource &&
          target.resource != null) {
        final singleTarget = _resolveResourceTarget(
          target.resource!,
          baselineManifest,
          signed.payload,
        );
        if (!singleTarget.isPak) {
          final targetAsset = signed.payload.assets[singleTarget.id];
          if (targetAsset != null) requiredHashes.add(targetAsset.sha256);
        }
      }
      final missingFiles = <PocketManifestFile>[];
      for (final file in files) {
        token.throwIfCancelled();
        if (!requiredHashes.contains(file.sha256)) continue;
        if (blobs.containsKey(file.sha256)) continue;
        final cached = await _store.validBlob(file, cancellation: token);
        if (cached != null) {
          blobs[file.sha256] = cached;
          reusedFiles += 1;
          reusedBytes += file.size;
        } else {
          missingFiles.add(file);
        }
      }
      final totalToDownload = missingFiles.fold<int>(
        downloadedBytes,
        (sum, file) => sum + file.size,
      );
      if (missingFiles.isNotEmpty) {
        _report(
          onProgress,
          PocketUpdateProgress(
            stage: PocketUpdateStage.downloading,
            downloadedBytes: downloadedBytes,
            totalBytes: totalToDownload,
          ),
        );
      }
      for (final file in missingFiles) {
        token.throwIfCancelled();
        final blob = await _download(
          originManifestUri,
          artifactManifestUri,
          file,
          token,
          onProgress,
          downloadedBytes,
          totalToDownload,
        );
        blobs[file.sha256] = blob;
        downloadedFiles += 1;
        downloadedBytes += file.size;
        _report(
          onProgress,
          PocketUpdateProgress(
            stage: PocketUpdateStage.downloading,
            downloadedBytes: downloadedBytes,
            totalBytes: totalToDownload,
            fileSha256: file.sha256,
          ),
        );
      }
    }
    token.throwIfCancelled();
    if (effectiveMode != PocketUpdateMode.zip || downloadedFiles > 1) {
      _report(
        onProgress,
        const PocketUpdateProgress(stage: PocketUpdateStage.verifying),
      );
    }
    final entryBlob = blobs[signed.payload.entry.sha256];
    if (entryBlob == null)
      throw const PocketPackageException(
        'entry blob missing',
        code: 'entry-file',
        stage: PocketPackageErrorStage.verify,
      );
    final PocketPackage package;
    try {
      package = await _store.stage(
        signed: signed,
        verifier: verifier,
        entryBlob: entryBlob,
        blobs: blobs,
        cancellation: token,
        onPreparationProgress: (progress) => _report(
          onProgress,
          PocketUpdateProgress(
            stage: PocketUpdateStage.verifying,
            downloadedBytes: downloadedBytes,
            totalBytes: downloadedBytes,
            preparationProgress: progress,
          ),
        ),
      );
      await _store.writeArtifactOrigin(
        package,
        originManifestUri: originManifestUri,
        artifactManifestUri: artifactManifestUri,
      );
    } on PocketPackageException catch (error) {
      throw error.withContext(
        stage: PocketPackageErrorStage.verify,
        failedUrl: _redactUpdateUri(artifactManifestUri),
      );
    }
    return PocketPreparedPackage(
      package: package,
      needsActivation: true,
      deliveryMode: effectiveMode,
      target: target,
      downloadedFiles: downloadedFiles,
      reusedFiles: reusedFiles,
      downloadedBytes: downloadedBytes,
      reusedBytes: reusedBytes,
      updatedComponents: List<String>.unmodifiable(diff.updatedComponents),
    );
  }

  /// Reads a healthy package. The active-pointer fallback remains available
  /// for legacy embedded clients; remote-only cold opens disable it because
  /// a staged/externally activated package may never have passed health.
  Future<PocketPreparedPackage?> lastGood({
    PocketCancellationToken? cancellation,
    bool allowActiveFallback = true,
  }) async {
    cancellation?.throwIfCancelled();
    final healthy = await _store.lastGood(verifier: verifier);
    final package =
        healthy ??
        (allowActiveFallback ? await _store.active(verifier: verifier) : null);
    return package == null
        ? null
        : PocketPreparedPackage(package: package, needsActivation: false);
  }

  Future<void> commitHealthy(PocketPreparedPackage prepared) {
    if (prepared.isRollback) {
      return _store.rollback(
        versionId: prepared.package.versionId,
        verifier: verifier,
      );
    }
    return _store.commitHealthy(
      prepared.package,
      verifier: verifier,
      minimumBuild: minimumBuild,
      allowDowngrade: allowDowngrade,
    );
  }

  Future<void> activate(PocketPreparedPackage prepared) =>
      commitHealthy(prepared);

  /// Validates cached bytes and current trust immediately before a host
  /// publishes a candidate, without advancing the healthy package pointers.
  /// [use] must not start another package or trust-policy operation.
  Future<T> withVerifiedPrepared<T>(
    PocketPreparedPackage prepared,
    FutureOr<T> Function() use,
  ) => _store.withVerifiedPackage(
    prepared.package,
    verifier: verifier,
    use: use,
  );

  Future<PocketPreparedPackage?> fallbackFor(
    PocketPreparedPackage failed,
  ) async {
    final pkg = await _store.fallbackFor(
      failed.package.versionId,
      verifier: verifier,
    );
    return pkg == null
        ? null
        : PocketPreparedPackage(package: pkg, needsActivation: false);
  }

  Future<List<PocketVersionInfo>> listVersions() =>
      _store.listVersions(verifier: verifier);

  void _enforceReleaseAdmission(
    PocketPackageManifest candidate,
    Iterable<PocketPackage?> baselinePackages, {
    required bool hasBaseline,
  }) {
    if (allowDowngrade || !hasBaseline) return;
    var floorBuild = minimumBuild;
    final baselines = baselinePackages.whereType<PocketPackage>().toList();
    for (final baseline in baselines) {
      floorBuild = math.max(floorBuild, baseline.manifest.payload.build);
    }
    final establishedIdsAtFloor = <String>{
      for (final baseline in baselines)
        if (baseline.manifest.payload.build == floorBuild) baseline.versionId,
    };
    final candidateId = pocketVersionId(candidate);
    if (candidate.build < floorBuild ||
        (candidate.build == floorBuild &&
            (establishedIdsAtFloor.isEmpty ||
                !establishedIdsAtFloor.every((id) => id == candidateId)))) {
      throw PocketPackageFormatException(
        'Refusing downgrade or replay: package build ${candidate.build} is not newer than current build $floorBuild',
      );
    }
  }

  /// Reads package pointers and, when requested, fetches only the latest
  /// signed index/manifest. It never downloads blobs or changes package state.
  Future<PocketUpdateInspection> inspectLatest({
    bool checkLatest = true,
    PocketCancellationToken? cancellation,
    PocketPackage? mountedPackage,
  }) async {
    final token = cancellation ?? PocketCancellationToken();
    _validateManifestUri();
    _validateTrustPolicyUri();
    if (checkLatest) await _refreshTrustPolicy(token, null);
    token.throwIfCancelled();

    final versions = await _store.listVersions(verifier: verifier);
    PocketVersionInfo? find(bool Function(PocketVersionInfo) predicate) {
      for (final version in versions) {
        if (predicate(version)) return version;
      }
      return null;
    }

    final active = find((version) => version.isActive);
    final lastGood = find((version) => version.isLastGood);
    final previous = find((version) => version.isPrevious);
    var floorBuild = math.max(
      minimumBuild,
      math.max(
        active?.build ?? 0,
        math.max(
          lastGood?.build ?? 0,
          mountedPackage?.manifest.payload.build ?? 0,
        ),
      ),
    );
    final floorIds = <String>{
      if (active?.build == floorBuild) active!.versionId,
      if (lastGood?.build == floorBuild) lastGood!.versionId,
      if (mountedPackage?.manifest.payload.build == floorBuild)
        mountedPackage!.versionId,
    };
    PocketVersionInfo? staged;
    for (final version in versions) {
      if (version.isActive || version.isLastGood || version.isPrevious) {
        continue;
      }
      if (version.build < floorBuild ||
          (version.build == floorBuild &&
              floorIds.any((id) => id != version.versionId))) {
        continue;
      }
      if (staged == null || version.build > staged.build) staged = version;
    }

    String? latestVersion;
    int? latestBuild;
    String? latestVersionId;
    if (checkLatest) {
      final fetched = await _fetchManifest(token, null);
      await verifier.verify(fetched.signed);
      token.throwIfCancelled();
      final payload = fetched.signed.payload;
      _enforceReleaseAdmission(
        payload,
        <PocketPackage?>[active?.package, lastGood?.package, mountedPackage],
        hasBaseline:
            minimumBuild > 0 ||
            active != null ||
            lastGood != null ||
            mountedPackage != null,
      );
      latestVersion = payload.version;
      latestBuild = payload.build;
      latestVersionId = pocketVersionId(payload);
    }
    return PocketUpdateInspection(
      active: active,
      lastGood: lastGood,
      previous: previous,
      staged: staged,
      latestVersion: latestVersion,
      latestBuild: latestBuild,
      latestVersionId: latestVersionId,
      baselineVersionId:
          mountedPackage?.versionId ?? (lastGood ?? active)?.versionId,
    );
  }

  Future<void> rollback({String? versionId}) =>
      _store.rollback(versionId: versionId, verifier: verifier);

  /// Resets only activation state. Version history and content-addressed
  /// blobs remain available for diagnostics or a later explicit rollback.
  Future<void> resetToEmbedded() => _store.clearActivation();

}
