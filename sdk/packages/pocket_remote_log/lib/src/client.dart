import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show
        DebugPrintCallback,
        FlutterError,
        FlutterErrorDetails,
        FlutterExceptionHandler,
        PlatformDispatcher,
        debugPrint;
import 'package:pocket_sdk/pocket_sdk.dart';
import 'package:pocket_system/pocket_system.dart';

import 'lan_guard.dart';
import 'sink_and_plugin.dart';
import 'types.dart';

const int _maxBatchPayloadBytes = 60 * 1024;
const Duration _failureBackoffDuration = Duration(seconds: 3);

/// Active Flutter `debugPrint`, `FlutterError.onError`, and `PlatformDispatcher.onError`
/// listener registration returned by [PocketRemoteLogClient.attachFlutter].
final class PocketRemoteLogFlutterHandle {
  PocketRemoteLogFlutterHandle._(this._onDetach);

  final void Function() _onDetach;
  bool _active = true;

  bool get active => _active;

  /// Restores the previous Flutter print and error handlers cleanly.
  void detach() {
    if (!_active) return;
    _active = false;
    _onDetach();
  }
}

/// Asynchronous, non-blocking LAN remote debug log batch sender.
final class PocketRemoteLogClient {
  PocketRemoteLogClient(
    this.config, {
    HttpClient? httpClient,
    PocketRemoteLogSender? sender,
  }) : _httpClient = httpClient ?? HttpClient(),
       _ownsHttpClient = httpClient == null,
       _sender = sender;

  /// Creates an active client directly from a [PocketHostConfig] loaded from
  /// a LAN Studio endpoint, or an inactive no-op client when no debug
  /// callback is present.
  factory PocketRemoteLogClient.fromHostConfig(
    PocketHostConfig hostConfig, {
    Uri? callbackUrlOverride,
    String? tokenOverride,
    String? projectIdOverride,
    String? deviceName,
    String? deviceId,
    Set<String> extraAllowedHosts = const <String>{},
    bool allowPrivateLanOnly = true,
    bool enabled = true,
    HttpClient? httpClient,
    PocketRemoteLogSender? sender,
  }) => PocketRemoteLogClient(
    PocketRemoteLogConfig.fromHostConfig(
      hostConfig,
      callbackUrlOverride: callbackUrlOverride,
      tokenOverride: tokenOverride,
      projectIdOverride: projectIdOverride,
      deviceName: deviceName,
      deviceId: deviceId,
      extraAllowedHosts: extraAllowedHosts,
      allowPrivateLanOnly: allowPrivateLanOnly,
      enabled: enabled,
    ),
    httpClient: httpClient,
    sender: sender,
  );

  final PocketRemoteLogConfig config;
  final HttpClient _httpClient;
  final bool _ownsHttpClient;
  final PocketRemoteLogSender? _sender;

  final ListQueue<PocketRemoteLogEntry> _queue =
      ListQueue<PocketRemoteLogEntry>();
  final List<PocketRemoteLogFlutterHandle> _flutterHandles =
      <PocketRemoteLogFlutterHandle>[];

  Timer? _flushTimer;
  Future<bool>? _inFlightFlush;
  DateTime? _backoffUntil;
  bool _inFlutterHook = false;
  bool _closed = false;

  /// Whether this client has a valid, policy-allowed LAN callback endpoint.
  bool get isActive {
    if (_closed || !config.enabled) return false;
    final endpoint = config.callbackUrl;
    if (endpoint == null) return false;
    return isAllowedRemoteLogEndpoint(
      endpoint,
      allowPrivateLanOnly: config.allowPrivateLanOnly,
      allowedHosts: config.allowedHosts,
    );
  }

  /// Number of entries currently buffered in memory.
  int get queuedCount => _queue.length;

