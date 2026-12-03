part of '../pocket_host_config.dart';

Future<PocketHostConfig?> _tryLoadCachedHostConfig(
  Uri source, {
  required Set<String> allowedHttpHosts,
  required Directory trustDirectory,
  required String? requiredRootPayloadSha256,
  required PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final cacheDir = _hostConfigCacheDirectory(trustDirectory);
  if (!await cacheDir.exists()) return null;
  final sourceKey = _hostConfigSourceKey(source);
  final expectedRootHash = requiredRootPayloadSha256?.toLowerCase();
  if (expectedRootHash != null &&
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedRootHash)) {
    return null;
  }
  final file = expectedRootHash != null
      ? _hostConfigRootCacheFile(cacheDir, sourceKey, expectedRootHash)
      : _hostConfigLatestCacheFile(cacheDir, sourceKey);
  return _readCachedHostConfigFile(
    file,
    source: source,
    allowedHttpHosts: allowedHttpHosts,
    trustDirectory: trustDirectory,
    expectedRootHash: expectedRootHash,
    cancellation: cancellation,
  );
}

Future<PocketHostConfig?> _readCachedHostConfigFile(
  File file, {
  required Uri source,
  required Set<String> allowedHttpHosts,
  required Directory trustDirectory,
  required String? expectedRootHash,
  required PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  if (!await file.exists()) return null;
  Map<String, dynamic> envelope;
  try {
    final stat = await file.stat();
    if (stat.size <= 0 || stat.size > _hostCacheMaxFileBytes) {
      await _deleteQuietly(file);
      return null;
    }
    final raw = await _awaitCancellable(file.readAsString(), cancellation);
    cancellation?.throwIfCancelled();
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      await _deleteQuietly(file);
      return null;
    }
    envelope = Map<String, dynamic>.from(decoded);
  } on PocketUpdateCancellation {
    rethrow;
  } on Object {
    await _deleteQuietly(file);
    return null;
  }

  PocketHostConfig loaded;
  try {
    if (envelope['schemaVersion'] != 1 ||
        envelope['kind'] != 'pocket-host-bootstrap-cache') {
      throw const FormatException('Unsupported Pocket host bootstrap cache');
    }
    final cachedSource = _string(envelope, 'source');
    if (cachedSource != _hostConfigSourceKey(source)) {
      throw const FormatException(
        'Pocket host bootstrap cache source mismatch',
      );
    }
    final isIndex = _boolean(envelope, 'isIndex') ?? false;
    final baseUriString = _string(envelope, 'baseUri');
    if (baseUriString == null) {
      throw const FormatException(
        'Pocket host bootstrap cache missing baseUri',
      );
    }
    final baseUri = _resolveSameOriginUri(
      source,
      baseUriString,
      source: source,
      allowedHttpHosts: allowedHttpHosts,
      label: 'Cached Pocket host descriptor',
    );
    final document = _object(envelope['document'], 'document');
    final catalog = <PocketHostCatalogEntry>[];
    PocketHostCatalogEntry? selectedCatalogEntry;
    if (isIndex) {
      final rawCatalog = envelope['catalog'];
      if (rawCatalog is! List || rawCatalog.isEmpty) {
        throw const FormatException(
          'Cached Pocket package index catalog must be a non-empty array',
        );
      }
      for (final raw in rawCatalog) {
        if (raw is! Map) {
          throw const FormatException(
            'Cached Pocket package index entry is invalid',
          );
        }
        final entry = _catalogEntry(
          const <String, dynamic>{},
          Map<String, dynamic>.from(raw),
          source,
          allowedHttpHosts,
        );
        if (!catalog.any(
          (candidate) =>
              candidate.hostConfigUrl == entry.hostConfigUrl &&
              candidate.rootPayloadSha256 == entry.rootPayloadSha256,
        )) {
          catalog.add(entry);
        }
      }
      final rawSelected = _object(
        envelope['selectedCatalogEntry'],
        'selectedCatalogEntry',
      );
      final parsedSelected = _catalogEntry(
        const <String, dynamic>{},
        rawSelected,
        source,
        allowedHttpHosts,
      );
      for (final entry in catalog) {
        if (entry.hostConfigUrl == parsedSelected.hostConfigUrl &&
            entry.rootPayloadSha256?.toLowerCase() ==
                parsedSelected.rootPayloadSha256?.toLowerCase()) {
          selectedCatalogEntry = entry;
          break;
        }
      }
      selectedCatalogEntry ??= parsedSelected;
      if (!catalog.contains(selectedCatalogEntry)) {
        catalog.insert(0, selectedCatalogEntry);
      }
    }
    _verifyHostDescriptorDocument(
      document,
      expectedPayloadSha256:
          expectedRootHash ?? selectedCatalogEntry?.rootPayloadSha256,
    );
    if (expectedRootHash != null &&
        selectedCatalogEntry?.rootPayloadSha256?.toLowerCase() !=
            expectedRootHash) {
      throw const FormatException(
        'Cached Pocket host descriptor root payload hash mismatch',
      );
    }
    await _verifyCachedBootstrapAssets(
      document,
      source: source,
      baseUri: baseUri,
      allowedHttpHosts: allowedHttpHosts,
      cancellation: cancellation,
    );
    cancellation?.throwIfCancelled();
    loaded = PocketHostConfig.fromJson(
      document,
      source: source,
      allowInsecureHttpHosts: allowedHttpHosts,
      catalog: catalog,
      selectedCatalogEntry: selectedCatalogEntry,
      packageIndexSource: isIndex ? source : null,
    );
  } on PocketUpdateCancellation {
    rethrow;
  } on Object {
    await _deleteQuietly(file);
    return null;
  }

  cancellation?.throwIfCancelled();
  await _checkTrustAnchor(
    loaded,
    directory: trustDirectory,
    cancellation: cancellation,
  );
  cancellation?.throwIfCancelled();
  return loaded;
}

