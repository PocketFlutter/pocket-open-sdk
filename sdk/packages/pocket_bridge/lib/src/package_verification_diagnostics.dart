// Internal diagnostics protocol used by PocketSession and the package store.
import 'dart:async';

typedef _Report = void Function(Map<String, Object?> data);

final Object _scopeKey = Object();
final Object _disabled = Object();

Future<T> tracePackageVerification<T>(
  Future<T> Function() run,
  _Report report,
) async {
  final scope = _VerificationScope(report);
  try {
    return await runZoned(run, zoneValues: {_scopeKey: scope});
  } finally {
    scope.report = null;
  }
}

T withoutPackageVerificationTrace<T>(T Function() run) =>
    Zone.current[_scopeKey] is _VerificationScope
    ? runZoned(run, zoneValues: {_scopeKey: _disabled})
    : run();

final class _VerificationScope {
  _VerificationScope(this.report);

  _Report? report;
  int sequence = 0;
}

final class PackageVerificationRound {
  PackageVerificationRound._(this._scope, this.sequence, this.source);

  static PackageVerificationRound? begin(String source) {
    final scope = Zone.current[_scopeKey];
    if (scope is! _VerificationScope || scope.report == null) return null;
    return PackageVerificationRound._(scope, ++scope.sequence, source);
  }

  final _VerificationScope _scope;
  final int sequence;
  final String source;
  final Stopwatch total = Stopwatch()..start();
  final Stopwatch paths = Stopwatch()..start();
  final Stopwatch content = Stopwatch();
  final Stopwatch signature = Stopwatch();
  int? assetWorkerUs;
  String? versionId;
  String? versionKey;
  int filesRead = 0;
  int bytesRead = 0;
  int invalidOptionalFiles = 0;
  bool success = false;

  void finish() {
    paths.stop();
    content.stop();
    signature.stop();
    total.stop();
    try {
      _scope.report?.call({
        'sequence': sequence,
        'source': source,
        'versionId': ?versionId,
        'versionKey': ?versionKey,
        'filesRead': filesRead,
        'bytesRead': bytesRead,
        'invalidOptionalFiles': invalidOptionalFiles,
        'pathCheckUs': paths.elapsedMicroseconds,
        'contentCheckUs': content.elapsedMicroseconds,
        'signatureCheckUs': signature.elapsedMicroseconds,
        'assetWorkerUs': ?assetWorkerUs,
        'elapsedUs': total.elapsedMicroseconds,
        'result': success ? 'accepted' : 'rejected',
      });
    } catch (_) {
      // A diagnostic sink cannot change cache admission or its failure.
    }
  }
}
