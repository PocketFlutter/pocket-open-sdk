part of '../pocket_runtime.dart';

/// The narrow ABI shared by the Flutter side and the PocketJS host library.
///
/// The native implementation owns the QuickJS/PocketJS instance. Injected
/// runtimes may keep their source-compatible JSON implementation, but the
/// production FFI runtime requires the compact borrowed PFB1/PFP1 frame ABI
/// and B1 message ABI. Dart copies borrowed binary results before making
/// another native call, so no native pointer is retained by this class.
abstract interface class PocketRuntime {
  PocketFrame eval(String source);

  /// Loads a guest source together with its PocketJS `.pak` bytes.
  ///
  /// The default keeps injected test runtimes and source-only hosts source
  /// compatible. The real FFI implementation overrides this and copies the
  /// package into the native guest before requesting the first frame.
  PocketFrame load(String source, Uint8List pak) => eval(source);

  /// Legacy integer-delta entry point retained for injected runtimes.
  PocketFrame frame(int deltaMilliseconds);

  /// Enables the optional PocketJS auxiliary DrawList before the guest is
  /// loaded. Injected test runtimes keep the default no-op implementation;
  /// the real FFI runtime forwards the viewport to native once per handle.
  void enableAuxiliary(double width, double height) {}

  /// Resizes a mounted guest without recreating its QuickJS realm.
  ///
  /// Implementations backed by an older native library return false. Injected
  /// runtimes keep the no-op default so existing tests and hosts retain their
  /// original fixed viewport contract.
  bool resizeViewport(double width, double height) => false;

  void send(Map<String, dynamic> message);

  String? get lastError;

  void dispose();
}

/// Optional trusted compositor configuration installed before guest evaluation.
abstract interface class PocketCompositorRuntime {
  void configureCompositor(Map<String, int> applications);
}

/// Optional scheduling snapshot for runtimes that know when the guest next
/// needs a frame. Values follow the native `pocket_next_wake_delay_ms` ABI:
/// negative means indefinitely idle, zero means continuous/unknown, and a
/// positive finite value is the delay to the next virtual timer deadline.
///
/// This stays separate from [PocketRuntime] so existing injected runtimes keep
/// their source-compatible contract and safely continue to use vsync.
abstract interface class PocketRuntimeScheduling {
  double get nextWakeDelayMilliseconds;
}

/// Returns a runtime's optional scheduling snapshot. Runtimes without the
/// capability are treated as continuously active; the renderer must not infer
/// legacy timer deadlines by periodically probing them.
double pocketNextWakeDelayMilliseconds(PocketRuntime runtime) =>
    runtime is PocketRuntimeScheduling
    ? (runtime as PocketRuntimeScheduling).nextWakeDelayMilliseconds
    : 0.0;

/// Optional capability implemented by native runtimes that can admit real
/// QuickJS bytecode. Keeping this separate preserves source-only injected
/// runtimes without introducing a source fallback.
abstract interface class PocketBytecodeRuntime {
  PocketFrame loadBytecode(
    Uint8List bytecode,
    Uint8List pak, {
    String? expectedRuntimeAbi,
  });

  String? get actualAbi;
}

/// Optional capability for loading topologically ordered shared Layer 1
/// dependency bytecodes and Layer 2 overlay PAKs alongside a mini-app entry.
abstract interface class PocketBundledBytecodeRuntime {
  Future<PocketFrame> loadBytecodeBundleFiles({
    required List<String> depBytecodePaths,
    required String appBytecodePath,
    List<String> depPakPaths = const <String>[],
    required String appPakPath,
    String? expectedRuntimeAbi,
  });

  int? get bindingGeneration;
}

extension PocketRuntimeBytecode on PocketRuntime {
  PocketFrame loadBytecode(
    Uint8List bytecode,
    Uint8List pak, {
    String? expectedRuntimeAbi,
  }) {
    final runtime = this;
    if (runtime is PocketBytecodeRuntime) {
      return (runtime as PocketBytecodeRuntime).loadBytecode(
        bytecode,
        pak,
        expectedRuntimeAbi: expectedRuntimeAbi,
      );
    }
    throw UnsupportedError('QuickJS bytecode is unavailable');
  }

