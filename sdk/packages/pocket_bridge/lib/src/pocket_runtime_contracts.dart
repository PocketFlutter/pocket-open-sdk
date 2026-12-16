import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;
import 'package:pocket_flutter/src/pocket_package.dart' show PocketPackageSource;

import 'pocket_guest_manifest.dart';

abstract final class PocketPackageErrorStage {
  static const String index = 'index';
  static const String manifest = 'manifest';
  static const String bundle = 'bundle';
  static const String blob = 'blob';
  static const String verify = 'verify';
  static const String extract = 'extract';
  static const Set<String> values = <String>{
    index,
    manifest,
    bundle,
    blob,
    verify,
    extract,
  };
}

final class PocketPackageException implements Exception {
  const PocketPackageException(
    this.message, {
    this.code = 'package',
    this.stage,
    this.httpStatus,
    this.failedUrl,
  });

  final String message;
  final String code;
  final String? stage;
  final int? httpStatus;
  final String? failedUrl;

  PocketPackageException withContext({
    String? stage,
    int? httpStatus,
    String? failedUrl,
  }) => PocketPackageException(
    message,
    code: code,
    stage: this.stage ?? stage,
    httpStatus: this.httpStatus ?? httpStatus,
    failedUrl: this.failedUrl ?? failedUrl,
  );

  @override
  String toString() {
    final details = <String>[
      if (stage != null) 'stage=$stage',
      if (httpStatus != null) 'http=$httpStatus',
      if (failedUrl != null) 'url=$failedUrl',
    ];
    final suffix = details.isEmpty ? '' : ' [${details.join(', ')}]';
    return 'PocketPackageException($code): $message$suffix';
  }
}

final class PocketPackageFormatException extends PocketPackageException {
  const PocketPackageFormatException(
    super.message, {
    super.code = 'manifest-format',
    super.stage,
    super.httpStatus,
    super.failedUrl,
  });

  @override
  PocketPackageFormatException withContext({
    String? stage,
    int? httpStatus,
    String? failedUrl,
  }) => PocketPackageFormatException(
    message,
    code: code,
    stage: this.stage ?? stage,
    httpStatus: this.httpStatus ?? httpStatus,
    failedUrl: this.failedUrl ?? failedUrl,
  );
}

/// Work reported while a downloaded package moves through extraction,
/// per-file verification, and local package assembly.
enum PocketPackagePreparationStage {
  decodingArchive,
  verifyingFiles,
  assemblingPackage,
}

/// A snapshot of work that has actually completed during package preparation.
final class PocketPackagePreparationProgress {
  const PocketPackagePreparationProgress({
    required this.stage,
    this.processedBytes,
    this.totalBytes,
    this.processedFiles,
    this.totalFiles,
  });

  final PocketPackagePreparationStage stage;
  final int? processedBytes;
  final int? totalBytes;
  final int? processedFiles;
  final int? totalFiles;
}

/// Optional host capability for extracting a verified 7z archive directly
/// from its staged file into a fresh destination directory.
typedef PocketArchiveExtractor =
    Future<void> Function({
      required String archivePath,
      required String destinationPath,
      required int maxOutputBytes,
    });

final class PocketUpdateCancellation implements Exception {
  const PocketUpdateCancellation();

  @override
  String toString() => 'Pocket update was cancelled';
}

final class PocketCancellationToken {
  final Completer<void> _cancelledCompleter = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;
  Future<void> get whenCancelled => _cancelledCompleter.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancelledCompleter.complete();
  }

  void throwIfCancelled() {
    if (_cancelled) throw const PocketUpdateCancellation();
  }
}

enum PocketUpdateStage {
  checking,
  downloading,
  verifying,
  loading,
  ready,
  error,
  retry,
}

final class PocketUpdateProgress {
  const PocketUpdateProgress({
    required this.stage,
    this.downloadedBytes = 0,
    this.totalBytes = 0,
    this.fileSha256,
    this.attempt = 0,
    this.message,
    this.preparationProgress,
  });

  final PocketUpdateStage stage;
  final int downloadedBytes;
  final int totalBytes;
  final String? fileSha256;
  final int attempt;
  final String? message;
  final PocketPackagePreparationProgress? preparationProgress;

