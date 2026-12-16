part of '../pocket_package.dart';

final RegExp _pocketAssetGroupIdPattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$',
);

bool isValidPocketAssetGroupId(String groupId) {
  if (groupId.isEmpty ||
      groupId.length > 128 ||
      groupId.trim() != groupId ||
      _hasControlChars(groupId) ||
      groupId.contains('..')) {
    return false;
  }
  return _pocketAssetGroupIdPattern.hasMatch(groupId);
}

void _validateAssetGroupAssetName(String name, String groupId) {
  if (name.contains('\\')) {
    throw PocketPackageException(
      'assetGroups.groups["$groupId"] asset path must use forward slashes: $name',
      code: 'manifest-asset-groups',
    );
  }
  try {
    _validateAssetName(name);
  } on PocketPackageException {
    throw PocketPackageException(
      'assetGroups.groups["$groupId"] contains unsafe asset path $name',
      code: 'manifest-asset-groups',
    );
  }
  final lower = name.toLowerCase();
  const forbidden = <String>[
    '.so',
    '.dylib',
    '.dll',
    '.framework',
    '.aar',
    '.apk',
    '.ipa',
    '.exe',
    '.node',
  ];
  if (forbidden.any(lower.endsWith)) {
    throw PocketPackageException(
      'assetGroups.groups["$groupId"] cannot reference native code $name',
      code: 'manifest-asset-groups',
    );
  }
}

final class PocketAssetGroupSpec {
  const PocketAssetGroupSpec({
    required this.assets,
    this.deps = const <String>[],
  });

  factory PocketAssetGroupSpec.fromJson(Object? value, {String groupId = ''}) {
    if (value is! Map) {
      throw PocketPackageException(
        'assetGroups.groups["$groupId"] must be an object',
        code: 'manifest-asset-groups',
      );
    }
    for (final key in value.keys) {
      if (key != 'assets' && key != 'deps') {
        throw PocketPackageException(
          'assetGroups.groups["$groupId"] has unsupported field $key',
          code: 'manifest-asset-groups',
        );
      }
    }
    final rawAssets = value['assets'];
    if (rawAssets is! List) {
      throw PocketPackageException(
        'assetGroups.groups["$groupId"].assets must be a list',
        code: 'manifest-asset-groups',
      );
    }
    final seenAssets = <String>{};
    final assets = <String>[];
    for (final item in rawAssets) {
      if (item is! String || item.isEmpty) {
        throw PocketPackageException(
          'assetGroups.groups["$groupId"].assets contains an invalid path',
          code: 'manifest-asset-groups',
        );
      }
      _validateAssetGroupAssetName(item, groupId);
      if (!seenAssets.add(item)) {
        throw PocketPackageException(
          'duplicate asset "$item" in assetGroups.groups["$groupId"]',
          code: 'manifest-asset-groups',
        );
      }
      assets.add(item);
    }

    final deps = <String>[];
    final rawDeps = value['deps'];
    if (rawDeps != null) {
      if (rawDeps is! List) {
        throw PocketPackageException(
          'assetGroups.groups["$groupId"].deps must be a list',
          code: 'manifest-asset-groups',
        );
      }
      final seenDeps = <String>{};
      for (final dep in rawDeps) {
        if (dep is! String || !isValidPocketAssetGroupId(dep)) {
          throw PocketPackageException(
            'assetGroups.groups["$groupId"].deps contains invalid group ID $dep',
            code: 'manifest-asset-groups',
          );
        }
        if (dep == groupId) {
          throw PocketPackageException(
            'asset group "$groupId" cannot depend on itself',
            code: 'manifest-asset-groups',
          );
        }
        if (!seenDeps.add(dep)) {
          throw PocketPackageException(
            'duplicate dep "$dep" in assetGroups.groups["$groupId"]',
            code: 'manifest-asset-groups',
          );
        }
        deps.add(dep);
      }
    }

    return PocketAssetGroupSpec(
      assets: List<String>.unmodifiable(assets),
      deps: List<String>.unmodifiable(deps),
    );
  }

  final List<String> assets;
  final List<String> deps;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'assets': assets,
    if (deps.isNotEmpty) 'deps': deps,
  };
}

