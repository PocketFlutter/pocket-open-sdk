import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/widgets.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

part 'screen_recorder_plugin/apng_encoder.dart';
part 'screen_recorder_plugin/frame_codec.dart';
part 'screen_recorder_plugin/mp4_exporter.dart';

const String pocketScreenRecorderPluginId = 'flutter.screen_recorder';

/// Capability names exposed by [PocketScreenRecorderPlugin].
abstract final class PocketScreenRecorderCapabilities {
  static const String status = 'platform.screenRecorder.status';
  static const String start = 'platform.screenRecorder.start';
  static const String stop = 'platform.screenRecorder.stop';
  static const String frame = 'platform.screenRecorder.frame';
  static const String export = 'platform.screenRecorder.export';
  static const String clear = 'platform.screenRecorder.clear';

  static const Set<String> all = <String>{
    status,
    start,
    stop,
    frame,
    export,
    clear,
  };
}

/// Captured PNG frame held in the bounded in-memory recording clip.
final class PocketScreenRecorderFrame {
  const PocketScreenRecorderFrame({
    required this.pngBytes,
    required this.width,
    required this.height,
    required this.timestampMs,
    required this.delayMs,
  });

  final Uint8List pngBytes;
  final int width;
  final int height;
  final int timestampMs;
  final int delayMs;

  PocketScreenRecorderFrame copyWith({int? delayMs}) =>
      PocketScreenRecorderFrame(
        pngBytes: pngBytes,
        width: width,
        height: height,
        timestampMs: timestampMs,
        delayMs: delayMs ?? this.delayMs,
      );
}

typedef PocketScreenRecorderCaptureHandler =
    Future<PocketScreenRecorderFrame?> Function({
      required int maxWidth,
      required int maxHeight,
    });

/// Process execution outcome returned by [PocketScreenRecorderProcessRunner].
final class PocketScreenRecorderProcessResult {
  const PocketScreenRecorderProcessResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
  });

  final int exitCode;
  final String stdout;
  final String stderr;
}

typedef PocketScreenRecorderProcessRunner =
    Future<PocketScreenRecorderProcessResult> Function(
      String executable,
      List<String> arguments,
    );

/// Thin Flutter plugin for bounded visual screen capture, on-demand frame
/// readback into `PSM_8888` textures, APNG export, and optional desktop `ffmpeg`
/// MP4 transcoding. Playback state, timeline scrubbing, and controls stay in JS.
final class PocketScreenRecorderPlugin extends PocketPlugin {
  PocketScreenRecorderPlugin({
    required PocketScreenRecorderCaptureHandler onCaptureFrame,
    Future<Directory> Function()? outputDirectory,
    PocketScreenRecorderProcessRunner? processRunner,
    bool? isMobilePlatform,
    int maxBufferBytes = 32 * 1024 * 1024,
    int maxResponseBytes = 1024 * 1024,
  }) : _onCaptureFrame = onCaptureFrame,
       _outputDirectory =
           outputDirectory ??
           (() async => Directory(
             '${Directory.systemTemp.path}${Platform.pathSeparator}pocket-screen-recordings',
           )),
       _processRunner = processRunner ?? _defaultProcessRunner,
       _isMobile = isMobilePlatform ?? _detectMobilePlatform(),
       maxBufferBytes = maxBufferBytes > 0
           ? maxBufferBytes
           : throw ArgumentError.value(
               maxBufferBytes,
               'maxBufferBytes',
               'must be positive',
             ),
       maxResponseBytes = maxResponseBytes > 0
           ? maxResponseBytes
           : throw ArgumentError.value(
               maxResponseBytes,
               'maxResponseBytes',
               'must be positive',
             );

  final PocketScreenRecorderCaptureHandler _onCaptureFrame;
  final Future<Directory> Function() _outputDirectory;
  final PocketScreenRecorderProcessRunner _processRunner;
  final bool _isMobile;
  final int maxBufferBytes;
  final int maxResponseBytes;

