part of '../pocket_recording.dart';

String pocketCanonicalJson(Object? value) {
  final output = StringBuffer();
  _writeCanonicalJson(output, value, 0);
  return output.toString();
}

/// Validates and freezes the trace envelope attached to a host transaction.
/// Version 1 is the original pure UI clock lane. Version 2 adds optional
/// Worker and offload fact lanes while keeping those older archives readable.
Map<String, dynamic> pocketValidateTraceClockEnvelope(Object? value) {
  if (value is! Map) {
    throw const PocketRecordingFormatException(
      'trace clock envelope must be object',
    );
  }
  final map = _object(value, 'trace clock envelope');
  final version = map['version'];
  final isLegacy = version == null;
  if (isLegacy) {
    _expectKeys(map, const <String>{'idleMs', 'scalars'}, 'trace clock');
    _requireKeys(map, const <String>{'idleMs', 'scalars'}, 'trace clock');
  } else {
    if (version != 2) {
      throw const PocketRecordingFormatException(
        'unsupported trace clock envelope version',
      );
    }
    _expectKeys(map, const <String>{
      'version',
      'idleMs',
      'scalars',
      'workerEvents',
      'offloadEvents',
    }, 'trace clock');
    _requireKeys(map, const <String>{
      'version',
      'idleMs',
      'scalars',
    }, 'trace clock');
  }
  final idle = map['idleMs'];
  final scalars = map['scalars'];
  if (idle is! List || scalars is! List) {
    throw const PocketRecordingFormatException(
      'trace clock envelope arrays are required',
    );
  }
  if (idle.length > 1 << 16 || scalars.length > 1 << 16) {
    throw const PocketRecordingFormatException(
      'trace clock envelope is too large',
    );
  }
  final idleValues = <num>[];
  for (final item in idle) {
    if (item is! num || !item.isFinite || item < 0) {
      throw const PocketRecordingFormatException(
        'trace clock idleMs value is invalid',
      );
    }
    idleValues.add(item);
  }
  final scalarValues = <Map<String, dynamic>>[];
  for (final item in scalars) {
    if (item is! Map) {
      throw const PocketRecordingFormatException(
        'trace clock scalar is invalid',
      );
    }
    final scalar = _object(item, 'trace clock scalar');
    if (scalar.length != 2 ||
        scalar['kind'] is! String ||
        scalar['value'] is! num) {
      throw const PocketRecordingFormatException(
        'trace clock scalar shape is invalid',
      );
    }
    final scalarValue = scalar['value'] as num;
    final kind = scalar['kind'] as String;
    if (!scalarValue.isFinite || kind.length > 32) {
      throw const PocketRecordingFormatException(
        'trace clock scalar value is invalid',
      );
    }
    if (kind != 'dateNow' &&
        kind != 'mathRandom' &&
        kind != 'performanceNow' &&
        kind != 'hostTextAdvance') {
      throw const PocketRecordingFormatException(
        'trace clock scalar kind is invalid',
      );
    }
    if (kind == 'hostTextAdvance' && scalarValue < 0) {
      throw const PocketRecordingFormatException(
        'trace clock hostTextAdvance scalar must be non-negative',
      );
    }
    scalarValues.add(<String, dynamic>{'kind': kind, 'value': scalarValue});
  }

  final result = <String, dynamic>{
    if (!isLegacy) 'version': 2,
    'idleMs': idleValues,
    'scalars': scalarValues,
  };
  var laneBytes = 0;
  for (final lane in const <String>['workerEvents', 'offloadEvents']) {
    if (!map.containsKey(lane)) continue;
    final events = map[lane];
    if (events is! List || events.length > pocketRecordingMaxTraceLaneEvents) {
      throw PocketRecordingFormatException(
        'trace clock $lane must be a bounded array',
      );
    }
    var previousSequence = -1;
    final frozenEvents = <Map<String, dynamic>>[];
    for (final value in events) {
      if (value is! Map) {
        throw PocketRecordingFormatException(
          'trace clock $lane event must be an object',
        );
      }
      final event = _object(value, 'trace clock $lane event');
      _requireKeys(event, const <String>{
        'seq',
        'session',
        'kind',
        'data',
      }, 'trace clock $lane event');
      _expectKeys(event, const <String>{
        'seq',
        'session',
        'kind',
        'data',
      }, 'trace clock $lane event');
      final sequence = event['seq'];
      if (sequence is! int ||
          sequence < 0 ||
          sequence > 0x7fffffffffffffff ||
          sequence <= previousSequence) {
        throw PocketRecordingFormatException(
          'trace clock $lane event sequence is invalid',
        );
      }
      previousSequence = sequence;
      final session = _string(
        event['session'],
        'trace clock $lane event session',
        maxLength: 256,
      );
      final kind = _string(
        event['kind'],
        'trace clock $lane event kind',
        maxLength: 96,
      );
      if (session.isEmpty || kind.isEmpty || event['data'] is! Map) {
        throw PocketRecordingFormatException(
          'trace clock $lane event fields are invalid',
        );
      }
      final data =
          _freezeObject(
                _object(event['data'], 'trace clock $lane event data'),
                'trace clock $lane event data',
              )
              as Map<String, dynamic>;
      final frozen = <String, dynamic>{
        'seq': sequence,
        'session': session,
        'kind': kind,
        'data': data,
      };
      final eventBytes = utf8.encode(pocketCanonicalJson(frozen)).length;
      if (eventBytes > 16 * 1024 ||
          laneBytes > pocketRecordingMaxTraceLaneBytes - eventBytes) {
        throw PocketRecordingFormatException(
          'trace clock $lane exceeds its event byte limit',
        );
      }
      laneBytes += eventBytes;
      frozenEvents.add(Map<String, dynamic>.unmodifiable(frozen));
    }
    result[lane] = List<Map<String, dynamic>>.unmodifiable(frozenEvents);
  }
  return Map<String, dynamic>.unmodifiable(result);
}

