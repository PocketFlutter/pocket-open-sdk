part of '../pocket_package.dart';

final class PocketManifestFile {
  const PocketManifestFile({
    required this.sha256,
    required this.size,
    required this.url,
  });

  factory PocketManifestFile.fromJson(Object? value) {
    final json = _object(value, 'manifest file');
    return PocketManifestFile(
      sha256: _hash(json['sha256'], 'files.sha256'),
      size: _int(json['size'], 'files.size'),
      url: _string(json['url'], 'files.url'),
    );
  }

  final String sha256;
  final int size;
  final String url;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sha256': sha256,
    'size': size,
    'url': url,
  };
}

final class PocketManifestEntry {
  const PocketManifestEntry({required this.sha256, required this.size});

  factory PocketManifestEntry.fromJson(Object? value) {
    final json = _object(value, 'manifest entry');
    return PocketManifestEntry(
      sha256: _hash(json['sha256'], 'entry.sha256'),
      size: _int(json['size'], 'entry.size'),
    );
  }

  final String sha256;
  final int size;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sha256': sha256,
    'size': size,
  };
}

final class PocketPakPart {
  const PocketPakPart({
    required this.offset,
    required this.sha256,
    required this.size,
    this.kind,
    this.key,
    this.dtype,
  });

  factory PocketPakPart.fromJson(Object? value) {
    final json = _object(value, 'pak part');
    final rawKind = json['kind'];
    if (rawKind != null && rawKind != 'blob' && rawKind != 'metadata') {
      throw const PocketPackageException(
        'pak.parts.kind must be blob or metadata',
        code: 'manifest-parts',
      );
    }
    final rawKey = json['key'];
    if (rawKey != null) {
      if (rawKey is! String ||
          rawKey.isEmpty ||
          rawKey.trim() != rawKey ||
          _hasControlChars(rawKey) ||
          utf8.encode(rawKey).length > 0xffff) {
        throw const PocketPackageException(
          'pak.parts.key must be a valid non-empty key within 65535 UTF-8 bytes',
          code: 'manifest-parts',
        );
      }
    }
    final rawDtype = json['dtype'];
    int? dtype;
    if (rawDtype != null) {
      dtype = _int(rawDtype, 'pak.parts.dtype');
      if (dtype < 0 || dtype > 0xff) {
        throw const PocketPackageException(
          'pak.parts.dtype must be an integer in 0..255',
          code: 'manifest-parts',
        );
      }
    }
    if (rawKind == 'metadata' && (rawKey != null || dtype != null)) {
      throw const PocketPackageException(
        'metadata pak part must not declare key or dtype',
        code: 'manifest-parts',
      );
    }
    return PocketPakPart(
      offset: _int(json['offset'], 'pak.parts.offset'),
      sha256: _hash(json['sha256'], 'pak.parts.sha256'),
      size: _int(json['size'], 'pak.parts.size'),
      kind: rawKind as String?,
      key: rawKey as String?,
      dtype: dtype,
    );
  }

  final int offset;
  final String sha256;
  final int size;
  final String? kind;
  final String? key;
  final int? dtype;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'offset': offset,
    'sha256': sha256,
    'size': size,
    if (kind != null) 'kind': kind,
    if (key != null) 'key': key,
    if (dtype != null) 'dtype': dtype,
  };
}

final class PocketManifestBundle {
  const PocketManifestBundle({
    required this.format,
    required this.sha256,
    required this.size,
    required this.url,
    this.blobs,
  });

  factory PocketManifestBundle.fromJson(Object? value) {
    final json = _object(value, 'manifest bundle');
    final format = _string(json['format'], 'bundle.format');
    if (format != '7z' && format != 'zip') {
      throw PocketPackageException(
        'unsupported bundle format $format',
        code: 'manifest-bundle',
      );
    }
    final rawBlobs = json['blobs'];
    if (rawBlobs != null && rawBlobs is! List) {
      throw const PocketPackageException(
        'bundle.blobs must be a list of content hashes',
        code: 'manifest-bundle',
      );
    }
    return PocketManifestBundle(
      format: format,
      sha256: _hash(json['sha256'], 'bundle.sha256'),
      size: _int(json['size'], 'bundle.size'),
      url: _string(json['url'], 'bundle.url'),
      blobs: rawBlobs == null
          ? null
          : List<String>.unmodifiable(
              (rawBlobs as List).map((value) => _hash(value, 'bundle.blobs')),
            ),
    );
  }

