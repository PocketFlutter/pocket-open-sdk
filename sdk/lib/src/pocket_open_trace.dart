import 'package:flutter/foundation.dart';

/// How a guest open request was satisfied at the runtime boundary.
enum PocketLaunchKind {
  /// First install or remote fetch with no local cached/embedded package.
  coldInstall,

  /// Fresh session started immediately from a verified cached or embedded package.
  cachedRestart,

  /// Already-initialized live session reused from a [PocketSessionPool].
  warmReuse,
}

/// Unified startup and re-entry timing trace for a single guest open attempt.
///
/// Captures package admission facts alongside separate [firstFrameAt] and
/// [interactiveAt] milestones under one [requestId] without storing credentials
/// or tokens.
final class PocketOpenTrace extends ChangeNotifier {
  static int _nextSequence = 0;

  PocketOpenTrace({
    String? requestId,
    required this.environment,
    required this.appId,
    this.accountId = '',
    PocketLaunchKind launchKind = PocketLaunchKind.coldInstall,
    this.hostVersion,
    int? actualBuild,
    bool cacheHit = false,
    int downloadedBytes = 0,
    DateTime? openedAt,
  }) : requestId = (requestId != null && requestId.isNotEmpty)
           ? requestId
           : 'open-${++_nextSequence}-${DateTime.now().microsecondsSinceEpoch}',
       _launchKind = launchKind,
       _actualBuild = actualBuild,
       _cacheHit = cacheHit,
       _downloadedBytes = downloadedBytes < 0 ? 0 : downloadedBytes,
       openedAt = openedAt ?? DateTime.now();

  /// Correlation ID emitted across session readiness, first-frame, and
  /// interactive diagnostics logs.
  final String requestId;

  /// Target environment (for example `'prod'` or `'staging'`).
  final String environment;

  /// Target guest application ID.
  final String appId;

  /// Scoped account ID owning this open attempt, or `''` when anonymous.
  final String accountId;

  /// Host app/runtime version string supplied at open time, when available.
  final String? hostVersion;

  /// Timestamp when the open or acquire request began.
  final DateTime openedAt;

  PocketLaunchKind _launchKind;
  int? _actualBuild;
  bool _cacheHit;
  int _downloadedBytes;
  DateTime? _readyAt;
  DateTime? _firstFrameAt;
  DateTime? _interactiveAt;
  DateTime? _healthyAt;
  String? _failureStage;
  String? _failureReason;

  PocketLaunchKind get launchKind => _launchKind;
  int? get actualBuild => _actualBuild;
  bool get cacheHit => _cacheHit;
  int get downloadedBytes => _downloadedBytes;
  DateTime? get readyAt => _readyAt;
  DateTime? get firstFrameAt => _firstFrameAt;
  DateTime? get interactiveAt => _interactiveAt;
  DateTime? get healthyAt => _healthyAt;
  String? get failureStage => _failureStage;
  String? get failureReason => _failureReason;

  /// Elapsed duration from [openedAt] to [readyAt], or `null` if not ready.
  Duration? get timeToReady => _readyAt?.difference(openedAt);

  /// Elapsed duration from [openedAt] to [firstFrameAt], or `null` before first frame.
  Duration? get timeToFirstFrame => _firstFrameAt?.difference(openedAt);

  /// Elapsed duration from [openedAt] to [interactiveAt], or `null` before interactive.
  Duration? get timeToInteractive => _interactiveAt?.difference(openedAt);

  /// Elapsed duration from [openedAt] to [healthyAt], or `null` before health promotion.
  Duration? get timeToHealthy => _healthyAt?.difference(openedAt);

  /// Updates admission metadata discovered during session initialization.
  void updateLaunchDetails({
    PocketLaunchKind? launchKind,
    bool? cacheHit,
    int? actualBuild,
  }) {
    var changed = false;
    if (launchKind != null && _launchKind != launchKind) {
      _launchKind = launchKind;
      changed = true;
    }
    if (cacheHit != null && _cacheHit != cacheHit) {
      _cacheHit = cacheHit;
      changed = true;
    }
    if (actualBuild != null && _actualBuild != actualBuild) {
      _actualBuild = actualBuild;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Records cumulative downloaded bytes observed during this open's package transfer.
  void recordDownloadedBytes(int bytes) {
    if (bytes <= _downloadedBytes) return;
    _downloadedBytes = bytes;
    notifyListeners();
  }

  /// Marks the native runtime bridge/package admission boundary as ready.
  void markReady({DateTime? at, int? actualBuild}) {
    var changed = false;
    if (actualBuild != null && _actualBuild != actualBuild) {
      _actualBuild = actualBuild;
      changed = true;
    }
    if (_readyAt == null) {
      _readyAt = at ?? DateTime.now();
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Marks the first rendered frame (`session.first_frame`).
  void markFirstFrame({DateTime? at}) {
    if (_firstFrameAt != null) return;
    _firstFrameAt = at ?? DateTime.now();
    notifyListeners();
  }

  /// Marks the guest interactive boundary (`session.interactive` / `ui.ready`).
  void markInteractive({DateTime? at}) {
    if (_interactiveAt != null) return;
    _interactiveAt = at ?? DateTime.now();
    notifyListeners();
  }

  /// Marks post-frame health promotion (`session.healthy`).
  void markHealthy({DateTime? at, int? actualBuild}) {
    var changed = false;
    if (actualBuild != null && _actualBuild != actualBuild) {
      _actualBuild = actualBuild;
      changed = true;
    }
    if (_healthyAt == null) {
      _healthyAt = at ?? DateTime.now();
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Records a startup or runtime failure without including credentials/tokens.
  void markFailure({required String stage, required Object error}) {
    _failureStage = stage;
    _failureReason = _sanitizeFailureReason('$error');
    notifyListeners();
  }

  static String _sanitizeFailureReason(String raw) {
    final singleLine = raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final redacted = singleLine
        .replaceAll(
          RegExp(r'(Bearer\s+)[A-Za-z0-9\-._~+/]+=*', caseSensitive: false),
          r'$1[REDACTED]',
        )
        .replaceAll(
          RegExp(
            r'((?:access_token|refresh_token|id_token|token|secret|password|authorization)=)[^\s&]+',
            caseSensitive: false,
          ),
          r'$1[REDACTED]',
        );
    return redacted.length <= 512 ? redacted : '${redacted.substring(0, 512)}…';
  }

  /// Serializes this trace for telemetry and diagnostics without credentials or tokens.
  Map<String, Object?> toJson() => <String, Object?>{
    'requestId': requestId,
    'environment': environment,
    'appId': appId,
    'accountId': accountId,
    'launchKind': _launchKind.name,
    'hostVersion': hostVersion,
    'actualBuild': _actualBuild,
    'cacheHit': _cacheHit,
    'downloadedBytes': _downloadedBytes,
    'openedAt': openedAt.toUtc().toIso8601String(),
    'readyAt': _readyAt?.toUtc().toIso8601String(),
    'firstFrameAt': _firstFrameAt?.toUtc().toIso8601String(),
    'interactiveAt': _interactiveAt?.toUtc().toIso8601String(),
    'healthyAt': _healthyAt?.toUtc().toIso8601String(),
    'timeToFirstFrameMs': timeToFirstFrame?.inMilliseconds,
    'timeToInteractiveMs': timeToInteractive?.inMilliseconds,
    'failureStage': _failureStage,
    'failureReason': _failureReason,
  };
}