int _traceEventBytes(List? events) {
  if (events == null) return 0;
  var total = 0;
  for (final event in events) {
    total += utf8.encode(pocketCanonicalJson(event)).length;
  }
  return total;
}

void _writeCanonicalJson(StringBuffer output, Object? value, int depth) {
  if (depth > 32)
    throw PocketRecordingFormatException('JSON nesting is too deep');
  if (value == null) {
    output.write('null');
  } else if (value is bool) {
    output.write(value ? 'true' : 'false');
  } else if (value is String) {
    if (value.length > 4 * 1024 * 1024) {
      throw PocketRecordingFormatException('JSON string is too long');
    }
    output.write(jsonEncode(value));
  } else if (value is int) {
    output.write(value);
  } else if (value is double) {
    if (!value.isFinite)
      throw PocketRecordingFormatException('JSON number is not finite');
    output.write(
      value == 0 ? (value.isNegative ? '-0.0' : '0') : value.toString(),
    );
  } else if (value is num) {
    if (!value.isFinite)
      throw PocketRecordingFormatException('JSON number is not finite');
    output.write(value.toString());
  } else if (value is Map) {
    final entries = <List<Object?>>[];
    for (final item in value.entries) {
      if (item.key is! String) {
        throw PocketRecordingFormatException(
          'JSON object keys must be strings',
        );
      }
      entries.add(<Object?>[item.key as String, item.value]);
    }
    entries.sort((a, b) => (a[0]! as String).compareTo(b[0]! as String));
    output.write('{');
    for (var index = 0; index < entries.length; index++) {
      if (index > 0) output.write(',');
      output.write(jsonEncode(entries[index][0]));
      output.write(':');
      _writeCanonicalJson(output, entries[index][1], depth + 1);
    }
    output.write('}');
  } else if (value is Iterable) {
    output.write('[');
    var index = 0;
    for (final item in value) {
      if (index++ > 0) output.write(',');
      _writeCanonicalJson(output, item, depth + 1);
    }
    output.write(']');
  } else {
    throw PocketRecordingFormatException(
      'unsupported JSON value: ${value.runtimeType}',
    );
  }
}

