/// Zero-copy external GPU texture contract and cross-platform `MethodChannel`
/// host bridge for ThreeRT native rendering (`P3b-Core`).
///
/// Decoupled from `pocket_assets.dart` / `PFB1` software upload paths so host
/// plugins across iOS/macOS Metal (`IOSurface`/`CVPixelBuffer`), Android/Linux
/// Vulkan (`AHardwareBuffer`/`SurfaceTexture`/DMA-BUF), Windows DirectX 12,
/// desktop/embedded OpenGL/GLES, and HarmonyOS NEXT / OpenHarmony (`OHNativeWindow`
/// / `NativeImage`) register behind one Dart contract while unregistered or
/// `none` hosts degrade cleanly to CPU/Rust raster uploads.
library;

import 'package:flutter/services.dart';

import 'pocket_render_quality.dart';
import 'pocket_view.dart';

/// Platform GPU backend supplying the shared external texture surface.
///
/// Wire integer codes match `PocketGpuBackendKind` in `sdk/native/src/threert_gpu`
/// and `POCKET_GPU_BACKEND_CODE` in `@pocket/threert` (`0..5`).
enum PocketExternalTextureBackend {
  none(0),
  metal(1),
  vulkan(2),
  dx12(3),
  opengl(4),
  ohos(5);

  const PocketExternalTextureBackend(this.code);

  /// Stable integer wire code (`0..5`) shared with Rust C-ABI and JS.
  final int code;

  /// Whether this backend represents an active hardware GPU surface.
  bool get isHardware => this != PocketExternalTextureBackend.none;

  /// Parse a wire value (numeric code `0..5` or backend name string), falling
  /// back safely to [PocketExternalTextureBackend.none] on unknown values.
  static PocketExternalTextureBackend fromWire(Object? raw) {
    if (raw is PocketExternalTextureBackend) return raw;
    if (raw is num) {
      switch (raw.toInt()) {
        case 1:
          return PocketExternalTextureBackend.metal;
        case 2:
          return PocketExternalTextureBackend.vulkan;
        case 3:
          return PocketExternalTextureBackend.dx12;
        case 4:
          return PocketExternalTextureBackend.opengl;
        case 5:
          return PocketExternalTextureBackend.ohos;
        default:
          return PocketExternalTextureBackend.none;
      }
    }
    if (raw is String) {
      switch (raw.trim().toLowerCase()) {
        case 'metal':
          return PocketExternalTextureBackend.metal;
        case 'vulkan':
          return PocketExternalTextureBackend.vulkan;
        case 'dx12':
        case 'd3d12':
          return PocketExternalTextureBackend.dx12;
        case 'opengl':
        case 'gles':
        case 'gl':
          return PocketExternalTextureBackend.opengl;
        case 'ohos':
        case 'openharmony':
        case 'harmonyos':
          return PocketExternalTextureBackend.ohos;
        default:
          return PocketExternalTextureBackend.none;
      }
    }
    return PocketExternalTextureBackend.none;
  }
}

/// Creation descriptor for a multi-buffered external GPU texture.
class PocketExternalTextureDescriptor {
  const PocketExternalTextureDescriptor({
    required this.width,
    required this.height,
    this.backend = PocketExternalTextureBackend.none,
    this.bufferCount = 3,
    this.hdr = false,
  }) : assert(width > 0),
       assert(height > 0),
       assert(bufferCount >= 2);

  final int width;
  final int height;
  final PocketExternalTextureBackend backend;
  final int bufferCount;
  final bool hdr;

  Map<String, Object> toMap() => <String, Object>{
    'width': width,
    'height': height,
    'backend': backend.name,
    'backendCode': backend.code,
    'bufferCount': bufferCount,
    'hdr': hdr,
  };
}

/// Registered handle bound to Flutter's `Texture(textureId: textureId)` widget.
class PocketExternalTextureHandle {
  const PocketExternalTextureHandle({
    required this.textureId,
    required this.width,
    required this.height,
    required this.backend,
    required this.nativeHandle,
    this.surfaceId = 0,
  });