final class PocketAssetGroupsManifest {
  const PocketAssetGroupsManifest({
    required this.version,
    required this.boot,
    required this.groups,
  });

  factory PocketAssetGroupsManifest.fromJson(Object? value) {
    if (value is! Map) {
      throw const PocketPackageException(
        'assetGroups must be an object',
        code: 'manifest-asset-groups',
      );
    }
    for (final key in value.keys) {
      if (key != 'version' && key != 'boot' && key != 'groups') {
        throw PocketPackageException(
          'assetGroups contains unsupported field $key',
          code: 'manifest-asset-groups',
        );
      }
    }
    final rawVersion = value['version'];
    if (rawVersion is! int || rawVersion != 1) {
      throw PocketPackageException(
        'assetGroups.version must be 1 (got $rawVersion)',
        code: 'manifest-asset-groups',
      );
    }
    final rawBoot = value['boot'];
    if (rawBoot is! List || rawBoot.isEmpty) {
      throw const PocketPackageException(
        'assetGroups.boot must be a non-empty list of group IDs',
        code: 'manifest-asset-groups',
      );
    }
    final rawGroups = value['groups'];
    if (rawGroups is! Map || rawGroups.isEmpty) {
      throw const PocketPackageException(
        'assetGroups.groups must be a non-empty object',
        code: 'manifest-asset-groups',
      );
    }

    final sortedKeys = <String>[];
    for (final rawKey in rawGroups.keys) {
      if (rawKey is! String || !isValidPocketAssetGroupId(rawKey)) {
        throw PocketPackageException(
          'invalid asset group ID $rawKey',
          code: 'manifest-asset-groups',
        );
      }
      sortedKeys.add(rawKey);
    }
    sortedKeys.sort();

    final groups = <String, PocketAssetGroupSpec>{
      for (final key in sortedKeys)
        key: PocketAssetGroupSpec.fromJson(rawGroups[key], groupId: key),
    };

    final boot = <String>[];
    final seenBoot = <String>{};
    for (final item in rawBoot) {
      if (item is! String || !isValidPocketAssetGroupId(item)) {
        throw PocketPackageException(
          'assetGroups.boot contains invalid group ID $item',
          code: 'manifest-asset-groups',
        );
      }
      if (!seenBoot.add(item)) {
        throw PocketPackageException(
          'duplicate group ID "$item" in assetGroups.boot',
          code: 'manifest-asset-groups',
        );
      }
      if (!groups.containsKey(item)) {
        throw PocketPackageException(
          'assetGroups.boot references unknown group "$item"',
          code: 'manifest-asset-groups',
        );
      }
      boot.add(item);
    }

    for (final entry in groups.entries) {
      for (final dep in entry.value.deps) {
        if (!groups.containsKey(dep)) {
          throw PocketPackageException(
            'assetGroups.groups["${entry.key}"] depends on unknown group "$dep"',
            code: 'manifest-asset-groups',
          );
        }
      }
    }

    final manifest = PocketAssetGroupsManifest(
      version: 1,
      boot: List<String>.unmodifiable(boot),
      groups: Map<String, PocketAssetGroupSpec>.unmodifiable(groups),
    );
    manifest._validateAcyclic();
    return manifest;
  }

  final int version;
  final List<String> boot;
  final Map<String, PocketAssetGroupSpec> groups;

