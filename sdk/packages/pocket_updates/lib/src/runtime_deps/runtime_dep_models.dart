import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartEd25519;
import 'package:pocket_flutter/pocket_flutter.dart';

import 'runtime_dep_semver.dart';

/// Official Ed25519 registry public key PEM matching `registry_catalog.ts`.
const String kPocketOfficialRegistryPublicKeyPem =
    '-----BEGIN PUBLIC KEY-----\n'
    'MCowBQYDK2VwAyEA2mNQBcGv9EfJeU2dzwzMHpw7WA5jVql+ltR++GhTXog=\n'
    '-----END PUBLIC KEY-----\n';

final RegExp _sha256HexRe = RegExp(r'^[0-9a-f]{64}$');

final List<int> _ed25519SpkiPrefix = <int>[
  0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
];

/// Topological order of Layer 1 runtime dependencies.
const List<String> kLayer1RuntimePackageOrder = <String>[
  '@pocket/runtime-core',
  '@pocket/ui',
  '@pocket/skins',
  '@pocket/router',
  '@pocket/fast',
  '@pocket/surfaces',
  '@pocket/devtools_ui',
  '@pocket/open-sdk',
  '@pocket/diagnostics',
  '@pocket/sync',
  '@pocket/spine',
  '@pocket/live2d',
  '@pocket/arc',
  '@pocket/liquid_glass',
  '@pocket/looseleaf',
  '@pocket/vn',
];

String packageNameToRuntimeSlug(String packageName) {
  if (packageName == '@pocket/runtime-core') return 'pocket_runtime_core';
  if (!packageName.startsWith('@pocket/')) {
    throw FormatException('Expected @pocket/* package name, got: $packageName');
  }
  return 'pocket_${packageName.substring('@pocket/'.length).replaceAll('-', '_')}';
}

final class PocketRuntimeDepException implements Exception {
  const PocketRuntimeDepException(this.message, {this.code = 'runtime_deps'});

  final String message;
  final String code;

  @override
  String toString() => 'PocketRuntimeDepException($code): $message';
}

final class PocketHostCompatibility {
  const PocketHostCompatibility({
    required this.trackId,
    required this.bytecodeAbi,
    required this.bindingGeneration,
    required this.minHostSdkVersion,
    this.maxHostSdkVersion,
    this.requiredHostCapabilities = const <String>[],
    this.requiredHostPackages = const <String, String>{},
  });

  factory PocketHostCompatibility.fromJson(Map<String, dynamic> json) {
    final capsRaw = json['requiredHostCapabilities'];
    final pkgsRaw = json['requiredHostPackages'];
    return PocketHostCompatibility(
      trackId: _reqString(json['trackId'], 'trackId'),
      bytecodeAbi: _reqString(json['bytecodeAbi'], 'bytecodeAbi'),
      bindingGeneration: _reqInt(json['bindingGeneration'], 'bindingGeneration'),
      minHostSdkVersion: _reqString(
        json['minHostSdkVersion'],
        'minHostSdkVersion',
      ),
      maxHostSdkVersion: json['maxHostSdkVersion'] is String
          ? json['maxHostSdkVersion'] as String
          : null,
      requiredHostCapabilities: capsRaw is List
          ? capsRaw.map((e) => e.toString()).toList(growable: false)
          : const <String>[],
      requiredHostPackages: pkgsRaw is Map
          ? pkgsRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const <String, String>{},
    );
  }

  final String trackId;
  final String bytecodeAbi;
  final int bindingGeneration;
  final String minHostSdkVersion;
  final String? maxHostSdkVersion;
  final List<String> requiredHostCapabilities;
  final Map<String, String> requiredHostPackages;

