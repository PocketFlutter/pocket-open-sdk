import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as path;
import 'package:pocket_flutter/pocket_flutter.dart';

import 'runtime_dep_models.dart';
import 'runtime_dep_semver.dart';

final class PocketInstalledRuntimeDepRecord {
  const PocketInstalledRuntimeDepRecord({
    required this.slug,
    required this.packageName,
    required this.version,
    required this.bytecodeSha256,
    this.resourcePakSha256,
    required this.hostCompatibility,
    this.fromBaseline = false,
  });

  factory PocketInstalledRuntimeDepRecord.fromJson(Map<String, dynamic> json) {
    return PocketInstalledRuntimeDepRecord(
      slug: json['slug'] as String,
      packageName: json['packageName'] as String,
      version: json['version'] as String,
      bytecodeSha256: json['bytecodeSha256'] as String,
      resourcePakSha256: json['resourcePakSha256'] as String?,
      hostCompatibility: PocketHostCompatibility.fromJson(
        Map<String, dynamic>.from(json['hostCompatibility'] as Map),
      ),
      fromBaseline: json['fromBaseline'] == true,
    );
  }

  final String slug;
  final String packageName;
  final String version;
  final String bytecodeSha256;
  final String? resourcePakSha256;
  final PocketHostCompatibility hostCompatibility;
  final bool fromBaseline;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'slug': slug,
    'packageName': packageName,
    'version': version,
    'bytecodeSha256': bytecodeSha256,
    if (resourcePakSha256 != null) 'resourcePakSha256': resourcePakSha256,
    'hostCompatibility': <String, dynamic>{
      'trackId': hostCompatibility.trackId,
      'bytecodeAbi': hostCompatibility.bytecodeAbi,
      'bindingGeneration': hostCompatibility.bindingGeneration,
      'minHostSdkVersion': hostCompatibility.minHostSdkVersion,
      if (hostCompatibility.maxHostSdkVersion != null)
        'maxHostSdkVersion': hostCompatibility.maxHostSdkVersion,
      'requiredHostCapabilities': hostCompatibility.requiredHostCapabilities,
      'requiredHostPackages': hostCompatibility.requiredHostPackages,
    },
    'fromBaseline': fromBaseline,
  };
}

/// Content-addressed local storage (`_blobs/<sha256>`), `lastGood` ledger,
/// persistent quarantine list, and bundled baseline registration.
final class PocketRuntimeDepStore {
  PocketRuntimeDepStore({required this.rootDir});

  final Directory rootDir;

  Directory get _blobsDir => Directory(path.join(rootDir.path, '_blobs'));
  File get _stateFile => File(path.join(rootDir.path, 'state.json'));
  File get _quarantineFile => File(path.join(rootDir.path, 'quarantine.json'));
  File get _signedIndexFile =>
      File(path.join(rootDir.path, 'signed-index.json'));

  final Map<String, List<PocketInstalledRuntimeDepRecord>> _baselines =
      <String, List<PocketInstalledRuntimeDepRecord>>{};

  static final RegExp _sha256HexRe = RegExp(r'^[0-9a-f]{64}$');

  String blobPath(String sha256) {
    final normalized = sha256.trim().toLowerCase();
    if (!_sha256HexRe.hasMatch(normalized)) {
      throw PocketRuntimeDepException(
        'Invalid blob sha256: $sha256',
        code: 'blob_sha256',
      );
    }
    return path.join(_blobsDir.path, normalized);
  }

