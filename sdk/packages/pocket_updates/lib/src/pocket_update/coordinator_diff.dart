part of '../pocket_update.dart';

extension _PocketUpdateCoordinatorDiff on PocketUpdateCoordinator {
  _ManifestComponentDiff _computeManifestDiff(
    PocketPackageManifest? baseline,
    PocketPackageManifest candidate,
  ) {
    final entryChanged =
        baseline == null ||
        baseline.entry.sha256 != candidate.entry.sha256 ||
        baseline.entry.size != candidate.entry.size ||
        baseline.entryFormat != candidate.entryFormat ||
        (baseline.runtimeAbi ?? '') != (candidate.runtimeAbi ?? '');
    final workerChanged =
        _canonicalWorker(baseline) != _canonicalWorker(candidate);
    final codeChanged = entryChanged || workerChanged;
    final policyChanged =
        baseline != null &&
        _canonicalGuestPolicy(baseline) != _canonicalGuestPolicy(candidate);
    final pakChanged =
        baseline == null ||
        baseline.pak.sha256 != candidate.pak.sha256 ||
        baseline.pak.size != candidate.pak.size;

    final changedPakEntries = <String>[];
    if (baseline == null) {
      changedPakEntries.addAll(_pakBlobMap(candidate).keys);
    } else if (pakChanged) {
      final basePakBlobs = _pakBlobMap(baseline);
      final nextPakBlobs = _pakBlobMap(candidate);
      if (basePakBlobs.isEmpty && nextPakBlobs.isEmpty) {
        final baseHashes = baseline.pak.parts
            .map((part) => part.sha256)
            .toSet();
        for (final part in candidate.pak.parts) {
          if (!baseHashes.contains(part.sha256)) {
            changedPakEntries.add(part.key ?? 'offset:${part.offset}');
          }
        }
      } else if (basePakBlobs.isEmpty) {
        final baseAlignedParts = baseline.pak.parts
            .where(
              (part) =>
                  part.kind != 'metadata' &&
                  part.offset > 0 &&
                  part.offset % 16 == 0,
            )
            .toList();
        final baseCandidateParts = baseAlignedParts.isNotEmpty
            ? baseAlignedParts
            : baseline.pak.parts;
        final baseCounts = <String, int>{};
        for (final part in baseCandidateParts) {
          final token = '${part.sha256}:${part.size}';
          baseCounts[token] = (baseCounts[token] ?? 0) + 1;
        }
        var unmatchedBase = baseCandidateParts.length;
        final nextKeys = nextPakBlobs.keys.toList()..sort();
        for (final key in nextKeys) {
          final next = nextPakBlobs[key]!;
          final token = '${next.sha256}:${next.size}';
          final remaining = baseCounts[token] ?? 0;
          if (remaining > 0) {
            baseCounts[token] = remaining - 1;
            unmatchedBase -= 1;
          } else {
            changedPakEntries.add(key);
          }
        }
        for (var i = 0; i < unmatchedBase; i++) {
          changedPakEntries.add('legacy-removed#$i');
        }
      } else {
        final allKeys = <String>{
          ...basePakBlobs.keys,
          ...nextPakBlobs.keys,
        }.toList()..sort();
        for (final key in allKeys) {
          final prev = basePakBlobs[key];
          final next = nextPakBlobs[key];
          if (prev == null ||
              next == null ||
              prev.sha256 != next.sha256 ||
              prev.size != next.size ||
              (prev.dtype ?? 0) != (next.dtype ?? 0)) {
            changedPakEntries.add(key);
          }
        }
      }
    }

    final changedAssets = <String>[];
    if (baseline == null) {
      changedAssets.addAll(_looseAssetMap(candidate).keys);
    } else {
      final baseAssets = _looseAssetMap(baseline);
      final nextAssets = _looseAssetMap(candidate);
      final allNames = <String>{...baseAssets.keys, ...nextAssets.keys}.toList()
        ..sort();
      for (final name in allNames) {
        final prev = baseAssets[name];
        final next = nextAssets[name];
        if (prev == null ||
            next == null ||
            prev.sha256 != next.sha256 ||
            prev.size != next.size) {
          changedAssets.add(name);
        }
      }
    }

    final updatedComponents = <String>[
      if (entryChanged) 'code',
      if (workerChanged) 'worker',
      if (policyChanged) 'policy',
      for (final key in changedPakEntries) 'pak:$key',
      for (final name in changedAssets) 'asset:$name',
    ];
    return _ManifestComponentDiff(
      entryChanged: entryChanged,
      workerChanged: workerChanged,
      codeChanged: codeChanged,
      policyChanged: policyChanged,
      pakChanged: pakChanged,
      changedPakEntries: changedPakEntries,
      changedAssets: changedAssets,
      updatedComponents: updatedComponents,
    );
  }