/// Compact pure-Dart SHA-256. Keeping this here avoids making the Flutter
/// renderer depend on a package used only by the service layer.
String pocketSha256(List<int> bytes) {
  final bitLength = bytes.length * 8;
  final padded = <int>[...bytes, 0x80];
  while (padded.length % 64 != 56) padded.add(0);
  for (var shift = 56; shift >= 0; shift -= 8)
    padded.add((bitLength >> shift) & 0xff);
  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;
  const k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];
  const mask = 0xffffffff;
  int rotr(int value, int bits) =>
      ((value >> bits) | (value << (32 - bits))) & mask;
  int add32(Iterable<int> values) =>
      values.fold<int>(0, (sum, item) => (sum + item) & mask);
  for (var offset = 0; offset < padded.length; offset += 64) {
    final words = List<int>.filled(64, 0);
    for (var index = 0; index < 16; index++) {
      final start = offset + index * 4;
      words[index] =
          (padded[start] << 24) |
          (padded[start + 1] << 16) |
          (padded[start + 2] << 8) |
          padded[start + 3];
    }
    for (var index = 16; index < 64; index++) {
      final word15 = words[index - 15];
      final word2 = words[index - 2];
      final s0 = rotr(word15, 7) ^ rotr(word15, 18) ^ (word15 >> 3);
      final s1 = rotr(word2, 17) ^ rotr(word2, 19) ^ (word2 >> 10);
      words[index] = add32(<int>[words[index - 16], s0, words[index - 7], s1]);
    }
    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;
    var f = h5;
    var g = h6;
    var h = h7;
    for (var index = 0; index < 64; index++) {
      final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
      final ch = (e & f) ^ ((~e) & g);
      final temp1 = add32(<int>[h, s1, ch, k[index], words[index]]);
      final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = add32(<int>[s0, maj]);
      h = g;
      g = f;
      f = e;
      e = add32(<int>[d, temp1]);
      d = c;
      c = b;
      b = a;
      a = add32(<int>[temp1, temp2]);
    }
    h0 = add32(<int>[h0, a]);
    h1 = add32(<int>[h1, b]);
    h2 = add32(<int>[h2, c]);
    h3 = add32(<int>[h3, d]);
    h4 = add32(<int>[h4, e]);
    h5 = add32(<int>[h5, f]);
    h6 = add32(<int>[h6, g]);
    h7 = add32(<int>[h7, h]);
  }
  final output = StringBuffer();
  for (final word in <int>[h0, h1, h2, h3, h4, h5, h6, h7]) {
    output.write(word.toRadixString(16).padLeft(8, '0'));
  }
  return output.toString();
}

Map<String, dynamic> _object(Object? value, String field) {
  if (value is! Map)
    throw PocketRecordingFormatException('$field must be an object');
  for (final key in value.keys) {
    if (key is! String)
      throw PocketRecordingFormatException('$field has a non-string key');
  }
  return Map<String, dynamic>.from(value);
}

void _expectKeys(
  Map<String, dynamic> value,
  Set<String> allowed,
  String field,
) {
  for (final key in value.keys) {
    if (!allowed.contains(key))
      throw PocketRecordingFormatException('$field contains unknown key $key');
  }
}

void _requireKeys(
  Map<String, dynamic> value,
  Set<String> required,
  String field,
) {
  for (final key in required) {
    if (!value.containsKey(key)) {
      throw PocketRecordingFormatException(
        '$field is missing required key $key',
      );
    }
  }
}

Map<String, dynamic> _freezeRecordingResult(Map<String, dynamic> value) {
  final frozen = _freezeObject(value, 'entry.result') as Map<String, dynamic>;
  if (!frozen.containsKey('traceClock')) return frozen;
  final result = Map<String, dynamic>.from(frozen);
  result['traceClock'] = pocketValidateTraceClockEnvelope(frozen['traceClock']);
  return Map<String, dynamic>.unmodifiable(result);
}