  /// Queues a single log entry for asynchronous LAN delivery.
  void log({
    required PocketRemoteLogLevel level,
    required String source,
    required String message,
    String? tag,
    String? appId,
    Map<String, Object?>? data,
  }) {
    if (!isActive) return;
    final normalizedMessage = _truncate(message.trimRight(), config.maxMessageChars);
    if (normalizedMessage.isEmpty) return;

    final maxQueue = config.maxQueueSize < 1 ? 1 : config.maxQueueSize;
    while (_queue.length >= maxQueue) {
      _queue.removeFirst();
    }
    _queue.addLast(
      PocketRemoteLogEntry(
        timestamp: DateTime.now().toUtc(),
        level: level,
        source: source.trim().isEmpty ? 'host' : source.trim(),
        message: normalizedMessage,
        tag: tag?.trim().isEmpty == true ? null : tag?.trim(),
        appId: appId?.trim().isEmpty == true ? null : appId?.trim(),
        data: data == null || data.isEmpty
            ? null
            : Map<String, Object?>.unmodifiable(data),
      ),
    );

    final batchLimit = config.batchSize < 1 ? 1 : config.batchSize;
    if (level == PocketRemoteLogLevel.error ||
        level == PocketRemoteLogLevel.crash ||
        _queue.length >= batchLimit) {
      _flushTimer?.cancel();
      _flushTimer = null;
      if (!_isBackingOff()) {
        unawaited(flush());
      } else {
        _scheduleFlush();
      }
      return;
    }
    _scheduleFlush();
  }

  /// Sends buffered log batches to the configured LAN callback endpoint.
  Future<bool> flush() {
    final existing = _inFlightFlush;
    if (existing != null) return existing;
    if (!isActive || _queue.isEmpty) {
      return Future<bool>.value(true);
    }
    final future = _drainQueue().whenComplete(() {
      _inFlightFlush = null;
    });
    _inFlightFlush = future;
    return future;
  }