  factory PocketExternalTextureHandle.fromMap(
    Map<Object?, Object?> map, {
    required int fallbackWidth,
    required int fallbackHeight,
    PocketExternalTextureBackend fallbackBackend =
        PocketExternalTextureBackend.none,
    int? fallbackTextureId,
  }) {
    final rawTexId = map['textureId'];
    final textureId = rawTexId is num
        ? rawTexId.toInt()
        : (fallbackTextureId ?? -1);
    if (textureId < 0) {
      throw const FormatException(
        'External texture host response is missing a non-negative textureId.',
      );
    }
    final rawWidth = map['width'];
    final rawHeight = map['height'];
    final rawNative = map['nativeHandle'] ?? map['nativeSurfaceHandle'];
    final rawSurfaceId = map['surfaceId'];
    final backend = map.containsKey('backend')
        ? PocketExternalTextureBackend.fromWire(map['backend'])
        : (map.containsKey('backendCode')
              ? PocketExternalTextureBackend.fromWire(map['backendCode'])
              : fallbackBackend);
    return PocketExternalTextureHandle(
      textureId: textureId,
      width: rawWidth is num && rawWidth.toInt() > 0
          ? rawWidth.toInt()
          : fallbackWidth,
      height: rawHeight is num && rawHeight.toInt() > 0
          ? rawHeight.toInt()
          : fallbackHeight,
      backend: backend,
      nativeHandle: rawNative is num ? rawNative.toInt() : 0,
      surfaceId: rawSurfaceId is num ? rawSurfaceId.toInt() : 0,
    );
  }

  /// Flutter `TextureRegistry` identifier passed to `Texture(textureId:)`.
  final int textureId;
  final int width;
  final int height;
  final PocketExternalTextureBackend backend;

  /// Opaque platform handle (`CVPixelBufferRef`/`IOSurfaceRef` on Apple Metal,
  /// `AHardwareBuffer*` on Android Vulkan, DXGI shared handle on Windows DX12,
  /// GL texture/EGLImage on OpenGL, `OHNativeWindow*` on HarmonyOS NEXT).
  final int nativeHandle;

  /// Optional Rust `pocket_threert_gpu_*` surface identifier bound by the host.
  final int surfaceId;
}

/// Frame submission outcome returned by [PocketExternalTextureHost.submitFrame].
class PocketExternalTextureFrameResult {
  const PocketExternalTextureFrameResult({
    required this.ok,
    required this.backend,
    this.usedCpuFallback = false,
    this.degraded = false,
    this.frameIndex = 0,
    this.fenceValue = 0,
    this.drawCalls = 0,
    this.trianglesSubmitted = 0,
  });

  const PocketExternalTextureFrameResult.degraded({
    this.backend = PocketExternalTextureBackend.none,
  }) : ok = false,
       usedCpuFallback = true,
       degraded = true,
       frameIndex = 0,
       fenceValue = 0,
       drawCalls = 0,
       trianglesSubmitted = 0;

  factory PocketExternalTextureFrameResult.fromWire(
    Object? raw, {
    PocketExternalTextureBackend fallbackBackend =
        PocketExternalTextureBackend.none,
  }) {
    if (raw is bool) {
      return PocketExternalTextureFrameResult(
        ok: raw,
        backend: raw ? fallbackBackend : PocketExternalTextureBackend.none,
        degraded: !raw,
      );
    }
    if (raw is Map<Object?, Object?>) {
      final ok = raw['ok'] is bool ? raw['ok']! as bool : true;
      final usedCpuFallback = raw['usedCpuFallback'] is bool
          ? raw['usedCpuFallback']! as bool
          : false;
      final backend = raw.containsKey('activeBackend')
          ? PocketExternalTextureBackend.fromWire(raw['activeBackend'])
          : (raw.containsKey('backend')
                ? PocketExternalTextureBackend.fromWire(raw['backend'])
                : fallbackBackend);
      int readInt(String key) {
        final v = raw[key];
        return v is num ? v.toInt() : 0;
      }

      return PocketExternalTextureFrameResult(
        ok: ok,
        backend: backend,
        usedCpuFallback: usedCpuFallback,
        degraded: !ok || !backend.isHardware,
        frameIndex: readInt('frameIndex'),
        fenceValue: readInt('fenceValue'),
        drawCalls: readInt('drawCalls'),
        trianglesSubmitted: readInt('trianglesSubmitted'),
      );
    }
    return PocketExternalTextureFrameResult(
      ok: true,
      backend: fallbackBackend,
      degraded: !fallbackBackend.isHardware,
    );
  }

