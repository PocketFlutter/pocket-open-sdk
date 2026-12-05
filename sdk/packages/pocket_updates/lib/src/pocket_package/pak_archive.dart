part of '../pocket_package.dart';

final class PocketPakBlobEntry {
  const PocketPakBlobEntry({
    required this.key,
    required this.data,
    this.dtype = 0,
  });

  final String key;
  final List<int> data;
  final int dtype;
}

int _fnv1a32(List<int> bytes) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < bytes.length; i++) {
    hash ^= bytes[i] & 0xff;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}

int _alignPak(int n) => (n + (_pakAlign - 1)) & ~(_pakAlign - 1);

/// Deterministic `.pak` binary encoder for tests and local packaging.
Uint8List encodePocketPak(List<PocketPakBlobEntry> entriesIn) {
  final entries = [...entriesIn]..sort((a, b) => a.key.compareTo(b.key));
  final seen = <String>{};
  final encodedNames = <Uint8List>[];
  for (final entry in entries) {
    if (entry.key.isEmpty ||
        entry.key.trim() != entry.key ||
        _hasControlChars(entry.key) ||
        !seen.add(entry.key)) {
      throw PocketPackageException(
        'invalid or duplicate PAK key ${entry.key}',
        code: 'pak-layout',
      );
    }
    final nameBytes = Uint8List.fromList(utf8.encode(entry.key));
    if (nameBytes.isEmpty || nameBytes.length > 0xffff) {
      throw PocketPackageException(
        'PAK key ${entry.key} exceeds 65535 UTF-8 bytes',
        code: 'pak-layout',
      );
    }
    if (entry.data.isEmpty) {
      throw PocketPackageException(
        'PAK entry ${entry.key} must not be empty',
        code: 'pak-layout',
      );
    }
    if (entry.dtype < 0 || entry.dtype > 0xff) {
      throw PocketPackageException(
        'PAK entry ${entry.key} has invalid dtype ${entry.dtype}',
        code: 'pak-layout',
      );
    }
    encodedNames.add(nameBytes);
  }
  const dirOffset = _pakHeaderSize;
  final namesOffset = dirOffset + entries.length * _pakEntrySize;
  var nameCursor = 0;
  final nameOffsets = <int>[];
  for (final name in encodedNames) {
    nameOffsets.add(nameCursor);
    nameCursor += name.length;
  }
  final blobsOffset = _alignPak(namesOffset + nameCursor);
  var blobCursor = blobsOffset;
  final blobOffsets = <int>[];
  for (final entry in entries) {
    blobOffsets.add(blobCursor);
    blobCursor += _alignPak(entry.data.length);
  }
  final out = Uint8List(blobCursor);
  final view = ByteData.sublistView(out);
  view.setUint32(0, _pakMagic, Endian.little);
  view.setUint16(4, _pakVersion, Endian.little);
  view.setUint16(6, 0, Endian.little);
  view.setUint32(8, entries.length, Endian.little);
  view.setUint32(12, dirOffset, Endian.little);
  view.setUint32(16, namesOffset, Endian.little);
  view.setUint32(20, blobsOffset, Endian.little);
  view.setUint32(24, out.length, Endian.little);
  view.setUint32(28, 0, Endian.little);
  for (var index = 0; index < entries.length; index++) {
    final entryOffset = dirOffset + index * _pakEntrySize;
    final entry = entries[index];
    final nameBytes = encodedNames[index];
    view.setUint32(entryOffset + 0, _fnv1a32(nameBytes), Endian.little);
    view.setUint32(entryOffset + 4, blobOffsets[index], Endian.little);
    view.setUint32(entryOffset + 8, entry.data.length, Endian.little);
    view.setUint32(entryOffset + 12, nameOffsets[index], Endian.little);
    view.setUint16(entryOffset + 16, nameBytes.length, Endian.little);
    out[entryOffset + 18] = entry.dtype & 0xff;
    out[entryOffset + 19] = 0;
    view.setUint32(entryOffset + 20, 0, Endian.little);
    out.setRange(
      namesOffset + nameOffsets[index],
      namesOffset + nameOffsets[index] + nameBytes.length,
      nameBytes,
    );
    out.setRange(
      blobOffsets[index],
      blobOffsets[index] + entry.data.length,
      entry.data,
    );
  }
  return out;
}

