import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartEd25519;
import 'package:path/path.dart' as path;

import 'pocket_trust.dart';

final RegExp _appIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');

/// A single third-party application entry inside a signed [PocketPlatformCatalog].
final class PocketPlatformCatalogEntry {
  const PocketPlatformCatalogEntry({
    required this.appId,
    required this.releaseId,
    required this.buildNo,
    required this.packageDigest,
    required this.packageBaseUrl,
    required this.releaseKeyId,
    required this.abi,
    required this.minBuild,
    required this.capabilityCeiling,
    required this.domains,
    required this.storageQuotaBytes,
    this.trustTier = 'third-party',
    required this.env,
    required this.channel,
  });

  factory PocketPlatformCatalogEntry.fromJson(Object? value) {
    final json = _object(value, 'platform catalog entry');
    final entry = PocketPlatformCatalogEntry(
      appId: _token(json['appId'], 'entry appId'),
      releaseId: _token(json['releaseId'], 'entry releaseId'),
      buildNo: _positiveInt(json['buildNo'], 'entry buildNo'),
      packageDigest: _digest(json['packageDigest'], 'entry packageDigest'),
      packageBaseUrl: _uriString(
        json['packageBaseUrl'],
        'entry packageBaseUrl',
      ),
      releaseKeyId: _token(json['releaseKeyId'], 'entry releaseKeyId'),
      abi: _token(json['abi'], 'entry abi'),
      minBuild: _uint(json['minBuild'], 'entry minBuild'),
      capabilityCeiling: _stringList(
        json['capabilityCeiling'],
        'entry capabilityCeiling',
      ),
      domains: _stringList(json['domains'], 'entry domains'),
      storageQuotaBytes: _uint(
        json['storageQuotaBytes'],
        'entry storageQuotaBytes',
      ),
      trustTier: json['trustTier'] == null
          ? 'third-party'
          : _string(json['trustTier'], 'entry trustTier'),
      env: _token(json['env'], 'entry env'),
      channel: _token(json['channel'], 'entry channel'),
    );
    entry.validate();
    return entry;
  }

  final String appId;
  final String releaseId;
  final int buildNo;
  final String packageDigest;
  final String packageBaseUrl;
  final String releaseKeyId;
  final String abi;
  final int minBuild;
  final List<String> capabilityCeiling;
  final List<String> domains;
  final int storageQuotaBytes;
  final String trustTier;
  final String env;
  final String channel;

  void validate() {
    if (!appId.startsWith('3p.') || !_appIdPattern.hasMatch(appId)) {
      throw PocketTrustException(
        'platform catalog entry appId "$appId" must start with "3p." and match format',
        code: 'platform_catalog_app_id',
      );
    }
    if (releaseId.trim().isEmpty) {
      throw const PocketTrustException(
        'platform catalog entry releaseId must not be empty',
        code: 'platform_catalog_format',
      );
    }
    if (buildNo <= 0) {
      throw const PocketTrustException(
        'platform catalog entry buildNo must be > 0',
        code: 'platform_catalog_format',
      );
    }
    if (!_sha256HexPattern.hasMatch(packageDigest)) {
      throw const PocketTrustException(
        'platform catalog entry packageDigest must be 64 hex chars',
        code: 'platform_catalog_digest',
      );
    }
    final parsedUri = Uri.tryParse(packageBaseUrl);
    if (packageBaseUrl.trim().isEmpty ||
        parsedUri == null ||
        parsedUri.toString().isEmpty) {
      throw const PocketTrustException(
        'platform catalog entry packageBaseUrl must be a non-empty URI',
        code: 'platform_catalog_uri',
      );
    }
    if (releaseKeyId.trim().isEmpty ||
        abi.trim().isEmpty ||
        env.trim().isEmpty ||
        channel.trim().isEmpty) {
      throw const PocketTrustException(
        'platform catalog entry required token fields must not be empty',
        code: 'platform_catalog_format',
      );
    }
    if (minBuild < 0 || storageQuotaBytes < 0) {
      throw const PocketTrustException(
        'platform catalog entry minBuild and storageQuotaBytes must be >= 0',
        code: 'platform_catalog_format',
      );
    }
    if (trustTier != 'third-party') {
      throw PocketTrustException(
        'platform catalog entry trustTier "$trustTier" must be "third-party"',
        code: 'platform_catalog_trust_tier',
      );
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'releaseId': releaseId,
    'buildNo': buildNo,
    'packageDigest': packageDigest.toLowerCase(),
    'packageBaseUrl': packageBaseUrl,
    'releaseKeyId': releaseKeyId,
    'abi': abi,
    'minBuild': minBuild,
    'capabilityCeiling': List<String>.unmodifiable(capabilityCeiling),
    'domains': List<String>.unmodifiable(domains),
    'storageQuotaBytes': storageQuotaBytes,
    'trustTier': trustTier,
    'env': env,
    'channel': channel,
  };
}

/// Signed third-party application catalog payload.
final class PocketPlatformCatalog {
  const PocketPlatformCatalog({
    this.schemaVersion = 1,
    required this.epoch,
    required this.issuedAt,
    required this.applications,
  });