  final bool ok;
  final PocketExternalTextureBackend backend;
  final bool usedCpuFallback;
  final bool degraded;
  final int frameIndex;
  final int fenceValue;
  final int drawCalls;
  final int trianglesSubmitted;
}

/// Platform host contract implemented by Metal / Vulkan / DX12 / OpenGL / OHOS plugins.
abstract interface class PocketExternalTextureHost {
  /// Returns the active zero-copy GPU backend on the current device.
  Future<PocketExternalTextureBackend> queryBackend();

  /// Allocates a shared GPU texture ring and registers it with Flutter.
  Future<PocketExternalTextureHandle> createTexture(
    PocketExternalTextureDescriptor descriptor,
  );

  /// Resizes the backing swapchain without changing `textureId` when possible.
  Future<PocketExternalTextureHandle> resizeTexture(
    int textureId, {
    required int width,
    required int height,
  });

  /// Submits a binary `PK3G` v1 scene packet for GPU rendering onto `textureId`.
  Future<PocketExternalTextureFrameResult> submitFrame(
    int textureId, {
    required Uint8List packetBytes,
  });

  /// Hot-swaps the render quality profile on `textureId` without recreating
  /// the underlying GPU swapchain.
  Future<PocketRenderQualityProfile> setRenderQuality(
    int textureId,
    PocketRenderQualityProfile profile,
  );

  /// Queries the active render quality profile of `textureId`.
  Future<PocketRenderQualityProfile> getRenderQuality(int textureId);

  /// Releases the swapchain and unregisters `textureId` from Flutter.
  Future<void> disposeTexture(int textureId);
}

/// Safe no-op registry helper used when no GPU external texture host is attached.
class UnsupportedPocketExternalTextureHost
    implements PocketExternalTextureHost {
  const UnsupportedPocketExternalTextureHost();

  @override
  Future<PocketExternalTextureBackend> queryBackend() async =>
      PocketExternalTextureBackend.none;

  @override
  Future<PocketExternalTextureHandle> createTexture(
    PocketExternalTextureDescriptor descriptor,
  ) {
    throw UnsupportedError(
      'Zero-copy external GPU textures are not registered on this host.',
    );
  }

  @override
  Future<PocketExternalTextureHandle> resizeTexture(
    int textureId, {
    required int width,
    required int height,
  }) {
    throw UnsupportedError(
      'Zero-copy external GPU textures are not registered on this host.',
    );
  }

  @override
  Future<PocketExternalTextureFrameResult> submitFrame(
    int textureId, {
    required Uint8List packetBytes,
  }) async => const PocketExternalTextureFrameResult.degraded();

  @override
  Future<PocketRenderQualityProfile> setRenderQuality(
    int textureId,
    PocketRenderQualityProfile profile,
  ) async => profile.sanitized();

  @override
  Future<PocketRenderQualityProfile> getRenderQuality(int textureId) async =>
      const PocketRenderQualityProfile.high();

  @override
  Future<void> disposeTexture(int textureId) async {}
}

