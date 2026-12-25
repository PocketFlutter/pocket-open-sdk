import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'pocket_ohos_host.dart';

/// Unified `MethodChannel` name shared across iOS, macOS, Android, Windows,
/// Linux, and HarmonyOS NEXT (`pocket_ohos`) external GPU texture hosts.
const String kPocketExternalTextureChannelName =
    'pocket_flutter/external_texture';

/// Fixed header byte size of a `PK3G` v1 binary scene packet.
const int kPocketPk3gHeaderBytes = 112;

/// `PK3G` wire version supported by the host renderers.
const int kPocketPk3gVersion = 1;

/// HarmonyOS NDK `<native_buffer/native_buffer.h>` usage & pixel format flags
/// negotiated when allocating `OH_NativeBuffer` rings on OpenHarmony API 12+.
abstract final class PocketOhosNativeBufferConstants {
  static const int usageCpuRead = 1 << 0;
  static const int usageCpuWrite = 1 << 1;
  static const int usageMemDma = 1 << 3;
  static const int usageHwRender = 1 << 8;
  static const int usageHwTexture = 1 << 9;

  /// Default zero-copy GPU render-target + compositor texture DMA mask.
  static const int defaultZeroCopyUsage =
      usageMemDma | usageHwRender | usageHwTexture;

  /// `NATIVEBUFFER_PIXEL_FMT_RGBA_8888` (12) and `BGRA_8888` (22) in OHOS NDK.
  static const int pixelFormatRgba8888 = 12;
  static const int pixelFormatBgra8888 = 22;
}

/// Six-platform external GPU backend identifier returned by `getBackend()`.
enum PocketGpuHostBackend {
  none,
  metal,
  vulkan,
  dx12,
  opengl,
  ohos;

  static PocketGpuHostBackend fromWire(Object? raw) {
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'metal':
          return PocketGpuHostBackend.metal;
        case 'vulkan':
          return PocketGpuHostBackend.vulkan;
        case 'dx12':
        case 'd3d12':
        case 'd3d11':
          return PocketGpuHostBackend.dx12;
        case 'opengl':
        case 'gles':
        case 'gl':
          return PocketGpuHostBackend.opengl;
        case 'ohos':
        case 'openharmony':
        case 'harmonyos':
          return PocketGpuHostBackend.ohos;
      }
    }
    return PocketGpuHostBackend.none;
  }
}

/// Pixel format requested when creating an external GPU texture ring.
enum PocketGpuPixelFormat {
  rgba8(0, 'rgba8'),
  bgra8(1, 'bgra8');

  const PocketGpuPixelFormat(this.code, this.wireName);
  final int code;
  final String wireName;
}

/// Capability snapshot returned by `getBackend()` on `pocket_flutter/external_texture`.
class PocketGpuBackendStatus {
  const PocketGpuBackendStatus({
    required this.backend,
    required this.deviceName,
    required this.isParavirtual,
  });

  const PocketGpuBackendStatus.none({
    this.deviceName = 'unavailable',
    this.isParavirtual = false,
  }) : backend = PocketGpuHostBackend.none;

  factory PocketGpuBackendStatus.fromMap(Map<Object?, Object?> map) {
    return PocketGpuBackendStatus(
      backend: PocketGpuHostBackend.fromWire(map['backend']),
      deviceName: (map['deviceName'] as String?)?.trim().isNotEmpty == true
          ? (map['deviceName'] as String).trim()
          : 'unavailable',
      isParavirtual: map['isParavirtual'] == true,
    );
  }

  final PocketGpuHostBackend backend;
  final String deviceName;
  final bool isParavirtual;

  bool get isAvailable => backend != PocketGpuHostBackend.none;

  /// When `true`, ThreeRT must fall back cleanly to the Rust CPU LBS + Z-buffer
  /// (`threert_raster`) + `PFB1` `IMG_FLAG_OPAQUE` upload path.
  bool get shouldFallbackToRustRaster => !isAvailable;

  Map<String, Object> toMap() => <String, Object>{
    'backend': backend.name,
    'deviceName': deviceName,
    'isParavirtual': isParavirtual,
  };
}

/// Active external GPU texture session registered with Flutter's `TextureRegistry`.
class PocketGpuTextureSessionInfo {
  const PocketGpuTextureSessionInfo({
    required this.textureId,
    required this.width,
    required this.height,
    required this.backend,
    required this.nativeHandle,
    this.ohosSurfaceId,
  });