  void _validateAcyclic() {
    if (version != 1) {
      throw PocketPackageException(
        'assetGroups.version must be 1 (got $version)',
        code: 'manifest-asset-groups',
      );
    }
    if (boot.isEmpty || groups.isEmpty) {
      throw const PocketPackageException(
        'assetGroups.boot and assetGroups.groups must be non-empty',
        code: 'manifest-asset-groups',
      );
    }
    final state = <String, int>{}; // 0=unvisited, 1=visiting, 2=visited
    final stack = <String>[];

    void visit(String id) {
      if (!isValidPocketAssetGroupId(id)) {
        throw PocketPackageException(
          'invalid asset group ID $id',
          code: 'manifest-asset-groups',
        );
      }
      final spec = groups[id];
      if (spec == null) {
        throw PocketPackageException(
          'unknown asset group "$id"',
          code: 'manifest-asset-groups',
        );
      }
      final current = state[id] ?? 0;
      if (current == 2) return;
      if (current == 1) {
        final idx = stack.indexOf(id);
        final cycle = <String>[
          ...stack.sublist(idx >= 0 ? idx : 0),
          id,
        ].join(' -> ');
        throw PocketPackageException(
          'circular dependency in assetGroups: $cycle',
          code: 'manifest-asset-groups',
        );
      }
      state[id] = 1;
      stack.add(id);
      for (final dep in spec.deps) {
        if (!groups.containsKey(dep)) {
          throw PocketPackageException(
            'assetGroups.groups["$id"] depends on unknown group "$dep"',
            code: 'manifest-asset-groups',
          );
        }
        visit(dep);
      }
      stack.removeLast();
      state[id] = 2;
    }

    for (final bootId in boot) {
      if (!groups.containsKey(bootId)) {
        throw PocketPackageException(
          'assetGroups.boot references unknown group "$bootId"',
          code: 'manifest-asset-groups',
        );
      }
    }
    for (final groupId in groups.keys) {
      visit(groupId);
    }
  }

  /// Expands [targetGroupIds] and their transitive `deps` in dependency-first
  /// topological order.
  List<String> resolveGroupClosure(Iterable<String> targetGroupIds) {
    final ordered = <String>[];
    final visited = <String>{};
    final visiting = <String>{};

    void dfs(String groupId) {
      if (visited.contains(groupId)) return;
      final spec = groups[groupId];
      if (spec == null) {
        throw PocketPackageException(
          'unknown asset group "$groupId"',
          code: 'manifest-asset-groups',
        );
      }
      if (!visiting.add(groupId)) {
        throw PocketPackageException(
          'circular dependency in assetGroups at "$groupId"',
          code: 'manifest-asset-groups',
        );
      }
      for (final dep in spec.deps) {
        dfs(dep);
      }
      visiting.remove(groupId);
      visited.add(groupId);
      ordered.add(groupId);
    }

    for (final id in targetGroupIds) {
      dfs(id);
    }
    return List<String>.unmodifiable(ordered);
  }

  void validateAgainstAssets({
    required Map<String, PocketManifestAsset> assets,
    required Map<String, dynamic>? worker,
  }) {
    _validateAcyclic();
    for (final entry in groups.entries) {
      final seenAssets = <String>{};
      for (final assetName in entry.value.assets) {
        _validateAssetGroupAssetName(assetName, entry.key);
        if (!seenAssets.add(assetName)) {
          throw PocketPackageException(
            'duplicate asset "$assetName" in assetGroups.groups["${entry.key}"]',
            code: 'manifest-asset-groups',
          );
        }
        if (!assets.containsKey(assetName)) {
          throw PocketPackageException(
            'assetGroups.groups["${entry.key}"] references unknown asset "$assetName"',
            code: 'manifest-asset-groups',
          );
        }
      }
    }

    String? workerPath;
    if (worker != null) {
      final bytecode = worker['bytecode'];
      if (bytecode is Map && bytecode['path'] is String) {
        workerPath = bytecode['path'] as String;
      }
    }
    if (workerPath != null) {
      final bootGroupIds = resolveGroupClosure(boot).toSet();
      final explicitBootAssets = <String>{};
      final nonBootAssets = <String>{};
      for (final entry in groups.entries) {
        final bucket = bootGroupIds.contains(entry.key)
            ? explicitBootAssets
            : nonBootAssets;
        bucket.addAll(entry.value.assets);
      }
      if (nonBootAssets.contains(workerPath) &&
          !explicitBootAssets.contains(workerPath)) {
        throw PocketPackageException(
          'required worker bytecode asset "$workerPath" cannot appear only in non-boot assetGroups',
          code: 'manifest-asset-groups',
        );
      }
    }
  }

  Map<String, dynamic> toJson() {
    final sortedGroups = <String, dynamic>{};
    for (final key in groups.keys.toList()..sort()) {
      sortedGroups[key] = groups[key]!.toJson();
    }
    return <String, dynamic>{
      'version': version,
      'boot': boot,
      'groups': sortedGroups,
    };
  }
}

