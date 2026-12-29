import 'pocket_runtime_contracts.dart' show PocketAdmittedVersion;

/// Internal optional fast path for startup candidate selection.
abstract interface class PocketStagedVersionListing {
  /// Returns signed version metadata. The chosen candidate must still pass
  /// full admission before any use, including materialized asset lookups.
  Future<List<PocketAdmittedVersion>> listStagedVersionCandidates();
}