  factory PocketPlatformCatalog.fromJson(Object? value) {
    final json = _object(value, 'platform catalog');
    final schemaVersion = _uint(
      json['schemaVersion'],
      'platform catalog schemaVersion',
    );
    if (schemaVersion != 1) {
      throw PocketTrustException(
        'unsupported platform catalog schemaVersion $schemaVersion',
        code: 'platform_catalog_schema',
      );
    }
    final epoch = _uint(json['epoch'], 'platform catalog epoch');
    final issuedAt = _string(json['issuedAt'], 'platform catalog issuedAt');
    final rawApps = json['applications'];
    if (rawApps is! List) {
      throw const PocketTrustException(
        'platform catalog applications must be a list',
        code: 'platform_catalog_format',
      );
    }
    final entries = <PocketPlatformCatalogEntry>[];
    final seenAppIds = <String>{};
    for (final item in rawApps) {
      final entry = PocketPlatformCatalogEntry.fromJson(item);
      if (!seenAppIds.add(entry.appId)) {
        throw PocketTrustException(
          'duplicate platform catalog appId ${entry.appId}',
          code: 'platform_catalog_duplicate_app',
        );
      }
      entries.add(entry);
    }
    final catalog = PocketPlatformCatalog(
      schemaVersion: schemaVersion,
      epoch: epoch,
      issuedAt: issuedAt,
      applications: List<PocketPlatformCatalogEntry>.unmodifiable(entries),
    );
    catalog.validate();
    return catalog;
  }

  final int schemaVersion;
  final int epoch;
  final String issuedAt;
  final List<PocketPlatformCatalogEntry> applications;

  void validate() {
    if (schemaVersion != 1) {
      throw PocketTrustException(
        'unsupported platform catalog schemaVersion $schemaVersion',
        code: 'platform_catalog_schema',
      );
    }
    if (epoch < 0) {
      throw const PocketTrustException(
        'platform catalog epoch must be >= 0',
        code: 'platform_catalog_epoch',
      );
    }
    if (issuedAt.trim().isEmpty) {
      throw const PocketTrustException(
        'platform catalog issuedAt must not be empty',
        code: 'platform_catalog_format',
      );
    }
    final seenAppIds = <String>{};
    for (final entry in applications) {
      entry.validate();
      if (!seenAppIds.add(entry.appId)) {
        throw PocketTrustException(
          'duplicate platform catalog appId ${entry.appId}',
          code: 'platform_catalog_duplicate_app',
        );
      }
    }
  }

  PocketPlatformCatalogEntry? entryFor(String appId) {
    for (final entry in applications) {
      if (entry.appId == appId) return entry;
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'epoch': epoch,
    'issuedAt': issuedAt,
    'applications': applications
        .map((entry) => entry.toJson())
        .toList(growable: false),
  };
}

/// Signed envelope wrapping a [PocketPlatformCatalog].
///
/// Signature verification always checks [payloadBytes] exactly as decoded from
/// the envelope without re-serializing the parsed JSON map.
final class PocketSignedPlatformCatalog {
  const PocketSignedPlatformCatalog({
    required this.keyId,
    required this.payloadBytes,
    required this.signatureBytes,
    required this.catalog,
    required this.envelopeBytes,
  });