  final String format;
  final String sha256;
  final int size;
  final String url;

  /// Exact signed contents of a partial base archive. Null means the legacy
  /// archive containing every manifest file. Other files still require hash
  /// verification and complete PAK admission before the guest can execute.
  final List<String>? blobs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'format': format,
    'sha256': sha256,
    'size': size,
    'url': url,
    if (blobs != null) 'blobs': blobs,
  };
}

final class PocketPakManifest {
  const PocketPakManifest({
    required this.sha256,
    required this.size,
    required this.parts,
  });

  factory PocketPakManifest.fromJson(Object? value) {
    final json = _object(value, 'manifest pak');
    final rawParts = json['parts'];
    if (rawParts is! List || rawParts.isEmpty) {
      throw const PocketPackageException(
        'manifest pak.parts must be non-empty',
      );
    }
    return PocketPakManifest(
      sha256: _hash(json['sha256'], 'pak.sha256'),
      size: _int(json['size'], 'pak.size'),
      parts: List<PocketPakPart>.unmodifiable(
        rawParts.map(PocketPakPart.fromJson),
      ),
    );
  }

  final String sha256;
  final int size;
  final List<PocketPakPart> parts;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sha256': sha256,
    'size': size,
    'parts': parts.map((part) => part.toJson()).toList(growable: false),
  };
}

final class PocketManifestAsset {
  const PocketManifestAsset({required this.sha256, required this.size});

  factory PocketManifestAsset.fromJson(Object? value) {
    final json = _object(value, 'manifest asset');
    return PocketManifestAsset(
      sha256: _hash(json['sha256'], 'assets.sha256'),
      size: _int(json['size'], 'assets.size'),
    );
  }

  final String sha256;
  final int size;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'sha256': sha256,
    'size': size,
  };
}

/// Exact JSON payload signed by the Ed25519 envelope.
///
/// `entryFormat` is deliberately part of the signed payload. A bytecode entry
/// is never passed through a UTF-8 source evaluator, and `runtimeAbi` binds it
/// to the host's actual QuickJS build.
final class PocketPackageManifest {
  const PocketPackageManifest({
    required this.schemaVersion,
    required this.appId,
    required this.version,
    required this.build,
    required this.protocol,
    required this.minHostVersion,
    required this.entry,
    required this.pak,
    required this.files,
    this.bundle,
    this.entryFormat = 'bytecode',
    this.runtimeAbi,
    this.signedAt,
    this.assets = const <String, PocketManifestAsset>{},
    this.assetGroups,
    this.guestManifest = const PocketGuestManifest(),
    this.worker,
    this.releaseNotes,
  });

