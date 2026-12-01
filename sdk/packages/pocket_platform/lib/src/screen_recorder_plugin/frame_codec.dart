part of '../screen_recorder_plugin.dart';

bool _bytesEqual(Uint8List left, Uint8List right) {
  if (identical(left, right)) return true;
  if (left.lengthInBytes != right.lengthInBytes) return false;
  for (var i = 0; i < left.lengthInBytes; i++) {
    if (left[i] != right[i]) return false;
  }
  return true;
}

int _nextPowerOfTwo(int value) {
  var result = 1;
  while (result < value) {
    result <<= 1;
  }
  return result;
}

int _largestPowerOfTwoAtMost(int value) {
  var result = 1;
  while ((result << 1) <= value) {
    result <<= 1;
  }
  return result;
}

Future<
  ({
    Uint8List bytes,
    int width,
    int height,
    int textureWidth,
    int textureHeight,
  })
>
_decodePngToImgEntry(Uint8List pngBytes, {required int maxTextureSize}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    final boundedTextureSize = _largestPowerOfTwoAtMost(maxTextureSize);
    buffer = await ui.ImmutableBuffer.fromUint8List(pngBytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final srcWidth = descriptor.width;
    final srcHeight = descriptor.height;
    if (srcWidth <= 0 || srcHeight <= 0) {
      throw const PocketCapabilityException(
        'image_decode_failed',
        'Recorded frame PNG has invalid dimensions',
      );
    }
    final scale = math.min(
      1.0,
      math.min(boundedTextureSize / srcWidth, boundedTextureSize / srcHeight),
    );
    final targetWidth = math
        .max(1, (srcWidth * scale).floor())
        .clamp(1, boundedTextureSize);
    final targetHeight = math
        .max(1, (srcHeight * scale).floor())
        .clamp(1, boundedTextureSize);
    codec = await descriptor.instantiateCodec(
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    image = (await codec.getNextFrame()).image;
    final width = image.width;
    final height = image.height;
    final textureWidth = _nextPowerOfTwo(width);
    final textureHeight = _nextPowerOfTwo(height);
    if (textureWidth > boundedTextureSize ||
        textureHeight > boundedTextureSize) {
      throw const PocketCapabilityException(
        'image_dimensions_unsupported',
        'Decoded frame exceeds max texture size',
      );
    }
    final byteData = await image.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    if (byteData == null || byteData.lengthInBytes != width * height * 4) {
      throw const PocketCapabilityException(
        'image_decode_failed',
        'Unable to read RGBA pixels from recorded frame',
      );
    }
    final rgba = byteData.buffer.asUint8List(
      byteData.offsetInBytes,
      byteData.lengthInBytes,
    );
    final entry = Uint8List(8 + textureWidth * textureHeight * 4);
    final header = ByteData.sublistView(entry);
    header.setUint16(0, textureWidth, Endian.little);
    header.setUint16(2, textureHeight, Endian.little);
    entry[4] = 3; // PSM_8888
    entry[5] = 2; // IMG_FLAG_LINEAR
    for (var row = 0; row < height; row++) {
      final srcStart = row * width * 4;
      final dstStart = 8 + row * textureWidth * 4;
      entry.setRange(dstStart, dstStart + width * 4, rgba, srcStart);
    }
    return (
      bytes: entry,
      width: width,
      height: height,
      textureWidth: textureWidth,
      textureHeight: textureHeight,
    );
  } on PocketCapabilityException {
    rethrow;
  } on Object catch (error) {
    throw PocketCapabilityException(
      'image_decode_failed',
      'Unable to decode recorded frame: $error',
    );
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