/// Standard `MethodChannel` implementation of [PocketExternalTextureHost] over
/// `pocket_flutter/external_texture` (`getBackend`, `createTexture`,
/// `resizeTexture`, `submitFrame`, `disposeTexture`).
///
/// Degrades cleanly to [PocketExternalTextureBackend.none] whenever the native
/// platform plugin is unregistered ([MissingPluginException]).
class PocketMethodChannelExternalTextureHost
    implements PocketExternalTextureHost {
  const PocketMethodChannelExternalTextureHost({
    MethodChannel? channel,
  }) : _channel = channel ?? _defaultChannel;

  static const String defaultChannelName = 'pocket_flutter/external_texture';
  static const MethodChannel _defaultChannel = MethodChannel(
    defaultChannelName,
  );

  final MethodChannel _channel;

  @override
  Future<PocketExternalTextureBackend> queryBackend() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getBackend');
      if (raw is Map<Object?, Object?>) {
        return PocketExternalTextureBackend.fromWire(
          raw['backend'] ?? raw['backendCode'],
        );
      }
      return PocketExternalTextureBackend.fromWire(raw);
    } on MissingPluginException {
      return PocketExternalTextureBackend.none;
    } on PlatformException catch (error) {
      if (error.code == 'UNSUPPORTED' || error.code == 'UNAVAILABLE') {
        return PocketExternalTextureBackend.none;
      }
      rethrow;
    }
  }

  @override
  Future<PocketExternalTextureHandle> createTexture(
    PocketExternalTextureDescriptor descriptor,
  ) async {
    if (descriptor.width <= 0 || descriptor.height <= 0) {
      throw ArgumentError('External texture dimensions must be positive.');
    }
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'createTexture',
        descriptor.toMap(),
      );
      if (reply == null) {
        throw UnsupportedError(
          'External texture host returned null from createTexture.',
        );
      }
      return PocketExternalTextureHandle.fromMap(
        reply,
        fallbackWidth: descriptor.width,
        fallbackHeight: descriptor.height,
        fallbackBackend: descriptor.backend,
      );
    } on MissingPluginException {
      throw UnsupportedError(
        'pocket_flutter/external_texture plugin is not registered on this host.',
      );
    }
  }

  @override
  Future<PocketExternalTextureHandle> resizeTexture(
    int textureId, {
    required int width,
    required int height,
  }) async {
    if (textureId < 0 || width <= 0 || height <= 0) {
      throw ArgumentError(
        'resizeTexture requires non-negative textureId and positive size.',
      );
    }
    try {
      final reply = await _channel.invokeMethod<Object?>(
        'resizeTexture',
        <String, Object>{
          'textureId': textureId,
          'width': width,
          'height': height,
        },
      );
      if (reply is Map<Object?, Object?>) {
        return PocketExternalTextureHandle.fromMap(
          reply,
          fallbackWidth: width,
          fallbackHeight: height,
          fallbackTextureId: textureId,
        );
      }
      return PocketExternalTextureHandle(
        textureId: textureId,
        width: width,
        height: height,
        backend: PocketExternalTextureBackend.none,
        nativeHandle: 0,
      );
    } on MissingPluginException {
      throw UnsupportedError(
        'pocket_flutter/external_texture plugin is not registered on this host.',
      );
    }
  }

  @override
  Future<PocketExternalTextureFrameResult> submitFrame(
    int textureId, {
    required Uint8List packetBytes,
  }) async {
    if (textureId < 0 || packetBytes.isEmpty) {
      return const PocketExternalTextureFrameResult.degraded();
    }
    try {
      final reply = await _channel.invokeMethod<Object?>(
        'submitFrame',
        <String, Object>{
          'textureId': textureId,
          'packet': packetBytes,
        },
      );
      return PocketExternalTextureFrameResult.fromWire(reply);
    } on MissingPluginException {
      return const PocketExternalTextureFrameResult.degraded();
    }
  }

  @override
  Future<PocketRenderQualityProfile> setRenderQuality(
    int textureId,
    PocketRenderQualityProfile profile,
  ) async {
    final sanitized = profile.sanitized();
    if (textureId < 0) return sanitized;
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'setRenderQuality',
        <String, Object>{
          'textureId': textureId,
          ...sanitized.toMap(),
        },
      );
      if (reply != null) {
        return PocketRenderQualityProfile.fromMap(reply);
      }
      return sanitized;
    } on MissingPluginException {
      return sanitized;
    }
  }

  @override
  Future<PocketRenderQualityProfile> getRenderQuality(int textureId) async {
    if (textureId < 0) return const PocketRenderQualityProfile.high();
    try {
      final reply = await _channel.invokeMapMethod<Object?, Object?>(
        'getRenderQuality',
        <String, Object>{'textureId': textureId},
      );
      if (reply != null) {
        return PocketRenderQualityProfile.fromMap(reply);
      }
      return const PocketRenderQualityProfile.high();
    } on MissingPluginException {
      return const PocketRenderQualityProfile.high();
    }
  }

  @override
  Future<void> disposeTexture(int textureId) async {
    if (textureId < 0) return;
    try {
      await _channel.invokeMethod<Object?>(
        'disposeTexture',
        <String, Object>{'textureId': textureId},
      );
    } on MissingPluginException {
      // Safe no-op when the platform plugin is not registered.
    }
  }
}