  double? get fraction => totalBytes <= 0
      ? null
      : (downloadedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
}

typedef PocketUpdateProgressCallback =
    void Function(PocketUpdateProgress progress);

/// Availability state of a signed story/scene asset group on disk.
enum PocketAssetGroupAvailability {
  ready,
  partial,
  missing,
  downloading,
}

/// Priority lane for on-demand vs background prefetch asset group transfers.
enum PocketAssetGroupPriority {
  high,
  low,
}

/// Structured outcome codes returned to guest JS by `ensureReady` / `prefetch`.
enum PocketAssetGroupFetchCode {
  ready('ready'),
  offline('offline'),
  networkError('network_error'),
  insufficientStorage('insufficient_storage'),
  verificationFailed('verification_failed'),
  unknownGroup('unknown_group'),
  cancelled('cancelled');

  const PocketAssetGroupFetchCode(this.wireCode);

  final String wireCode;
}

/// Per-group deduplicated byte/file readiness summary.
final class PocketAssetGroupDetail {
  const PocketAssetGroupDetail({
    required this.groupId,
    required this.state,
    required this.readyBytes,
    required this.totalBytes,
    required this.remainingBytes,
    required this.readyFiles,
    required this.totalFiles,
    this.deps = const <String>[],
  });

  final String groupId;
  final PocketAssetGroupAvailability state;
  final int readyBytes;
  final int totalBytes;
  final int remainingBytes;
  final int readyFiles;
  final int totalFiles;
  final List<String> deps;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'groupId': groupId,
    'state': state.name,
    'readyBytes': readyBytes,
    'totalBytes': totalBytes,
    'remainingBytes': remainingBytes,
    'readyFiles': readyFiles,
    'totalFiles': totalFiles,
    'deps': deps,
  };
}

/// Aggregate deduplicated readiness snapshot across one or more asset groups
/// and their transitive `deps` closure.
final class PocketAssetGroupStatus {
  const PocketAssetGroupStatus({
    required this.configured,
    required this.groupIds,
    required this.resolvedGroupIds,
    required this.state,
    required this.readyBytes,
    required this.totalBytes,
    required this.remainingBytes,
    required this.readyFiles,
    required this.totalFiles,
    this.unknownGroups = const <String>[],
    this.groups = const <String, PocketAssetGroupDetail>{},
  });

  final bool configured;
  final List<String> groupIds;
  final List<String> resolvedGroupIds;
  final List<String> unknownGroups;
  final PocketAssetGroupAvailability state;
  final int readyBytes;
  final int totalBytes;
  final int remainingBytes;
  final int readyFiles;
  final int totalFiles;
  final Map<String, PocketAssetGroupDetail> groups;

  bool get ok => unknownGroups.isEmpty;
  String get code => unknownGroups.isEmpty ? 'ready' : 'unknown_group';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'configured': configured,
    'ok': ok,
    'code': code,
    'groupIds': groupIds,
    'resolvedGroupIds': resolvedGroupIds,
    'unknownGroups': unknownGroups,
    'state': state.name,
    'readyBytes': readyBytes,
    'totalBytes': totalBytes,
    'remainingBytes': remainingBytes,
    'readyFiles': readyFiles,
    'totalFiles': totalFiles,
    'groups': <String, dynamic>{
      for (final entry in groups.entries) entry.key: entry.value.toJson(),
    },
  };
}

/// Progress snapshot emitted while downloading/verifying an asset group closure.
final class PocketAssetGroupsProgress {
  const PocketAssetGroupsProgress({
    required this.groupIds,
    required this.stage,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.readyFiles,
    required this.totalFiles,
  });

  final List<String> groupIds;
  final String stage;
  final int downloadedBytes;
  final int totalBytes;
  final int readyFiles;
  final int totalFiles;

  double? get fraction => totalBytes <= 0
      ? (stage == 'ready' ? 1.0 : null)
      : (downloadedBytes / totalBytes).clamp(0.0, 1.0).toDouble();