void _validateRecordingEntry(
  String kind,
  Map<String, dynamic> args,
  Map<String, dynamic> result,
  Map<String, dynamic>? error,
) {
  switch (kind) {
    case 'workerConfigure':
      _expectKeys(args, const <String>{
        'workerBytecode',
        'config',
        'configSha256',
      }, 'workerConfigure.args');
      _requireKeys(args, const <String>{
        'workerBytecode',
        'config',
        'configSha256',
      }, 'workerConfigure.args');
      _validateAssetDescriptor(
        args['workerBytecode'],
        'workerConfigure.bytecode',
      );
      final config = _object(args['config'], 'workerConfigure.config');
      const configKeys = <String>{
        'protocolVersion',
        'nativeGeneration',
        'bindingGeneration',
        'tickHz',
        'expectedRuntimeAbi',
        'declaration',
        'policy',
        'limits',
      };
      _expectKeys(config, configKeys, 'workerConfigure.config');
      _requireKeys(config, configKeys, 'workerConfigure.config');
      for (final field in const <String>[
        'protocolVersion',
        'nativeGeneration',
        'bindingGeneration',
        'tickHz',
      ]) {
        _validateBoundedInteger(config[field], 'workerConfigure.config.$field');
      }
      _string(
        config['expectedRuntimeAbi'],
        'workerConfigure.config.expectedRuntimeAbi',
        maxLength: 4096,
      );
      _object(config['declaration'], 'workerConfigure.config.declaration');
      final policy = _object(config['policy'], 'workerConfigure.config.policy');
      _expectKeys(policy, const <String>{
        'requiredCapabilities',
        'allowedHttpOrigins',
      }, 'workerConfigure.config.policy');
      _requireKeys(policy, const <String>{
        'requiredCapabilities',
        'allowedHttpOrigins',
      }, 'workerConfigure.config.policy');
      _validateStringArray(
        policy['requiredCapabilities'],
        'workerConfigure.config.policy.requiredCapabilities',
      );
      _validateStringArray(
        policy['allowedHttpOrigins'],
        'workerConfigure.config.policy.allowedHttpOrigins',
      );
      final limits = _object(config['limits'], 'workerConfigure.config.limits');
      const limitKeys = <String>{
        'heapBytes',
        'stackBytes',
        'turnBudgetMicros',
        'windowMicros',
        'quotaMicros',
      };
      _expectKeys(limits, limitKeys, 'workerConfigure.config.limits');
      _requireKeys(limits, limitKeys, 'workerConfigure.config.limits');
      for (final item in limits.entries) {
        _validateBoundedInteger(
          item.value,
          'workerConfigure.config.limits.${item.key}',
        );
      }
      _validateSha256(args['configSha256'], 'workerConfigure.configSha256');
      if (args['configSha256'] !=
          pocketSha256(utf8.encode(pocketCanonicalJson(config)))) {
        throw const PocketRecordingFormatException(
          'workerConfigure.config SHA-256 mismatch',
        );
      }
      _requireVersion2TraceClock(result, 'workerConfigure.result');
      _expectKeys(result, const <String>{
        'configured',
        'traceClock',
      }, 'workerConfigure.result');
      if (result.containsKey('configured') && result['configured'] is! bool) {
        throw const PocketRecordingFormatException(
          'workerConfigure.result.configured must be boolean',
        );
      }
      if (error == null && result['configured'] != true) {
        throw const PocketRecordingFormatException(
          'workerConfigure.result must confirm configuration',
        );
      }
      break;
    case 'offloadConfigure':
      _expectKeys(args, const <String>{'config'}, 'offloadConfigure.args');
      _requireKeys(args, const <String>{'config'}, 'offloadConfigure.args');
      final config = _object(args['config'], 'offloadConfigure.config');
      _expectKeys(config, const <String>{
        'generation',
        'session',
        'timeoutMs',
        'methods',
      }, 'offloadConfigure.config');
      _requireKeys(config, const <String>{
        'generation',
        'session',
        'timeoutMs',
        'methods',
      }, 'offloadConfigure.config');
      for (final key in const <String>['generation', 'session', 'timeoutMs']) {
        _validateBoundedInteger(config[key], 'offloadConfigure.config.$key');
      }
      _validateStringArray(
        config['methods'],
        'offloadConfigure.config.methods',
      );
      _requireVersion2TraceClock(result, 'offloadConfigure.result');
      _expectKeys(result, const <String>{
        'configured',
        'traceClock',
      }, 'offloadConfigure.result');
      if (result.containsKey('configured') && result['configured'] is! bool) {
        throw const PocketRecordingFormatException(
          'offloadConfigure.result.configured must be boolean',
        );
      }
      if (error == null && result['configured'] != true) {
        throw const PocketRecordingFormatException(
          'offloadConfigure.result must confirm configuration',
        );
      }
      break;
    case 'externalWork':
      _expectKeys(args, const <String>{'source'}, 'externalWork.args');
      _requireKeys(args, const <String>{'source'}, 'externalWork.args');
      _string(args['source'], 'externalWork.args.source', maxLength: 64);
      _expectKeys(result, const <String>{
        'notified',
        'traceClock',
      }, 'externalWork.result');
      if (result.containsKey('notified') && result['notified'] is! bool) {
        throw const PocketRecordingFormatException(
          'externalWork.result.notified must be boolean',
        );
      }
      if (error == null && result['notified'] != true) {
        throw const PocketRecordingFormatException(
          'externalWork.result must confirm notification',
        );
      }
      if (!result.containsKey('traceClock')) {
        throw const PocketRecordingFormatException(
          'externalWork.result is missing traceClock',
        );
      }
      break;
    case 'asyncStop':
      _expectKeys(args, const <String>{}, 'asyncStop.args');
      _requireVersion2TraceClock(result, 'asyncStop.result');
      _expectKeys(result, const <String>{
        'stopped',
        'traceClock',
      }, 'asyncStop.result');
      if (result.containsKey('stopped') && result['stopped'] is! bool) {
        throw const PocketRecordingFormatException(
          'asyncStop.result.stopped must be boolean',
        );
      }
      if (error == null && result['stopped'] != true) {
        throw const PocketRecordingFormatException(
          'asyncStop.result must confirm stop',
        );
      }
      break;
    case 'captureStop':
      _expectKeys(args, const <String>{}, 'captureStop.args');
      if (result['traceClock'] is! Map) {
        throw const PocketRecordingFormatException(
          'captureStop.result must contain a trace clock envelope',
        );
      }
      _expectKeys(result, const <String>{
        'captured',
        'traceClock',
      }, 'captureStop.result');
      if (result.containsKey('captured') && result['captured'] is! bool) {
        throw const PocketRecordingFormatException(
          'captureStop.result.captured must be boolean',
        );
      }
      if (error == null && result['captured'] != true) {
        throw const PocketRecordingFormatException(
          'captureStop.result must confirm trace capture',
        );
      }
      break;
  }
}