  factory PocketPackageManifest.fromJson(Object? value) {
    final json = _object(value, 'manifest payload');
    final rawFiles = json['files'];
    if (rawFiles is! List || rawFiles.isEmpty) {
      throw const PocketPackageException('manifest files must be non-empty');
    }
    final rawAssets = json['assets'];
    final assets = <String, PocketManifestAsset>{};
    if (rawAssets != null) {
      final map = _object(rawAssets, 'manifest assets');
      for (final item in map.entries) {
        if (item.key.isEmpty)
          throw const PocketPackageException('asset name must not be empty');
        assets[item.key] = PocketManifestAsset.fromJson(item.value);
      }
    }
    Map<String, dynamic>? releaseNotes;
    final rawReleaseNotes = json['releaseNotes'];
    if (rawReleaseNotes != null) {
      if (rawReleaseNotes is! Map) {
        throw const PocketPackageException(
          'releaseNotes must be an object',
          code: 'manifest-release-notes',
        );
      }
      final normalized = Map<String, dynamic>.from(rawReleaseNotes);
      final encodedLen = utf8.encode(jsonEncode(normalized)).length;
      if (encodedLen > 32 * 1024) {
        throw const PocketPackageException(
          'releaseNotes exceeds 32 KiB limit',
          code: 'manifest-release-notes',
        );
      }
      releaseNotes = Map<String, dynamic>.unmodifiable(normalized);
    }
    // Guest declaration is top-level to keep it part of the package contract,
    // while `guest` remains accepted for early development manifests.
    final guestJson = json['guest'] ?? json;
    return PocketPackageManifest(
      schemaVersion: _int(json['schemaVersion'], 'schemaVersion'),
      appId: _string(json['appId'], 'appId'),
      version: _string(json['version'], 'version'),
      build: _int(json['build'], 'build'),
      protocol: _int(json['protocol'], 'protocol'),
      minHostVersion: _int(json['minHostVersion'], 'minHostVersion'),
      entry: PocketManifestEntry.fromJson(json['entry']),
      pak: PocketPakManifest.fromJson(json['pak']),
      files: List<PocketManifestFile>.unmodifiable(
        rawFiles.map(PocketManifestFile.fromJson),
      ),
      bundle: json['bundle'] == null
          ? null
          : PocketManifestBundle.fromJson(json['bundle']),
      entryFormat: json['entryFormat'] is String
          ? json['entryFormat'] as String
          : 'bytecode',
      runtimeAbi: json['runtimeAbi'] is String
          ? json['runtimeAbi'] as String
          : null,
      signedAt:
          json['signedAt'] is num &&
              (json['signedAt'] as num).isFinite &&
              (json['signedAt'] as num) >= 0 &&
              (json['signedAt'] as num) ==
                  (json['signedAt'] as num).truncateToDouble()
          ? (json['signedAt'] as num).toInt()
          : null,
      assets: Map<String, PocketManifestAsset>.unmodifiable(assets),
      assetGroups: json['assetGroups'] == null
          ? null
          : PocketAssetGroupsManifest.fromJson(json['assetGroups']),
      guestManifest: PocketGuestManifest.fromJson(guestJson),
      worker: json['worker'] == null
          ? null
          : Map<String, dynamic>.unmodifiable(
              _object(json['worker'], 'worker descriptor'),
            ),
      releaseNotes: releaseNotes,
    );
  }

  final int schemaVersion;
  final String appId;
  final String version;
  final int build;
  final int protocol;
  final int minHostVersion;
  final PocketManifestEntry entry;
  final String entryFormat;
  final String? runtimeAbi;

  /// Unix seconds recorded by the release tool. Legacy packages omit it and
  /// remain valid only when the old trusted-key mode is in use.
  final int? signedAt;
  final PocketPakManifest pak;
  final List<PocketManifestFile> files;
  final PocketManifestBundle? bundle;
  final Map<String, PocketManifestAsset> assets;
  final PocketAssetGroupsManifest? assetGroups;
  final PocketGuestManifest guestManifest;

  /// Signed worker bytecode/declaration, linked to a verified loose asset.
  final Map<String, dynamic>? worker;

  /// Optional Ed25519-signed structured release summary for guest OTA banners.
  final Map<String, dynamic>? releaseNotes;

  bool get isBytecode =>
      entryFormat == 'quickjs-bytecode' || entryFormat == 'bytecode';

  Map<String, dynamic> toJson() {
    final sortedAssets = <String, dynamic>{};
    for (final name in assets.keys.toList()..sort()) {
      sortedAssets[name] = assets[name]!.toJson();
    }
    return <String, dynamic>{
      'schemaVersion': schemaVersion,
      'appId': appId,
      'version': version,
      'build': build,
      if (signedAt != null) 'signedAt': signedAt,
      'protocol': protocol,
      'minHostVersion': minHostVersion,
      'entry': entry.toJson(),
      'entryFormat': entryFormat,
      if (runtimeAbi != null) 'runtimeAbi': runtimeAbi,
      'pak': pak.toJson(),
      'files': files.map((file) => file.toJson()).toList(growable: false),
      if (bundle != null) 'bundle': bundle!.toJson(),
      if (sortedAssets.isNotEmpty) 'assets': sortedAssets,
      if (assetGroups != null) 'assetGroups': assetGroups!.toJson(),
      ...guestManifest.toJson(),
      if (worker != null) 'worker': worker,
      if (releaseNotes != null) 'releaseNotes': releaseNotes,
    };
  }

  String get contentHash =>
      crypto.sha256.convert(utf8.encode(jsonEncode(toJson()))).toString();