  /// Enforces all 5 Layer 3-4 compatibility checks against the running mobile host.
  bool isCompatibleWithHost(PocketHostBaselineIdentity host) {
    if (bytecodeAbi != host.bytecodeAbi) return false;
    if (bindingGeneration != host.bindingGeneration) return false;
    try {
      final hostVer = PocketSemver.parse(host.hostSdkVersion);
      if (hostVer.compareTo(PocketSemver.parse(minHostSdkVersion)) < 0) {
        return false;
      }
      if (maxHostSdkVersion != null &&
          hostVer.compareTo(PocketSemver.parse(maxHostSdkVersion!)) > 0) {
        return false;
      }
      for (final cap in requiredHostCapabilities) {
        if (!host.installedCapabilities.contains(cap)) return false;
      }
      for (final entry in requiredHostPackages.entries) {
        final actual = host.installedHostPackages[entry.key];
        if (actual == null ||
            !PocketSemver.satisfiesRange(actual, entry.value)) {
          return false;
        }
      }
    } on FormatException {
      return false;
    }
    return true;
  }
}

final class PocketRuntimeDepArtifact {
  const PocketRuntimeDepArtifact({
    required this.sha256,
    required this.size,
    required this.r2Url,
    required this.githubUrl,
    this.path,
  });

  factory PocketRuntimeDepArtifact.fromJson(Map<String, dynamic> json) {
    final sha256 = _reqString(json['sha256'], 'artifact.sha256').toLowerCase();
    if (!_sha256HexRe.hasMatch(sha256)) {
      throw PocketRuntimeDepException(
        'artifact.sha256 must be a 64-char hex digest: $sha256',
        code: 'index_format',
      );
    }
    final size = _reqInt(json['size'], 'artifact.size');
    if (size <= 0) {
      throw PocketRuntimeDepException(
        'artifact.size must be positive: $size',
        code: 'index_format',
      );
    }
    return PocketRuntimeDepArtifact(
      sha256: sha256,
      size: size,
      r2Url: _reqString(json['r2Url'], 'artifact.r2Url'),
      githubUrl: _reqString(json['githubUrl'], 'artifact.githubUrl'),
      path: json['path'] is String ? json['path'] as String : null,
    );
  }

  final String sha256;
  final int size;
  final String r2Url;
  final String githubUrl;
  final String? path;
}

final class PocketRuntimeDepRelease {
  const PocketRuntimeDepRelease({
    required this.slug,
    required this.packageName,
    required this.version,
    required this.exportsContract,
    this.dependencies = const <String, String>{},
    required this.hostCompatibility,
    required this.runtimeBytecode,
    this.resourcePack,
  });

  factory PocketRuntimeDepRelease.fromJson(Map<String, dynamic> json) {
    final depsRaw = json['dependencies'];
    return PocketRuntimeDepRelease(
      slug: _reqString(json['slug'], 'slug'),
      packageName: _reqString(json['packageName'], 'packageName'),
      version: _reqString(json['version'], 'version'),
      exportsContract: _reqInt(json['exportsContract'], 'exportsContract'),
      dependencies: depsRaw is Map
          ? depsRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
          : const <String, String>{},
      hostCompatibility: PocketHostCompatibility.fromJson(
        _reqMap(json['hostCompatibility'], 'hostCompatibility'),
      ),
      runtimeBytecode: PocketRuntimeDepArtifact.fromJson(
        _reqMap(json['runtimeBytecode'], 'runtimeBytecode'),
      ),
      resourcePack: json['resourcePack'] is Map
          ? PocketRuntimeDepArtifact.fromJson(
              Map<String, dynamic>.from(json['resourcePack'] as Map),
            )
          : null,
    );
  }

  final String slug;
  final String packageName;
  final String version;
  final int exportsContract;
  final Map<String, String> dependencies;
  final PocketHostCompatibility hostCompatibility;
  final PocketRuntimeDepArtifact runtimeBytecode;
  final PocketRuntimeDepArtifact? resourcePack;
}

final class PocketRuntimeDepIndex {
  const PocketRuntimeDepIndex({
    required this.sdkVersion,
    required this.bytecodeAbi,
    required this.releasesByPackage,
  });