  factory PocketGpuTextureSessionInfo.fromMap(Map<Object?, Object?> map) {
    final rawSurfaceId = map['surfaceId'] ?? map['ohosSurfaceId'];
    return PocketGpuTextureSessionInfo(
      textureId: (map['textureId'] as num).toInt(),
      width: (map['width'] as num).toInt(),
      height: (map['height'] as num).toInt(),
      backend: PocketGpuHostBackend.fromWire(map['backend']),
      nativeHandle: (map['nativeHandle'] as num?)?.toInt() ?? 0,
      ohosSurfaceId: rawSurfaceId?.toString(),
    );
  }

  final int textureId;
  final int width;
  final int height;
  final PocketGpuHostBackend backend;

  /// Platform surface/buffer handle (`IOSurfaceID` on Metal, `Surface` hash on
  /// Android, DXGI shared `HANDLE` on Windows, GL texture ID on Linux, or
  /// `OH_NativeBuffer*` / `OHNativeWindow*` token on OHOS).
  final int nativeHandle;

  /// Optional HarmonyOS `OH_NativeImage` surface identifier (`uint64` decimal
  /// string) bound to `XComponent` / `FlutterTextureRegistry` on OHOS API 12+.
  final String? ohosSurfaceId;
}

/// Per-frame GPU execution telemetry returned by `submitFrame()`.
class PocketGpuFrameSubmitReport {
  const PocketGpuFrameSubmitReport({
    required this.ok,
    required this.gpuFrameMs,
    required this.drawCalls,
    required this.triangles,
    this.errorCode,
  });

  const PocketGpuFrameSubmitReport.failed([String? code])
    : ok = false,
      gpuFrameMs = 0.0,
      drawCalls = 0,
      triangles = 0,
      errorCode = code;

  factory PocketGpuFrameSubmitReport.fromMap(Map<Object?, Object?> map) {
    return PocketGpuFrameSubmitReport(
      ok: map['ok'] == true,
      gpuFrameMs: (map['gpuFrameMs'] as num?)?.toDouble() ?? 0.0,
      drawCalls: (map['drawCalls'] as num?)?.toInt() ?? 0,
      triangles: (map['triangles'] as num?)?.toInt() ?? 0,
      errorCode: map['errorCode'] as String?,
    );
  }

  final bool ok;
  final double gpuFrameMs;
  final int drawCalls;
  final int triangles;
  final String? errorCode;
}

/// Parsed summary of a 112-byte `PK3G` v1 packet header.
class PocketPk3gHeaderSummary {
  const PocketPk3gHeaderSummary({
    required this.version,
    required this.flags,
    required this.viewportWidth,
    required this.viewportHeight,
    required this.nearPlane,
    required this.bgColor,
    required this.lightCount,
    required this.jointCount,
    required this.textureCount,
    required this.meshCount,
  });

  final int version;
  final int flags;
  final int viewportWidth;
  final int viewportHeight;
  final double nearPlane;
  final List<double> bgColor;
  final int lightCount;
  final int jointCount;
  final int textureCount;
  final int meshCount;
}

/// Validator and minimal encoder for `PK3G` v1 binary frame packets.
abstract final class PocketPk3gCodec {
  /// Inspects and validates the 112-byte `PK3G` v1 header, returning `null`
  /// if [packetBytes] is truncated, has bad magic, or specifies invalid dimensions.
  static PocketPk3gHeaderSummary? inspectHeader(Uint8List packetBytes) {
    if (packetBytes.lengthInBytes < kPocketPk3gHeaderBytes) return null;
    if (packetBytes[0] != 0x50 ||
        packetBytes[1] != 0x4B ||
        packetBytes[2] != 0x33 ||
        packetBytes[3] != 0x47) {
      return null;
    }
    final bd = ByteData.sublistView(packetBytes);
    final version = bd.getUint16(4, Endian.little);
    if (version != kPocketPk3gVersion) return null;
    final flags = bd.getUint16(6, Endian.little);
    final vw = bd.getUint32(8, Endian.little);
    final vh = bd.getUint32(12, Endian.little);
    if (vw == 0 || vh == 0) return null;

    final nearPlane = bd.getFloat32(80, Endian.little);
    final bgR = bd.getFloat32(84, Endian.little);
    final bgG = bd.getFloat32(88, Endian.little);
    final bgB = bd.getFloat32(92, Endian.little);
    final lightCount = bd.getUint32(96, Endian.little);
    final jointCount = bd.getUint32(100, Endian.little);
    final textureCount = bd.getUint32(104, Endian.little);
    final meshCount = bd.getUint32(108, Endian.little);

    return PocketPk3gHeaderSummary(
      version: version,
      flags: flags,
      viewportWidth: vw,
      viewportHeight: vh,
      nearPlane: nearPlane,
      bgColor: <double>[bgR, bgG, bgB],
      lightCount: lightCount,
      jointCount: jointCount,
      textureCount: textureCount,
      meshCount: meshCount,
    );
  }

