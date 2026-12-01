part of '../pocket_package.dart';

final class PocketManifestVerifier {
  const PocketManifestVerifier({
    required this.trustedKeys,
    required this.appId,
    this.hostVersion = 1,
    this.expectedProtocol = 1,
    this.maxFileBytes = 256 * 1024 * 1024,
    this.maxEntryBytes = 16 * 1024 * 1024,
    this.maxPakBytes = 256 * 1024 * 1024,
    this.maxTotalBytes = 768 * 1024 * 1024,
    this.expectedRuntimeAbi,
    this.requireBytecode = false,
    this.trustStore,
  });

  final Map<String, List<int>> trustedKeys;
  final String appId;
  final int hostVersion;
  final int expectedProtocol;
  final int maxFileBytes;
  final int maxEntryBytes;
  final int maxPakBytes;
  final int maxTotalBytes;
  final String? expectedRuntimeAbi;
  final bool requireBytecode;

  /// When set, the host-owned root policy is the only source of release keys.
  /// [trustedKeys] is deliberately ignored in this mode, preventing an old
  /// configured key from bypassing rotation or revocation.
  final PocketTrustStore? trustStore;

  /// Final verification and use form one admission relative to policy install.
  /// The package-store lock, when needed, must already be held. [use] must not
  /// install policies or acquire another package lock.
  Future<T> withVerified<T>(
    PocketSignedManifest signed,
    FutureOr<T> Function() use,
  ) {
    Future<T> admit() async {
      await verify(signed);
      return use();
    }

    return trustStore?.withPolicyAdmission(admit) ?? admit();
  }

  Future<void> verify(PocketSignedManifest signed) async {
    try {
      if (trustStore == null) {
        await signed.verify(trustedKeys: trustedKeys);
      } else {
        final key = await trustStore!.publicKeyForPackage(
          keyId: signed.keyId,
          packageAppId: signed.payload.appId,
          signedAt: signed.payload.signedAt,
          contentHash: signed.payload.contentHash,
          payloadBytes: signed.payloadBytes,
        );
        await signed.verify(
          trustedKeys: <String, List<int>>{signed.keyId: key},
        );
      }
    } on PocketTrustException catch (error) {
      throw PocketPackageException(error.message, code: error.code);
    }
    signed.payload.validate(
      expectedAppId: appId,
      hostVersion: hostVersion,
      expectedProtocol: expectedProtocol,
      maxFileBytes: maxFileBytes,
      maxEntryBytes: maxEntryBytes,
      maxPakBytes: maxPakBytes,
      maxTotalBytes: maxTotalBytes,
    );
    if (requireBytecode && !signed.payload.isBytecode) {
      throw const PocketPackageException(
        'host requires QuickJS bytecode',
        code: 'manifest-entry-format',
      );
    }
    if (signed.payload.isBytecode &&
        expectedRuntimeAbi != null &&
        signed.payload.runtimeAbi != expectedRuntimeAbi) {
      throw PocketPackageException(
        'package runtimeAbi ${signed.payload.runtimeAbi} does not match host $expectedRuntimeAbi',
        code: 'manifest-runtime-abi',
      );
    }
  }
}

String pocketVersionId(PocketPackageManifest manifest) {
  final version = manifest.version.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final safe = version.isEmpty
      ? 'version'
      : version.substring(0, math.min(48, version.length));
  return '$safe-${manifest.build}-${manifest.contentHash}';
}

String _versionId(PocketPackageManifest manifest) => pocketVersionId(manifest);

String _requireSafeToken(String value, String field) {
  final trimmed = value.trim();
  if (trimmed.isEmpty ||
      trimmed == '.' ||
      trimmed == '..' ||
      trimmed.contains('/') ||
      trimmed.contains('\\') ||
      trimmed.contains('\u0000') ||
      !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(trimmed)) {
    throw PocketPackageException(
      'unsafe token for $field: $value',
      code: 'unsafe-token',
    );
  }
  return trimmed;
}

String _safePart(String value) {
  final normalized = value.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (normalized == value &&
      normalized.isNotEmpty &&
      normalized != '.' &&
      normalized != '..')
    return normalized;
  return '${normalized.isEmpty ? 'app' : normalized}-${crypto.sha256.convert(utf8.encode(value)).toString().substring(0, 16)}';
}

bool _hasControlChars(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code <= 0x1f || code == 0x7f) return true;
  }
  return false;
}

