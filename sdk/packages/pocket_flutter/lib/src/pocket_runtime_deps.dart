import 'package:flutter/foundation.dart';

import 'pocket_host_sdk_identity.dart';

/// Layer 3-4 host baseline identity used to gate Layer 1-2 hot-update packages.
@immutable
final class PocketHostBaselineIdentity {
  const PocketHostBaselineIdentity({
    this.hostSdkVersion = kPocketHostSdkVersion,
    this.bytecodeAbi = kPocketHostBytecodeAbi,
    this.bindingGeneration = 12,
    this.installedCapabilities = const <String>{},
    this.installedHostPackages = kPocketHostPackageVersions,
  });

  final String hostSdkVersion;
  final String bytecodeAbi;
  final int bindingGeneration;
  final Set<String> installedCapabilities;
  final Map<String, String> installedHostPackages;
}

/// Single resolved Layer 1 shared bytecode + optional Layer 2 overlay PAK dependency.
@immutable
final class PocketResolvedRuntimeDep {
  const PocketResolvedRuntimeDep({
    required this.slug,
    required this.packageName,
    required this.version,
    required this.bytecodePath,
    required this.bytecodeSha256,
    this.resourcePakPath,
    this.resourcePakSha256,
    this.fromBaseline = false,
  });

  final String slug;
  final String packageName;
  final String version;
  final String bytecodePath;
  final String bytecodeSha256;
  final String? resourcePakPath;
  final String? resourcePakSha256;
  final bool fromBaseline;
}

/// Topologically ordered set of resolved Layer 1-2 dependencies for a mini-app.
@immutable
final class PocketResolvedRuntimeDeps {
  const PocketResolvedRuntimeDeps({
    this.dependencies = const <PocketResolvedRuntimeDep>[],
  });

  final List<PocketResolvedRuntimeDep> dependencies;

  List<String> get bytecodePaths => dependencies
      .map((dep) => dep.bytecodePath)
      .toList(growable: false);

  List<String> get resourcePakPaths => dependencies
      .map((dep) => dep.resourcePakPath)
      .whereType<String>()
      .toList(growable: false);

  bool get usedHotUpdate => dependencies.any((dep) => !dep.fromBaseline);
}

/// Zero-dependency contract implemented by `pocket_updates` and consumed by
/// `PocketView` and `PocketSystemHost` so all mini-apps share hot-updated
/// Layer 1-2 official dependencies gated to the host's Layer 3-4 baseline.
abstract interface class PocketRuntimeDepResolver {
  Future<PocketResolvedRuntimeDeps> resolveForDependencies(
    Map<String, String> runtimeDependencies, {
    Map<String, String> resourceDependencies = const <String, String>{},
    required PocketHostBaselineIdentity hostBaseline,
    Map<String, String>? versionOverrides,
    bool forceBaselineOnly = false,
  });

  Future<void> reportFailure(
    PocketResolvedRuntimeDeps resolved,
    Object error,
  );
}
