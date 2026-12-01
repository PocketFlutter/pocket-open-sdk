import 'dart:convert';
import 'pocket_memory_limits.dart';
import 'dart:typed_data';

part 'pocket_recording/controller_and_replay.dart';
part 'pocket_recording/canonical_and_validation.dart';


const int pocketRecordingSchemaVersion = 2;
const String pocketRecordingSchema = 'pocket.runtime.recording';
const int pocketRecordingDefaultMaxEntries = 8192;
const int pocketRecordingDefaultMaxBytes = 8 * 1024 * 1024;
const int pocketRecordingMaxTraceLaneEvents = 8192;
const int pocketRecordingMaxTraceLaneBytes = 8 * 1024 * 1024;

final class PocketRecordingFormatException extends FormatException {
  const PocketRecordingFormatException(
    super.message, [
    super.source,
    super.offset,
  ]);
}

/// Immutable 21-slot host font metrics snapshot captured in recording metadata
/// so deterministic replay reproduces exact layout without reading OS fonts.
final class PocketHostFontMetricsSnapshot {
  PocketHostFontMetricsSnapshot({
    required Iterable<double> lineHeights,
    required Iterable<double> cjkAdvances,
    required Iterable<double> asciiAdvances,
  }) : lineHeights = List<double>.unmodifiable(lineHeights),
       cjkAdvances = List<double>.unmodifiable(cjkAdvances),
       asciiAdvances = List<double>.unmodifiable(asciiAdvances) {
    if (this.lineHeights.length != 21 ||
        this.cjkAdvances.length != 21 ||
        this.asciiAdvances.length != 21 * 95) {
      throw const PocketRecordingFormatException(
        'metadata.hostFonts must have 21 lineHeights, 21 cjkAdvances, and 1995 asciiAdvances',
      );
    }
    for (final value in this.lineHeights) {
      if (!value.isFinite || value <= 0) {
        throw const PocketRecordingFormatException(
          'metadata.hostFonts.lineHeights must be finite and positive',
        );
      }
    }
    for (final value in this.cjkAdvances) {
      if (!value.isFinite || value <= 0) {
        throw const PocketRecordingFormatException(
          'metadata.hostFonts.cjkAdvances must be finite and positive',
        );
      }
    }
    for (final value in this.asciiAdvances) {
      if (!value.isFinite || value < 0) {
        throw const PocketRecordingFormatException(
          'metadata.hostFonts.asciiAdvances must be finite and non-negative',
        );
      }
    }
  }

  factory PocketHostFontMetricsSnapshot.fromJson(Object? value) {
    final map = _object(value, 'metadata.hostFonts');
    _requireKeys(map, const <String>{
      'lineHeights',
      'cjkAdvances',
      'asciiAdvances',
    }, 'metadata.hostFonts');
    _expectKeys(map, const <String>{
      'lineHeights',
      'cjkAdvances',
      'asciiAdvances',
    }, 'metadata.hostFonts');
    List<double> numList(Object? raw, String field) {
      if (raw is! List) {
        throw PocketRecordingFormatException('$field must be an array');
      }
      return raw
          .map((item) => _finiteNumber(item, field))
          .toList(growable: false);
    }

    return PocketHostFontMetricsSnapshot(
      lineHeights: numList(map['lineHeights'], 'metadata.hostFonts.lineHeights'),
      cjkAdvances: numList(map['cjkAdvances'], 'metadata.hostFonts.cjkAdvances'),
      asciiAdvances: numList(
        map['asciiAdvances'],
        'metadata.hostFonts.asciiAdvances',
      ),
    );
  }

  final List<double> lineHeights;
  final List<double> cjkAdvances;
  final List<double> asciiAdvances;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'lineHeights': lineHeights,
    'cjkAdvances': cjkAdvances,
    'asciiAdvances': asciiAdvances,
  };
}