  Map<String, dynamic> toJson({String? requestId}) => <String, dynamic>{
    if (requestId != null) 'requestId': requestId,
    if (requestId != null) 'taskId': requestId,
    'groupIds': groupIds,
    'stage': stage,
    'downloadedBytes': downloadedBytes,
    'totalBytes': totalBytes,
    'readyFiles': readyFiles,
    'totalFiles': totalFiles,
    'fraction': fraction,
  };
}

typedef PocketAssetGroupsProgressCallback =
    void Function(PocketAssetGroupsProgress progress);

typedef PocketAssetMaterializedCallback =
    void Function(Set<String> newlyMaterializedAssets);

/// Final result of an `ensureReady` or `prefetch` operation for asset groups.
final class PocketAssetGroupsFetchResult {
  const PocketAssetGroupsFetchResult({
    required this.code,
    required this.status,
    this.downloadedBytes = 0,
    this.downloadedFiles = 0,
    this.reusedFiles = 0,
    this.message,
  });

  final PocketAssetGroupFetchCode code;
  final PocketAssetGroupStatus status;
  final int downloadedBytes;
  final int downloadedFiles;
  final int reusedFiles;
  final String? message;

  bool get ok => code == PocketAssetGroupFetchCode.ready;

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...status.toJson(),
    'ok': ok,
    'code': code.wireCode,
    'downloadedBytes': downloadedBytes,
    'downloadedFiles': downloadedFiles,
    'reusedFiles': reusedFiles,
    'status': status.toJson(),
    if (message != null) 'message': message,
  };
}

/// Optional sink interface implemented by `package:pocket_diagnostics` so
/// L0 `pocket_sdk` remains decoupled from persistent crash storage.
abstract interface class PocketDiagnosticsSink {
  Future<Object?> ensureCollector();

  void recordSessionLog({
    required String appId,
    required int generation,
    required String tag,
    required String message,
    Object? revision,
    String? runtimeId,
    Map<String, Object?>? data,
  });

  Future<Object?> recordSessionCrash({
    required String appId,
    required int generation,
    required String stage,
    required String event,
    required Object error,
    StackTrace? stackTrace,
    Object? revision,
    String? version,
    String? payloadSha256,
    String? runtimeId,
    bool unhandled = true,
  });

  Future<void> flush();
  Future<void> close();
}

/// Admitted package view returned by an optional OTA update driver.
abstract interface class PocketAdmittedPackage {
  PocketPackageSource get source;
  String get version;
  int get build;
  String get versionId;
  Uint8List get manifestPayloadBytes;
  String get entrySha256;
  int get entrySize;
  Map<String, dynamic>? get worker;
  PocketGuestManifest get guestManifest;
  bool get hasAssetGroups;
  bool get needsActivation;
  bool get isRollback;
  Map<String, dynamic> toSummaryJson();
}

/// Admitted local package version metadata.
abstract interface class PocketAdmittedVersion {
  String get versionId;
  String get version;
  int get build;
  bool get isActive;
  bool get isPrevious;
  bool get isLastGood;
  Map<String, dynamic> toJson();
  PocketAdmittedPackage toPrepared({
    required bool needsActivation,
    bool isRollback = false,
  });
}

/// Inspection summary exposed by an optional OTA update driver.
abstract interface class PocketUpdateInspectionView {
  PocketAdmittedVersion? get active;
  PocketAdmittedVersion? get lastGood;
  PocketAdmittedVersion? get previous;
  PocketAdmittedVersion? get staged;
  String? get latestVersion;
  int? get latestBuild;
  String? get latestVersionId;
  String? get baselineVersionId;
  bool get updateAvailable;
}

/// Pluggable OTA update driver interface implemented by `package:pocket_updates`.
abstract interface class PocketUpdateDriver {
  int get minimumBuild;
  void dispose();

  Future<PocketAdmittedPackage?> lastGood({
    PocketCancellationToken? cancellation,
    bool allowActiveFallback = true,
  });

  Future<PocketAdmittedPackage> prepareFromParams({
    PocketCancellationToken? cancellation,
    PocketUpdateProgressCallback? onProgress,
    Object? rawMode,
    Object? rawScope,
    Object? rawResource,
    PocketAdmittedPackage? mountedPackage,
  });