  Map<String, PocketManifestFile> get filesByHash {
    final result = <String, PocketManifestFile>{};
    for (final file in files) {
      final old = result[file.sha256];
      if (old != null && (old.size != file.size || old.url != file.url)) {
        throw PocketPackageException(
          'conflicting file ${file.sha256}',
          code: 'manifest-duplicate',
        );
      }
      result[file.sha256] = file;
    }
    return result;
  }

  void validate({
    required String expectedAppId,
    required int hostVersion,
    int expectedProtocol = 1,
    int maxFileBytes = 256 * 1024 * 1024,
    int maxEntryBytes = 16 * 1024 * 1024,
    int maxPakBytes = 256 * 1024 * 1024,
    int maxTotalBytes = 768 * 1024 * 1024,
  }) {
    if (schemaVersion != 1) {
      throw PocketPackageException(
        'unsupported manifest schemaVersion $schemaVersion',
        code: 'manifest-schema',
      );
    }
    if (appId != expectedAppId) {
      throw PocketPackageException(
        'manifest appId $appId does not match $expectedAppId',
        code: 'manifest-app',
      );
    }
    if (protocol != expectedProtocol) {
      throw PocketPackageException(
        'unsupported package protocol $protocol',
        code: 'manifest-protocol',
      );
    }
    if (minHostVersion > hostVersion) {
      throw PocketPackageException(
        'package needs host version $minHostVersion',
        code: 'host-version',
      );
    }
    if (entryFormat != 'javascript' &&
        entryFormat != 'quickjs-bytecode' &&
        entryFormat != 'bytecode') {
      throw PocketPackageException(
        'unsupported entryFormat $entryFormat',
        code: 'manifest-entry-format',
      );
    }
    if (isBytecode && (runtimeAbi == null || runtimeAbi!.trim().isEmpty)) {
      throw const PocketPackageException(
        'bytecode entry requires runtimeAbi',
        code: 'manifest-runtime-abi',
      );
    }
    final byHash = filesByHash;
    final entryFile = byHash[entry.sha256];
    if (entryFile == null || entryFile.size != entry.size) {
      throw const PocketPackageException(
        'entry must reference a matching files item',
        code: 'manifest-entry',
      );
    }
    if (entry.size > maxFileBytes || entry.size > maxEntryBytes) {
      throw const PocketPackageException(
        'entry exceeds configured size limits',
        code: 'manifest-entry-size',
      );
    }
    if (pak.size > maxPakBytes) {
      throw const PocketPackageException(
        'pak exceeds configured size limit',
        code: 'manifest-size',
      );
    }
    final parts = [...pak.parts]..sort((a, b) => a.offset.compareTo(b.offset));
    final seenPakKeys = <String>{};
    var cursor = 0;
    for (final part in parts) {
      if (part.key != null && !seenPakKeys.add(part.key!)) {
        throw PocketPackageException(
          'duplicate pak part key ${part.key}',
          code: 'manifest-parts',
        );
      }
      if (part.offset != cursor || part.size <= 0 || part.size > maxFileBytes) {
        throw const PocketPackageException(
          'pak parts must be ordered and gap-free',
          code: 'manifest-parts',
        );
      }
      final file = byHash[part.sha256];
      if (file == null || file.size != part.size) {
        throw PocketPackageException(
          'pak part ${part.sha256} is not in files',
          code: 'manifest-parts',
        );
      }
      cursor += part.size;
    }
    if (cursor != pak.size) {
      throw const PocketPackageException(
        'pak parts do not cover pak.size',
        code: 'manifest-parts',
      );
    }
    for (final item in assets.entries) {
      _validateAssetName(item.key);
      final file = byHash[item.value.sha256];
      if (file == null || file.size != item.value.size) {
        throw PocketPackageException(
          'asset ${item.key} is not in files',
          code: 'manifest-assets',
        );
      }
    }
    final descriptor = worker;
    if (descriptor != null) {
      final bytecode = _object(descriptor['bytecode'], 'worker bytecode');
      final name = _string(bytecode['path'], 'worker bytecode path');
      _validateAssetName(name);
      final hash = _string(bytecode['sha256'], 'worker bytecode sha256');
      final bytes = _int(bytecode['bytes'], 'worker bytecode bytes');
      final asset = assets[name];
      final required = descriptor['requiredCaps'];
      final declared = {
        ...guestManifest.requiredCapabilities,
        ...guestManifest.optionalCapabilities,
      };
      if (!isBytecode ||
          descriptor['kind'] != 'quickjs-bytecode' ||
          descriptor['protocolVersion'] != 1 ||
          descriptor['runtimeAbi'] != runtimeAbi ||
          asset == null ||
          asset.sha256 != hash ||
          asset.size != bytes ||
          bytes <= 124 ||
          bytes > 64 * 1024 * 1024 ||
          required is! List ||
          required.any((c) => c is! String || !declared.contains(c)) ||
          !declared.contains('runtime.worker')) {
        throw const PocketPackageException(
          'worker descriptor is not bound to admitted bytecode/assets/capabilities',
          code: 'manifest-worker',
        );
      }
    } else if (guestManifest.requiredCapabilities.contains('runtime.worker')) {
      throw const PocketPackageException(
        'required worker descriptor is missing',
        code: 'manifest-worker',
      );
    }
    assetGroups?.validateAgainstAssets(assets: assets, worker: worker);
    final total = byHash.values.fold<int>(0, (sum, file) => sum + file.size);
    if (total > maxTotalBytes ||
        byHash.values.any(
          (file) => file.size > maxFileBytes || file.url.isEmpty,
        )) {
      throw const PocketPackageException(
        'manifest files exceed configured size limits',
        code: 'manifest-size',
      );
    }
    if (bundle != null) {
      if (bundle!.size <= 0 ||
          bundle!.size > maxTotalBytes ||
          bundle!.url.isEmpty) {
        throw const PocketPackageException(
          'manifest bundle exceeds configured size limits',
          code: 'manifest-size',
        );
      }
      _validateAssetName(bundle!.url);
      final included = bundle!.blobs;
      if (included != null &&
          (included.isEmpty ||
              included.toSet().length != included.length ||
              included.any((hash) => !byHash.containsKey(hash)))) {
        throw const PocketPackageException(
          'bundle.blobs must contain unique declared file hashes',
          code: 'manifest-bundle',
        );
      }
    }
  }
}