  Future<void> writeVerifiedBlob(
    Uint8List bytes, {
    required String expectedSha256,
  }) async {
    final actualSha = crypto.sha256.convert(bytes).toString().toLowerCase();
    if (actualSha != expectedSha256.toLowerCase()) {
      throw PocketRuntimeDepException(
        'Runtime dep blob sha256 mismatch: expected=$expectedSha256 actual=$actualSha',
        code: 'blob_sha256',
      );
    }
    await _blobsDir.create(recursive: true);
    final dest = File(blobPath(expectedSha256));
    if (await dest.exists() && await dest.length() == bytes.length) return;
    final tmp = File(
      '${dest.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(dest.path);
  }

  Future<bool> hasVerifiedBlob(String sha256, {int? expectedSize}) async {
    final file = File(blobPath(sha256));
    if (!await file.exists()) return false;
    if (expectedSize != null && await file.length() != expectedSize) {
      return false;
    }
    final bytes = await file.readAsBytes();
    final actual = crypto.sha256.convert(bytes).toString().toLowerCase();
    return actual == sha256.toLowerCase();
  }

  Future<void> registerBaseline({
    required String packageName,
    required String version,
    required Uint8List bytecodeBytes,
    required PocketHostCompatibility hostCompatibility,
    Uint8List? resourcePakBytes,
  }) async {
    final bcSha = crypto.sha256.convert(bytecodeBytes).toString().toLowerCase();
    await writeVerifiedBlob(bytecodeBytes, expectedSha256: bcSha);
    String? pakSha;
    if (resourcePakBytes != null) {
      pakSha = crypto.sha256.convert(resourcePakBytes).toString().toLowerCase();
      await writeVerifiedBlob(resourcePakBytes, expectedSha256: pakSha);
    }
    final record = PocketInstalledRuntimeDepRecord(
      slug: packageNameToRuntimeSlug(packageName),
      packageName: packageName,
      version: version,
      bytecodeSha256: bcSha,
      resourcePakSha256: pakSha,
      hostCompatibility: hostCompatibility,
      fromBaseline: true,
    );
    final list = _baselines.putIfAbsent(
      packageName,
      () => <PocketInstalledRuntimeDepRecord>[],
    );
    list.removeWhere((item) => item.version == version);
    list.add(record);
  }

  Future<void> saveSignedIndexBytes(Uint8List bytes) async {
    await rootDir.create(recursive: true);
    final tmp = File(
      '${_signedIndexFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_signedIndexFile.path);
  }

  Future<Uint8List?> readSignedIndexBytes() async {
    if (!await _signedIndexFile.exists()) return null;
    return _signedIndexFile.readAsBytes();
  }

  Future<Map<String, List<PocketInstalledRuntimeDepRecord>>> _readState() async {
    if (!await _stateFile.exists()) {
      return <String, List<PocketInstalledRuntimeDepRecord>>{};
    }
    try {
      final decoded = jsonDecode(await _stateFile.readAsString());
      if (decoded is! Map) return <String, List<PocketInstalledRuntimeDepRecord>>{};
      final out = <String, List<PocketInstalledRuntimeDepRecord>>{};
      for (final entry in decoded.entries) {
        if (entry.value is! List) continue;
        out[entry.key.toString()] = (entry.value as List)
            .whereType<Map>()
            .map(
              (m) => PocketInstalledRuntimeDepRecord.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
      }
      return out;
    } on Object {
      return <String, List<PocketInstalledRuntimeDepRecord>>{};
    }
  }

  Future<void> _writeState(
    Map<String, List<PocketInstalledRuntimeDepRecord>> state,
  ) async {
    await rootDir.create(recursive: true);
    final encoded = jsonEncode(<String, Object?>{
      for (final entry in state.entries)
        entry.key: entry.value.map((r) => r.toJson()).toList(growable: false),
    });
    final tmp = File(
      '${_stateFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    await tmp.writeAsString(encoded, flush: true);
    await tmp.rename(_stateFile.path);
  }

  Future<void> recordInstalled(PocketInstalledRuntimeDepRecord record) async {
    final state = await _readState();
    final list = state.putIfAbsent(
      record.packageName,
      () => <PocketInstalledRuntimeDepRecord>[],
    );
    list.removeWhere(
      (item) =>
          item.version == record.version &&
          item.hostCompatibility.trackId == record.hostCompatibility.trackId,
    );
    list.add(record);
    await _writeState(state);
  }

  Future<Set<String>> quarantinedVersionsFor(String packageName) async {
    final map = await _readQuarantine();
    return map[packageName] ?? const <String>{};
  }

  Future<void> quarantine(
    String packageName,
    String version,
    String reason,
  ) async {
    final map = await _readQuarantine();
    map.putIfAbsent(packageName, () => <String>{}).add(version);
    await rootDir.create(recursive: true);
    final tmp = File(
      '${_quarantineFile.path}.tmp.${DateTime.now().microsecondsSinceEpoch}',
    );
    await tmp.writeAsString(
      jsonEncode(<String, Object?>{
        for (final entry in map.entries)
          entry.key: entry.value.toList()..sort(),
        '_lastReason': reason,
      }),
      flush: true,
    );
    await tmp.rename(_quarantineFile.path);
  }

  Future<Map<String, Set<String>>> _readQuarantine() async {
    if (!await _quarantineFile.exists()) return <String, Set<String>>{};
    try {
      final decoded = jsonDecode(await _quarantineFile.readAsString());
      if (decoded is! Map) return <String, Set<String>>{};
      final out = <String, Set<String>>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        if (key.startsWith('_') || entry.value is! List) continue;
        out[key] = (entry.value as List).map((e) => e.toString()).toSet();
      }
      return out;
    } on Object {
      return <String, Set<String>>{};
    }
  }

  Future<PocketResolvedRuntimeDep?> selectBestLocal({
    required String packageName,
    required String semverRange,
    required PocketHostBaselineIdentity hostBaseline,
    String? pinnedVersion,
    bool baselineOnly = false,
  }) async {
    final quarantined = await quarantinedVersionsFor(packageName);
    final candidates = <PocketInstalledRuntimeDepRecord>[];
    if (!baselineOnly) {
      final state = await _readState();
      candidates.addAll(state[packageName] ?? const []);
    }
    candidates.addAll(_baselines[packageName] ?? const []);

    final valid = <PocketInstalledRuntimeDepRecord>[];
    for (final item in candidates) {
      if (!item.fromBaseline && quarantined.contains(item.version)) continue;
      if (pinnedVersion != null && item.version != pinnedVersion) continue;
      if (!PocketSemver.satisfiesRange(item.version, semverRange)) continue;
      if (!item.hostCompatibility.isCompatibleWithHost(hostBaseline)) continue;
      if (!await hasVerifiedBlob(item.bytecodeSha256)) continue;
      if (item.resourcePakSha256 != null &&
          !await hasVerifiedBlob(item.resourcePakSha256!)) {
        continue;
      }
      valid.add(item);
    }
    if (valid.isEmpty) return null;
    valid.sort((a, b) {
      if (baselineOnly && a.fromBaseline != b.fromBaseline) {
        return a.fromBaseline ? -1 : 1;
      }
      final verCmp = PocketSemver.parse(
        b.version,
      ).compareTo(PocketSemver.parse(a.version));
      if (verCmp != 0) return verCmp;
      return a.fromBaseline ? 1 : -1;
    });
    final chosen = valid.first;
    return PocketResolvedRuntimeDep(
      slug: chosen.slug,
      packageName: chosen.packageName,
      version: chosen.version,
      bytecodePath: blobPath(chosen.bytecodeSha256),
      bytecodeSha256: chosen.bytecodeSha256,
      resourcePakPath: chosen.resourcePakSha256 == null
          ? null
          : blobPath(chosen.resourcePakSha256!),
      resourcePakSha256: chosen.resourcePakSha256,
      fromBaseline: chosen.fromBaseline,
    );
  }
}