/// Dimensions and build identity attached to a runtime recording.
final class PocketRecordingMetadata {
  PocketRecordingMetadata({
    required this.width,
    required this.height,
    required this.density,
    required this.tickHz,
    this.engineAbi,
    this.memoryLimits = const PocketMemoryLimits(),
    this.hostFonts,
    Map<String, String> contentHashes = const <String, String>{},
  }) : contentHashes = Map<String, String>.unmodifiable(
         Map<String, String>.from(contentHashes),
       ) {
    memoryLimits.validate();
    _validateFinite(width, 'metadata.width');
    _validateFinite(height, 'metadata.height');
    if (width <= 0 || height <= 0) {
      throw PocketRecordingFormatException(
        'metadata width and height must be positive',
      );
    }
    if (density < 1 || density > 4) {
      throw PocketRecordingFormatException('metadata.density must be 1..4');
    }
    if (tickHz < 1 || tickHz > 120) {
      throw PocketRecordingFormatException('metadata.tickHz must be 1..120');
    }
    if (engineAbi != null && engineAbi!.length > 4096) {
      throw PocketRecordingFormatException('metadata.engineAbi is too long');
    }
    for (final entry in this.contentHashes.entries) {
      _validateSha256(entry.value, 'metadata.contentHashes.${entry.key}');
    }
  }

  factory PocketRecordingMetadata.fromJson(Object? value) {
    final map = _object(value, 'metadata');
    _requireKeys(map, const <String>{
      'width',
      'height',
      'density',
      'tickHz',
      'engineAbi',
      'contentHashes',
    }, 'metadata');
    _expectKeys(map, const <String>{
      'width',
      'height',
      'density',
      'tickHz',
      'engineAbi',
      'contentHashes',
      'memory',
      'hostFonts',
    }, 'metadata');
    final engineAbi = map['engineAbi'];
    if (engineAbi != null && engineAbi is! String) {
      throw PocketRecordingFormatException('metadata.engineAbi must be string');
    }
    final hashes = _object(map['contentHashes'], 'metadata.contentHashes');
    final contentHashes = <String, String>{};
    for (final entry in hashes.entries) {
      if (entry.key.isEmpty ||
          entry.key.length > 128 ||
          entry.value is! String) {
        throw PocketRecordingFormatException(
          'metadata.contentHashes has an invalid entry',
        );
      }
      contentHashes[entry.key] = entry.value as String;
    }
    return PocketRecordingMetadata(
      width: _finiteNumber(map['width'], 'metadata.width'),
      height: _finiteNumber(map['height'], 'metadata.height'),
      density: _integer(map['density'], 'metadata.density'),
      tickHz: _integer(map['tickHz'], 'metadata.tickHz'),
      engineAbi: engineAbi as String?,
      contentHashes: contentHashes,
      memoryLimits: map.containsKey('memory')
          ? PocketMemoryLimits.fromJson(map['memory'])
          : const PocketMemoryLimits(),
      hostFonts: map['hostFonts'] == null
          ? null
          : PocketHostFontMetricsSnapshot.fromJson(map['hostFonts']),
    );
  }

  final double width;
  final double height;
  final int density;
  final int tickHz;
  final String? engineAbi;
  final PocketMemoryLimits memoryLimits;
  final PocketHostFontMetricsSnapshot? hostFonts;
  final Map<String, String> contentHashes;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'width': width,
    'height': height,
    'density': density,
    'tickHz': tickHz,
    'engineAbi': engineAbi,
    'contentHashes': contentHashes,
    if (!memoryLimits.isEmpty) 'memory': memoryLimits.toJson(),
    if (hostFonts != null) 'hostFonts': hostFonts!.toJson(),
  };
}

/// One host transaction. Asset bytes are represented by hash/length
/// descriptors; only fixed-size duplex records are retained as replay inputs.
final class PocketRecordingEntry {
  PocketRecordingEntry({
    required this.index,
    required this.kind,
    Map<String, dynamic> args = const <String, dynamic>{},
    Map<String, dynamic> result = const <String, dynamic>{},
    Map<String, dynamic>? error,
  }) : args = _freezeObject(args, 'entry.args') as Map<String, dynamic>,
       result = _freezeRecordingResult(result),
       error = error == null
           ? null
           : _freezeObject(error, 'entry.error') as Map<String, dynamic> {
    if (index < 0) {
      throw PocketRecordingFormatException('entry.index must be non-negative');
    }
    if (kind.isEmpty || kind.length > 96 || !_entryKinds.contains(kind)) {
      throw PocketRecordingFormatException(
        'unknown recording entry kind: $kind',
      );
    }
    if (error != null) _validateError(error);
    _validateRecordingEntry(kind, this.args, this.result, this.error);
  }