  /// Builds a canonical 112-byte `PK3G` v1 clear-only frame packet.
  static Uint8List encodeClearPacket({
    required int viewportWidth,
    required int viewportHeight,
    List<double> bgColor = const <double>[0.05, 0.06, 0.09],
    double nearPlane = 0.1,
    int flags = 0x0007,
  }) {
    assert(viewportWidth > 0 && viewportHeight > 0);
    final bytes = Uint8List(kPocketPk3gHeaderBytes);
    final bd = ByteData.sublistView(bytes);
    bytes[0] = 0x50; // 'P'
    bytes[1] = 0x4B; // 'K'
    bytes[2] = 0x33; // '3'
    bytes[3] = 0x47; // 'G'
    bd.setUint16(4, kPocketPk3gVersion, Endian.little);
    bd.setUint16(6, flags, Endian.little);
    bd.setUint32(8, viewportWidth, Endian.little);
    bd.setUint32(12, viewportHeight, Endian.little);
    // Identity 4x4 column-major viewProj at bytes 16..80.
    bd.setFloat32(16, 1.0, Endian.little);
    bd.setFloat32(36, 1.0, Endian.little);
    bd.setFloat32(56, 1.0, Endian.little);
    bd.setFloat32(76, 1.0, Endian.little);
    bd.setFloat32(80, nearPlane, Endian.little);
    bd.setFloat32(84, bgColor.isNotEmpty ? bgColor[0] : 0.05, Endian.little);
    bd.setFloat32(88, bgColor.length > 1 ? bgColor[1] : 0.06, Endian.little);
    bd.setFloat32(92, bgColor.length > 2 ? bgColor[2] : 0.09, Endian.little);
    return bytes;
  }
}

/// Cross-platform & HarmonyOS NEXT (`OH_NativeBuffer` / `OH_NativeImage`)
/// `MethodChannel` bridge for `pocket_flutter/external_texture`.
///
/// Keeps zero `ohos/` native files inside `pocket_flutter` (preserving the
/// `pocket_ohos` optional package boundary in `sdk/docs/OHOS_HOST_CONTRACT.md`)
/// while negotiating `OH_NativeBuffer` DMA zero-copy parameters on `'ohos'`
/// hosts and degrading cleanly to `backend: "none"` whenever the optional
/// native GPU surface plugin is absent or unsupported.
class PocketOhosExternalTextureBridge {
  PocketOhosExternalTextureBridge({
    MethodChannel? channel,
    BinaryMessenger? binaryMessenger,
  }) : _channel =
           channel ??
           MethodChannel(
             kPocketExternalTextureChannelName,
             const StandardMethodCodec(),
             binaryMessenger,
           );

  final MethodChannel _channel;
  final Set<int> _activeTextureIds = <int>{};
  bool _disposed = false;

  /// Active texture IDs currently owned by this bridge instance.
  Set<int> get activeTextureIds => Set<int>.unmodifiable(_activeTextureIds);

  bool get isDisposed => _disposed;

  /// Returns whether the current runtime is HarmonyOS NEXT / OpenHarmony (`'ohos'`).
  bool get isOhosRuntime => isPocketOhosHost();