/// Parses a binary `.pak` archive into ordered, gap-free [PocketPakPart] slices
/// (`metadata` for header/directory/padding and `blob` for each named entry).
List<PocketPakPart> parsePocketPakLayout(Uint8List file) {
  if (file.length < _pakHeaderSize) {
    throw const PocketPackageException(
      'PAK is smaller than header size',
      code: 'pak-layout',
    );
  }
  final view = ByteData.sublistView(file);
  if (view.getUint32(0, Endian.little) != _pakMagic ||
      view.getUint16(4, Endian.little) != _pakVersion) {
    throw const PocketPackageException(
      'invalid PAK magic or version',
      code: 'pak-layout',
    );
  }
  final entryCount = view.getUint32(8, Endian.little);
  final directoryOffset = view.getUint32(12, Endian.little);
  final namesOffset = view.getUint32(16, Endian.little);
  final blobsOffset = view.getUint32(20, Endian.little);
  final declaredSize = view.getUint32(24, Endian.little);
  final directoryEnd = directoryOffset + entryCount * _pakEntrySize;
  if (declaredSize != file.length ||
      directoryOffset < _pakHeaderSize ||
      directoryEnd > namesOffset ||
      namesOffset > blobsOffset ||
      blobsOffset > file.length) {
    throw const PocketPackageException(
      'invalid PAK header offsets',
      code: 'pak-layout',
    );
  }
  final ranges = <({int offset, int size, String key, int dtype})>[];
  final seenKeys = <String>{};
  for (var index = 0; index < entryCount; index++) {
    final entryOffset = directoryOffset + index * _pakEntrySize;
    final blobOffset = view.getUint32(entryOffset + 4, Endian.little);
    final blobSize = view.getUint32(entryOffset + 8, Endian.little);
    final nameOffset = view.getUint32(entryOffset + 12, Endian.little);
    final nameSize = view.getUint16(entryOffset + 16, Endian.little);
    final dtype = file[entryOffset + 18];
    if (nameSize <= 0 ||
        namesOffset + nameOffset + nameSize > blobsOffset ||
        blobOffset < blobsOffset ||
        blobSize <= 0 ||
        blobOffset + blobSize > file.length) {
      throw const PocketPackageException(
        'invalid or empty PAK directory entry',
        code: 'pak-layout',
      );
    }
    final String key;
    try {
      key = utf8.decode(
        Uint8List.sublistView(
          file,
          namesOffset + nameOffset,
          namesOffset + nameOffset + nameSize,
        ),
      );
    } on FormatException {
      throw const PocketPackageException(
        'invalid UTF-8 in PAK directory key',
        code: 'pak-layout',
      );
    }
    if (key.isEmpty ||
        key.trim() != key ||
        _hasControlChars(key) ||
        !seenKeys.add(key)) {
      throw PocketPackageException(
        'invalid or duplicate PAK directory key $key',
        code: 'pak-layout',
      );
    }
    ranges.add((offset: blobOffset, size: blobSize, key: key, dtype: dtype));
  }
  ranges.sort((a, b) => a.offset.compareTo(b.offset));
  for (var i = 1; i < ranges.length; i++) {
    if (ranges[i].offset < ranges[i - 1].offset + ranges[i - 1].size) {
      throw const PocketPackageException(
        'overlapping or aliased PAK blob ranges',
        code: 'pak-layout',
      );
    }
  }
  final parts = <PocketPakPart>[];
  var cursor = 0;
  String sliceSha(int start, int end) =>
      crypto.sha256.convert(Uint8List.sublistView(file, start, end)).toString();
  for (final range in ranges) {
    if (range.offset > cursor) {
      parts.add(
        PocketPakPart(
          offset: cursor,
          size: range.offset - cursor,
          sha256: sliceSha(cursor, range.offset),
          kind: 'metadata',
        ),
      );
    }
    parts.add(
      PocketPakPart(
        offset: range.offset,
        size: range.size,
        sha256: sliceSha(range.offset, range.offset + range.size),
        kind: 'blob',
        key: range.key,
        dtype: range.dtype,
      ),
    );
    cursor = range.offset + range.size;
  }
  if (cursor < file.length) {
    parts.add(
      PocketPakPart(
        offset: cursor,
        size: file.length - cursor,
        sha256: sliceSha(cursor, file.length),
        kind: 'metadata',
      ),
    );
  }
  if (parts.isEmpty && file.isNotEmpty) {
    parts.add(
      PocketPakPart(
        offset: 0,
        size: file.length,
        sha256: sliceSha(0, file.length),
        kind: 'metadata',
      ),
    );
  }
  return List<PocketPakPart>.unmodifiable(parts);
}