  final List<PocketScreenRecorderFrame> _frames = <PocketScreenRecorderFrame>[];
  Timer? _timer;
  Stopwatch? _stopwatch;
  int _fps = 8;
  int _maxFrames = 180;
  int _maxWidth = 360;
  int _maxHeight = 640;
  int _bufferedBytes = 0;
  int _sessionGeneration = 0;
  int _lifecycleGeneration = 0;
  bool _recording = false;
  bool _truncated = false;
  bool _captureInFlight = false;
  bool _disposed = false;
  String? _lastExportPath;
  String? _lastExportFormat;
  bool? _mp4Supported;
  String? _mp4Reason;

  /// Captures the widget subtree behind [boundaryKey] into a bounded PNG frame.
  static Future<PocketScreenRecorderFrame?> captureRepaintBoundaryFrame(
    GlobalKey boundaryKey, {
    required int maxWidth,
    required int maxHeight,
  }) async {
    if (maxWidth <= 0 || maxHeight <= 0) return null;
    var boundaryContext = boundaryKey.currentContext;
    if (boundaryContext == null) return null;
    var renderObject = boundaryContext.findRenderObject();
    if (renderObject is! RenderRepaintBoundary ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return null;
    }
    final binding = WidgetsBinding.instance;
    final needsFrameWait =
        (kDebugMode && renderObject.debugNeedsPaint) ||
        (!kDebugMode && binding.schedulerPhase != SchedulerPhase.idle);
    if (needsFrameWait) {
      await binding.endOfFrame;
      boundaryContext = boundaryKey.currentContext;
      if (boundaryContext == null) return null;
      renderObject = boundaryContext.findRenderObject();
      if (renderObject is! RenderRepaintBoundary ||
          !renderObject.attached ||
          !renderObject.hasSize) {
        return null;
      }
    }
    final size = renderObject.size;
    if (size.isEmpty ||
        !size.width.isFinite ||
        !size.height.isFinite ||
        size.width <= 0 ||
        size.height <= 0) {
      return null;
    }
    final pixelRatio = math
        .min(2.0, math.min(maxWidth / size.width, maxHeight / size.height))
        .clamp(0.05, 2.0)
        .toDouble();
    ui.Image? image;
    try {
      image = await renderObject.toImage(pixelRatio: pixelRatio);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes == 0) return null;
      return PocketScreenRecorderFrame(
        pngBytes: data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        ),
        width: image.width,
        height: image.height,
        timestampMs: 0,
        delayMs: 125,
      );
    } finally {
      image?.dispose();
    }
  }

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: pocketScreenRecorderPluginId,
    version: '1.0.0',
    description:
        'Bounded visual screen capture, frame texture readback, and APNG/MP4 export.',
    limits: PocketPluginLimits(
      maxConcurrentRequests: 2,
      maxResponseBytes: maxResponseBytes,
    ),
    capabilities: <String, PocketPluginCapability>{
      for (final cap in PocketScreenRecorderCapabilities.all)
        cap: PocketPluginCapability(
          name: cap,
          kind: PocketCapabilityKind.request,
          description: 'Screen recorder capability $cap',
        ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest(
      PocketScreenRecorderCapabilities.status,
      (_) => _handleStatus(),
    );
    context.registerRequest(
      PocketScreenRecorderCapabilities.start,
      _handleStart,
    );
    context.registerRequest(
      PocketScreenRecorderCapabilities.stop,
      (_) => _handleStop(),
    );
    context.registerRequest(
      PocketScreenRecorderCapabilities.frame,
      _handleFrame,
    );
    context.registerRequest(
      PocketScreenRecorderCapabilities.export,
      _handleExport,
    );
    context.registerRequest(
      PocketScreenRecorderCapabilities.clear,
      (_) => _handleClear(),
    );
  }

  @override
  Future<void> activate(PocketPluginContext context) {
    if (_disposed) {
      return Future<void>.error(
        StateError('$pocketScreenRecorderPluginId is disposed'),
      );
    }
    _lifecycleGeneration++;
    return Future<void>.value();
  }

  @override
  Future<void> deactivate(PocketPluginContext context) async {
    _lifecycleGeneration++;
    _stopSampling();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _lifecycleGeneration++;
    _stopSampling();
    _resetBuffer();
  }

  void _ensureActive([int? expectedLifecycleGeneration]) {
    if (_disposed ||
        (expectedLifecycleGeneration != null &&
            expectedLifecycleGeneration != _lifecycleGeneration)) {
      throw const PocketCapabilityException(
        'unavailable',
        'Screen recorder plugin is unavailable or deactivated',
      );
    }
  }

  int get _frameIntervalMs => math.max(16, (1000 / _fps).round());

  int get _totalDurationMs =>
      _frames.fold<int>(0, (sum, frame) => sum + frame.delayMs);

  Map<String, Object?> _statusMap({bool includeFrames = false}) {
    final width = _frames.isEmpty ? 0 : _frames.first.width;
    final height = _frames.isEmpty ? 0 : _frames.first.height;
    return <String, Object?>{
      'recording': _recording,
      'truncated': _truncated,
      'frameCount': _frames.length,
      'totalDurationMs': _totalDurationMs,
      'maxFrames': _maxFrames,
      'fps': _fps,
      'width': width,
      'height': height,
      'bufferedBytes': _bufferedBytes,
      'mp4Supported': _mp4Supported ?? false,
      'mp4Reason':
          _mp4Reason ??
          (_isMobile
              ? 'MP4 export requires desktop ffmpeg; use APNG export on mobile hosts.'
              : 'MP4 export status not yet probed.'),
      'lastExportPath': _lastExportPath,
      'lastExportFormat': _lastExportFormat,
      if (includeFrames)
        'frames': <Map<String, Object?>>[
          for (var i = 0; i < _frames.length; i++)
            <String, Object?>{
              'index': i,
              'timestampMs': _frames[i].timestampMs,
              'delayMs': _frames[i].delayMs,
              'width': _frames[i].width,
              'height': _frames[i].height,
              'bytes': _frames[i].pngBytes.lengthInBytes,
            },
        ],
    };
  }

  Future<Map<String, Object?>> _handleStatus() async {
    _ensureActive();
    final lifecycleGen = _lifecycleGeneration;
    await _ensureMp4CapabilityProbed();
    _ensureActive(lifecycleGen);
    return _statusMap(includeFrames: _frames.isNotEmpty);
  }

  Future<Map<String, Object?>> _handleStart(Map<String, dynamic> params) async {
    _ensureActive();
    final fps = _readIntParam(params, 'fps', fallback: 8, min: 1, max: 15);
    final maxFrames = _readIntParam(
      params,
      'maxFrames',
      fallback: 180,
      min: 1,
      max: 300,
    );
    final maxWidth = _readIntParam(
      params,
      'maxWidth',
      fallback: 360,
      min: 64,
      max: 720,
    );
    final maxHeight = _readIntParam(
      params,
      'maxHeight',
      fallback: 640,
      min: 64,
      max: 1280,
    );

    final lifecycleGen = _lifecycleGeneration;
    await _ensureMp4CapabilityProbed();
    _ensureActive(lifecycleGen);

    _stopSampling();
    _resetBuffer();
    _fps = fps;
    _maxFrames = maxFrames;
    _maxWidth = maxWidth;
    _maxHeight = maxHeight;
    final generation = ++_sessionGeneration;
    _recording = true;
    _stopwatch = Stopwatch()..start();

    await _captureSample(generation, throwOnFailure: true);
    if (_disposed || lifecycleGen != _lifecycleGeneration) {
      _stopSampling();
      _ensureActive(lifecycleGen);
      return _statusMap();
    }
    if (generation != _sessionGeneration) {
      return _statusMap();
    }
    if (_recording) {
      _timer = Timer.periodic(Duration(milliseconds: _frameIntervalMs), (_) {
        unawaited(_captureSample(generation));
      });
    }
    return _statusMap();
  }

  Future<Map<String, Object?>> _handleStop() async {
    _ensureActive();
    _stopSampling();
    final lifecycleGen = _lifecycleGeneration;
    await _ensureMp4CapabilityProbed();
    _ensureActive(lifecycleGen);
    return _statusMap(includeFrames: true);
  }

  Future<Map<String, Object?>> _handleFrame(Map<String, dynamic> params) async {
    _ensureActive();
    final rawIndex = params['index'];
    if (rawIndex is! int) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'index must be an integer frame index',
      );
    }
    if (rawIndex < 0 || rawIndex >= _frames.length) {
      throw PocketCapabilityException(
        'frame_not_found',
        'Frame index $rawIndex is out of range (0..${_frames.length})',
      );
    }
    final maxTextureSize = _readIntParam(
      params,
      'maxTextureSize',
      fallback: 256,
      min: 32,
      max: 256,
    );
    final frame = _frames[rawIndex];
    final lifecycleGen = _lifecycleGeneration;
    final decoded = await _decodePngToImgEntry(
      frame.pngBytes,
      maxTextureSize: maxTextureSize,
    );
    _ensureActive(lifecycleGen);
    return <String, Object?>{
      'index': rawIndex,
      'timestampMs': frame.timestampMs,
      'delayMs': frame.delayMs,
      'width': decoded.width,
      'height': decoded.height,
      'textureWidth': decoded.textureWidth,
      'textureHeight': decoded.textureHeight,
      'img': decoded.bytes,
    };
  }

  Future<Map<String, Object?>> _handleExport(
    Map<String, dynamic> params,
  ) async {
    _ensureActive();
    final rawFormat = params['format'] ?? 'apng';
    if (rawFormat is! String || (rawFormat != 'apng' && rawFormat != 'mp4')) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'format must be "apng" or "mp4"',
      );
    }
    if (_recording) {
      _stopSampling();
    }
    if (_frames.isEmpty) {
      throw const PocketCapabilityException(
        'no_frames',
        'No recorded screen frames are available to export.',
      );
    }
    final lifecycleGen = _lifecycleGeneration;
    final sessionGen = _sessionGeneration;
    final frames = List<PocketScreenRecorderFrame>.unmodifiable(_frames);
    final durationMs = frames.fold<int>(0, (sum, frame) => sum + frame.delayMs);
    final frameCount = frames.length;
    final width = frames.first.width;
    final height = frames.first.height;

    if (rawFormat == 'mp4') {
      await _ensureMp4CapabilityProbed();
      _ensureActive(lifecycleGen);
      if (_mp4Supported != true) {
        throw PocketCapabilityException(
          'mp4_encoder_unavailable',
          _mp4Reason ??
              'MP4 export requires desktop ffmpeg; use APNG export instead.',
        );
      }
    }

    final Uint8List apngBytes;
    try {
      apngBytes = _encodeApng(frames);
    } on FormatException catch (error) {
      throw PocketCapabilityException(
        'encode_failed',
        'Failed to encode APNG recording: ${error.message}',
      );
    }

    final directory = await _outputDirectory();
    _ensureActive(lifecycleGen);
    await directory.create(recursive: true);
    final stamp = DateTime.now().microsecondsSinceEpoch;
    if (rawFormat == 'apng') {
      final target = File(
        '${directory.path}${Platform.pathSeparator}pocket-recording-$stamp.apng',
      );
      await _writeFileAtomically(target, apngBytes);
      if (!_disposed && sessionGen == _sessionGeneration) {
        _lastExportPath = target.path;
        _lastExportFormat = 'apng';
      }
      return <String, Object?>{
        'format': 'apng',
        'path': target.path,
        'bytes': apngBytes.lengthInBytes,
        'frameCount': frameCount,
        'durationMs': durationMs,
        'width': width,
        'height': height,
      };
    }

    final mp4Target = File(
      '${directory.path}${Platform.pathSeparator}pocket-recording-$stamp.mp4',
    );
    final tempApng = File(
      '${directory.path}${Platform.pathSeparator}.pocket-recording-$stamp.tmp.apng',
    );
    try {
      await _writeFileAtomically(tempApng, apngBytes);
      final bytes = await _transcodeApngToMp4(
        processRunner: _processRunner,
        inputApngPath: tempApng.path,
        outputMp4Path: mp4Target.path,
      );
      if (!_disposed && sessionGen == _sessionGeneration) {
        _lastExportPath = mp4Target.path;
        _lastExportFormat = 'mp4';
      }
      return <String, Object?>{
        'format': 'mp4',
        'path': mp4Target.path,
        'bytes': bytes,
        'frameCount': frameCount,
        'durationMs': durationMs,
        'width': width,
        'height': height,
        'codec': 'h264',
      };
    } finally {
      if (await tempApng.exists()) {
        await tempApng.delete();
      }
    }
  }

  Map<String, Object?> _handleClear() {
    _ensureActive();
    _stopSampling();
    _resetBuffer();
    return const <String, Object?>{'cleared': true};
  }

  Future<void> _captureSample(
    int generation, {
    bool throwOnFailure = false,
  }) async {
    if (_disposed ||
        !_recording ||
        generation != _sessionGeneration ||
        _captureInFlight) {
      return;
    }
    _captureInFlight = true;
    try {
      final captured = await _onCaptureFrame(
        maxWidth: _maxWidth,
        maxHeight: _maxHeight,
      );
      if (captured == null ||
          _disposed ||
          !_recording ||
          generation != _sessionGeneration) {
        return;
      }
      final elapsedMs = _stopwatch?.elapsedMilliseconds ?? 0;
      if (_frames.isNotEmpty) {
        final previous = _frames.last;
        if (captured.width != previous.width ||
            captured.height != previous.height) {
          _truncated = true;
          _stopSampling();
          return;
        }
        if (_bytesEqual(previous.pngBytes, captured.pngBytes)) {
          final extendedDelay = math
              .max(_frameIntervalMs, elapsedMs - previous.timestampMs)
              .clamp(16, 60000);
          _frames[_frames.length - 1] = previous.copyWith(
            delayMs: extendedDelay,
          );
          return;
        }
        final previousDelay = math
            .max(16, elapsedMs - previous.timestampMs)
            .clamp(16, 60000);
        _frames[_frames.length - 1] = previous.copyWith(delayMs: previousDelay);
      }

      if (_frames.length >= _maxFrames ||
          _bufferedBytes + captured.pngBytes.lengthInBytes > maxBufferBytes) {
        _truncated = true;
        _stopSampling();
        return;
      }

      _frames.add(
        PocketScreenRecorderFrame(
          pngBytes: captured.pngBytes,
          width: captured.width,
          height: captured.height,
          timestampMs: elapsedMs,
          delayMs: _frameIntervalMs.clamp(16, 60000),
        ),
      );
      _bufferedBytes += captured.pngBytes.lengthInBytes;
    } on UnsupportedError catch (error) {
      _stopSampling();
      if (throwOnFailure) {
        throw PocketCapabilityException(
          'unsupported',
          error.message ?? 'Screen capture is unsupported on this host',
        );
      }
    } on Object {
      if (throwOnFailure) {
        _stopSampling();
        rethrow;
      }
    } finally {
      _captureInFlight = false;
    }
  }

  void _stopSampling() {
    _timer?.cancel();
    _timer = null;
    if (_recording && _frames.isNotEmpty) {
      final elapsedMs = _stopwatch?.elapsedMilliseconds ?? 0;
      final last = _frames.last;
      final finalDelay = math
          .max(_frameIntervalMs, elapsedMs - last.timestampMs)
          .clamp(16, 60000);
      _frames[_frames.length - 1] = last.copyWith(delayMs: finalDelay);
    }
    _stopwatch?.stop();
    _recording = false;
  }

  void _resetBuffer() {
    _sessionGeneration++;
    _frames.clear();
    _bufferedBytes = 0;
    _truncated = false;
    _lastExportPath = null;
    _lastExportFormat = null;
  }

  Future<void> _ensureMp4CapabilityProbed() async {
    if (_mp4Supported != null) return;
    final probe = await _probeFfmpegSupport(
      isMobile: _isMobile,
      processRunner: _processRunner,
    );
    _mp4Supported = probe.supported;
    _mp4Reason = probe.reason;
  }

  static Future<void> _writeFileAtomically(File target, Uint8List bytes) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(target.path);
  }

  static int _readIntParam(
    Map<String, dynamic> params,
    String key, {
    required int fallback,
    required int min,
    required int max,
  }) {
    final raw = params[key];
    if (raw == null) return fallback;
    if (raw is! int || raw < min || raw > max) {
      throw PocketCapabilityException(
        'invalid_argument',
        '$key must be an integer in $min..$max',
      );
    }
    return raw;
  }

  static bool _detectMobilePlatform() =>
      !kIsWeb &&
      (Platform.isAndroid ||
          Platform.isIOS ||
          Platform.operatingSystem == 'ohos');
}
