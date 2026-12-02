/// Strict x.y.z SemVer parsing and 0.x-safe range matching for Layer 1-2 deps.
final class PocketSemver implements Comparable<PocketSemver> {
  const PocketSemver(this.major, this.minor, this.patch);

  factory PocketSemver.parse(String raw) {
    final match = _semverRe.firstMatch(raw.trim());
    if (match == null) {
      throw FormatException('Invalid strict SemVer (expected x.y.z): $raw');
    }
    return PocketSemver(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
    );
  }

  static final RegExp _semverRe = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');

  final int major;
  final int minor;
  final int patch;

  @override
  int compareTo(PocketSemver other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  /// Evaluates strict SemVer constraints with 0.x safety:
  /// - `x.y.z` -> exact match
  /// - `~x.y.z` -> >= x.y.z and < x.(y+1).0
  /// - `^x.y.z` -> >= x.y.z and < (x==0 ? 0.(y+1).0 : (x+1).0.0)
  /// - `>=x.y.z` -> >= x.y.z
  static bool satisfiesRange(String versionRaw, String rangeRaw) {
    final range = rangeRaw.trim();
    final ver = PocketSemver.parse(versionRaw);
    if (range.isEmpty || range == '*') return true;
    if (range.startsWith('>=')) {
      final floor = PocketSemver.parse(range.substring(2));
      return ver.compareTo(floor) >= 0;
    }
    if (range.startsWith('~')) {
      final floor = PocketSemver.parse(range.substring(1));
      return ver.compareTo(floor) >= 0 &&
          ver.major == floor.major &&
          ver.minor == floor.minor;
    }
    if (range.startsWith('^')) {
      final floor = PocketSemver.parse(range.substring(1));
      if (ver.compareTo(floor) < 0) return false;
      if (floor.major == 0) {
        return ver.major == 0 && ver.minor == floor.minor;
      }
      return ver.major == floor.major;
    }
    return ver.compareTo(PocketSemver.parse(range)) == 0;
  }

  @override
  bool operator ==(Object other) =>
      other is PocketSemver &&
      major == other.major &&
      minor == other.minor &&
      patch == other.patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}
