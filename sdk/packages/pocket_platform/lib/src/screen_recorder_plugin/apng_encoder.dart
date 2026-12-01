part of '../screen_recorder_plugin.dart';

const List<int> _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];

final Uint32List _crc32Table = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}();

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (var i = 0; i < bytes.length; i++) {
    crc = _crc32Table[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

final class _ParsedPngFrame {
  const _ParsedPngFrame({
    required this.ihdr,
    required this.plte,
    required this.trns,
    required this.idatPayload,
  });

  final Uint8List ihdr;
  final Uint8List? plte;
  final Uint8List? trns;
  final Uint8List idatPayload;
}

_ParsedPngFrame _parsePngFrame(Uint8List pngBytes) {
  if (pngBytes.length < 33) {
    throw const FormatException('PNG payload too small');
  }
  for (var i = 0; i < _pngSignature.length; i++) {
    if (pngBytes[i] != _pngSignature[i]) {
      throw const FormatException('Invalid PNG signature');
    }
  }
  Uint8List? ihdr;
  Uint8List? plte;
  Uint8List? trns;
  final idatBuilder = BytesBuilder(copy: false);
  var seenIend = false;
  var offset = 8;
  while (offset + 12 <= pngBytes.length) {
    final header = ByteData.sublistView(pngBytes, offset, offset + 8);
    final length = header.getUint32(0, Endian.big);
    final dataStart = offset + 8;
    final dataEnd = dataStart + length;
    if (length > pngBytes.length || dataEnd + 4 > pngBytes.length) {
      throw const FormatException('Truncated PNG chunk');
    }
    final type = String.fromCharCodes(pngBytes.sublist(offset + 4, offset + 8));
    final data = pngBytes.sublist(dataStart, dataEnd);
    if (type == 'IHDR') {
      if (length != 13) {
        throw const FormatException('Invalid IHDR chunk length');
      }
      ihdr = data;
    } else if (type == 'PLTE') {
      plte = data;
    } else if (type == 'tRNS') {
      trns = data;
    } else if (type == 'IDAT') {
      idatBuilder.add(data);
    } else if (type == 'IEND') {
      seenIend = true;
      break;
    }
    offset = dataEnd + 4;
  }
  final idatPayload = idatBuilder.takeBytes();
  if (ihdr == null || idatPayload.isEmpty || !seenIend) {
    throw const FormatException('PNG missing IHDR, IDAT, or IEND chunk');
  }
  return _ParsedPngFrame(
    ihdr: ihdr,
    plte: plte,
    trns: trns,
    idatPayload: idatPayload,
  );
}

Uint8List _buildPngChunk(String type, List<int> payload) {
  final typeBytes = type.codeUnits;
  if (typeBytes.length != 4) {
    throw ArgumentError.value(type, 'type', 'must be 4 ASCII chars');
  }
  final body = Uint8List(4 + payload.length);
  body.setRange(0, 4, typeBytes);
  if (payload.isNotEmpty) {
    body.setRange(4, body.length, payload);
  }
  final crc = _crc32(body);

  final chunk = Uint8List(12 + payload.length);
  final view = ByteData.sublistView(chunk);
  view.setUint32(0, payload.length, Endian.big);
  chunk.setRange(4, 4 + body.length, body);
  view.setUint32(4 + body.length, crc, Endian.big);
  return chunk;
}

Uint8List _buildActlChunk(int frameCount, {int numPlays = 0}) {
  final payload = Uint8List(8);
  final view = ByteData.sublistView(payload);
  view.setUint32(0, frameCount, Endian.big);
  view.setUint32(4, numPlays, Endian.big);
  return _buildPngChunk('acTL', payload);
}

Uint8List _buildFctlChunk({
  required int sequenceNumber,
  required int width,
  required int height,
  required int delayMs,
}) {
  final payload = Uint8List(26);
  final view = ByteData.sublistView(payload);
  view.setUint32(0, sequenceNumber, Endian.big);
  view.setUint32(4, width, Endian.big);
  view.setUint32(8, height, Endian.big);
  view.setUint32(12, 0, Endian.big); // x_offset
  view.setUint32(16, 0, Endian.big); // y_offset
  view.setUint16(20, delayMs.clamp(16, 60000), Endian.big); // delay_num
  view.setUint16(22, 1000, Endian.big); // delay_den
  payload[24] = 0; // APNG_DISPOSE_OP_NONE
  payload[25] = 0; // APNG_BLEND_OP_SOURCE
  return _buildPngChunk('fcTL', payload);
}

Uint8List _buildFdatChunk({
  required int sequenceNumber,
  required Uint8List idatPayload,
}) {
  final payload = Uint8List(4 + idatPayload.length);
  ByteData.sublistView(payload).setUint32(0, sequenceNumber, Endian.big);
  payload.setRange(4, payload.length, idatPayload);
  return _buildPngChunk('fdAT', payload);
}

/// Encodes recorded PNG frames into a spec-compliant APNG byte stream.
Uint8List _encodeApng(List<PocketScreenRecorderFrame> frames) {
  if (frames.isEmpty) {
    throw const FormatException('Cannot encode APNG with 0 frames');
  }
  final parsedFrames = <_ParsedPngFrame>[
    for (final frame in frames) _parsePngFrame(frame.pngBytes),
  ];
  final baseIhdr = parsedFrames.first.ihdr;
  for (var i = 1; i < parsedFrames.length; i++) {
    if (!_bytesEqual(baseIhdr, parsedFrames[i].ihdr)) {
      throw const FormatException('All APNG frames must share identical IHDR');
    }
  }
  final ihdrView = ByteData.sublistView(baseIhdr);
  final width = ihdrView.getUint32(0, Endian.big);
  final height = ihdrView.getUint32(4, Endian.big);

  final output = BytesBuilder(copy: false);
  output.add(_pngSignature);
  output.add(_buildPngChunk('IHDR', baseIhdr));
  output.add(_buildActlChunk(frames.length));
  if (parsedFrames.first.plte case final plte?) {
    output.add(_buildPngChunk('PLTE', plte));
  }
  if (parsedFrames.first.trns case final trns?) {
    output.add(_buildPngChunk('tRNS', trns));
  }

  var seq = 0;
  output.add(
    _buildFctlChunk(
      sequenceNumber: seq++,
      width: width,
      height: height,
      delayMs: frames.first.delayMs,
    ),
  );
  output.add(_buildPngChunk('IDAT', parsedFrames.first.idatPayload));

  for (var i = 1; i < frames.length; i++) {
    output.add(
      _buildFctlChunk(
        sequenceNumber: seq++,
        width: width,
        height: height,
        delayMs: frames[i].delayMs,
      ),
    );
    output.add(
      _buildFdatChunk(
        sequenceNumber: seq++,
        idatPayload: parsedFrames[i].idatPayload,
      ),
    );
  }
  output.add(_buildPngChunk('IEND', const <int>[]));
  return output.takeBytes();
}