  Future<List<PocketAdmittedVersion>> listAdmittedVersions();

  Future<T> withVerifiedAdmitted<T>(
    PocketAdmittedPackage prepared,
    FutureOr<T> Function() use,
  );

  Future<PocketAdmittedPackage?> fallbackForAdmitted(
    PocketAdmittedPackage failed,
  );

  Future<void> commitHealthyAdmitted(PocketAdmittedPackage prepared);

  Future<void> resetToEmbedded();

  Future<PocketUpdateInspectionView> inspectLatestView({
    bool checkLatest = true,
    PocketCancellationToken? cancellation,
    PocketAdmittedPackage? mountedPackage,
  });

  Future<PocketAssetGroupStatus> inspectAssetGroups({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
  });

  Future<PocketAssetGroupsFetchResult> ensureAssetGroups({
    required PocketAdmittedPackage mountedPackage,
    required List<String> groupIds,
    PocketAssetGroupPriority priority = PocketAssetGroupPriority.high,
    PocketCancellationToken? cancellation,
    PocketAssetGroupsProgressCallback? onProgress,
    PocketAssetMaterializedCallback? onAssetsMaterialized,
  });
}

/// Declarative OTA update specification implemented by `PocketUpdateConfig`
/// in `package:pocket_updates`.
abstract interface class PocketUpdateSpec {
  String get url;
  String get indexUrl;
  String get baseUrl;
  String get hostVersion;
  String get packageVersion;
  String get keyId;
  String get publicKey;
  String get namespace;
  String? get trustRootKeyId;
  String? get trustRootPublicKey;
  String? get trustPolicyUrl;
  List<String> get debugHttpHosts;
  bool get trustPolicyConfigured;
  bool get configured;

  Uri manifestUri(String packageId);
  void validate();

  Future<PocketUpdateDriver?> createUpdateDriver({
    required String appId,
    required Map<String, dynamic> metadata,
    required Object? manifest,
  });
}

const MethodChannel _pocketNativeArchiveChannel = MethodChannel(
  'dev.pocketjs/pocket_archive',
);

/// Invokes the optional `pocket_archive` native 7z extractor when linked by
/// the host app. Standard `.zip` and granular OTA bundles decode in pure Dart.
Future<void> extractPocketNativeArchive({
  required String archivePath,
  required String destinationPath,
  required int maxOutputBytes,
}) async {
  if (archivePath.isEmpty || destinationPath.isEmpty) {
    throw ArgumentError('Archive and destination paths must not be empty.');
  }
  if (maxOutputBytes <= 0) {
    throw ArgumentError.value(
      maxOutputBytes,
      'maxOutputBytes',
      'Must be greater than zero.',
    );
  }
  try {
    await _pocketNativeArchiveChannel.invokeMethod<void>(
      'extract',
      <String, Object?>{
        'archivePath': archivePath,
        'destinationPath': destinationPath,
        'maxOutputBytes': maxOutputBytes,
      },
    );
  } on MissingPluginException catch (error) {
    throw PocketPackageException(
      error.message ?? 'native archive extraction plugin is unavailable',
      code: 'native-archive-unavailable',
    );
  } on PlatformException catch (error) {
    throw PocketPackageException(
      error.message ?? 'native archive extraction failed (${error.code})',
      code: 'bundle-format',
    );
  }
}

int resolvePocketEmbeddedBuild(
  Map<String, dynamic> metadata,
  Object? manifest, {
  required bool requireBuild,
}) {
  final value = metadata.containsKey('build')
      ? metadata['build']
      : manifest is Map && manifest.containsKey('build')
      ? manifest['build']
      : null;
  if (value == null && !requireBuild) return 0;
  if (value is! num ||
      !value.isFinite ||
      value < 1 ||
      value > 9007199254740991 ||
      value != value.truncateToDouble()) {
    throw const FormatException(
      'A positive integer embedded build is required in app.bytecode.json '
      'or guest-manifest.json before enabling updates',
    );
  }
  return value.toInt();
}