Future<void> _verifyPakAnnotations(
  PocketPackageManifest manifest,
  File pakFile,
) async {
  final hasAnnotations = manifest.pak.parts.any(
    (part) => part.kind != null || part.key != null || part.dtype != null,
  );
  final fileSize = manifest.pak.size;
  var hasPakMagic = false;
  if (fileSize >= _pakHeaderSize) {
    final headerBuilder = BytesBuilder(copy: false);
    await for (final chunk in pakFile.openRead(0, _pakHeaderSize)) {
      headerBuilder.add(chunk);
    }
    final headerBytes = headerBuilder.takeBytes();
    if (headerBytes.length == _pakHeaderSize) {
      final headerView = ByteData.sublistView(headerBytes);
      hasPakMagic = headerView.getUint32(0, Endian.little) == _pakMagic;
    }
  }
  if (!hasAnnotations && !hasPakMagic) {
    return;
  }
  if (fileSize < _pakHeaderSize) {
    throw const PocketPackageException(
      'annotated PAK is smaller than PAK header size',
      code: 'pak-layout',
    );
  }
  final headerBuilder = BytesBuilder(copy: false);
  await for (final chunk in pakFile.openRead(0, _pakHeaderSize)) {
    headerBuilder.add(chunk);
  }
  final headerBytes = headerBuilder.takeBytes();
  final headerView = ByteData.sublistView(headerBytes);
  if (headerView.getUint32(0, Endian.little) != _pakMagic ||
      headerView.getUint16(4, Endian.little) != _pakVersion) {
    throw const PocketPackageException(
      'invalid PAK magic or version',
      code: 'pak-layout',
    );
  }
  final entryCount = headerView.getUint32(8, Endian.little);
  final directoryOffset = headerView.getUint32(12, Endian.little);
  final namesOffset = headerView.getUint32(16, Endian.little);
  final blobsOffset = headerView.getUint32(20, Endian.little);
  final declaredSize = headerView.getUint32(24, Endian.little);
  final directoryEnd = directoryOffset + entryCount * _pakEntrySize;
  if (declaredSize != fileSize ||
      directoryOffset < _pakHeaderSize ||
      directoryEnd > namesOffset ||
      namesOffset > blobsOffset ||
      blobsOffset > fileSize) {
    throw const PocketPackageException(
      'invalid PAK header offsets',
      code: 'pak-layout',
    );
  }
  final prefixBuilder = BytesBuilder(copy: false);
  await for (final chunk in pakFile.openRead(0, blobsOffset)) {
    prefixBuilder.add(chunk);
  }
  final prefixBytes = prefixBuilder.takeBytes();
  final view = ByteData.sublistView(prefixBytes);
  final dirEntries = <({int offset, int size, String key, int dtype})>[];
  final seenKeys = <String>{};
  for (var index = 0; index < entryCount; index++) {
    final entryOffset = directoryOffset + index * _pakEntrySize;
    final blobOffset = view.getUint32(entryOffset + 4, Endian.little);
    final blobSize = view.getUint32(entryOffset + 8, Endian.little);
    final nameOffset = view.getUint32(entryOffset + 12, Endian.little);
    final nameSize = view.getUint16(entryOffset + 16, Endian.little);
    final dtype = prefixBytes[entryOffset + 18];
    if (nameSize <= 0 ||
        namesOffset + nameOffset + nameSize > blobsOffset ||
        blobOffset < blobsOffset ||
        blobSize <= 0 ||
        blobOffset + blobSize > fileSize) {
      throw const PocketPackageException(
        'invalid or empty PAK directory entry',
        code: 'pak-layout',
      );
    }
    final String key;
    try {
      key = utf8.decode(
        Uint8List.sublistView(
          prefixBytes,
          namesOffset + nameOffset,
          namesOffset + nameOffset + nameSize,
        ),
      );
    } on FormatException {
      throw const PocketPackageException(
        'invalid UTF-8 in PAK directory key',
        code: 'pak-layout',
      );
    }
    if (key.isEmpty ||
        key.trim() != key ||
        _hasControlChars(key) ||
        !seenKeys.add(key)) {
      throw PocketPackageException(
        'invalid or duplicate PAK directory key $key',
        code: 'pak-layout',
      );
    }
    dirEntries.add((
      offset: blobOffset,
      size: blobSize,
      key: key,
      dtype: dtype,
    ));
  }
  dirEntries.sort((a, b) => a.offset.compareTo(b.offset));
  for (var index = 1; index < dirEntries.length; index++) {
    final prev = dirEntries[index - 1];
    final curr = dirEntries[index];
    if (curr.offset < prev.offset + prev.size) {
      throw const PocketPackageException(
        'overlapping or aliased PAK blob ranges',
        code: 'pak-layout',
      );
    }
  }
  if (hasAnnotations) {
    final annotatedBlobs =
        manifest.pak.parts
            .where((part) => part.kind == 'blob' || part.key != null)
            .toList()
          ..sort((a, b) => a.offset.compareTo(b.offset));
    if (annotatedBlobs.length != dirEntries.length) {
      throw const PocketPackageException(
        'PAK directory entry count does not match signed pak.parts annotations',
        code: 'pak-layout',
      );
    }
    for (var i = 0; i < dirEntries.length; i++) {
      final dir = dirEntries[i];
      final part = annotatedBlobs[i];
      if (part.offset != dir.offset ||
          part.size != dir.size ||
          (part.key != null && part.key != dir.key) ||
          (part.dtype != null && part.dtype != dir.dtype)) {
        throw const PocketPackageException(
          'PAK directory entry does not match signed pak.parts annotation',
          code: 'pak-layout',
        );
      }
    }
  }
}