final class PocketSignedManifest {
  const PocketSignedManifest({
    required this.keyId,
    required this.payloadBytes,
    required this.signatureBytes,
    required this.payload,
    required this.envelopeBytes,
  });

  factory PocketSignedManifest.fromBytes(Uint8List bytes) {
    final envelope = _object(
      jsonDecode(utf8.decode(bytes)),
      'signed manifest envelope',
    );
    final keyId = _string(envelope['keyId'], 'keyId');
    final payloadText = _string(envelope['payload'], 'payload');
    final signatureText = _string(envelope['signature'], 'signature');
    try {
      final payloadBytes = Uint8List.fromList(base64.decode(payloadText));
      final signatureBytes = Uint8List.fromList(base64.decode(signatureText));
      return PocketSignedManifest(
        keyId: keyId,
        payloadBytes: payloadBytes,
        signatureBytes: signatureBytes,
        payload: PocketPackageManifest.fromJson(
          jsonDecode(utf8.decode(payloadBytes)),
        ),
        envelopeBytes: Uint8List.fromList(bytes),
      );
    } on FormatException catch (error) {
      throw PocketPackageException(
        'invalid signed manifest encoding: $error',
        code: 'manifest-encoding',
      );
    }
  }

  final String keyId;
  final Uint8List payloadBytes;
  final Uint8List signatureBytes;
  final PocketPackageManifest payload;
  final Uint8List envelopeBytes;

  Future<void> verify({required Map<String, List<int>> trustedKeys}) async {
    final keyBytes = trustedKeys[keyId];
    if (keyBytes == null ||
        keyBytes.length != 32 ||
        signatureBytes.length != 64) {
      throw const PocketPackageException(
        'untrusted or malformed Ed25519 key',
        code: 'manifest-signature',
      );
    }
    final valid = await DartEd25519().verify(
      payloadBytes,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(keyBytes, type: KeyPairType.ed25519),
      ),
    );
    if (!valid)
      throw const PocketPackageException(
        'manifest signature is invalid',
        code: 'manifest-signature',
      );
  }
}