  factory PocketSignedPlatformCatalog.fromBytes(Uint8List bytes) {
    late final Map<String, dynamic> envelope;
    try {
      envelope = _object(
        jsonDecode(utf8.decode(bytes)),
        'signed platform catalog envelope',
      );
    } on FormatException catch (error) {
      throw PocketTrustException(
        'invalid platform catalog envelope: $error',
        code: 'platform_catalog_encoding',
      );
    }
    final keyId = _token(envelope['keyId'], 'platform catalog keyId');
    final payloadText = _string(
      envelope['payload'],
      'platform catalog payload',
    );
    final signatureText = _string(
      envelope['signature'],
      'platform catalog signature',
    );
    try {
      final payloadBytes = Uint8List.fromList(base64.decode(payloadText));
      final signatureBytes = Uint8List.fromList(base64.decode(signatureText));
      final catalog = PocketPlatformCatalog.fromJson(
        jsonDecode(utf8.decode(payloadBytes)),
      );
      return PocketSignedPlatformCatalog(
        keyId: keyId,
        payloadBytes: payloadBytes,
        signatureBytes: signatureBytes,
        catalog: catalog,
        envelopeBytes: Uint8List.fromList(bytes),
      );
    } on FormatException catch (error) {
      throw PocketTrustException(
        'invalid platform catalog encoding: $error',
        code: 'platform_catalog_encoding',
      );
    }
  }

  final String keyId;
  final Uint8List payloadBytes;
  final Uint8List signatureBytes;
  final PocketPlatformCatalog catalog;
  final Uint8List envelopeBytes;

  String get payloadHash => crypto.sha256.convert(payloadBytes).toString();

  Future<PocketPlatformCatalog> verify({
    required PocketTrustPolicy policy,
    String? expectedEnv,
    String? expectedChannel,
    DateTime? now,
  }) => _verifyInternal(
    policy: policy,
    expectedEnv: expectedEnv,
    expectedChannel: expectedChannel,
    now: now,
    enforceEntryPolicy: true,
  );

  Future<PocketPlatformCatalog> _verifyInternal({
    required PocketTrustPolicy policy,
    String? expectedEnv,
    String? expectedChannel,
    DateTime? now,
    required bool enforceEntryPolicy,
  }) async {
    final nowSeconds =
        (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final normalizedEnv = expectedEnv == null
        ? null
        : _policyToken(expectedEnv, 'expectedEnv');
    final normalizedChannel = expectedChannel == null
        ? null
        : _policyToken(expectedChannel, 'expectedChannel');
    catalog.validate();
    _validateCatalogTrustPolicy(policy, nowSeconds);
    if (policy.revokedKeys.contains(keyId)) {
      throw PocketTrustException(
        'platform catalog signing key $keyId is revoked',
        code: 'platform_catalog_key_revoked',
      );
    }
    final matchingKeys = policy.releaseKeys.where((item) => item.keyId == keyId);
    if (matchingKeys.length != 1) {
      throw PocketTrustException(
        'platform catalog signing key $keyId is unknown',
        code: 'platform_catalog_key_unknown',
      );
    }
    final key = matchingKeys.single;
    key.validateStructure();
    if (nowSeconds < key.notBefore || nowSeconds > key.notAfter) {
      throw PocketTrustException(
        'platform catalog signing key $keyId is outside its validity interval',
        code: 'platform_catalog_key_expired',
      );
    }
    final coversWildcard3p =
        key.appScope.contains('*') || key.appScope.contains('3p.*');
    final coversAllEntries =
        catalog.applications.isNotEmpty &&
        catalog.applications.every(
          (entry) => _scopeMatches(key.appScope, entry.appId),
        );
    if (!coversWildcard3p && !coversAllEntries) {
      throw PocketTrustException(
        'platform catalog signing key $keyId scope does not cover 3p.*',
        code: 'platform_catalog_key_scope',
      );
    }
    for (final entry in catalog.applications) {
      if (!entry.appId.startsWith('3p.') ||
          !_scopeMatches(key.appScope, entry.appId)) {
        throw PocketTrustException(
          'platform catalog entry ${entry.appId} is outside key $keyId scope',
          code: 'platform_catalog_key_scope',
        );
      }
    }
    if (signatureBytes.length != 64) {
      throw const PocketTrustException(
        'platform catalog signature must be 64 bytes',
        code: 'platform_catalog_signature',
      );
    }
    final validSignature = await DartEd25519().verify(
      payloadBytes,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(key.publicKey, type: KeyPairType.ed25519),
      ),
    );
    if (!validSignature) {
      throw const PocketTrustException(
        'platform catalog signature verification failed',
        code: 'platform_catalog_signature',
      );
    }
    if (enforceEntryPolicy) {
      for (final entry in catalog.applications) {
        if (normalizedEnv != null && entry.env != normalizedEnv) {
          throw PocketTrustException(
            'platform catalog entry ${entry.appId} env "${entry.env}" does not match expected env "$normalizedEnv"',
            code: 'platform_catalog_conflict',
          );
        }
        if (normalizedChannel != null && entry.channel != normalizedChannel) {
          throw PocketTrustException(
            'platform catalog entry ${entry.appId} channel "${entry.channel}" does not match expected channel "$normalizedChannel"',
            code: 'platform_catalog_conflict',
          );
        }
        if (policy.revokedPackages.contains(entry.packageDigest.toLowerCase())) {
          throw PocketTrustException(
            'platform catalog entry ${entry.appId} package digest is revoked',
            code: 'platform_catalog_package_revoked',
          );
        }
      }
    }
    return catalog;
  }
}

/// Persistent monotonic store for the verified platform catalog and revoked releases.
final class PocketPlatformCatalogStore {
  static final Map<String, Future<void>> _stateLocks = <String, Future<void>>{};