/// Lifecycle coordinator pairing [PocketExternalTextureHost] swapchain
/// management with [PocketViewController.authorizePlatformTexture] and
/// [PocketViewController.revokePlatformTexture].
///
/// When the host plugin is unregistered or reports
/// [PocketExternalTextureBackend.none], [initialize] marks [isDegraded] `true`
/// and returns `null` without throwing or authorizing an untrusted texture ID.
class PocketExternalTextureController {
  PocketExternalTextureController({
    required this.viewController,
    PocketExternalTextureHost? host,
  }) : host = host ?? const PocketMethodChannelExternalTextureHost();

  final PocketViewController viewController;
  final PocketExternalTextureHost host;

  PocketExternalTextureBackend _backend = PocketExternalTextureBackend.none;
  PocketExternalTextureHandle? _handle;
  PocketRenderQualityProfile _qualityProfile =
      const PocketRenderQualityProfile.high();
  bool _degraded = false;
  bool _disposed = false;

  PocketExternalTextureBackend get backend => _backend;
  PocketExternalTextureHandle? get handle => _handle;
  int? get textureId => _handle?.textureId;
  PocketRenderQualityProfile get renderQuality => _qualityProfile;
  bool get isDegraded => _degraded;
  bool get isDisposed => _disposed;
  bool get isHardwareActive =>
      !_disposed && !_degraded && _handle != null && _backend.isHardware;

  /// Probes the platform GPU backend, creates the external texture swapchain,
  /// and authorizes its `textureId` on [viewController].
  ///
  /// Returns `null` and sets [isDegraded] to `true` when no native GPU host is
  /// registered or when the host reports [PocketExternalTextureBackend.none].
  Future<PocketExternalTextureHandle?> initialize({
    required int width,
    required int height,
    int bufferCount = 3,
    bool hdr = false,
  }) async {
    if (_disposed) {
      throw StateError('PocketExternalTextureController has been disposed.');
    }
    if (width <= 0 || height <= 0) {
      throw ArgumentError.value(
        width <= 0 ? width : height,
        width <= 0 ? 'width' : 'height',
        'must be positive',
      );
    }

    final previous = _handle;
    if (previous != null) {
      _handle = null;
      viewController.revokePlatformTexture(previous.textureId);
      await host.disposeTexture(previous.textureId);
    }

    final detected = await host.queryBackend();
    if (_disposed) return null;
    if (!detected.isHardware) {
      _backend = PocketExternalTextureBackend.none;
      _degraded = true;
      return null;
    }

    try {
      final created = await host.createTexture(
        PocketExternalTextureDescriptor(
          width: width,
          height: height,
          backend: detected,
          bufferCount: bufferCount,
          hdr: hdr,
        ),
      );
      if (_disposed) {
        await host.disposeTexture(created.textureId);
        return null;
      }
      final resolvedBackend = created.backend.isHardware
          ? created.backend
          : detected;
      if (created.textureId < 0 || !resolvedBackend.isHardware) {
        if (created.textureId >= 0) {
          await host.disposeTexture(created.textureId);
        }
        _backend = PocketExternalTextureBackend.none;
        _degraded = true;
        return null;
      }
      final normalized = PocketExternalTextureHandle(
        textureId: created.textureId,
        width: created.width,
        height: created.height,
        backend: resolvedBackend,
        nativeHandle: created.nativeHandle,
        surfaceId: created.surfaceId,
      );
      _backend = resolvedBackend;
      _handle = normalized;
      _degraded = false;
      viewController.authorizePlatformTexture(normalized.textureId);
      return normalized;
    } on UnsupportedError {
      _backend = PocketExternalTextureBackend.none;
      _degraded = true;
      return null;
    } on MissingPluginException {
      _backend = PocketExternalTextureBackend.none;
      _degraded = true;
      return null;
    } on PlatformException {
      _backend = PocketExternalTextureBackend.none;
      _degraded = true;
      return null;
    }
  }

