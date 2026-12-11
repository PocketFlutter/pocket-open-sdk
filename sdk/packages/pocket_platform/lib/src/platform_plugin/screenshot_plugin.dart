part of '../platform_plugin.dart';

/// Validated crop rectangle (logical coordinates) for [PocketScreenshotPlugin].
final class PocketScreenshotClip {
  const PocketScreenshotClip({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;
}

/// Normalized parameters received from `platform.screenshot` requests.
final class PocketScreenshotRequest {
  const PocketScreenshotRequest({
    this.scale = 1.0,
    this.clip,
    this.maxWidth = maxDimension,
    this.maxHeight = maxDimension,
    this.maxPixels = defaultMaxPixels,
  });

  static const int maxDimension = 4096;
  static const int defaultMaxPixels = 1024 * 1024;

  final double scale;
  final PocketScreenshotClip? clip;
  final int maxWidth;
  final int maxHeight;
  final int maxPixels;
}

/// PNG capture payload returned by [PocketScreenshotCaptureHandler].
final class PocketScreenshotPayload {
  const PocketScreenshotPayload({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.logicalWidth,
    required this.logicalHeight,
    required this.scale,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final double logicalWidth;
  final double logicalHeight;
  final double scale;
}

typedef PocketScreenshotCaptureHandler =
    Future<PocketScreenshotPayload?> Function(PocketScreenshotRequest request);

const PocketPluginSchema _screenshotClipSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'x': PocketPluginSchema.number(),
    'y': PocketPluginSchema.number(),
    'width': PocketPluginSchema.number(),
    'height': PocketPluginSchema.number(),
  },
  required: <String>{'x', 'y', 'width', 'height'},
);

const PocketPluginSchema _screenshotParamsSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'scale': PocketPluginSchema.number(),
    'clip': _screenshotClipSchema,
    'maxWidth': PocketPluginSchema.integer(),
    'maxHeight': PocketPluginSchema.integer(),
    'maxPixels': PocketPluginSchema.integer(),
  },
);

const PocketPluginSchema _screenshotResultSchema = PocketPluginSchema.object(
  properties: <String, PocketPluginSchema>{
    'mimeType': PocketPluginSchema.enumValue(<Object?>['image/png']),
    'width': PocketPluginSchema.integer(),
    'height': PocketPluginSchema.integer(),
    'logicalWidth': PocketPluginSchema.number(),
    'logicalHeight': PocketPluginSchema.number(),
    'scale': PocketPluginSchema.number(),
    'bytes': PocketPluginSchema.integer(),
    'pngBase64': PocketPluginSchema.string(),
  },
  required: <String>{
    'mimeType',
    'width',
    'height',
    'logicalWidth',
    'logicalHeight',
    'scale',
    'bytes',
    'pngBase64',
  },
);

