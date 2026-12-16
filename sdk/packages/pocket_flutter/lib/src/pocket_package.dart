/// Locations of an already-admitted PocketJS guest package.
///
/// Package download, signatures and update policy belong to the application
/// layer. The renderer only needs these two local files when a host chooses to
/// avoid copying a large PAK through Dart's FFI allocator.
final class PocketPackageSource {
  const PocketPackageSource({
    required this.entryPath,
    required this.pakPath,
    this.entryFormat = 'bytecode',
    this.runtimeAbi,
    this.assetPaths = const <String, String>{},
    this.deferredAssets = const <String>{},
    this.runtimeDependencies = const <String, String>{},
    this.resourceDependencies = const <String, String>{},
  });

  factory PocketPackageSource.fromJson(Object? value) {
    if (value is! Map) {
      throw ArgumentError.value(value, 'value', 'must be a Map');
    }
    final json = value.cast<String, dynamic>();
    return PocketPackageSource(
      entryPath: json['entryPath'] as String? ?? '',
      pakPath: json['pakPath'] as String? ?? '',
      entryFormat: json['entryFormat'] as String? ?? 'bytecode',
      runtimeAbi: json['runtimeAbi'] as String?,
      assetPaths: (json['assetPaths'] as Map?)?.cast<String, dynamic>().map(
            (k, v) => MapEntry(k, v.toString()),
          ) ??
          const <String, String>{},
      deferredAssets: (json['deferredAssets'] as List?)
              ?.map((item) => item.toString())
              .toSet() ??
          const <String>{},
      runtimeDependencies: (json['runtimeDependencies'] as Map?)
              ?.cast<String, dynamic>()
              .map((k, v) => MapEntry(k, v.toString())) ??
          const <String, String>{},
      resourceDependencies: (json['resourceDependencies'] as Map?)
              ?.cast<String, dynamic>()
              .map((k, v) => MapEntry(k, v.toString())) ??
          const <String, String>{},
    );
  }

  final String entryPath;
  final String pakPath;
  final String entryFormat;
  final String? runtimeAbi;

  /// Verified on-disk paths for materialized non-PAK resources. Assets not yet
  /// downloaded in an `assetGroups` package are omitted here until verified.
  final Map<String, String> assetPaths;

  /// Signed loose asset names declared in `assetGroups` that have not yet been
  /// downloaded/materialized onto disk.
  final Set<String> deferredAssets;

  /// Optional declarative Layer 1 shared bytecode dependency constraints.
  final Map<String, String> runtimeDependencies;

  /// Optional declarative Layer 2 shared resource pack constraints.
  final Map<String, String> resourceDependencies;

  String? pathForAsset(String asset) => assetPaths[asset];

  bool isDeferredUnmaterializedAsset(String asset) {
    if (asset.isEmpty || deferredAssets.isEmpty) return false;
    if (deferredAssets.contains(asset)) return true;
    if (!asset.startsWith('assets/') && deferredAssets.contains('assets/$asset')) {
      return true;
    }
    if (asset.startsWith('assets/') &&
        deferredAssets.contains(asset.substring('assets/'.length))) {
      return true;
    }
    return false;
  }
}

typedef PocketPackageManifest = PocketPackageSource;