void _validateAssetName(String name) {
  if (name.isEmpty ||
      name.startsWith('/') ||
      name.startsWith('\\') ||
      name.endsWith('/') ||
      name.endsWith('\\') ||
      _hasControlChars(name) ||
      name.contains('://') ||
      RegExp(r'^[A-Za-z]:').hasMatch(name)) {
    throw PocketPackageException(
      'unsafe asset name $name',
      code: 'manifest-assets',
    );
  }
  final segments = name.split('/');
  if (segments.any(
    (part) =>
        part.isEmpty || part == '.' || part == '..' || part.trim() != part,
  )) {
    throw PocketPackageException(
      'unsafe asset name $name',
      code: 'manifest-assets',
    );
  }
}

const int _pakMagic = 0x4b504344;
const int _pakVersion = 1;
const int _pakHeaderSize = 32;
const int _pakEntrySize = 24;
const int _pakAlign = 16;


final class _BoundedByteSink extends ByteConversionSinkBase {
  _BoundedByteSink({
    required this.maxAllowedBytes,
    required this.declaredUnpackSize,
    required this.exceedsLimitMessage,
    required this.exceedsDeclaredMessage,
    this.onBytes,
  });

  final int maxAllowedBytes;
  final int declaredUnpackSize;
  final String exceedsLimitMessage;
  final String exceedsDeclaredMessage;
  final void Function(int producedBytes)? onBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _produced = 0;
  int _nextProgressBytes = 256 * 1024;