/// Trusted host capability provider for guest `platform.screenshot` requests.
///
/// Hosts typically delegate [onCapture] to
/// `PocketViewController.captureOffscreenScene`, translating external-texture
/// [UnsupportedError] and concurrent-capture [StateError] into standard
/// `PocketCapabilityException` codes (`unsupported`, `busy`, `unavailable`).
final class PocketScreenshotPlugin extends PocketPlugin {
  PocketScreenshotPlugin({
    required PocketScreenshotCaptureHandler onCapture,
    this.maxResponseBytes = 12 * 1024 * 1024,
  }) : _onCapture = onCapture {
    if (maxResponseBytes <= 0) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        'must be positive',
      );
    }
  }

  final PocketScreenshotCaptureHandler _onCapture;
  final int maxResponseBytes;
  bool _disposed = false;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: pocketScreenshotPluginId,
    version: '1.0.0',
    description: 'Trusted Flutter offscreen screenshot capture provider',
    limits: PocketPluginLimits(
      maxConcurrentRequests: 1,
      maxResponseBytes: maxResponseBytes,
    ),
    capabilities: <String, PocketPluginCapability>{
      PocketPlatformCapabilities.screenshot: const PocketPluginCapability(
        name: PocketPlatformCapabilities.screenshot,
        kind: PocketCapabilityKind.request,
        description: 'Capture the PocketView scene into a bounded PNG payload',
        schema: PocketPluginCapabilitySchema(
          parameters: _screenshotParamsSchema,
          result: _screenshotResultSchema,
        ),
      ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest(
      PocketPlatformCapabilities.screenshot,
      _handleCapture,
    );
  }

  @override
  Future<void> activate(PocketPluginContext context) {
    if (_disposed) {
      return Future<void>.error(
        StateError('$pocketScreenshotPluginId is disposed'),
      );
    }
    return Future<void>.value();
  }

  @override
  Future<void> deactivate(PocketPluginContext context) => Future<void>.value();

  @override
  Future<void> dispose() async {
    _disposed = true;
  }

  Future<Object?> _handleCapture(Map<String, dynamic> params) async {
    if (_disposed) {
      throw const PocketCapabilityException(
        'unavailable',
        'Screenshot plugin is disposed',
      );
    }
    final request = _parseRequest(params);
    final PocketScreenshotPayload? payload;
    try {
      payload = await _onCapture(request);
    } on UnsupportedError catch (error) {
      throw PocketCapabilityException(
        'unsupported',
        error.message ?? 'Screenshot capture unsupported for active surfaces',
      );
    } on StateError catch (error) {
      throw PocketCapabilityException('busy', error.message);
    }
    if (payload == null || payload.pngBytes.isEmpty) {
      throw const PocketCapabilityException(
        'unavailable',
        'Screenshot capture returned no active frame',
      );
    }
    final encoded = base64Encode(payload.pngBytes);
    return <String, dynamic>{
      'mimeType': 'image/png',
      'width': payload.width,
      'height': payload.height,
      'logicalWidth': payload.logicalWidth,
      'logicalHeight': payload.logicalHeight,
      'scale': payload.scale,
      'bytes': payload.pngBytes.lengthInBytes,
      'pngBase64': encoded,
    };
  }

  static int _readPositiveInt(
    Object? raw,
    int fallback,
    int max,
    String name,
  ) {
    if (raw == null) return fallback;
    if (raw is! num || !raw.isFinite || raw != raw.round()) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be an integer in 1..$max',
      );
    }
    final value = raw.toInt();
    if (value <= 0 || value > max) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$name must be an integer in 1..$max',
      );
    }
    return value;
  }

  static PocketScreenshotRequest _parseRequest(Map<String, dynamic> params) {
    var scale = 1.0;
    final rawScale = params['scale'];
    if (rawScale != null) {
      if (rawScale is! num ||
          !rawScale.isFinite ||
          rawScale <= 0 ||
          rawScale > 4.0) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'scale must be a finite number in (0, 4]',
        );
      }
      scale = rawScale.toDouble();
    }
    PocketScreenshotClip? clip;
    final rawClip = params['clip'];
    if (rawClip != null) {
      if (rawClip is! Map) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'clip must be an object with x, y, width, height',
        );
      }
      final x = rawClip['x'];
      final y = rawClip['y'];
      final width = rawClip['width'];
      final height = rawClip['height'];
      if (x is! num ||
          y is! num ||
          width is! num ||
          height is! num ||
          !x.isFinite ||
          !y.isFinite ||
          !width.isFinite ||
          !height.isFinite ||
          width <= 0 ||
          height <= 0) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'clip must contain finite coordinates with positive width and height',
        );
      }
      clip = PocketScreenshotClip(
        x: x.toDouble(),
        y: y.toDouble(),
        width: width.toDouble(),
        height: height.toDouble(),
      );
    }
    final maxWidth = _readPositiveInt(
      params['maxWidth'],
      PocketScreenshotRequest.maxDimension,
      PocketScreenshotRequest.maxDimension,
      'maxWidth',
    );
    final maxHeight = _readPositiveInt(
      params['maxHeight'],
      PocketScreenshotRequest.maxDimension,
      PocketScreenshotRequest.maxDimension,
      'maxHeight',
    );
    final maxPixels = _readPositiveInt(
      params['maxPixels'],
      PocketScreenshotRequest.defaultMaxPixels,
      PocketScreenshotRequest.defaultMaxPixels,
      'maxPixels',
    );
    return PocketScreenshotRequest(
      scale: scale,
      clip: clip,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
  }
}