Future<void> _verifyCachedBootstrapAssets(
  Map<String, dynamic> document, {
  required Uri source,
  required Uri baseUri,
  required Set<String> allowedHttpHosts,
  required PocketCancellationToken? cancellation,
}) => _processBootstrapAssets(
  document,
  source: source,
  baseUri: baseUri,
  allowedHttpHosts: allowedHttpHosts,
  cancellation: cancellation,
  loadAsset: (spec, {inlineMetadata, inlineManifest}) async {
    String? inlineContent;
    if (spec.name.endsWith('app.bytecode.json')) {
      inlineContent = inlineMetadata;
    } else if (spec.name.endsWith('guest-manifest.json')) {
      inlineContent = inlineManifest;
    } else {
      return null;
    }
    if (inlineContent == null) {
      throw FormatException(
        'Cached bootstrap asset missing content: ${spec.name}',
      );
    }
    final bytes = utf8.encode(inlineContent);
    final actualHash = _bootstrapBytesSha256(bytes);
    if (bytes.length != spec.expectedSize ||
        actualHash.toLowerCase() != spec.expectedHash.toLowerCase()) {
      throw FormatException(
        'Cached bootstrap asset verification failed: ${spec.name}',
      );
    }
    return (inlineContent, bytes.length);
  },
);