  void _enforceTargetScope({
    required PocketUpdateTarget target,
    required PocketPackageManifest? baseline,
    required PocketPackageManifest candidate,
    required _ManifestComponentDiff diff,
  }) {
    if (target.scope == PocketUpdateScope.all) return;
    if (target.scope == PocketUpdateScope.code) {
      if (diff.changedPakEntries.isNotEmpty ||
          diff.changedAssets.isNotEmpty ||
          (diff.pakChanged && diff.changedPakEntries.isEmpty)) {
        throw const PocketPackageException(
          'code-only update rejected because resource files also changed',
          code: 'update-target-scope',
        );
      }
      return;
    }
    if (target.scope == PocketUpdateScope.resource) {
      final rawTarget = target.resource ?? '';
      final resolved = _resolveResourceTarget(rawTarget, baseline, candidate);
      if (diff.codeChanged) {
        throw PocketPackageException(
          'single-resource update for $rawTarget rejected because code also changed',
          code: 'update-target-scope',
        );
      }
      if (diff.policyChanged) {
        throw PocketPackageException(
          'single-resource update for $rawTarget rejected because guest policy also changed',
          code: 'update-target-scope',
        );
      }
      final unexpectedPak = diff.changedPakEntries.where(
        (key) => !(resolved.isPak && key == resolved.id),
      );
      final unexpectedAssets = diff.changedAssets.where(
        (name) => !(!resolved.isPak && name == resolved.id),
      );
      final unattributedPakChange =
          diff.pakChanged &&
          (!resolved.isPak || !diff.changedPakEntries.contains(resolved.id));
      if (unexpectedPak.isNotEmpty ||
          unexpectedAssets.isNotEmpty ||
          unattributedPakChange) {
        throw PocketPackageException(
          'single-resource update for $rawTarget rejected because other resources also changed',
          code: 'update-target-scope',
        );
      }
    }
  }

}

bool _isDeterministicValidationError(Object error) =>
      error is PocketPackageException &&
      const <String>{
        'bundle-format',
        'bundle-content',
        'manifest-size',
        'manifest-url',
        'manifest-assets',
        'download-hash',
        'download-size',
      }.contains(error.code);


