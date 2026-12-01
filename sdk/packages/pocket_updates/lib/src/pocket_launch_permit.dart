import 'dart:convert';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartEd25519;

import 'pocket_trust.dart';

final RegExp _sha256HexPattern = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _thirdPartyAppIdPattern = RegExp(
  r'^3p\.[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
);

/// Short-lived online launch permit authorizing a specific package release.
final class PocketLaunchPermit {
  const PocketLaunchPermit({
    required this.appId,
    required this.releaseId,
    required this.packageDigest,
    required this.env,
    required this.channel,
    required this.sessionNonce,
    required this.notBefore,
    required this.notAfter,
    required this.policyEpoch,
  });

  /// Generates a fresh, cryptographically random per-host-session challenge
  /// token suitable for binding [sessionNonce] to a single host session.
  static String generateSessionNonce([Random? random]) {
    final rng = random ?? Random.secure();
    final buffer = StringBuffer('phs_');
    for (var i = 0; i < 16; i++) {
      buffer.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  factory PocketLaunchPermit.fromJson(Object? value) {
    final json = _object(value, 'launch permit');
    final permit = PocketLaunchPermit(
      appId: _token(json['appId'], 'launch permit appId'),
      releaseId: _token(json['releaseId'], 'launch permit releaseId'),
      packageDigest: _digest(
        json['packageDigest'],
        'launch permit packageDigest',
      ),
      env: _token(json['env'], 'launch permit env'),
      channel: _token(json['channel'], 'launch permit channel'),
      sessionNonce: _token(json['sessionNonce'], 'launch permit sessionNonce'),
      notBefore: _uint(json['notBefore'], 'launch permit notBefore'),
      notAfter: _uint(json['notAfter'], 'launch permit notAfter'),
      policyEpoch: _uint(json['policyEpoch'], 'launch permit policyEpoch'),
    );
    permit.validate();
    return permit;
  }

  final String appId;
  final String releaseId;
  final String packageDigest;
  final String env;
  final String channel;
  final String sessionNonce;
  final int notBefore;
  final int notAfter;
  final int policyEpoch;

  /// Whether [instant] falls within the inclusive `[notBefore, notAfter]`
  /// validity window of this launch permit.
  bool isValidAt(DateTime instant) {
    final nowSeconds = instant.toUtc().millisecondsSinceEpoch ~/ 1000;
    return nowSeconds >= notBefore && nowSeconds <= notAfter;
  }

  void validate() {
    if (appId.trim().isEmpty ||
        releaseId.trim().isEmpty ||
        env.trim().isEmpty ||
        channel.trim().isEmpty ||
        sessionNonce.trim().isEmpty) {
      throw const PocketTrustException(
        'launch permit fields must not be empty',
        code: 'launch_permit_invalid',
      );
    }
    if (!_thirdPartyAppIdPattern.hasMatch(appId)) {
      throw PocketTrustException(
        'launch permit appId "$appId" must match 3p.* format',
        code: 'launch_permit_invalid',
      );
    }
    if (!_sha256HexPattern.hasMatch(packageDigest)) {
      throw const PocketTrustException(
        'launch permit packageDigest must be 64 hex chars',
        code: 'launch_permit_invalid',
      );
    }
    if (notBefore < 0 || notAfter < 0 || notAfter < notBefore) {
      throw const PocketTrustException(
        'launch permit validity interval is invalid',
        code: 'launch_permit_invalid',
      );
    }
    if (policyEpoch < 0) {
      throw const PocketTrustException(
        'launch permit policyEpoch must be >= 0',
        code: 'launch_permit_invalid',
      );
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'appId': appId,
    'releaseId': releaseId,
    'packageDigest': packageDigest.toLowerCase(),
    'env': env,
    'channel': channel,
    'sessionNonce': sessionNonce,
    'notBefore': notBefore,
    'notAfter': notAfter,
    'policyEpoch': policyEpoch,
  };
}

/// Signed envelope wrapping a [PocketLaunchPermit].
///
/// The Ed25519 signature is verified over the exact [payloadBytes] received in
/// the envelope.
final class PocketSignedLaunchPermit {
  const PocketSignedLaunchPermit({
    required this.keyId,
    required this.payloadBytes,
    required this.signatureBytes,
    required this.permit,
    required this.envelopeBytes,
  });

  factory PocketSignedLaunchPermit.fromBytes(Uint8List bytes) {
    late final Map<String, dynamic> envelope;
    try {
      envelope = _object(
        jsonDecode(utf8.decode(bytes)),
        'signed launch permit envelope',
      );
    } on FormatException catch (error) {
      throw PocketTrustException(
        'invalid launch permit envelope: $error',
        code: 'launch_permit_invalid',
      );
    }
    final keyId = _token(envelope['keyId'], 'launch permit keyId');
    final payloadText = _string(envelope['payload'], 'launch permit payload');
    final signatureText = _string(
      envelope['signature'],
      'launch permit signature',
    );
    try {
      final payloadBytes = Uint8List.fromList(base64.decode(payloadText));
      final signatureBytes = Uint8List.fromList(base64.decode(signatureText));
      final permit = PocketLaunchPermit.fromJson(
        jsonDecode(utf8.decode(payloadBytes)),
      );
      return PocketSignedLaunchPermit(
        keyId: keyId,
        payloadBytes: payloadBytes,
        signatureBytes: signatureBytes,
        permit: permit,
        envelopeBytes: Uint8List.fromList(bytes),
      );
    } on FormatException catch (error) {
      throw PocketTrustException(
        'invalid launch permit encoding: $error',
        code: 'launch_permit_invalid',
      );
    }
  }

  final String keyId;
  final Uint8List payloadBytes;
  final Uint8List signatureBytes;
  final PocketLaunchPermit permit;
  final Uint8List envelopeBytes;

  Future<PocketLaunchPermit> verify({
    required PocketTrustPolicy policy,
    required String expectedAppId,
    required String expectedPackageDigest,
    required int minPolicyEpoch,
    String? expectedSessionNonce,
    String? expectedEnv,
    String? expectedChannel,
    DateTime? now,
  }) async {
    final nowSeconds =
        (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000;
    final normalizedSessionNonce = expectedSessionNonce == null
        ? null
        : _token(expectedSessionNonce, 'expectedSessionNonce');
    final normalizedEnv = expectedEnv == null
        ? null
        : _token(expectedEnv, 'expectedEnv');
    final normalizedChannel = expectedChannel == null
        ? null
        : _token(expectedChannel, 'expectedChannel');
    try {
      permit.validate();
    } on PocketTrustException {
      throw const PocketTrustException(
        'launch permit structure is invalid',
        code: 'launch_permit_invalid',
      );
    }

    if (policy.revokedKeys.contains(keyId)) {
      throw PocketTrustException(
        'launch permit signing key $keyId is revoked',
        code: 'launch_permit_invalid',
      );
    }
    final matchingKeys = policy.releaseKeys.where((item) => item.keyId == keyId);
    if (matchingKeys.length != 1) {
      throw PocketTrustException(
        'launch permit signing key $keyId is unknown',
        code: 'launch_permit_invalid',
      );
    }
    final key = matchingKeys.single;
    try {
      key.validateStructure();
    } on PocketTrustException {
      throw const PocketTrustException(
        'launch permit signing key structure is invalid',
        code: 'launch_permit_invalid',
      );
    }
    if (nowSeconds < key.notBefore || nowSeconds > key.notAfter) {
      throw PocketTrustException(
        'launch permit signing key $keyId is outside its validity interval',
        code: 'launch_permit_invalid',
      );
    }
    if (policy.notBefore != null && nowSeconds < policy.notBefore!) {
      throw const PocketTrustException(
        'trust policy is not valid yet',
        code: 'launch_permit_invalid',
      );
    }
    if (policy.notAfter != null && nowSeconds > policy.notAfter!) {
      throw const PocketTrustException(
        'trust policy has expired',
        code: 'launch_permit_invalid',
      );
    }
    if (permit.appId != expectedAppId ||
        !_scopeMatches(key.appScope, expectedAppId)) {
      throw PocketTrustException(
        'launch permit appId or key scope does not match $expectedAppId',
        code: 'launch_permit_invalid',
      );
    }
    if (signatureBytes.length != 64) {
      throw const PocketTrustException(
        'launch permit signature must be 64 bytes',
        code: 'launch_permit_invalid',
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
        'launch permit signature is invalid',
        code: 'launch_permit_invalid',
      );
    }
    if (normalizedEnv != null && permit.env != normalizedEnv) {
      throw PocketTrustException(
        'launch permit env "${permit.env}" does not match expected env "$normalizedEnv"',
        code: 'launch_permit_invalid',
      );
    }
    if (normalizedChannel != null && permit.channel != normalizedChannel) {
      throw PocketTrustException(
        'launch permit channel "${permit.channel}" does not match expected channel "$normalizedChannel"',
        code: 'launch_permit_invalid',
      );
    }
    if (normalizedSessionNonce != null &&
        permit.sessionNonce != normalizedSessionNonce) {
      throw const PocketTrustException(
        'launch permit sessionNonce does not match active host session challenge',
        code: 'launch_permit_invalid',
      );
    }
    if (nowSeconds < permit.notBefore || nowSeconds > permit.notAfter) {
      throw const PocketTrustException(
        'launch permit has expired or is not valid yet',
        code: 'launch_permit_expired',
      );
    }
    if (permit.packageDigest.toLowerCase() !=
        expectedPackageDigest.toLowerCase()) {
      throw const PocketTrustException(
        'launch permit packageDigest does not match expected package digest',
        code: 'launch_permit_digest_mismatch',
      );
    }
    if (permit.policyEpoch < minPolicyEpoch) {
      throw PocketTrustException(
        'launch permit policyEpoch ${permit.policyEpoch} is older than $minPolicyEpoch',
        code: 'launch_permit_epoch_stale',
      );
    }
    if (policy.revokedPackages.contains(permit.packageDigest.toLowerCase())) {
      throw const PocketTrustException(
        'launch permit package digest is revoked',
        code: 'launch_permit_invalid',
      );
    }
    return permit;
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
    code: 'launch_permit_invalid',
  );
}

String _string(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw PocketTrustException(
    '$field must be a non-empty string',
    code: 'launch_permit_invalid',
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
      code: 'launch_permit_invalid',
    );
  }
  return text;
}

String _digest(Object? value, String field) {
  final text = _string(value, field);
  if (!_sha256HexPattern.hasMatch(text)) {
    throw PocketTrustException(
      '$field must be a 64-character hex SHA-256 digest',
      code: 'launch_permit_invalid',
    );
  }
  return text.toLowerCase();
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
    code: 'launch_permit_invalid',
  );
}