  factory PocketRecordingEntry.fromJson(Object? value) {
    final map = _object(value, 'entry');
    _requireKeys(map, const <String>{
      'index',
      'kind',
      'args',
      'result',
      'error',
    }, 'entry');
    _expectKeys(map, const <String>{
      'index',
      'kind',
      'args',
      'result',
      'error',
    }, 'entry');
    final rawError = map['error'];
    if (rawError != null && rawError is! Map) {
      throw PocketRecordingFormatException(
        'entry.error must be an object or null',
      );
    }
    return PocketRecordingEntry(
      index: _integer(map['index'], 'entry.index'),
      kind: _string(map['kind'], 'entry.kind', maxLength: 96),
      args: _object(map['args'], 'entry.args'),
      result: _object(map['result'], 'entry.result'),
      error: rawError == null
          ? null
          : Map<String, dynamic>.from(_object(rawError, 'entry.error')),
    );
  }

  final int index;
  final String kind;
  final Map<String, dynamic> args;
  final Map<String, dynamic> result;
  final Map<String, dynamic>? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'index': index,
    'kind': kind,
    'args': args,
    'result': result,
    'error': error,
  };

  PocketRecordingEntry withIndex(int nextIndex) => PocketRecordingEntry(
    index: nextIndex,
    kind: kind,
    args: args,
    result: result,
    error: error,
  );
}

const Set<String> _entryKinds = <String>{
  'eval',
  'load',
  'loadBytecode',
  'loadFiles',
  'loadBytecodeFiles',
  'frame',
  'frameDelta',
  'send',
  'resize',
  'auxiliary',
  'compositor',
  'schedulerPause',
  'duplexIngressPublish',
  'duplexStep',
  'duplexEgressPeek',
  'duplexEgressConsume',
  'offloadConfigure',
  'workerConfigure',
  'externalWork',
  'captureStop',
  'asyncStop',
};

/// A complete bounded host trace.
final class PocketRecording {
  PocketRecording({
    required this.metadata,
    required List<PocketRecordingEntry> entries,
    required this.maxEntries,
    required this.maxBytes,
    required this.bytes,
    required this.incomplete,
    this.version = 1,
    this.incompleteReason,
  }) : entries = List<PocketRecordingEntry>.unmodifiable(entries) {
    if (version < 1 || version > pocketRecordingSchemaVersion) {
      throw PocketRecordingFormatException('unsupported recording version');
    }
    if (maxEntries < 1 ||
        maxEntries > 64 * 1024 * 1024 ||
        maxBytes < 1 ||
        maxBytes > 64 * 1024 * 1024) {
      throw PocketRecordingFormatException('recording limits must be positive');
    }
    if (bytes < 0 || bytes > maxBytes) {
      throw PocketRecordingFormatException('recording byte count is invalid');
    }
    if (!incomplete && incompleteReason != null) {
      throw PocketRecordingFormatException(
        'complete recording cannot have incompleteReason',
      );
    }
    if (this.entries.length > maxEntries) {
      throw PocketRecordingFormatException('recording has too many entries');
    }
    for (var index = 0; index < this.entries.length; index++) {
      if (this.entries[index].index != index) {
        throw PocketRecordingFormatException(
          'recording entry indexes are not contiguous',
        );
      }
    }
    if (version == 1 && this.entries.any(_entryRequiresRecordingV2)) {
      throw PocketRecordingFormatException(
        'recording version 1 cannot contain Worker or offload lanes',
      );
    }
    var workerEvents = 0;
    var offloadEvents = 0;
    var workerEventBytes = 0;
    var offloadEventBytes = 0;
    for (final entry in this.entries) {
      final traceClock = entry.result['traceClock'];
      if (traceClock is Map) {
        final workerLane = traceClock['workerEvents'] as List?;
        final offloadLane = traceClock['offloadEvents'] as List?;
        workerEvents += workerLane?.length ?? 0;
        offloadEvents += offloadLane?.length ?? 0;
        workerEventBytes += _traceEventBytes(workerLane);
        offloadEventBytes += _traceEventBytes(offloadLane);
      }
    }
    if (workerEvents + offloadEvents > pocketRecordingMaxTraceLaneEvents ||
        workerEventBytes + offloadEventBytes >
            pocketRecordingMaxTraceLaneBytes) {
      throw PocketRecordingFormatException(
        'recording Worker or offload trace lane exceeds its bounds',
      );
    }
  }