  @override
  void add(List<int> chunk) {
    addSlice(chunk, 0, chunk.length, false);
  }

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    final len = end - start;
    if (len <= 0) return;
    _produced += len;
    if (_produced > maxAllowedBytes) {
      throw PocketPackageException(exceedsLimitMessage, code: 'manifest-size');
    }
    if (_produced > declaredUnpackSize) {
      throw PocketPackageException(
        exceedsDeclaredMessage,
        code: 'bundle-format',
      );
    }
    if (start == 0 && end == chunk.length) {
      _builder.add(chunk);
    } else if (chunk is Uint8List) {
      _builder.add(Uint8List.sublistView(chunk, start, end));
    } else {
      _builder.add(chunk.sublist(start, end));
    }
    final report = onBytes;
    if (report != null &&
        (_produced >= _nextProgressBytes || _produced == declaredUnpackSize)) {
      report(_produced);
      _nextProgressBytes = _produced + 256 * 1024;
    }
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

/// Validates and extracts a PKZIP archive into memory with strict path,
/// size, and CRC-32 verification.
Map<String, Uint8List> decodePocketZip(
  Uint8List archive, {
  int maxTotalBytes = 768 * 1024 * 1024,
  void Function(int decodedBytes)? onOutputBytes,
}) {
  if (archive.length < 22) {
    throw const PocketPackageException(
      'zip archive is truncated',
      code: 'bundle-format',
    );
  }
  final view = ByteData.sublistView(archive);
  var eocdOffset = -1;
  final minSearch = math.max(0, archive.length - 22 - 0xffff);
  for (var offset = archive.length - 22; offset >= minSearch; offset--) {
    if (view.getUint32(offset, Endian.little) == _zipEndOfCentralDirSig) {
      final commentLen = view.getUint16(offset + 20, Endian.little);
      if (offset + 22 + commentLen == archive.length) {
        eocdOffset = offset;
        break;
      }
    }
  }
  if (eocdOffset < 0) {
    throw const PocketPackageException(
      'zip archive missing end of central directory',
      code: 'bundle-format',
    );
  }

  final entryCount = view.getUint16(eocdOffset + 10, Endian.little);
  final centralSize = view.getUint32(eocdOffset + 12, Endian.little);
  final centralOffset = view.getUint32(eocdOffset + 16, Endian.little);
  if (centralOffset < 0 ||
      centralSize < 0 ||
      centralOffset + centralSize > eocdOffset) {
    throw const PocketPackageException(
      'zip central directory out of bounds',
      code: 'bundle-format',
    );
  }

  final extracted = <String, Uint8List>{};
  var totalUncompressed = 0;
  var cursor = centralOffset;
  final rawInflater = ZLibDecoder(raw: true);

  for (var index = 0; index < entryCount; index++) {
    if (cursor + 46 > centralOffset + centralSize ||
        view.getUint32(cursor, Endian.little) != _zipCentralDirHeaderSig) {
      throw const PocketPackageException(
        'invalid zip central directory header',
        code: 'bundle-format',
      );
    }
    final method = view.getUint16(cursor + 10, Endian.little);
    final expectedCrc = view.getUint32(cursor + 16, Endian.little);
    final compressedSize = view.getUint32(cursor + 20, Endian.little);
    final uncompressedSize = view.getUint32(cursor + 24, Endian.little);
    final nameLen = view.getUint16(cursor + 28, Endian.little);
    final extraLen = view.getUint16(cursor + 30, Endian.little);
    final commentLen = view.getUint16(cursor + 32, Endian.little);
    final localHeaderOffset = view.getUint32(cursor + 42, Endian.little);
    final headerTotal = 46 + nameLen + extraLen + commentLen;
    if (cursor + headerTotal > centralOffset + centralSize) {
      throw const PocketPackageException(
        'truncated zip central directory entry',
        code: 'bundle-format',
      );
    }
    final rawName = utf8.decode(
      Uint8List.sublistView(archive, cursor + 46, cursor + 46 + nameLen),
    );
    final name = rawName.replaceAll('\\', '/');
    _validateAssetName(name);
    if (extracted.containsKey(name)) {
      throw PocketPackageException(
        'duplicate zip entry $name',
        code: 'bundle-format',
      );
    }

    if (localHeaderOffset < 0 ||
        localHeaderOffset + 30 > centralOffset ||
        view.getUint32(localHeaderOffset, Endian.little) !=
            _zipLocalFileHeaderSig) {
      throw const PocketPackageException(
        'invalid zip local file header',
        code: 'bundle-format',
      );
    }
    final localNameLen = view.getUint16(localHeaderOffset + 26, Endian.little);
    final localExtraLen = view.getUint16(localHeaderOffset + 28, Endian.little);
    final dataOffset = localHeaderOffset + 30 + localNameLen + localExtraLen;
    if (dataOffset < 0 ||
        compressedSize < 0 ||
        dataOffset + compressedSize > centralOffset) {
      throw const PocketPackageException(
        'zip entry data out of bounds',
        code: 'bundle-format',
      );
    }

    if (uncompressedSize > maxTotalBytes - totalUncompressed) {
      throw const PocketPackageException(
        'zip uncompressed size exceeds limit',
        code: 'manifest-size',
      );
    }

    final compressedSlice = Uint8List.sublistView(
      archive,
      dataOffset,
      dataOffset + compressedSize,
    );
    late final Uint8List uncompressedBytes;
    if (method == 0) {
      if (compressedSize != uncompressedSize) {
        throw const PocketPackageException(
          'stored zip entry size mismatch',
          code: 'bundle-format',
        );
      }
      totalUncompressed += uncompressedSize;
      uncompressedBytes = Uint8List.fromList(compressedSlice);
    } else if (method == 8) {
      final remainingBudget = maxTotalBytes - totalUncompressed;
      final boundedSink = _BoundedByteSink(
        maxAllowedBytes: remainingBudget,
        declaredUnpackSize: uncompressedSize,
        exceedsLimitMessage: 'zip uncompressed size exceeds limit',
        exceedsDeclaredMessage:
            'zip entry $name inflated past declared size $uncompressedSize',
        onBytes: onOutputBytes == null
            ? null
            : (produced) => onOutputBytes(totalUncompressed + produced),
      );
      final sink = rawInflater.startChunkedConversion(boundedSink);
      try {
        const sliceSize = 16 * 1024;
        if (compressedSlice.isEmpty) {
          sink.add(const <int>[]);
        } else {
          for (
            var offset = 0;
            offset < compressedSlice.length;
            offset += sliceSize
          ) {
            final end = math.min(offset + sliceSize, compressedSlice.length);
            sink.addSlice(
              compressedSlice,
              offset,
              end,
              end == compressedSlice.length,
            );
          }
        }
        sink.close();
        uncompressedBytes = boundedSink.takeBytes();
      } on PocketPackageException {
        rethrow;
      } on Object catch (error) {
        throw PocketPackageException(
          'failed to inflate zip entry $name: $error',
          code: 'bundle-format',
        );
      }
      totalUncompressed += uncompressedBytes.length;
    } else {
      throw PocketPackageException(
        'unsupported zip compression method $method',
        code: 'bundle-format',
      );
    }

    if (uncompressedBytes.length != uncompressedSize ||
        pocketCrc32(uncompressedBytes) != expectedCrc) {
      throw PocketPackageException(
        'zip entry $name failed CRC-32 or length check',
        code: 'bundle-format',
      );
    }
    extracted[name] = uncompressedBytes;
    onOutputBytes?.call(totalUncompressed);
    cursor += headerTotal;
  }
  return extracted;
}