  /// Resizes the active external texture, updating platform texture
  /// authorization on [viewController] if the host rotated `textureId`.
  Future<PocketExternalTextureHandle?> resize({
    required int width,
    required int height,
  }) async {
    if (_disposed) {
      throw StateError('PocketExternalTextureController has been disposed.');
    }
    if (width <= 0 || height <= 0) {
      throw ArgumentError('External texture resize dimensions must be > 0.');
    }
    final current = _handle;
    if (current == null || _degraded) return null;

    final resized = await host.resizeTexture(
      current.textureId,
      width: width,
      height: height,
    );
    if (_disposed) {
      if (resized.textureId != current.textureId && resized.textureId >= 0) {
        await host.disposeTexture(resized.textureId);
      }
      return null;
    }
    final updated = PocketExternalTextureHandle(
      textureId: resized.textureId,
      width: resized.width,
      height: resized.height,
      backend: resized.backend.isHardware ? resized.backend : _backend,
      nativeHandle: resized.nativeHandle != 0
          ? resized.nativeHandle
          : current.nativeHandle,
      surfaceId: resized.surfaceId != 0 ? resized.surfaceId : current.surfaceId,
    );
    if (updated.textureId != current.textureId) {
      viewController.revokePlatformTexture(current.textureId);
      viewController.authorizePlatformTexture(updated.textureId);
    }
    _handle = updated;
    return updated;
  }

  /// Submits a `PK3G` binary scene packet to the active GPU surface, returning
  /// a degraded result when no hardware external texture is active.
  Future<PocketExternalTextureFrameResult> submitFrame(
    Uint8List packetBytes,
  ) async {
    final current = _handle;
    if (_disposed || _degraded || current == null || !_backend.isHardware) {
      return const PocketExternalTextureFrameResult.degraded();
    }
    final res = await host.submitFrame(
      current.textureId,
      packetBytes: packetBytes,
    );
    return PocketExternalTextureFrameResult(
      ok: res.ok,
      backend: res.backend.isHardware ? res.backend : _backend,
      usedCpuFallback: res.usedCpuFallback,
      degraded: res.degraded,
      frameIndex: res.frameIndex,
      fenceValue: res.fenceValue,
      drawCalls: res.drawCalls,
      trianglesSubmitted: res.trianglesSubmitted,
    );
  }

  /// Built-in render quality presets (`low`, `medium`, `high`, `ultra`).
  List<PocketRenderQualityProfile> listRenderQualityPresets() =>
      listPocketRenderQualityPresets();

  /// Hot-swaps the render quality profile without recreating the swapchain or
  /// changing [textureId].
  Future<PocketRenderQualityProfile> setRenderQuality(
    PocketRenderQualityProfile profile,
  ) async {
    if (_disposed) {
      throw StateError('PocketExternalTextureController has been disposed.');
    }
    final sanitized = profile.sanitized();
    final current = _handle;
    if (current != null && !_degraded && _backend.isHardware) {
      _qualityProfile = await host.setRenderQuality(
        current.textureId,
        sanitized,
      );
    } else {
      _qualityProfile = sanitized;
    }
    return _qualityProfile;
  }

  /// Queries the active render quality profile (defaults to `high`).
  Future<PocketRenderQualityProfile> getRenderQuality() async {
    final current = _handle;
    if (!_disposed && current != null && !_degraded && _backend.isHardware) {
      _qualityProfile = await host.getRenderQuality(current.textureId);
    }
    return _qualityProfile;
  }

  /// Revokes platform texture authorization immediately and disposes the
  /// underlying native swapchain. Safe to call multiple times.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final current = _handle;
    _handle = null;
    if (current != null) {
      viewController.revokePlatformTexture(current.textureId);
      await host.disposeTexture(current.textureId);
    }
  }
}