  PocketPlatformCatalogStore(this.directory, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final Directory directory;
  final DateTime Function() _clock;

  File get stateFile =>
      File(path.join(directory.path, 'platform-catalog-state.json'));

  Future<PocketPlatformCatalog> install(
    PocketSignedPlatformCatalog signed,
    PocketTrustPolicy policy, {
    String? expectedEnv,
    String? expectedChannel,
  }) {
    return _withStateLock(() async {
      final verified = await signed.verify(
        policy: policy,
        expectedEnv: expectedEnv,
        expectedChannel: expectedChannel,
        now: _clock(),
      );
      final existing = await _readState();
      if (existing != null && existing.hasCatalog) {
        if (verified.epoch < existing.epoch) {
          throw const PocketTrustException(
            'platform catalog epoch rollback',
            code: 'platform_catalog_epoch_rollback',
          );
        }
        if (verified.epoch == existing.epoch &&
            existing.payloadHash != null &&
            existing.payloadHash != signed.payloadHash) {
          throw const PocketTrustException(
            'different platform catalog payloads share the same epoch',
            code: 'platform_catalog_conflict',
          );
        }
      }
      final nextState = _CatalogStoreState(
        epoch: verified.epoch,
        payloadHash: signed.payloadHash,
        catalog: verified,
        envelopeBytes: signed.envelopeBytes,
        revokedReleases: <String>{...?existing?.revokedReleases},
      );
      await _writeState(nextState);
      return verified;
    });
  }

  Future<PocketPlatformCatalog?> current() {
    return _withStateLock(() async {
      final state = await _readState();
      return state?.catalog;
    });
  }

  /// Returns the persisted catalog only after re-verifying its Ed25519
  /// signature (when envelope bytes are persisted), trust policy validity,
  /// key scope/expiry/revocation, and optional [expectedEnv] / [expectedChannel].
  ///
  /// When [filterMismatchedEntries] is `true`, entries whose `env`/`channel`
  /// or `packageDigest` no longer satisfy [policy] or host channel policy are
  /// filtered from the returned catalog without failing migration hydration.
  Future<PocketPlatformCatalog?> currentVerified(
    PocketTrustPolicy policy, {
    String? expectedEnv,
    String? expectedChannel,
    bool filterMismatchedEntries = false,
    DateTime? now,
  }) {
    return _withStateLock(() async {
      final state = await _readState();
      if (state == null || !state.hasCatalog) return null;
      final effectiveNow = now ?? _clock();
      final PocketPlatformCatalog verified;
      if (state.envelopeBytes != null) {
        final signed = PocketSignedPlatformCatalog.fromBytes(
          state.envelopeBytes!,
        );
        if (signed.catalog.epoch != state.epoch) {
          throw const PocketTrustException(
            'persisted platform catalog epoch mismatch',
            code: 'platform_catalog_state',
          );
        }
        verified = await signed._verifyInternal(
          policy: policy,
          expectedEnv: expectedEnv,
          expectedChannel: expectedChannel,
          now: effectiveNow,
          enforceEntryPolicy: !filterMismatchedEntries,
        );
      } else {
        verified = state.catalog!;
        verified.validate();
        final nowSeconds =
            effectiveNow.toUtc().millisecondsSinceEpoch ~/ 1000;
        _validateCatalogTrustPolicy(policy, nowSeconds);
        for (final entry in verified.applications) {
          if (policy.revokedKeys.contains(entry.releaseKeyId)) {
            throw PocketTrustException(
              'platform catalog signing key ${entry.releaseKeyId} is revoked',
              code: 'platform_catalog_key_revoked',
            );
          }
          final matchingKeys = policy.releaseKeys.where(
            (item) => item.keyId == entry.releaseKeyId,
          );
          if (matchingKeys.length != 1) {
            throw PocketTrustException(
              'platform catalog signing key ${entry.releaseKeyId} is unknown',
              code: 'platform_catalog_key_unknown',
            );
          }
          final key = matchingKeys.single;
          key.validateStructure();
          if (nowSeconds < key.notBefore || nowSeconds > key.notAfter) {
            throw PocketTrustException(
              'platform catalog signing key ${entry.releaseKeyId} is outside its validity interval',
              code: 'platform_catalog_key_expired',
            );
          }
          if (!_scopeMatches(key.appScope, entry.appId)) {
            throw PocketTrustException(
              'platform catalog entry ${entry.appId} is outside key ${entry.releaseKeyId} scope',
              code: 'platform_catalog_key_scope',
            );
          }
        }
      }
      final normalizedEnv = expectedEnv == null
          ? null
          : _policyToken(expectedEnv, 'expectedEnv');
      final normalizedChannel = expectedChannel == null
          ? null
          : _policyToken(expectedChannel, 'expectedChannel');
      final kept = <PocketPlatformCatalogEntry>[];
      for (final entry in verified.applications) {
        if (normalizedEnv != null && entry.env != normalizedEnv) {
          if (!filterMismatchedEntries) {
            throw PocketTrustException(
              'platform catalog entry ${entry.appId} env "${entry.env}" does not match expected env "$normalizedEnv"',
              code: 'platform_catalog_conflict',
            );
          }
          continue;
        }
        if (normalizedChannel != null && entry.channel != normalizedChannel) {
          if (!filterMismatchedEntries) {
            throw PocketTrustException(
              'platform catalog entry ${entry.appId} channel "${entry.channel}" does not match expected channel "$normalizedChannel"',
              code: 'platform_catalog_conflict',
            );
          }
          continue;
        }
        if (policy.revokedPackages.contains(
          entry.packageDigest.toLowerCase(),
        )) {
          if (!filterMismatchedEntries) {
            throw PocketTrustException(
              'platform catalog entry ${entry.appId} package digest is revoked',
              code: 'platform_catalog_package_revoked',
            );
          }
          continue;
        }
        kept.add(entry);
      }
      if (kept.length == verified.applications.length) return verified;
      return PocketPlatformCatalog(
        schemaVersion: verified.schemaVersion,
        epoch: verified.epoch,
        issuedAt: verified.issuedAt,
        applications: List<PocketPlatformCatalogEntry>.unmodifiable(kept),
      );
    });
  }

  Future<int> currentEpoch() {
    return _withStateLock(() async {
      final state = await _readState();
      return state?.epoch ?? 0;
    });
  }

  Future<void> revokeRelease(String releaseId) {
    final normalized = _token(releaseId, 'releaseId');
    return _withStateLock(() async {
      final existing = await _readState();
      final revoked = <String>{...?existing?.revokedReleases, normalized};
      await _writeState(
        _CatalogStoreState(
          epoch: existing?.epoch ?? 0,
          payloadHash: existing?.payloadHash,
          catalog: existing?.catalog,
          envelopeBytes: existing?.envelopeBytes,
          revokedReleases: revoked,
        ),
      );
    });
  }

  Future<Set<String>> revokedReleases() {
    return _withStateLock(() async {
      final state = await _readState();
      return Set<String>.unmodifiable(state?.revokedReleases ?? const <String>{});
    });
  }

  Future<bool> isRevoked(String releaseId) {
    return _withStateLock(() async {
      final state = await _readState();
      return state?.revokedReleases.contains(releaseId) ?? false;
    });
  }

  Future<_CatalogStoreState?> _readState() async {
    if (!await stateFile.exists()) return null;
    try {
      final json = _object(
        jsonDecode(await stateFile.readAsString()),
        'platform catalog state',
      );
      final schemaVersion = _uint(
        json['schemaVersion'],
        'platform catalog state schemaVersion',
      );
      if (schemaVersion != 1) {
        throw const PocketTrustException(
          'unsupported platform catalog state schemaVersion',
          code: 'platform_catalog_state',
        );
      }
      final epoch = _uint(json['epoch'], 'platform catalog state epoch');
      final rawRevoked = json['revokedReleases'];
      if (rawRevoked is! List) {
        throw const PocketTrustException(
          'platform catalog state revokedReleases must be a list',
          code: 'platform_catalog_state',
        );
      }
      final revokedReleases = rawRevoked
          .map((item) => _token(item, 'revokedReleases'))
          .toSet();
      Uint8List? envelopeBytes;
      PocketPlatformCatalog? catalog;
      String? payloadHash = json['payloadHash'] is String
          ? _string(json['payloadHash'], 'platform catalog state payloadHash')
          : null;
      if (json['envelope'] != null) {
        final envelopeText = _string(
          json['envelope'],
          'platform catalog state envelope',
        );
        envelopeBytes = Uint8List.fromList(base64.decode(envelopeText));
        final signed = PocketSignedPlatformCatalog.fromBytes(envelopeBytes);
        catalog = signed.catalog;
        payloadHash ??= signed.payloadHash;
      } else if (json['catalog'] != null) {
        catalog = PocketPlatformCatalog.fromJson(json['catalog']);
      }
      if (catalog != null && catalog.epoch != epoch) {
        throw const PocketTrustException(
          'persisted platform catalog epoch mismatch',
          code: 'platform_catalog_state',
        );
      }
      return _CatalogStoreState(
        epoch: epoch,
        payloadHash: payloadHash,
        catalog: catalog,
        envelopeBytes: envelopeBytes,
        revokedReleases: revokedReleases,
      );
    } on PocketTrustException {
      rethrow;
    } on Object catch (error) {
      throw PocketTrustException(
        'unable to read platform catalog state: $error',
        code: 'platform_catalog_state',
      );
    }
  }

  Future<void> _writeState(_CatalogStoreState state) async {
    await directory.create(recursive: true);
    final json = <String, dynamic>{
      'schemaVersion': 1,
      'epoch': state.epoch,
      if (state.payloadHash != null) 'payloadHash': state.payloadHash,
      if (state.envelopeBytes != null)
        'envelope': base64Encode(state.envelopeBytes!),
      if (state.catalog != null) 'catalog': state.catalog!.toJson(),
      'revokedReleases': state.revokedReleases.toList()..sort(),
    };
    final temporary = File(
      '${stateFile.path}.tmp-${DateTime.now().microsecondsSinceEpoch}',
    );
    await temporary.writeAsString(jsonEncode(json), flush: true);
    try {
      await temporary.rename(stateFile.path);
    } catch (_) {
      if (await stateFile.exists()) await stateFile.delete();
      await temporary.rename(stateFile.path);
    }
  }

  Future<T> _withStateLock<T>(Future<T> Function() action) {
    final lockKey = path.normalize(stateFile.absolute.path);
    final previous = _stateLocks[lockKey] ?? Future<void>.value();
    final release = Completer<void>();
    _stateLocks[lockKey] = release.future;
    final operation = previous.then<T>((_) => Future<T>.sync(action));
    return operation.whenComplete(() {
      if (!release.isCompleted) release.complete();
      if (identical(_stateLocks[lockKey], release.future)) {
        _stateLocks.remove(lockKey);
      }
    });
  }
}

final class _CatalogStoreState {
  const _CatalogStoreState({
    required this.epoch,
    required this.payloadHash,
    required this.catalog,
    required this.envelopeBytes,
    required this.revokedReleases,
  });