void _validateAssetDescriptor(Object? value, String field) {
  final descriptor = _object(value, field);
  _expectKeys(descriptor, const <String>{'key', 'bytes', 'sha256'}, field);
  _requireKeys(descriptor, const <String>{'key', 'bytes', 'sha256'}, field);
  if (_string(descriptor['key'], '$field.key', maxLength: 4096).isEmpty) {
    throw PocketRecordingFormatException('$field.key is invalid');
  }
  final bytes = descriptor['bytes'];
  if (bytes is! int || bytes < 0 || bytes > 64 * 1024 * 1024) {
    throw PocketRecordingFormatException('$field.bytes is invalid');
  }
  _validateSha256(descriptor['sha256'], '$field.sha256');
}

void _requireVersion2TraceClock(Map<String, dynamic> result, String field) {
  final traceClock = result['traceClock'];
  if (traceClock is! Map || traceClock['version'] != 2) {
    throw PocketRecordingFormatException(
      '$field must contain a version 2 trace clock envelope',
    );
  }
}

void _validateStringArray(Object? value, String field) {
  if (value is! List ||
      value.length > 256 ||
      value.any((item) => item is! String)) {
    throw PocketRecordingFormatException(
      '$field must be a bounded string array',
    );
  }
  final strings = value.cast<String>();
  if (strings.any((item) => item.length > 4096)) {
    throw PocketRecordingFormatException('$field contains an oversized entry');
  }
}