  /// Queries the host GPU backend, returning [PocketGpuBackendStatus.none]
  /// instead of throwing if the native channel is unregistered or fails.
  Future<PocketGpuBackendStatus> getBackend() async {
    if (_disposed) return const PocketGpuBackendStatus.none();
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'getBackend',
      );
      if (reply == null) return const PocketGpuBackendStatus.none();
      return PocketGpuBackendStatus.fromMap(reply);
    } on MissingPluginException {
      return const PocketGpuBackendStatus.none();
    } on PlatformException {
      return const PocketGpuBackendStatus.none();
    }
  }

  /// Allocates a triple-buffered external GPU texture ring (`OH_NativeBuffer`
  /// on HarmonyOS NEXT, `IOSurface` on Apple, `SurfaceProducer` on Android,
  /// DXGI shared texture on Windows, `FlTextureGL` FBO on Linux).
  ///
  /// Returns `null` when the host reports `gpu_unavailable` or the channel is
  /// unregistered so callers can switch seamlessly to Rust CPU rasterization.
  Future<PocketGpuTextureSessionInfo?> createTexture({
    required int width,
    required int height,
    int bufferCount = 3,
    PocketGpuPixelFormat pixelFormat = PocketGpuPixelFormat.rgba8,
    int? ohosUsageFlags,
  }) async {
    if (_disposed) {
      throw StateError('PocketOhosExternalTextureBridge has been disposed.');
    }
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Texture width ($width) and height ($height) must be > 0.');
    }
    final clampedBuffers = bufferCount.clamp(2, 3);
    final args = <String, Object>{
      'width': width,
      'height': height,
      'bufferCount': clampedBuffers,
      'pixelFormat': pixelFormat.wireName,
      'pixelFormatCode': pixelFormat.code,
    };
    if (isOhosRuntime) {
      args['ohosNativeBufferUsage'] =
          ohosUsageFlags ??
          PocketOhosNativeBufferConstants.defaultZeroCopyUsage;
      args['ohosNativeBufferFormat'] =
          pixelFormat == PocketGpuPixelFormat.bgra8
          ? PocketOhosNativeBufferConstants.pixelFormatBgra8888
          : PocketOhosNativeBufferConstants.pixelFormatRgba8888;
    }

    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'createTexture',
        args,
      );
      if (reply == null) return null;
      final session = PocketGpuTextureSessionInfo.fromMap(reply);
      if (session.backend == PocketGpuHostBackend.none) return null;
      _activeTextureIds.add(session.textureId);
      return session;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Resizes an existing external GPU texture ring without changing [textureId].
  Future<PocketGpuTextureSessionInfo?> resizeTexture({
    required int textureId,
    required int width,
    required int height,
  }) async {
    if (_disposed) return null;
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Texture width ($width) and height ($height) must be > 0.');
    }
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'resizeTexture',
        <String, Object>{
          'textureId': textureId,
          'width': width,
          'height': height,
        },
      );
      if (reply == null) return null;
      return PocketGpuTextureSessionInfo.fromMap(reply);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Validates the `PK3G` v1 header and submits the compact binary frame packet
  /// to the native GPU renderer for zero-copy presentation.
  Future<PocketGpuFrameSubmitReport> submitFrame({
    required int textureId,
    required Uint8List packetBytes,
  }) async {
    if (_disposed) {
      return const PocketGpuFrameSubmitReport.failed('bridge_disposed');
    }
    final header = PocketPk3gCodec.inspectHeader(packetBytes);
    if (header == null) {
      return const PocketGpuFrameSubmitReport.failed('invalid_pk3g_packet');
    }
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'submitFrame',
        <String, Object>{
          'textureId': textureId,
          'packetBytes': packetBytes,
        },
      );
      if (reply == null) {
        return const PocketGpuFrameSubmitReport.failed('empty_reply');
      }
      return PocketGpuFrameSubmitReport.fromMap(reply);
    } on MissingPluginException {
      return const PocketGpuFrameSubmitReport.failed('missing_plugin');
    } on PlatformException catch (err) {
      return PocketGpuFrameSubmitReport.failed(err.code);
    }
  }

  /// Releases a single external GPU texture ring on the host.
  Future<void> disposeTexture(int textureId) async {
    _activeTextureIds.remove(textureId);
    try {
      await _channel.invokeMethod<void>(
        'disposeTexture',
        <String, Object>{'textureId': textureId},
      );
    } on MissingPluginException {
      // Idempotent no-op when native channel is absent.
    } on PlatformException {
      // Ignore teardown errors after engine detach.
    }
  }

  /// Releases every active texture owned by this bridge and marks it disposed.
  Future<void> disposeAll() async {
    if (_disposed) return;
    _disposed = true;
    final ids = _activeTextureIds.toList(growable: false);
    _activeTextureIds.clear();
    for (final id in ids) {
      await disposeTexture(id);
    }
  }
}