Future<void> _persistCachedHostConfig(
  PocketHostConfig config, {
  required _ResolvedHostDocument resolved,
  required Directory trustDirectory,
  required PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final cacheDir = _hostConfigCacheDirectory(trustDirectory);
  final sourceKey = _hostConfigSourceKey(config.source);
  final envelope = <String, dynamic>{
    'schemaVersion': 1,
    'kind': 'pocket-host-bootstrap-cache',
    'source': sourceKey,
    'baseUri': resolved.baseUri.toString(),
    'isIndex': resolved.isIndex,
    'catalog': <Map<String, dynamic>>[
      for (final entry in config.catalog) _catalogEntryToJson(entry),
    ],
    if (config.selectedCatalogEntry != null)
      'selectedCatalogEntry': _catalogEntryToJson(config.selectedCatalogEntry!),
    'document': resolved.document,
  };
  final encoded = jsonEncode(envelope);
  if (utf8.encode(encoded).length > _hostCacheMaxFileBytes) {
    return;
  }
  cancellation?.throwIfCancelled();
  await cacheDir.create(recursive: true);
  cancellation?.throwIfCancelled();
  final rootHash = config.rootPayloadSha256?.toLowerCase();
  if (rootHash != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(rootHash)) {
    final rootFile = _hostConfigRootCacheFile(cacheDir, sourceKey, rootHash);
    await _writeFileAtomically(rootFile, encoded, cancellation: cancellation);
  }
  final isLatestSelection =
      !resolved.isIndex ||
      (config.catalog.isNotEmpty &&
          config.selectedCatalogEntry != null &&
          config.selectedCatalogEntry!.hostConfigUrl ==
              config.catalog.first.hostConfigUrl &&
          config.selectedCatalogEntry!.rootPayloadSha256?.toLowerCase() ==
              config.catalog.first.rootPayloadSha256?.toLowerCase());
  if (isLatestSelection) {
    final latestFile = _hostConfigLatestCacheFile(cacheDir, sourceKey);
    await _writeFileAtomically(latestFile, encoded, cancellation: cancellation);
  }
  await _pruneHostConfigCache(cacheDir, cancellation: cancellation);
}

Map<String, dynamic> _catalogEntryToJson(PocketHostCatalogEntry entry) =>
    <String, dynamic>{
      if (entry.releaseId != null) 'releaseId': entry.releaseId,
      if (entry.packageId != null) 'packageId': entry.packageId,
      if (entry.version != null) 'version': entry.version,
      if (entry.build != null) 'build': entry.build,
      'hostConfigUrl': entry.hostConfigUrl.toString(),
      if (entry.rootPayloadSha256 != null)
        'rootPayloadSha256': entry.rootPayloadSha256,
    };

Directory _hostConfigCacheDirectory(Directory trustDirectory) =>
    Directory('${trustDirectory.path}/pocket-host-cache');

String _hostConfigSourceKey(Uri source) =>
    source.replace(fragment: null).toString();

File _hostConfigLatestCacheFile(Directory cacheDir, String sourceKey) {
  final digest = sha256.convert(utf8.encode('latest\n$sourceKey')).toString();
  return File('${cacheDir.path}/entry_${digest.substring(0, 32)}.json');
}

File _hostConfigRootCacheFile(
  Directory cacheDir,
  String sourceKey,
  String lowercaseRootPayloadSha256,
) {
  final digest = sha256
      .convert(utf8.encode('root\n$sourceKey\n$lowercaseRootPayloadSha256'))
      .toString();
  return File('${cacheDir.path}/entry_${digest.substring(0, 32)}.json');
}

Future<void> _writeFileAtomically(
  File file,
  String contents, {
  required PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final sequence = ++_atomicWriteSequence;
  final temporary = File(
    '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-$sequence',
  );
  try {
    cancellation?.throwIfCancelled();
    await temporary.writeAsString(contents, flush: true);
    cancellation?.throwIfCancelled();
    await temporary.rename(file.path);
  } catch (_) {
    await _deleteQuietly(temporary);
    rethrow;
  }
}

Future<void> _pruneHostConfigCache(
  Directory cacheDir, {
  required PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  try {
    if (!await cacheDir.exists()) return;
    final entries = <(File, DateTime)>[];
    await for (final entity in cacheDir.list(followLinks: false)) {
      cancellation?.throwIfCancelled();
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      if (name.contains('.tmp-')) {
        await _deleteQuietly(entity);
        continue;
      }
      if (!name.startsWith('entry_') || !name.endsWith('.json')) continue;
      final stat = await entity.stat();
      entries.add((entity, stat.modified));
    }
    if (entries.length <= _hostCacheMaxEntries) return;
    entries.sort((a, b) => b.$2.compareTo(a.$2));
    for (final stale in entries.skip(_hostCacheMaxEntries)) {
      cancellation?.throwIfCancelled();
      await _deleteQuietly(stale.$1);
    }
  } on PocketUpdateCancellation {
    rethrow;
  } on Object {
    // Pruning is best-effort maintenance and must not fail a verified load.
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (await file.exists()) await file.delete();
  } on Object {
    // Ignore best-effort cleanup errors.
  }
}

/// Pins the first trust anchor accepted for the caller's exact host URL.
///
/// Policy mode stores the host-owned root anchor and may rotate release keys
/// through the existing signed policy coordinator. Legacy mode stores the
/// release key itself. The URL is the caller-provided scope; no identity or
/// version field from the fetched JSON can create a new trust namespace.
Future<void> _checkTrustAnchor(
  PocketHostConfig config, {
  required Directory directory,
  PocketCancellationToken? cancellation,
}) async {
  cancellation?.throwIfCancelled();
  final updates = config.systemUI.updates;
  if (updates == null || !updates.configured) {
    return;
  }
  final policyMode = updates.trustPolicyConfigured;
  if (!policyMode && (updates.keyId.isEmpty || updates.publicKey.isEmpty)) {
    throw const FormatException(
      'Pocket host update configuration has no initial trust key',
    );
  }
  // Query strings are transport selectors, not trust namespaces. Keep the
  // caller-owned route path (including its host/package branch) while making
  // `?x=...` unable to mint a second anchor for the same host URL.
  final scope = config.source.replace(query: null, fragment: null).toString();
  final file = File('${directory.path}/pocket-host-trust.json');
  Map<String, dynamic> document = <String, dynamic>{
    'schemaVersion': 1,
    'anchors': <String, dynamic>{},
  };
  cancellation?.throwIfCancelled();
  if (await file.exists()) {
    cancellation?.throwIfCancelled();
    final decoded = jsonDecode(await file.readAsString());
    cancellation?.throwIfCancelled();
    if (decoded is! Map || decoded['schemaVersion'] != 1) {
      throw const FormatException('Pocket host trust anchor is invalid');
    }
    final rawAnchors = decoded['anchors'];
    if (rawAnchors is! Map) {
      throw const FormatException('Pocket host trust anchor is invalid');
    }
    document = Map<String, dynamic>.from(decoded);
  }
  final anchors = Map<String, dynamic>.from(document['anchors'] as Map);
  final current = anchors[scope];
  final key = <String, dynamic>{
    'mode': policyMode ? 'policy' : 'release',
    'systemUI': config.systemUI.appId,
    'hostVersion': config.hostVersion,
    if (policyMode) ...<String, String>{
      'rootKeyId': updates.trustRootKeyId!,
      'rootPublicKey': updates.trustRootPublicKey!,
      'policyUrl': updates.trustPolicyUrl!,
    } else ...<String, String>{
      'keyId': updates.keyId,
      'publicKey': updates.publicKey,
    },
  };
  if (current != null) {
    if (current is! Map ||
        current['mode'] != key['mode'] ||
        current['systemUI'] != key['systemUI'] ||
        current['hostVersion'] != key['hostVersion'] ||
        (policyMode
            ? current['rootKeyId'] != key['rootKeyId'] ||
                  current['rootPublicKey'] != key['rootPublicKey'] ||
                  current['policyUrl'] != key['policyUrl']
            : current['keyId'] != key['keyId'] ||
                  current['publicKey'] != key['publicKey'])) {
      throw const FormatException(
        'Pocket host trust anchor changed for the existing host URL',
      );
    }
    return;
  }
  cancellation?.throwIfCancelled();
  anchors[scope] = key;
  document['anchors'] = anchors;
  await directory.create(recursive: true);
  cancellation?.throwIfCancelled();
  final temporary = File(
    '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    cancellation?.throwIfCancelled();
    await temporary.writeAsString(jsonEncode(document), flush: true);
    cancellation?.throwIfCancelled();
    await temporary.rename(file.path);
  } catch (_) {
    if (await temporary.exists()) await temporary.delete();
    rethrow;
  }
}

Future<T> _awaitCancellable<T>(
  Future<T> future,
  PocketCancellationToken? cancellation,
) {
  if (cancellation == null) return future;
  cancellation.throwIfCancelled();
  return Future.any<T>(<Future<T>>[
    future,
    cancellation.whenCancelled.then<T>(
      (_) => throw const PocketUpdateCancellation(),
    ),
  ]);
}

void _checkCancellation(
  PocketCancellationToken? cancellation, {
  void Function()? abortRequest,
}) {
  try {
    cancellation?.throwIfCancelled();
  } on PocketUpdateCancellation {
    abortRequest?.call();
    rethrow;
  }
}

// Keep the worker closure outside HTTP loader contexts: those capture an
// HttpClient, which cannot cross an isolate boundary.
Future<String> _bootstrapBytesSha256InWorker(List<int> bytes) =>
    Isolate.run<String>(() => _bootstrapBytesSha256(bytes));

String _bootstrapBytesSha256(List<int> bytes) =>
    sha256.convert(bytes).toString();

String? _string(Map<String, dynamic> value, String key) {
  final item = value[key];
  return item is String && item.isNotEmpty ? item : null;
}

int? _integer(
  Map<String, dynamic> value,
  String key, {
  required bool required,
}) {
  final item = value[key];
  if (item == null && !required) return null;
  if (item is int) return item;
  if (item is num && item == item.roundToDouble()) return item.toInt();
  throw FormatException('Pocket host config field $key must be an integer');
}

bool? _boolean(Map<String, dynamic> value, String key) {
  final item = value[key];
  if (item == null) return null;
  if (item is bool) return item;
  throw FormatException('Pocket host config field $key must be a boolean');
}

Set<String> _stringSet(dynamic value) {
  if (value == null) return <String>{};
  if (value is String) return value.isEmpty ? <String>{} : <String>{value};
  if (value is! List || value.any((item) => item is! String || item.isEmpty)) {
    throw const FormatException('Pocket host config string list is invalid');
  }
  return value.cast<String>().toSet();
}

Map<String, int> _integerMap(dynamic value) {
  if (value == null) return <String, int>{};
  if (value is! Map)
    throw const FormatException('Pocket host config map is invalid');
  final result = <String, int>{};
  for (final entry in value.entries) {
    final key = entry.key;
    final item = entry.value;
    if (key is! String || item is! int) {
      throw const FormatException('Pocket host config map value is invalid');
    }
    result[key] = item;
  }
  return result;
}

Uri? _uri(dynamic value) => value is String ? Uri.tryParse(value) : null;

Uri _fixedIndexUri(Uri source, String packageId) {
  final segments = source.pathSegments;
  final pocket = segments.indexOf('pocket');
  if (pocket < 0 || segments.length < pocket + 4) {
    throw const FormatException(
      'Pocket host source must be a canonical package index URL',
    );
  }
  final hostVersion = segments[pocket + 1];
  if (hostVersion.isEmpty || segments.last != 'latest.json') {
    throw const FormatException(
      'Pocket host source must end in /pocket/<hostVersion>/<package>/latest.json',
    );
  }
  return source.replace(
    pathSegments: <String>[
      ...segments.take(pocket + 1),
      hostVersion,
      packageId,
      'latest.json',
    ],
    query: null,
    fragment: null,
  );
}

String _stableIndexNamespace(String indexUrl, String appId) {
  final source = Uri.parse(
    indexUrl,
  ).replace(query: null, fragment: null).toString();
  final digest = sha256.convert(utf8.encode('$source\n$appId')).toString();
  return 'host_${digest.substring(0, 24)}';
}

String _origin(Uri uri) =>
    uri.replace(path: '', query: null, fragment: null).toString();

bool _allowHttp(Uri uri, Set<String> allowed) {
  if (uri.scheme != 'http') return false;
  if (uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1') {
    return kDebugMode || allowed.contains(uri.host);
  }
  return allowed.contains(uri.host);
}

PocketHostDebugConfig? _parseDebugConfig(
  Map<String, dynamic> json, {
  required Uri base,
  required Set<String> normalizedAllowedHosts,
}) {
  final rawDebug = json['debug'];
  final debugMap = rawDebug is Map ? Map<String, dynamic>.from(rawDebug) : null;
  final rawCallback =
      (debugMap != null ? _string(debugMap, 'logCallbackUrl') : null) ??
      _string(json, 'POCKET_DEBUG_LOG_CALLBACK_URL');
  Uri? callbackUrl;
  if (rawCallback != null) {
    final parsed = Uri.tryParse(rawCallback.trim());
    if (parsed != null &&
        parsed.hasScheme &&
        (parsed.scheme == 'https' || parsed.scheme == 'http') &&
        parsed.host.isNotEmpty &&
        parsed.userInfo.isEmpty &&
        (parsed.scheme == 'https' ||
            _allowHttp(parsed, normalizedAllowedHosts) ||
            (base.scheme == 'http' &&
                parsed.host.toLowerCase() == base.host.toLowerCase()))) {
      callbackUrl = parsed;
    }
  }
  final rawToken =
      (debugMap != null ? _string(debugMap, 'logToken') : null) ??
      _string(json, 'POCKET_DEBUG_LOG_TOKEN');
  final logToken =
      rawToken != null &&
          rawToken.trim().isNotEmpty &&
          rawToken.trim().length <= 256
      ? rawToken.trim()
      : null;
  final rawProjectId = debugMap != null ? _string(debugMap, 'projectId') : null;
  final projectId =
      rawProjectId != null &&
          rawProjectId.trim().isNotEmpty &&
          rawProjectId.trim().length <= 128
      ? rawProjectId.trim()
      : null;
  if (callbackUrl == null && logToken == null && projectId == null) {
    return null;
  }
  return PocketHostDebugConfig(
    logCallbackUrl: callbackUrl,
    logToken: logToken,
    projectId: projectId,
  );
}