  /// Hooks Flutter's [debugPrint], [FlutterError.onError], and
  /// [PlatformDispatcher.instance.onError] with re-entrancy guards.
  PocketRemoteLogFlutterHandle attachFlutter({
    bool captureDebugPrint = true,
    bool captureFlutterErrors = true,
    bool capturePlatformErrors = true,
    String? appId,
  }) {
    final dispatcher = PlatformDispatcher.instance;
    final previousDebugPrint = debugPrint;
    final previousFlutterOnError = FlutterError.onError;
    final previousDispatcherOnError = dispatcher.onError;
    var active = true;

    late final DebugPrintCallback wrappedDebugPrint;
    wrappedDebugPrint = (String? message, {int? wrapWidth}) {
      if (active && !_inFlutterHook && message != null) {
        _inFlutterHook = true;
        try {
          log(
            level: PocketRemoteLogLevel.info,
            source: 'flutter.print',
            message: message,
            tag: 'debugPrint',
            appId: appId,
          );
        } finally {
          _inFlutterHook = false;
        }
      }
      previousDebugPrint(message, wrapWidth: wrapWidth);
    };

    late final FlutterExceptionHandler wrappedFlutterOnError;
    wrappedFlutterOnError = (FlutterErrorDetails details) {
      if (active && !_inFlutterHook) {
        _inFlutterHook = true;
        try {
          final stackText = details.stack?.toString();
          log(
            level: details.silent
                ? PocketRemoteLogLevel.error
                : PocketRemoteLogLevel.crash,
            source: 'flutter.error',
            tag: 'FlutterError.onError',
            message: details.exceptionAsString(),
            appId: appId,
            data: <String, Object?>{
              if (details.library != null) 'library': details.library,
              if (details.context != null)
                'flutterContext': details.context!.toDescription(),
              'silent': details.silent,
              if (stackText != null && stackText.isNotEmpty)
                'stack': _truncate(stackText, 4096),
            },
          );
        } finally {
          _inFlutterHook = false;
        }
      }
      if (previousFlutterOnError != null) {
        previousFlutterOnError(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    late final bool Function(Object, StackTrace) wrappedDispatcherOnError;
    wrappedDispatcherOnError = (Object error, StackTrace stack) {
      if (active && !_inFlutterHook) {
        _inFlutterHook = true;
        try {
          log(
            level: PocketRemoteLogLevel.crash,
            source: 'flutter.platform_dispatcher',
            tag: 'PlatformDispatcher.onError',
            message: '$error',
            appId: appId,
            data: <String, Object?>{
              'stack': _truncate(stack.toString(), 4096),
            },
          );
        } finally {
          _inFlutterHook = false;
        }
      }
      if (previousDispatcherOnError != null) {
        return previousDispatcherOnError(error, stack);
      }
      return false;
    };

    if (captureDebugPrint) {
      debugPrint = wrappedDebugPrint;
    }
    if (captureFlutterErrors) {
      FlutterError.onError = wrappedFlutterOnError;
    }
    if (capturePlatformErrors) {
      dispatcher.onError = wrappedDispatcherOnError;
    }

    late final PocketRemoteLogFlutterHandle handle;
    handle = PocketRemoteLogFlutterHandle._(() {
      if (!active) return;
      active = false;
      _flutterHandles.remove(handle);
      if (captureDebugPrint && identical(debugPrint, wrappedDebugPrint)) {
        debugPrint = previousDebugPrint;
      }
      if (captureFlutterErrors &&
          identical(FlutterError.onError, wrappedFlutterOnError)) {
        FlutterError.onError = previousFlutterOnError;
      }
      if (capturePlatformErrors &&
          identical(dispatcher.onError, wrappedDispatcherOnError)) {
        dispatcher.onError = previousDispatcherOnError;
      }
    });
    _flutterHandles.add(handle);
    return handle;
  }

  /// Creates a [PocketRemoteLogSink] that mirrors [PocketSession] logs and
  /// crashes to this remote client and optionally forwards to [delegate].
  PocketRemoteLogSink createSink({PocketDiagnosticsSink? delegate}) =>
      PocketRemoteLogSink(client: this, delegate: delegate);

  /// Attaches remote session logging and the optional guest `pocket.remote_log`
  /// capability plugin onto one [PocketAppConfig].
  PocketAppConfig attachAppConfig(
    PocketAppConfig appConfig, {
    PocketDiagnosticsSink? delegateDiagnostics,
    bool enableGuestPlugin = true,
  }) {
    final existingSink = appConfig.diagnostics;
    final alreadyHasSink =
        existingSink is PocketRemoteLogSink &&
        identical(existingSink.client, this);
    final alreadyHasCaps =
        !enableGuestPlugin ||
        (appConfig.additionalCapabilities.contains('remote_log.write') &&
            appConfig.additionalCapabilities.contains('remote_log.batch'));
    if (alreadyHasSink && alreadyHasCaps) {
      return appConfig;
    }

    final resolvedDelegate =
        delegateDiagnostics ??
        (alreadyHasSink ? existingSink.delegate : existingSink);
    final sink = alreadyHasSink && delegateDiagnostics == null
        ? existingSink
        : createSink(delegate: resolvedDelegate);

    final factories = <PocketPluginFactory>[...appConfig.pluginFactories];
    final capabilities = <String>{...appConfig.additionalCapabilities};
    if (enableGuestPlugin && !alreadyHasCaps) {
      factories.add((_) => PocketRemoteLogPlugin(this, appConfig.appId));
      capabilities.addAll(PocketRemoteLogPlugin.capabilityNames);
    }

    return appConfig.copyWith(
      diagnostics: sink,
      pluginFactories: factories,
      additionalCapabilities: capabilities,
    );
  }

  /// Applies [attachAppConfig] across both `systemUI` and every mini app inside
  /// [hostConfig], preserving catalog metadata and `debug` fields.
  PocketHostConfig attachHostConfig(
    PocketHostConfig hostConfig, {
    PocketDiagnosticsSink? delegateDiagnostics,
    bool enableGuestPlugin = true,
  }) => PocketHostConfig(
    source: hostConfig.source,
    systemUI: attachAppConfig(
      hostConfig.systemUI,
      delegateDiagnostics: delegateDiagnostics,
      enableGuestPlugin: enableGuestPlugin,
    ),
    applications: <String, PocketAppConfig>{
      for (final entry in hostConfig.applications.entries)
        entry.key: attachAppConfig(
          entry.value,
          delegateDiagnostics: delegateDiagnostics,
          enableGuestPlugin: enableGuestPlugin,
        ),
    },
    hostVersion: hostConfig.hostVersion,
    packageVersion: hostConfig.packageVersion,
    catalog: hostConfig.catalog,
    selectedCatalogEntry: hostConfig.selectedCatalogEntry,
    debug: hostConfig.debug,
  );

  /// Direct callback suitable for `PocketSystemHost.fromHostConfig(approveSystemUI: ...)`.
  PocketAppConfig approveSystemUI(PocketAppConfig config) =>
      attachAppConfig(config);

  /// Direct callback suitable for `PocketSystemHost.fromHostConfig(approveApplication: ...)`.
  PocketAppConfig approveApplication(String appId, PocketAppConfig config) =>
      attachAppConfig(config);

  /// Detaches Flutter hooks, attempts one final flush, and closes the HTTP client.
  Future<void> close() async {
    if (_closed) return;
    _flushTimer?.cancel();
    _flushTimer = null;
    for (final handle in List<PocketRemoteLogFlutterHandle>.from(_flutterHandles)) {
      handle.detach();
    }
    _flutterHandles.clear();
    if (_queue.isNotEmpty && isActive) {
      try {
        await flush();
      } catch (_) {}
    }
    _closed = true;
    _queue.clear();
    if (_ownsHttpClient) {
      _httpClient.close(force: true);
    }
  }

  bool _isBackingOff() {
    final until = _backoffUntil;
    if (until == null) return false;
    return DateTime.now().toUtc().isBefore(until);
  }

  void _scheduleFlush() {
    if (_flushTimer != null || !isActive) return;
    var delay = config.flushInterval;
    final until = _backoffUntil;
    if (until != null) {
      final remaining = until.difference(DateTime.now().toUtc());
      if (remaining > delay) {
        delay = remaining;
      }
    }
    _flushTimer = Timer(delay, () {
      _flushTimer = null;
      if (_isBackingOff()) {
        if (_queue.isNotEmpty) _scheduleFlush();
        return;
      }
      unawaited(flush());
    });
  }

  Future<bool> _drainQueue() async {
    var allSucceeded = true;
    final batchLimit = config.batchSize < 1 ? 1 : config.batchSize;
    while (isActive && _queue.isNotEmpty) {
      final batch = <PocketRemoteLogEntry>[];
      String? payload;
      while (_queue.isNotEmpty && batch.length < batchLimit) {
        final next = _queue.removeFirst();
        batch.add(next);
        final candidate = _encodeBatch(batch);
        if (utf8.encode(candidate).length <= _maxBatchPayloadBytes) {
          payload = candidate;
          continue;
        }
        if (batch.length == 1) {
          // Compact one oversized record instead of blocking later logs.
          batch[0] = PocketRemoteLogEntry(
            timestamp: next.timestamp,
            level: next.level,
            source: next.source,
            message: _truncate(next.message, 1024),
            tag: next.tag,
            appId: next.appId,
          );
          payload = _encodeBatch(batch);
          break;
        }
        batch.removeLast();
        _queue.addFirst(next);
        break;
      }
      if (batch.isEmpty || payload == null) break;

      final ok = await _sendPayload(payload);
      if (!ok) {
        allSucceeded = false;
        final maxQueue = config.maxQueueSize < 1 ? 1 : config.maxQueueSize;
        for (var i = batch.length - 1; i >= 0; i -= 1) {
          if (_queue.length < maxQueue) {
            _queue.addFirst(batch[i]);
          }
        }
        _backoffUntil = DateTime.now().toUtc().add(_failureBackoffDuration);
        break;
      }
      _backoffUntil = null;
    }
    return allSucceeded;
  }

  String _encodeBatch(List<PocketRemoteLogEntry> batch) => jsonEncode(
    <String, Object?>{
      'schemaVersion': 1,
      'kind': 'pocket-remote-log-batch',
      if (config.projectId != null && config.projectId!.isNotEmpty)
        'projectId': config.projectId,
      'device': <String, Object?>{
        'platform': Platform.operatingSystem,
        if (config.deviceName != null && config.deviceName!.isNotEmpty)
          'name': config.deviceName,
        if (config.deviceId != null && config.deviceId!.isNotEmpty)
          'id': config.deviceId,
      },
      'entries': <Map<String, Object?>>[
        for (final entry in batch) entry.toJson(),
      ],
    },
  );

  Future<bool> _sendPayload(String payload) async {
    final endpoint = config.callbackUrl;
    if (endpoint == null) return false;
    final headers = <String, String>{
      'content-type': 'application/json; charset=utf-8',
      if (config.token != null && config.token!.isNotEmpty)
        'x-pocket-debug-token': config.token!,
    };
    final customSender = _sender;
    if (customSender != null) {
      try {
        return await customSender(endpoint, headers, payload);
      } catch (_) {
        return false;
      }
    }
    try {
      final request = await _httpClient
          .postUrl(endpoint)
          .timeout(config.requestTimeout);
      headers.forEach(request.headers.set);
      request.add(utf8.encode(payload));
      final response = await request.close().timeout(config.requestTimeout);
      await response.drain<void>().timeout(config.requestTimeout);
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  static String _truncate(String value, int maxChars) {
    if (maxChars <= 0 || value.length <= maxChars) return value;
    if (maxChars <= 3) return value.substring(0, maxChars);
    return '${value.substring(0, maxChars - 3)}...';
  }
}
