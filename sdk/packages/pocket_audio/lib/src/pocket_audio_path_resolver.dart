import 'pocket_audio_types.dart';

final class PocketAudioResolvedAsset {
  const PocketAudioResolvedAsset({
    required this.path,
    required this.sourceKind,
  });

  final String path;
  final String sourceKind;
}

abstract final class PocketAudioPathResolver {
  static Map<String, String> validateAssets(Map<String, String> assets) {
    final validated = <String, String>{};
    for (final entry in assets.entries) {
      if (!isSafeRelativePath(entry.key, maxLength: 256) ||
          !isSafeRelativePath(entry.value, maxLength: 512)) {
        throw ArgumentError('invalid audio asset mapping: ${entry.key}');
      }
      validated[entry.key] = entry.value;
    }
    return Map<String, String>.unmodifiable(validated);
  }

  static String? validateAssetPrefix(String? assetPrefix) {
    if (assetPrefix == null) return null;
    if (!assetPrefix.endsWith('/') ||
        !isSafeRelativePath(
          assetPrefix.substring(0, assetPrefix.length - 1),
          maxLength: 511,
        )) {
      throw ArgumentError('invalid audio asset prefix: $assetPrefix');
    }
    return assetPrefix;
  }

  static String? validateLocalAssetRoot(String? root) {
    if (root == null) return null;
    final normalized = _normalizeSlashes(root);
    if (normalized.isEmpty ||
        normalized.contains('\x00') ||
        normalized.contains('://') ||
        _hasTraversalSegment(normalized)) {
      throw ArgumentError('invalid local audio asset root: $root');
    }
    return normalized.length > 1 && normalized.endsWith('/')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  static PocketAudioResolvedAsset? resolve(
    Object? assetKey, {
    required Map<String, String> assets,
    required String? assetPrefix,
    PocketAudioLocalAssetResolver? resolveLocalAssetPath,
    String? localAssetRoot,
  }) {
    if (assetKey is! String || !isSafeRelativePath(assetKey, maxLength: 256)) {
      return null;
    }
    if (resolveLocalAssetPath != null) {
      final candidates = <String>[
        assetKey,
        if (!assetKey.startsWith('assets/')) 'assets/$assetKey',
        if (assetKey.startsWith('assets/'))
          assetKey.substring('assets/'.length),
      ];
      for (final candidate in candidates) {
        if (candidate.isEmpty) continue;
        final rawLocalPath = resolveLocalAssetPath(candidate);
        if (rawLocalPath == null || rawLocalPath.isEmpty) continue;
        final normalized = normalizeSafeLocalFilePath(
          rawLocalPath,
          localAssetRoot: localAssetRoot,
        );
        if (normalized == null) {
          return null;
        }
        return PocketAudioResolvedAsset(path: normalized, sourceKind: 'file');
      }
    }
    // Keep exact host mappings backwards compatible and make them authoritative
    // if a consumer configures both mapping styles.
    final mapped = assets[assetKey];
    if (mapped != null) {
      return PocketAudioResolvedAsset(path: mapped, sourceKind: 'bundle');
    }
    final prefix = assetPrefix;
    if (prefix == null) return null;
    final resolved = '$prefix$assetKey';
    return isSafeRelativePath(resolved, maxLength: 512)
        ? PocketAudioResolvedAsset(path: resolved, sourceKind: 'bundle')
        : null;
  }

  static bool isSafeRelativePath(String path, {required int maxLength}) {
    if (path.isEmpty ||
        path.length > maxLength ||
        !RegExp(r'^[A-Za-z0-9._/-]+$').hasMatch(path) ||
        path.startsWith('/') ||
        path.contains('://')) {
      return false;
    }
    return path
        .split('/')
        .every(
          (segment) => segment.isNotEmpty && segment != '.' && segment != '..',
        );
  }

  static String? normalizeSafeLocalFilePath(
    String path, {
    String? localAssetRoot,
  }) {
    if (path.isEmpty || path.length > 2048 || path.contains('\x00')) {
      return null;
    }
    if (path.contains('://')) {
      return null;
    }
    final normalized = _normalizeSlashes(path);
    if (_hasTraversalSegment(normalized)) {
      return null;
    }
    if (localAssetRoot != null) {
      final prefix = localAssetRoot == '/' ? '/' : '$localAssetRoot/';
      if (normalized != localAssetRoot && !normalized.startsWith(prefix)) {
        return null;
      }
    }
    return normalized;
  }

  static String _normalizeSlashes(String path) =>
      path.replaceAll('\\', '/').replaceAll(RegExp(r'/+'), '/');

  static bool _hasTraversalSegment(String path) =>
      path.split('/').any((segment) => segment == '..');
}