Future<Map<String, File>> _decodeBundleInWorker({
  required String archivePath,
  required String outputDirectory,
  required int maxTotalBytes,
  required List<PocketManifestFile> expectedFiles,
  required bool requireExactEntries,
  required PocketCancellationToken cancellation,
  void Function(PocketPackagePreparationProgress progress)?
  onPreparationProgress,
}) async {
  cancellation.throwIfCancelled();
  final responsePort = ReceivePort();
  final outcome = Completer<Map<String, String>>();
  final exited = Completer<void>();
  final responseSubscription = responsePort.listen((Object? message) {
    // The isolate's reply and onExit notifications share this port, so FIFO
    // delivery makes a missing result distinguishable without racing a
    // separate exit/error port.
    if (message == null) {
      if (!exited.isCompleted) exited.complete();
      if (!outcome.isCompleted) {
        outcome.completeError(
          const PocketPackageException(
            'bundle decoder exited before returning a result',
            code: 'bundle-worker',
          ),
        );
      }
      return;
    }
    if (outcome.isCompleted) return;
    if (message is List && message.length == 2) {
      outcome.completeError(
        PocketPackageException(
          'bundle decoder isolate failed: ${message.first}',
          code: 'bundle-worker',
        ),
      );
      return;
    }
    if (message is Map && message['progress'] == true) {
      final rawStage = message['stage'];
      final rawProcessedBytes = message['processedBytes'];
      final rawTotalBytes = message['totalBytes'];
      final rawProcessedFiles = message['processedFiles'];
      final rawTotalFiles = message['totalFiles'];
      if (rawStage is! int ||
          rawStage < 0 ||
          rawStage >= PocketPackagePreparationStage.values.length ||
          (rawProcessedBytes != null && rawProcessedBytes is! int) ||
          (rawTotalBytes != null && rawTotalBytes is! int) ||
          (rawProcessedFiles != null && rawProcessedFiles is! int) ||
          (rawTotalFiles != null && rawTotalFiles is! int)) {
        outcome.completeError(
          const PocketPackageException(
            'bundle decoder returned invalid progress',
            code: 'bundle-worker',
          ),
        );
        return;
      }
      onPreparationProgress?.call(
        PocketPackagePreparationProgress(
          stage: PocketPackagePreparationStage.values[rawStage],
          processedBytes: rawProcessedBytes as int?,
          totalBytes: rawTotalBytes as int?,
          processedFiles: rawProcessedFiles as int?,
          totalFiles: rawTotalFiles as int?,
        ),
      );
      return;
    }
    if (message is! Map || message['ok'] is! bool) {
      outcome.completeError(
        const PocketPackageException(
          'bundle decoder returned an invalid response',
          code: 'bundle-worker',
        ),
      );
      return;
    }
    if (message['ok'] != true) {
      outcome.completeError(
        PocketPackageException(
          message['message'] is String
              ? message['message'] as String
              : 'bundle decoder failed',
          code: message['code'] is String
              ? message['code'] as String
              : 'bundle-worker',
        ),
      );
      return;
    }
    final rawFiles = message['files'];
    if (rawFiles is! Map ||
        rawFiles.entries.any(
          (entry) => entry.key is! String || entry.value is! String,
        )) {
      outcome.completeError(
        const PocketPackageException(
          'bundle decoder returned invalid file paths',
          code: 'bundle-worker',
        ),
      );
      return;
    }
    outcome.complete(<String, String>{
      for (final entry in rawFiles.entries)
        entry.key as String: entry.value as String,
    });
  });

  Isolate? worker;
  var isCancelled = false;
  unawaited(
    cancellation.whenCancelled.then((_) {
      isCancelled = true;
      worker?.kill(priority: Isolate.immediate);
    }),
  );
  final result = Future.any<Map<String, String>>(<Future<Map<String, String>>>[
    outcome.future,
    cancellation.whenCancelled.then<Map<String, String>>(
      (_) => throw const PocketUpdateCancellation(),
    ),
  ]);
  // Subscribe before spawning: cancellation can arrive during Isolate.spawn,
  // and a worker exit error must never become an unhandled future error.
  unawaited(result.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
  Future<Isolate>? spawn;
  try {
    spawn =
        Isolate.spawn<List<Object?>>(
          _decodeBundleWorkerMain,
          <Object?>[
            responsePort.sendPort,
            archivePath,
            outputDirectory,
            maxTotalBytes,
            <List<Object?>>[
              for (final file in expectedFiles)
                <Object?>[file.sha256, file.size, file.url],
            ],
            requireExactEntries,
            onPreparationProgress != null,
          ],
          onError: responsePort.sendPort,
          onExit: responsePort.sendPort,
          errorsAreFatal: true,
          debugName: 'Pocket bundle decoder',
        ).then((isolate) {
          worker = isolate;
          if (isCancelled) isolate.kill(priority: Isolate.immediate);
          return isolate;
        });
    worker = await Future.any<Isolate>(<Future<Isolate>>[
      spawn,
      cancellation.whenCancelled.then<Isolate>(
        (_) => throw const PocketUpdateCancellation(),
      ),
    ]);
    // Unlike Isolate.run, this worker has an explicit lifetime. Closing the
    // package/session kills the decoder immediately instead of waiting for a
    // large pure-Dart inflate to finish on the caller isolate.
    cancellation.throwIfCancelled();
    final paths = await result;
    cancellation.throwIfCancelled();
    return <String, File>{
      for (final entry in paths.entries) entry.key: File(entry.value),
    };
  } finally {
    if (worker == null) {
      // Cancellation may win while Isolate.spawn is still resolving. Wait for
      // spawn failure or success; the success callback kills it immediately.
      final pendingSpawn = spawn;
      if (pendingSpawn != null) {
        try {
          worker = await pendingSpawn.timeout(const Duration(seconds: 5));
        } on Object {
          // A failed/timed-out spawn has no worker to reap.
        }
      }
    }
    final activeWorker = worker;
    if (activeWorker != null && !exited.isCompleted) {
      activeWorker.kill(priority: Isolate.immediate);
      await exited.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    }
    await responseSubscription.cancel();
    responsePort.close();
  }
}

@pragma('vm:entry-point')
Future<void> _decodeBundleWorkerMain(List<Object?> request) async {
  final reply = request[0] as SendPort;
  try {
    final archivePath = request[1] as String;
    final outputDirectory = request[2] as String;
    final maxTotalBytes = request[3] as int;
    final expectedFiles = (request[4] as List<Object?>).cast<List<Object?>>();
    final requireExactEntries = request[5] as bool;
    final reportProgress = request[6] as bool;
    final totalBytes = expectedFiles.fold<int>(
      0,
      (sum, file) => sum + (file[1] as int),
    );
    void sendProgress(PocketPackagePreparationProgress progress) {
      if (!reportProgress) return;
      reply.send(<String, Object?>{
        'progress': true,
        'stage': progress.stage.index,
        if (progress.processedBytes case final value?) 'processedBytes': value,
        if (progress.totalBytes case final value?) 'totalBytes': value,
        if (progress.processedFiles case final value?) 'processedFiles': value,
        if (progress.totalFiles case final value?) 'totalFiles': value,
      });
    }

    // Path-based transfer avoids duplicating an archive or extracted payload
    // of hundreds of MiB across isolate message queues.
    final archive = await File(archivePath).readAsBytes();
    final extracted = decodePocketZip(
      archive,
      maxTotalBytes: maxTotalBytes,
      onOutputBytes: reportProgress
          ? (decodedBytes) => sendProgress(
              PocketPackagePreparationProgress(
                stage: PocketPackagePreparationStage.decodingArchive,
                processedBytes: decodedBytes,
                totalBytes: totalBytes,
                processedFiles: 0,
                totalFiles: expectedFiles.length,
              ),
            )
          : null,
    );
    if (requireExactEntries) {
      final expectedPaths = expectedFiles
          .map((file) => file[2] as String)
          .toSet();
      if (extracted.length != expectedPaths.length ||
          extracted.keys.any((name) => !expectedPaths.contains(name))) {
        throw const PocketPackageException(
          'partial bundle entries differ from its signed subset',
          code: 'bundle-content',
        );
      }
    }

    final files = <String, String>{};
    var verifiedBytes = 0;
    var verifiedFiles = 0;
    for (final file in expectedFiles) {
      final sha256 = file[0] as String;
      final size = file[1] as int;
      final url = file[2] as String;
      final entryBytes =
          extracted[url] ?? extracted['blobs/$sha256'] ?? extracted[sha256];
      if (entryBytes == null ||
          entryBytes.length != size ||
          crypto.sha256.convert(entryBytes).toString() != sha256) {
        throw PocketPackageException(
          'bundle is missing or has corrupted blob $sha256',
          code: 'bundle-content',
        );
      }
      final outputPath = path.join(outputDirectory, sha256);
      if (!files.containsKey(sha256)) {
        await File(outputPath).writeAsBytes(entryBytes, flush: true);
        files[sha256] = outputPath;
      }
      verifiedBytes += size;
      verifiedFiles++;
      sendProgress(
        PocketPackagePreparationProgress(
          stage: PocketPackagePreparationStage.verifyingFiles,
          processedBytes: verifiedBytes,
          totalBytes: totalBytes,
          processedFiles: verifiedFiles,
          totalFiles: expectedFiles.length,
        ),
      );
    }
    reply.send(<String, Object?>{'ok': true, 'files': files});
  } on PocketPackageException catch (error) {
    reply.send(<String, Object?>{
      'ok': false,
      'code': error.code,
      'message': error.message,
    });
  } on Object catch (error) {
    reply.send(<String, Object?>{
      'ok': false,
      'code': 'bundle-worker',
      'message': '$error',
    });
  }
}

Future<String> _fileHash(
  File file, [
  PocketCancellationToken? cancellation,
  void Function(int readBytes)? onBytes,
]) async {
  final output = <crypto.Digest>[];
  final converter = crypto.sha256.startChunkedConversion(
    ChunkedConversionSink<crypto.Digest>.withCallback(output.addAll),
  );
  var readBytes = 0;
  var lastReportedBytes = 0;
  await for (final chunk in file.openRead()) {
    cancellation?.throwIfCancelled();
    converter.add(chunk);
    readBytes += chunk.length;
    if (onBytes != null && readBytes - lastReportedBytes >= 256 * 1024) {
      onBytes(readBytes);
      lastReportedBytes = readBytes;
    }
  }
  converter.close();
  if (onBytes != null && lastReportedBytes < readBytes) {
    onBytes(readBytes);
  }
  return output.single.toString();
}

Map<String, dynamic> _object(Object? value, String field) {
  if (value is! Map) throw PocketPackageException('$field must be an object');
  return Map<String, dynamic>.from(value);
}

String _string(Object? value, String field) {
  if (value is String && value.isNotEmpty) return value;
  throw PocketPackageException('$field must be a non-empty string');
}

int _int(Object? value, String field) {
  if (value is int && value >= 0) return value;
  if (value is num && value.isFinite && value >= 0 && value == value.round())
    return value.toInt();
  throw PocketPackageException('$field must be a non-negative integer');
}

String _hash(Object? value, String field) {
  final text = _string(value, field).toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(text))
    throw PocketPackageException('$field must be SHA-256');
  return text;
}