  String? get actualAbi => this is PocketBytecodeRuntime
      ? (this as PocketBytecodeRuntime).actualAbi
      : null;
}

class PocketRuntimeException implements Exception {
  const PocketRuntimeException(this.message);

  final String message;

  @override
  String toString() => 'PocketRuntimeException: $message';
}

/// Build-time metadata paired with `app.qjbc`. The native envelope remains
/// authoritative for cryptographic verification; this signed/asset metadata
/// binds the Flutter package entry to the host ABI and fixed tick rate before
/// any native allocation or evaluation.
final class PocketBytecodeMetadata {
  const PocketBytecodeMetadata({
    required this.entryFormat,
    required this.formatVersion,
    required this.kind,
    required this.bindingGeneration,
    required this.tickHz,
    required this.runtimeAbi,
    required this.bytecodeBytes,
    this.engineAbi,
    this.sourceSha256,
    this.payloadSha256,
    this.fonts,
    this.runtimeDependencies = const <String, String>{},
    this.resourceDependencies = const <String, String>{},
  });

  factory PocketBytecodeMetadata.fromJsonString(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const PocketRuntimeException(
        'bytecode metadata must be a JSON object',
      );
    }
    Object? field(String name) => decoded[name];
    String requiredString(String name) {
      final value = field(name);
      if (value is! String || value.trim().isEmpty) {
        throw PocketRuntimeException('bytecode metadata $name is required');
      }
      return value;
    }

    int requiredInt(String name) {
      final value = field(name);
      if (value is! num || !value.isFinite || value % 1 != 0) {
        throw PocketRuntimeException(
          'bytecode metadata $name must be an integer',
        );
      }
      return value.toInt();
    }

    final rawFonts = field('fonts');
    if (rawFonts != null && rawFonts != 'host') {
      throw const PocketRuntimeException(
        'bytecode metadata fonts must be "host"',
      );
    }

    return PocketBytecodeMetadata(
      entryFormat: requiredString('entryFormat'),
      formatVersion: requiredInt('formatVersion'),
      kind: requiredString('kind'),
      bindingGeneration: requiredInt('bindingGeneration'),
      tickHz: requiredInt('tickHz'),
      runtimeAbi: requiredString('runtimeAbi'),
      bytecodeBytes: requiredInt('bytecodeBytes'),
      engineAbi: field('engineAbi') is String
          ? field('engineAbi') as String
          : null,
      sourceSha256: field('sourceSha256') is String
          ? field('sourceSha256') as String
          : null,
      payloadSha256: field('payloadSha256') is String
          ? field('payloadSha256') as String
          : null,
      fonts: rawFonts as String?,
      runtimeDependencies: _optionalStringMap(field('runtimeDependencies')),
      resourceDependencies: _optionalStringMap(field('resourceDependencies')),
    );
  }

  static Map<String, String> _optionalStringMap(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final entry in raw.entries) {
      if (entry.key is String && entry.value is String) {
        final k = (entry.key as String).trim();
        final v = (entry.value as String).trim();
        if (k.isNotEmpty && v.isNotEmpty) out[k] = v;
      }
    }
    return Map<String, String>.unmodifiable(out);
  }

  final String entryFormat;
  final int formatVersion;
  final String kind;
  final int bindingGeneration;
  final int tickHz;
  final String runtimeAbi;
  final int bytecodeBytes;
  final String? engineAbi;
  final String? sourceSha256;
  final String? payloadSha256;
  final String? fonts;
  final Map<String, String> runtimeDependencies;
  final Map<String, String> resourceDependencies;
}

/// Drives a runtime with a fractional scheduler delta when the concrete host
/// supports it. Existing injected runtimes only implement the original
/// integer [PocketRuntime.frame] contract and are rounded at this boundary.
PocketFrame pocketFrameAt(PocketRuntime runtime, double deltaMilliseconds) {
  if (runtime is FfiPocketRuntime) {
    return runtime.frameAt(deltaMilliseconds);
  }
  return runtime.frame(deltaMilliseconds.round());
}