/// Single source of truth for asset names that MUST be present and verified
/// before staging/admitting a [PocketPackageManifest] for launch.
///
/// When [manifest.assetGroups] is null, every declared asset is required at
/// boot (100% legacy behavior). Otherwise, every asset in the `boot` closure
/// PLUS any declared asset not listed in any non-boot group (safety fallback)
/// is required at boot.
Set<String> requiredBootAssetNames(PocketPackageManifest manifest) {
  final assetGroups = manifest.assetGroups;
  if (assetGroups == null) {
    return Set<String>.unmodifiable(manifest.assets.keys.toSet());
  }
  final bootGroupIds = assetGroups.resolveGroupClosure(assetGroups.boot).toSet();
  final explicitBootAssets = <String>{};
  final nonBootAssets = <String>{};
  for (final entry in assetGroups.groups.entries) {
    final bucket = bootGroupIds.contains(entry.key)
        ? explicitBootAssets
        : nonBootAssets;
    bucket.addAll(entry.value.assets);
  }
  final workerBytecode = manifest.worker?['bytecode'];
  if (workerBytecode is Map && workerBytecode['path'] is String) {
    explicitBootAssets.add(workerBytecode['path'] as String);
  }
  final required = <String>{};
  for (final assetName in manifest.assets.keys) {
    if (explicitBootAssets.contains(assetName) ||
        !nonBootAssets.contains(assetName)) {
      required.add(assetName);
    }
  }
  return Set<String>.unmodifiable(required);
}

/// Loose asset names in [manifest] that are eligible for deferred post-boot
/// download via `ensureReady` / `prefetch`.
Set<String> deferredAssetNames(PocketPackageManifest manifest) {
  if (manifest.assetGroups == null) return const <String>{};
  final bootNames = requiredBootAssetNames(manifest);
  return Set<String>.unmodifiable(<String>{
    for (final name in manifest.assets.keys)
      if (!bootNames.contains(name)) name,
  });
}

/// Single source of truth for content-addressed `files` SHA-256 digests that
/// MUST be downloaded/verified before staging [manifest] for launch.
Set<String> requiredBootFileHashes(PocketPackageManifest manifest) {
  if (manifest.assetGroups == null) {
    return Set<String>.unmodifiable(
      manifest.files.map((file) => file.sha256).toSet(),
    );
  }
  final hashes = <String>{manifest.entry.sha256};
  for (final part in manifest.pak.parts) {
    hashes.add(part.sha256);
  }
  for (final assetName in requiredBootAssetNames(manifest)) {
    final asset = manifest.assets[assetName];
    if (asset != null) hashes.add(asset.sha256);
  }
  return Set<String>.unmodifiable(hashes);
}

/// Same-origin verified manifest URL pair persisted in `artifact-origin.json`
/// inside a staged version directory so reopened sessions (including `indexUrl`
/// configurations) can resolve relative `files[i].url` paths safely.
final class PocketArtifactOrigin {
  const PocketArtifactOrigin({
    required this.originManifestUri,
    required this.artifactManifestUri,
  });

  factory PocketArtifactOrigin.fromJson(Object? value) {
    final json = _object(value, 'artifact origin');
    final rawOrigin = _string(json['originManifestUri'], 'originManifestUri');
    final rawArtifact = _string(
      json['artifactManifestUri'],
      'artifactManifestUri',
    );
    final origin = Uri.tryParse(rawOrigin);
    final artifact = Uri.tryParse(rawArtifact);
    if (origin == null ||
        artifact == null ||
        !origin.hasScheme ||
        origin.host.isEmpty ||
        !artifact.hasScheme ||
        artifact.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        artifact.userInfo.isNotEmpty ||
        origin.hasFragment ||
        artifact.hasFragment ||
        origin.scheme != artifact.scheme ||
        origin.host != artifact.host ||
        origin.port != artifact.port) {
      throw const PocketPackageException(
        'invalid persisted artifact-origin.json',
        code: 'manifest-url',
      );
    }
    return PocketArtifactOrigin(
      originManifestUri: origin,
      artifactManifestUri: artifact,
    );
  }

  final Uri originManifestUri;
  final Uri artifactManifestUri;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': 1,
    'originManifestUri': originManifestUri.toString(),
    'artifactManifestUri': artifactManifestUri.toString(),
  };
}