  factory PocketRuntimeDepIndex.fromJson(Map<String, dynamic> json) {
    final releasesByPackage = <String, List<PocketRuntimeDepRelease>>{};
    final packagesRaw = json['packages'];
    if (packagesRaw is List) {
      for (final rawPkg in packagesRaw) {
        if (rawPkg is! Map) continue;
        final runtimeReleases = rawPkg['runtimeReleases'];
        if (runtimeReleases is! List) continue;
        for (final rawRel in runtimeReleases) {
          if (rawRel is! Map) continue;
          final release = PocketRuntimeDepRelease.fromJson(
            Map<String, dynamic>.from(rawRel),
          );
          releasesByPackage
              .putIfAbsent(release.packageName, () => <PocketRuntimeDepRelease>[])
              .add(release);
        }
      }
    }
    return PocketRuntimeDepIndex(
      sdkVersion: _reqString(json['sdkVersion'], 'sdkVersion'),
      bytecodeAbi: _reqString(json['bytecodeAbi'], 'bytecodeAbi'),
      releasesByPackage: releasesByPackage,
    );
  }

  final String sdkVersion;
  final String bytecodeAbi;
  final Map<String, List<PocketRuntimeDepRelease>> releasesByPackage;

  static Future<PocketRuntimeDepIndex> verifySignedBytes(
    Uint8List envelopeBytes, {
    String? publicKeyPem,
    List<int>? rawPublicKey,
  }) async {
    late final Map<String, dynamic> envelope;
    try {
      envelope = _reqMap(
        jsonDecode(utf8.decode(envelopeBytes)),
        'signed-index.json',
      );
    } on FormatException catch (error) {
      throw PocketRuntimeDepException(
        'Invalid signed runtime dep index JSON: $error',
        code: 'index_encoding',
      );
    }
    final payloadText = _reqString(envelope['payload'], 'payload');
    final signatureText = _reqString(envelope['signature'], 'signature');
    late final Uint8List payloadBytes;
    late final Uint8List signatureBytes;
    try {
      payloadBytes = Uint8List.fromList(base64.decode(payloadText));
      signatureBytes = Uint8List.fromList(base64.decode(signatureText));
    } on FormatException catch (error) {
      throw PocketRuntimeDepException(
        'Invalid base64 payload or signature: $error',
        code: 'index_encoding',
      );
    }
    if (signatureBytes.length != 64) {
      throw const PocketRuntimeDepException(
        'Registry Ed25519 signature must be 64 bytes',
        code: 'index_signature',
      );
    }
    final keyBytes =
        rawPublicKey ??
        _decodeEd25519PublicKeyPem(
          publicKeyPem ?? kPocketOfficialRegistryPublicKeyPem,
        );
    final valid = await DartEd25519().verify(
      payloadBytes,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(keyBytes, type: KeyPairType.ed25519),
      ),
    );
    if (!valid) {
      throw const PocketRuntimeDepException(
        'Registry Ed25519 signature verification failed',
        code: 'index_signature',
      );
    }
    final payloadJson = _reqMap(
      jsonDecode(utf8.decode(payloadBytes)),
      'index payload',
    );
    return PocketRuntimeDepIndex.fromJson(payloadJson);
  }
}

List<int> _decodeEd25519PublicKeyPem(String pem) {
  final body = pem
      .replaceAll('-----BEGIN PUBLIC KEY-----', '')
      .replaceAll('-----END PUBLIC KEY-----', '')
      .replaceAll(RegExp(r'\s+'), '');
  final der = base64.decode(body);
  if (der.length == 32) return der;
  if (der.length == 44) {
    for (var i = 0; i < _ed25519SpkiPrefix.length; i++) {
      if (der[i] != _ed25519SpkiPrefix[i]) {
        throw const PocketRuntimeDepException(
          'Unsupported SPKI Ed25519 public key header',
          code: 'index_key',
        );
      }
    }
    return der.sublist(12);
  }
  throw const PocketRuntimeDepException(
    'Invalid Ed25519 public key length',
    code: 'index_key',
  );
}

String _reqString(Object? value, String field) {
  if (value is! String || value.trim().isEmpty) {
    throw PocketRuntimeDepException(
      '$field must be a non-empty string',
      code: 'index_format',
    );
  }
  return value.trim();
}

int _reqInt(Object? value, String field) {
  if (value is! int) {
    throw PocketRuntimeDepException(
      '$field must be an integer',
      code: 'index_format',
    );
  }
  return value;
}

Map<String, dynamic> _reqMap(Object? value, String field) {
  if (value is! Map) {
    throw PocketRuntimeDepException(
      '$field must be a JSON object',
      code: 'index_format',
    );
  }
  return Map<String, dynamic>.from(value);
}