_ResolvedResourceTarget _resolveResourceTarget(
    String raw,
    PocketPackageManifest? baseline,
    PocketPackageManifest candidate,
  ) {
    if (raw.trim().isEmpty) {
      throw const PocketPackageException(
        'resource target name must not be empty',
        code: 'update-resource-missing',
      );
    }
    final candidateAssets = _looseAssetMap(candidate);
    final baselineAssets = baseline == null
        ? const <String, PocketManifestAsset>{}
        : _looseAssetMap(baseline);
    final candidatePak = _pakBlobMap(candidate);
    final baselinePak = baseline == null
        ? const <String, PocketPakPart>{}
        : _pakBlobMap(baseline);

    bool hasAsset(String name) =>
        candidateAssets.containsKey(name) || baselineAssets.containsKey(name);
    bool hasPak(String key) =>
        candidatePak.containsKey(key) || baselinePak.containsKey(key);

    if (raw.startsWith('asset:')) {
      final exact = raw.substring('asset:'.length);
      final name = hasAsset(exact)
          ? exact
          : hasAsset(exact.trim())
          ? exact.trim()
          : exact;
      if (name.trim().isEmpty || !hasAsset(name)) {
        throw PocketPackageException(
          'target asset $name does not exist in manifest',
          code: 'update-resource-missing',
        );
      }
      return _ResolvedResourceTarget(isPak: false, id: name);
    }
    if (raw.startsWith('pak:')) {
      final exact = raw.substring('pak:'.length);
      final key = hasPak(exact)
          ? exact
          : hasPak(exact.trim())
          ? exact.trim()
          : exact;
      if (key.trim().isEmpty || !hasPak(key)) {
        throw PocketPackageException(
          'target PAK entry $key does not exist in manifest',
          code: 'update-resource-missing',
        );
      }
      return _ResolvedResourceTarget(isPak: true, id: key);
    }
    if (hasAsset(raw)) {
      return _ResolvedResourceTarget(isPak: false, id: raw);
    }
    if (hasPak(raw)) {
      return _ResolvedResourceTarget(isPak: true, id: raw);
    }
    final trimmed = raw.trim();
    if (trimmed.startsWith('asset:')) {
      final name = trimmed.substring('asset:'.length);
      if (name.isNotEmpty && hasAsset(name)) {
        return _ResolvedResourceTarget(isPak: false, id: name);
      }
    }
    if (trimmed.startsWith('pak:')) {
      final key = trimmed.substring('pak:'.length);
      if (key.isNotEmpty && hasPak(key)) {
        return _ResolvedResourceTarget(isPak: true, id: key);
      }
    }
    if (hasAsset(trimmed)) {
      return _ResolvedResourceTarget(isPak: false, id: trimmed);
    }
    if (hasPak(trimmed)) {
      return _ResolvedResourceTarget(isPak: true, id: trimmed);
    }
    throw PocketPackageException(
      'target resource $raw was not found in assets or PAK entries',
      code: 'update-resource-missing',
    );
  }

String? _workerPath(PocketPackageManifest? manifest) {
    final bytecode = manifest?.worker?['bytecode'];
    if (bytecode is Map && bytecode['path'] is String) {
      return bytecode['path'] as String;
    }
    return null;
  }

Object? _canonicalizeValue(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, Object?>{
        for (final key in keys)
          if (value[key] != null) key: _canonicalizeValue(value[key]),
      };
    }
    if (value is List) {
      return value.map(_canonicalizeValue).toList(growable: false);
    }
    return value;
  }

String _canonicalWorker(PocketPackageManifest? manifest) {
    final worker = manifest?.worker;
    if (worker == null) return '';
    return jsonEncode(_canonicalizeValue(worker));
  }

String _canonicalGuestPolicy(PocketPackageManifest? manifest) {
    if (manifest == null) return '';
    return jsonEncode(_canonicalizeValue(manifest.guestManifest.toJson()));
  }

Map<String, PocketPakPart> _pakBlobMap(
    PocketPackageManifest manifest,
  ) {
    final result = <String, PocketPakPart>{};
    var unnamedIndex = 0;
    for (final part in manifest.pak.parts) {
      if (part.kind == 'metadata') continue;
      if (part.key != null && part.key!.isNotEmpty) {
        result[part.key!] = part;
      } else if (part.kind == 'blob') {
        result['blob#$unnamedIndex'] = part;
        unnamedIndex += 1;
      }
    }
    return result;
  }

Map<String, PocketManifestAsset> _looseAssetMap(
    PocketPackageManifest manifest,
  ) {
    final workerPath = _workerPath(manifest);
    return <String, PocketManifestAsset>{
      for (final item in manifest.assets.entries)
        if (workerPath == null || item.key != workerPath) item.key: item.value,
    };
  }


void _report(
    PocketUpdateProgressCallback? callback,
    PocketUpdateProgress progress,
  ) => callback?.call(progress);