const int _zipLocalFileHeaderSig = 0x04034b50;
const int _zipCentralDirHeaderSig = 0x02014b50;
const int _zipEndOfCentralDirSig = 0x06054b50;
const int _zipUtf8Flag = 0x0800;
const int _zipDosDate1980 = 0x0021;

final Uint32List _crc32Table = () {
  final table = Uint32List(256);
  for (var i = 0; i < 256; i++) {
    var crc = i;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (0xedb88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
    table[i] = crc & 0xffffffff;
  }
  return table;
}();

int pocketCrc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (var i = 0; i < bytes.length; i++) {
    crc = (_crc32Table[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8)) & 0xffffffff;
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// Deterministic PKZIP encoder (supporting method 8 DEFLATE and method 0 STORE).
Uint8List encodePocketZip(Map<String, List<int>> entries) {
  if (entries.length > 0xffff) {
    throw const PocketPackageException(
      'zip entry count exceeds ZIP32 limit',
      code: 'bundle-format',
    );
  }
  final normalizedEntries = <({String name, Uint8List data})>[];
  for (final item in entries.entries) {
    final normalized = item.key.replaceAll('\\', '/');
    _validateAssetName(normalized);
    normalizedEntries.add((
      name: normalized,
      data: Uint8List.fromList(item.value),
    ));
  }
  normalizedEntries.sort((a, b) => a.name.compareTo(b.name));
  for (var i = 1; i < normalizedEntries.length; i++) {
    if (normalizedEntries[i].name == normalizedEntries[i - 1].name) {
      throw PocketPackageException(
        'duplicate zip entry ${normalizedEntries[i].name}',
        code: 'bundle-format',
      );
    }
  }

  final localParts = <Uint8List>[];
  final centralParts = <Uint8List>[];
  var localOffset = 0;
  final rawDeflater = ZLibEncoder(raw: true);

  for (final entry in normalizedEntries) {
    final nameBytes = Uint8List.fromList(utf8.encode(entry.name));
    if (nameBytes.length > 0xffff) {
      throw PocketPackageException(
        'zip entry name exceeds 65535 bytes: ${entry.name}',
        code: 'bundle-format',
      );
    }
    final uncompressed = entry.data;
    if (uncompressed.length > 0xffffffff) {
      throw PocketPackageException(
        'zip entry ${entry.name} exceeds ZIP32 size limit',
        code: 'bundle-format',
      );
    }
    final deflated = uncompressed.isEmpty
        ? uncompressed
        : Uint8List.fromList(rawDeflater.convert(uncompressed));
    final useDeflate =
        uncompressed.isNotEmpty && deflated.length < uncompressed.length;
    final method = useDeflate ? 8 : 0;
    final compressed = useDeflate ? deflated : uncompressed;
    if (compressed.length > 0xffffffff || localOffset > 0xffffffff) {
      throw const PocketPackageException(
        'zip archive exceeds ZIP32 offset or size limit',
        code: 'bundle-format',
      );
    }
    final checksum = pocketCrc32(uncompressed);

    final localHeader = Uint8List(30 + nameBytes.length);
    final localView = ByteData.sublistView(localHeader);
    localView.setUint32(0, _zipLocalFileHeaderSig, Endian.little);
    localView.setUint16(4, 20, Endian.little);
    localView.setUint16(6, _zipUtf8Flag, Endian.little);
    localView.setUint16(8, method, Endian.little);
    localView.setUint16(10, 0, Endian.little);
    localView.setUint16(12, _zipDosDate1980, Endian.little);
    localView.setUint32(14, checksum, Endian.little);
    localView.setUint32(18, compressed.length, Endian.little);
    localView.setUint32(22, uncompressed.length, Endian.little);
    localView.setUint16(26, nameBytes.length, Endian.little);
    localView.setUint16(28, 0, Endian.little);
    localHeader.setRange(30, 30 + nameBytes.length, nameBytes);

    final centralHeader = Uint8List(46 + nameBytes.length);
    final centralView = ByteData.sublistView(centralHeader);
    centralView.setUint32(0, _zipCentralDirHeaderSig, Endian.little);
    centralView.setUint16(4, 20, Endian.little);
    centralView.setUint16(6, 20, Endian.little);
    centralView.setUint16(8, _zipUtf8Flag, Endian.little);
    centralView.setUint16(10, method, Endian.little);
    centralView.setUint16(12, 0, Endian.little);
    centralView.setUint16(14, _zipDosDate1980, Endian.little);
    centralView.setUint32(16, checksum, Endian.little);
    centralView.setUint32(20, compressed.length, Endian.little);
    centralView.setUint32(24, uncompressed.length, Endian.little);
    centralView.setUint16(28, nameBytes.length, Endian.little);
    centralView.setUint16(30, 0, Endian.little);
    centralView.setUint16(32, 0, Endian.little);
    centralView.setUint16(34, 0, Endian.little);
    centralView.setUint16(36, 0, Endian.little);
    centralView.setUint32(38, 0, Endian.little);
    centralView.setUint32(42, localOffset, Endian.little);
    centralHeader.setRange(46, 46 + nameBytes.length, nameBytes);

    localParts.add(localHeader);
    localParts.add(compressed);
    centralParts.add(centralHeader);
    localOffset += localHeader.length + compressed.length;
  }

  final centralSize = centralParts.fold<int>(
    0,
    (sum, part) => sum + part.length,
  );
  if (centralSize > 0xffffffff ||
      localOffset > 0xffffffff ||
      localOffset + centralSize + 22 > 0xffffffff) {
    throw const PocketPackageException(
      'zip archive exceeds ZIP32 size limit',
      code: 'bundle-format',
    );
  }
  final eocd = Uint8List(22);
  final eocdView = ByteData.sublistView(eocd);
  eocdView.setUint32(0, _zipEndOfCentralDirSig, Endian.little);
  eocdView.setUint16(4, 0, Endian.little);
  eocdView.setUint16(6, 0, Endian.little);
  eocdView.setUint16(8, normalizedEntries.length, Endian.little);
  eocdView.setUint16(10, normalizedEntries.length, Endian.little);
  eocdView.setUint32(12, centralSize, Endian.little);
  eocdView.setUint32(16, localOffset, Endian.little);
  eocdView.setUint16(20, 0, Endian.little);

  final builder = BytesBuilder(copy: false);
  for (final part in localParts) builder.add(part);
  for (final part in centralParts) builder.add(part);
  builder.add(eocd);
  return builder.takeBytes();
}