/// Same as [pocketFrameAt], but returns `null` when the native delta ABI
/// proves that the retained visual frame is unchanged. Older libraries and
/// injected runtimes take the full-frame fallback and never return null.
PocketFrame? pocketFrameDeltaAt(
  PocketRuntime runtime,
  double deltaMilliseconds,
) {
  if (runtime is FfiPocketRuntime) {
    return runtime.frameDeltaAt(deltaMilliseconds);
  }
  return runtime.frame(deltaMilliseconds.round());
}

double _finiteNonNegativeDelta(double deltaMilliseconds) =>
    deltaMilliseconds.isFinite && deltaMilliseconds > 0
    ? deltaMilliseconds
    : 0.0;

const int _pocketBinaryFrameMagic = 0x31424650; // PFB1
const int _pocketBinaryFrameDeltaMagic = 0x31504650; // PFP1
const int _pocketBinaryFrameDeltaHeaderBytes = 28;
const int _pocketMaxBinaryFrameBytes = 64 * 1024 * 1024;

final class _PocketFrameDeltaPacket {
  const _PocketFrameDeltaPacket({
    required this.baseSequence,
    required this.prefixCount,
    required this.deleteCount,
    required this.resultingOpCount,
    required this.frame,
  });

  final int baseSequence;
  final int prefixCount;
  final int deleteCount;
  final int resultingOpCount;
  final PocketFrame frame;
}

/// The PFP1 splice needs only the current primary operation list and viewport.
/// Keep this protocol baseline separate from the caller's full frame so one
/// resource-bearing PFB1 packet does not keep its transient pixel buffers
/// alive for the lifetime of an otherwise unchanged scene.
final class _PocketFrameDeltaBase {
  const _PocketFrameDeltaBase({
    required this.width,
    required this.height,
    required this.ops,
    required this.sequence,
  });

  final double width;
  final double height;
  final List<PocketOp> ops;
  final int? sequence;
}

/// Decodes the fixed-size PFP1 envelope without duplicating the PFB1 decoder.
/// The input is already copied from borrowed native memory before this function
/// is called. The embedded PFB1 payload is therefore a view into owned bytes;
/// no additional payload copy is needed before decoding.
_PocketFrameDeltaPacket _decodePocketFrameDeltaPacket(Uint8List source) {
  if (source.length < _pocketBinaryFrameDeltaHeaderBytes) {
    throw const FormatException(
      'Pocket binary frame delta header is truncated',
    );
  }
  final data = ByteData.sublistView(source);
  final magic = data.getUint32(0, Endian.little);
  if (magic != _pocketBinaryFrameDeltaMagic) {
    throw const FormatException('Invalid Pocket binary frame delta magic');
  }
  final baseSequence = data.getUint64(4, Endian.little);
  final prefixCount = data.getUint32(12, Endian.little);
  final deleteCount = data.getUint32(16, Endian.little);
  final resultingOpCount = data.getUint32(20, Endian.little);
  final embeddedPayloadLength = data.getUint32(24, Endian.little);
  final payloadEnd = _pocketBinaryFrameDeltaHeaderBytes + embeddedPayloadLength;
  if (payloadEnd != source.length) {
    throw FormatException(
      'Pocket binary frame delta payload length mismatch: '
      'header=$embeddedPayloadLength actual=${source.length - _pocketBinaryFrameDeltaHeaderBytes}',
    );
  }
  final payload = Uint8List.sublistView(
    source,
    _pocketBinaryFrameDeltaHeaderBytes,
    payloadEnd,
  );
  final frame = PocketFrame.fromBinary(payload);
  return _PocketFrameDeltaPacket(
    baseSequence: baseSequence,
    prefixCount: prefixCount,
    deleteCount: deleteCount,
    resultingOpCount: resultingOpCount,
    frame: frame,
  );
}