  factory PocketRecording.fromJsonString(String source) {
    if (source.length > 64 * 1024 * 1024) {
      throw PocketRecordingFormatException('recording JSON is too large');
    }
    return PocketRecording.fromJson(jsonDecode(source));
  }

  factory PocketRecording.fromJson(Object? value) {
    final map = _object(value, 'recording');
    _requireKeys(map, const <String>{
      'schema',
      'version',
      'metadata',
      'limits',
      'bytes',
      'incomplete',
      'incompleteReason',
      'entries',
    }, 'recording');
    _expectKeys(map, const <String>{
      'schema',
      'version',
      'metadata',
      'limits',
      'bytes',
      'incomplete',
      'incompleteReason',
      'entries',
    }, 'recording');
    if (map['schema'] != pocketRecordingSchema) {
      throw PocketRecordingFormatException('unsupported recording schema');
    }
    final version = _integer(map['version'], 'recording.version');
    if (version < 1 || version > pocketRecordingSchemaVersion) {
      throw PocketRecordingFormatException('unsupported recording version');
    }
    final limits = _object(map['limits'], 'recording.limits');
    _requireKeys(limits, const <String>{
      'maxEntries',
      'maxBytes',
    }, 'recording.limits');
    _expectKeys(limits, const <String>{
      'maxEntries',
      'maxBytes',
    }, 'recording.limits');
    final rawEntries = map['entries'];
    if (rawEntries is! List) {
      throw PocketRecordingFormatException(
        'recording.entries must be an array',
      );
    }
    final entries = <PocketRecordingEntry>[];
    for (final entry in rawEntries) {
      entries.add(PocketRecordingEntry.fromJson(entry));
    }
    final incomplete = map['incomplete'];
    if (incomplete is! bool) {
      throw PocketRecordingFormatException(
        'recording.incomplete must be boolean',
      );
    }
    final reason = map['incompleteReason'];
    if (reason != null && reason is! String) {
      throw PocketRecordingFormatException(
        'recording.incompleteReason must be string or null',
      );
    }
    final recording = PocketRecording(
      metadata: PocketRecordingMetadata.fromJson(map['metadata']),
      entries: entries,
      maxEntries: _integer(limits['maxEntries'], 'recording.limits.maxEntries'),
      maxBytes: _integer(limits['maxBytes'], 'recording.limits.maxBytes'),
      bytes: _integer(map['bytes'], 'recording.bytes'),
      incomplete: incomplete,
      version: version,
      incompleteReason: reason as String?,
    );
    var measuredBytes = 0;
    for (final entry in recording.entries) {
      measuredBytes += utf8.encode(pocketCanonicalJson(entry.toJson())).length;
    }
    if (measuredBytes != recording.bytes) {
      throw PocketRecordingFormatException(
        'recording.bytes does not match entries',
      );
    }
    return recording;
  }

  final PocketRecordingMetadata metadata;
  final List<PocketRecordingEntry> entries;
  final int maxEntries;
  final int maxBytes;
  final int bytes;
  final bool incomplete;
  final int version;
  final String? incompleteReason;

  bool get replayable => !incomplete && entries.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schema': pocketRecordingSchema,
    'version': version,
    'metadata': metadata.toJson(),
    'limits': <String, dynamic>{'maxEntries': maxEntries, 'maxBytes': maxBytes},
    'bytes': bytes,
    'incomplete': incomplete,
    'incompleteReason': incompleteReason,
    'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
  };

  String toJsonString() => pocketCanonicalJson(toJson());
}

/// Owns a bounded trace. Omitting a controller from [FfiPocketRuntime.open]
/// leaves the runtime's disabled path allocation-free.