void _validateBoundedInteger(Object? value, String field) {
  if (value is! int || value < 0 || value > 0x7fffffffffffffff) {
    throw PocketRecordingFormatException('$field must be a bounded integer');
  }
}

bool _entryRequiresRecordingV2(PocketRecordingEntry entry) {
  if (entry.kind == 'workerConfigure' ||
      entry.kind == 'offloadConfigure' ||
      entry.kind == 'externalWork' ||
      entry.kind == 'captureStop' ||
      entry.kind == 'asyncStop') {
    return true;
  }
  final traceClock = entry.result['traceClock'];
  return traceClock is Map &&
      (traceClock['version'] == 2 ||
          traceClock.containsKey('workerEvents') ||
          traceClock.containsKey('offloadEvents'));
}

String _string(Object? value, String field, {int maxLength = 4096}) {
  if (value is! String || value.length > maxLength) {
    throw PocketRecordingFormatException('$field must be a bounded string');
  }
  return value;
}

int _integer(Object? value, String field) {
  if (value is! int || value < 0)
    throw PocketRecordingFormatException(
      '$field must be a non-negative integer',
    );
  return value;
}

double _finiteNumber(Object? value, String field) {
  if (value is! num || !value.isFinite)
    throw PocketRecordingFormatException('$field must be finite');
  return value.toDouble();
}

void _validateFinite(double value, String field) {
  if (!value.isFinite)
    throw PocketRecordingFormatException('$field must be finite');
}

void _validateSha256(String value, String field) {
  if (value.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
    throw PocketRecordingFormatException(
      '$field must be a lowercase SHA-256 digest',
    );
  }
}

void _validateError(Map<String, dynamic> error) {
  _expectKeys(error, const <String>{'type', 'message'}, 'entry.error');
  _string(error['type'], 'entry.error.type', maxLength: 128);
  _string(error['message'], 'entry.error.message', maxLength: 4096);
}

Object? _freezeObject(Object? value, String field, [int depth = 0]) {
  if (depth > 16)
    throw PocketRecordingFormatException('$field is too deeply nested');
  if (value == null || value is String || value is bool || value is int)
    return value;
  if (value is double) {
    if (!value.isFinite)
      throw PocketRecordingFormatException(
        '$field contains a non-finite number',
      );
    return value;
  }
  if (value is num) {
    if (!value.isFinite)
      throw PocketRecordingFormatException(
        '$field contains a non-finite number',
      );
    return value.toDouble();
  }
  if (value is Map) {
    final result = <String, dynamic>{};
    for (final entry in value.entries) {
      if (entry.key is! String)
        throw PocketRecordingFormatException('$field has a non-string key');
      result[entry.key as String] = _freezeObject(
        entry.value,
        field,
        depth + 1,
      );
    }
    return Map<String, dynamic>.unmodifiable(result);
  }
  if (value is Iterable) {
    return List<Object?>.unmodifiable(
      value.map((item) => _freezeObject(item, field, depth + 1)),
    );
  }
  throw PocketRecordingFormatException('$field contains an unsupported value');
}

int _positiveLimit(int value, String field) {
  if (value < 1 || value > 64 * 1024 * 1024)
    throw RangeError.range(value, 1, 64 * 1024 * 1024, field);
  return value;
}

Map<String, Uint8List> _copyBytesMap(Map<String, Uint8List> source) {
  final result = <String, Uint8List>{};
  var totalBytes = 0;
  for (final entry in source.entries) {
    if (entry.key.isEmpty || entry.key.length > 4096)
      throw ArgumentError.value(entry.key, 'asset key');
    if (entry.value.length > 64 * 1024 * 1024 ||
        totalBytes > 64 * 1024 * 1024 - entry.value.length) {
      throw ArgumentError.value(entry.key, 'asset map', 'assets are too large');
    }
    result[entry.key] = Uint8List.fromList(entry.value);
    totalBytes += entry.value.length;
  }
  return Map<String, Uint8List>.unmodifiable(result);
}