  final int epoch;
  final String? payloadHash;
  final PocketPlatformCatalog? catalog;
  final Uint8List? envelopeBytes;
  final Set<String> revokedReleases;

  bool get hasCatalog => catalog != null;
}

void _validateCatalogTrustPolicy(PocketTrustPolicy policy, int nowSeconds) {
  if (policy.schemaVersion != 1) {
    throw PocketTrustException(
      'unsupported trust policy schemaVersion ${policy.schemaVersion}',
      code: 'platform_catalog_policy_schema',
    );
  }
  if (policy.notBefore != null &&
      policy.notAfter != null &&
      policy.notAfter! < policy.notBefore!) {
    throw const PocketTrustException(
      'trust policy validity interval is inverted',
      code: 'platform_catalog_policy_time',
    );
  }
  if (policy.notBefore != null && nowSeconds < policy.notBefore!) {
    throw const PocketTrustException(
      'trust policy is not valid yet',
      code: 'platform_catalog_policy_expired',
    );
  }
  if (policy.notAfter != null && nowSeconds > policy.notAfter!) {
    throw const PocketTrustException(
      'trust policy has expired',
      code: 'platform_catalog_policy_expired',
    );
  }
}

bool _scopeMatches(Iterable<String> scopes, String appId) {
  for (final scope in scopes) {
    if (scope == '*' || scope == appId) return true;
    if (scope.endsWith('.*') &&
        appId.startsWith(scope.substring(0, scope.length - 2)) &&
        appId.length > scope.length - 2 &&
        appId[scope.length - 2] == '.') {
      return true;
    }
  }
  return false;
}

Map<String, dynamic> _object(Object? value, String field) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((key, val) => MapEntry(key.toString(), val));
  }
  throw PocketTrustException(
    '$field must be an object',
    code: 'platform_catalog_format',
  );
}

String _string(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw PocketTrustException(
    '$field must be a non-empty string',
    code: 'platform_catalog_format',
  );
}

String _token(Object? value, String field) {
  final text = _string(value, field);
  if (text.trim() != text ||
      text.contains('/') ||
      text.contains('\\') ||
      text.contains('\u0000')) {
    throw PocketTrustException(
      '$field contains an unsafe token',
      code: 'platform_catalog_format',
    );
  }
  return text;
}

String _policyToken(String value, String field) {
  if (value.isEmpty ||
      value.trim() != value ||
      value.contains('/') ||
      value.contains('\\') ||
      value.contains('\u0000')) {
    throw PocketTrustException(
      '$field contains an invalid policy token',
      code: 'platform_catalog_conflict',
    );
  }
  return value;
}

String _digest(Object? value, String field) {
  final text = _string(value, field);
  if (!_sha256HexPattern.hasMatch(text)) {
    throw PocketTrustException(
      '$field must be a 64-character hex SHA-256 digest',
      code: 'platform_catalog_digest',
    );
  }
  return text.toLowerCase();
}

String _uriString(Object? value, String field) {
  final text = _string(value, field);
  if (text.trim() != text || Uri.tryParse(text) == null) {
    throw PocketTrustException(
      '$field must be a valid non-empty URI',
      code: 'platform_catalog_uri',
    );
  }
  return text;
}

List<String> _stringList(Object? value, String field) {
  if (value is! List) {
    throw PocketTrustException(
      '$field must be a list of strings',
      code: 'platform_catalog_format',
    );
  }
  return List<String>.unmodifiable(
    value.map((item) => _string(item, field)),
  );
}

int _uint(Object? value, String field) {
  if (value is int && value >= 0) return value;
  if (value is num &&
      value.isFinite &&
      value >= 0 &&
      value == value.truncateToDouble()) {
    return value.toInt();
  }
  throw PocketTrustException(
    '$field must be a non-negative integer',
    code: 'platform_catalog_format',
  );
}

int _positiveInt(Object? value, String field) {
  final parsed = _uint(value, field);
  if (parsed <= 0) {
    throw PocketTrustException(
      '$field must be a positive integer',
      code: 'platform_catalog_format',
    );
  }
  return parsed;
}
