import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartEd25519;
import 'package:path/path.dart' as path;
import 'package:pocket_flutter/src/pocket_package.dart'
    show PocketPackageSource;

import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_bridge/src/package_verification_diagnostics.dart';
import 'pocket_trust.dart';

part 'pocket_package/asset_groups_models.dart';
part 'pocket_package/manifest_models.dart';
part 'pocket_package/package_store.dart';
part 'pocket_package/store_asset_groups.dart';
part 'pocket_package/store_lifecycle.dart';
part 'pocket_package/store_versions.dart';
part 'pocket_package/manifest_verifier.dart';
part 'pocket_package/pak_archive.dart';

final class PocketPackage {
  PocketPackage({
    required this.manifest,
    required this.versionId,
    required this.directory,
    Iterable<String>? materializedAssets,
  }) : _materializedAssets = Set<String>.from(
         materializedAssets ??
             (manifest.payload.assetGroups == null
                 ? manifest.payload.assets.keys
                 : requiredBootAssetNames(manifest.payload)),
       );

  final PocketSignedManifest manifest;
  final String versionId;
  final Directory directory;
  final Set<String> _materializedAssets;
  PocketPackageSource? _cachedSource;

  /// Snapshot of declared loose asset names verified and materialized in
  /// `versions/<versionId>/loose-assets/`.
  Set<String> get materializedAssets =>
      Set<String>.unmodifiable(_materializedAssets);

  bool isAssetMaterialized(String name) => _materializedAssets.contains(name);

  bool recordMaterializedAsset(String name) {
    if (!manifest.payload.assets.containsKey(name)) return false;
    final added = _materializedAssets.add(name);
    if (added) _cachedSource = null;
    return added;
  }

  bool recordMaterializedAssets(Iterable<String> names) {
    var changed = false;
    for (final name in names) {
      if (recordMaterializedAsset(name)) changed = true;
    }
    return changed;
  }

  bool unmarkMaterializedAsset(String name) {
    final removed = _materializedAssets.remove(name);
    if (removed) _cachedSource = null;
    return removed;
  }

  void _syncMaterializedAssets(Iterable<String> names) {
    _materializedAssets
      ..clear()
      ..addAll(names.where(manifest.payload.assets.containsKey));
    _cachedSource = null;
  }

  File get entryFile => File(path.join(directory.path, 'entry.js'));
  File get pakFile => File(path.join(directory.path, 'package.pak'));

  /// The renderer's source value object exposes only verified materialized
  /// local asset paths; unmaterialized deferred assets return `null` from
  /// [PocketPackageSource.pathForAsset].
  PocketPackageSource get source =>
      _cachedSource ??= PocketPackageSource(
        entryPath: entryFile.path,
        pakPath: pakFile.path,
        entryFormat: manifest.payload.entryFormat,
        runtimeAbi: manifest.payload.runtimeAbi,
        assetPaths: Map<String, String>.unmodifiable(<String, String>{
          for (final name in manifest.payload.assets.keys)
            if (_materializedAssets.contains(name))
              name: path.join(directory.path, 'loose-assets', name),
        }),
        deferredAssets: Set<String>.unmodifiable(<String>{
          for (final name in manifest.payload.assets.keys)
            if (!_materializedAssets.contains(name)) name,
        }),
        runtimeDependencies:
            manifest.payload.guestManifest.runtimeDependencies,
        resourceDependencies:
            manifest.payload.guestManifest.resourceDependencies,
      );

  Future<PocketPackageArtifact> readArtifact() async {
    final bytes = await entryFile.readAsBytes();
    return PocketPackageArtifact(
      package: this,
      entryBytes: bytes,
      entrySource: manifest.payload.isBytecode ? null : utf8.decode(bytes),
      pakBytes: await pakFile.readAsBytes(),
    );
  }
}

final class PocketPackageArtifact {
  const PocketPackageArtifact({
    required this.package,
    required this.entryBytes,
    required this.entrySource,
    required this.pakBytes,
  });

  final PocketPackage package;
  final Uint8List entryBytes;
  final String? entrySource;
  final Uint8List pakBytes;
}

final class PocketVersionInfo implements PocketAdmittedVersion {
  const PocketVersionInfo({
    required this.package,
    required this.isActive,
    required this.isPrevious,
    required this.isLastGood,
  });

  final PocketPackage package;
  final bool isActive;
  final bool isPrevious;
  final bool isLastGood;

  String get versionId => package.versionId;
  String get version => package.manifest.payload.version;
  int get build => package.manifest.payload.build;
  String get contentHash => package.manifest.payload.contentHash;

  @override
  PocketAdmittedPackage toPrepared({
    required bool needsActivation,
    bool isRollback = false,
  }) => _AdmittedPackageRef(
    package: package,
    needsActivation: needsActivation,
    isRollback: isRollback,
  );

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'versionId': versionId,
    'version': version,
    'build': build,
    'contentHash': contentHash,
    'entryFormat': package.manifest.payload.entryFormat,
    'runtimeAbi': package.manifest.payload.runtimeAbi,
    'active': isActive,
    'previous': isPrevious,
    'lastGood': isLastGood,
    if (package.manifest.payload.releaseNotes != null)
      'releaseNotes': package.manifest.payload.releaseNotes,
  };
}

abstract interface class PocketPackageBackedAdmitted
    implements PocketAdmittedPackage {
  PocketPackage get package;
}

final class _AdmittedPackageRef implements PocketPackageBackedAdmitted {
  const _AdmittedPackageRef({
    required this.package,
    required this.needsActivation,
    this.isRollback = false,
  });

  @override
  final PocketPackage package;
  @override
  final bool needsActivation;
  @override
  final bool isRollback;

  @override
  PocketPackageSource get source => package.source;
  @override
  String get version => package.manifest.payload.version;
  @override
  int get build => package.manifest.payload.build;
  @override
  String get versionId => package.versionId;
  @override
  Uint8List get manifestPayloadBytes => package.manifest.payloadBytes;
  @override
  String get entrySha256 => package.manifest.payload.entry.sha256;
  @override
  int get entrySize => package.manifest.payload.entry.size;
  @override
  Map<String, dynamic>? get worker => package.manifest.payload.worker;
  @override
  PocketGuestManifest get guestManifest =>
      package.manifest.payload.guestManifest;
  @override
  bool get hasAssetGroups => package.manifest.payload.assetGroups != null;

  @override
  Map<String, dynamic> toSummaryJson() => <String, dynamic>{
    'version': version,
    'build': build,
    'needsActivation': needsActivation,
    'deliveryMode': 'granular',
    'scope': 'all',
    'downloadedFiles': 0,
    'reusedFiles': 0,
    'downloadedBytes': 0,
    'reusedBytes': 0,
    'updatedComponents': const <String>[],
    if (package.manifest.payload.releaseNotes != null)
      'releaseNotes': package.manifest.payload.releaseNotes,
  };
}

extension PocketAdmittedPackageUpdates on PocketAdmittedPackage {
  PocketPackage get package {
    final self = this;
    if (self is PocketPackageBackedAdmitted) return self.package;
    throw ArgumentError(
      'Unsupported admitted package implementation: ${self.runtimeType}',
    );
  }
}
