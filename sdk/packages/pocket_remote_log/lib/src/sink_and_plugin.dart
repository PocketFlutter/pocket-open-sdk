import 'dart:async';

import 'package:pocket_bridge/pocket_bridge.dart';

import 'client.dart';
import 'types.dart';

/// [PocketDiagnosticsSink] adapter that mirrors session lifecycle logs and
/// crashes to a [PocketRemoteLogClient] while optionally forwarding to another
/// sink (such as `PocketHostDiagnostics`).
final class PocketRemoteLogSink implements PocketDiagnosticsSink {
  PocketRemoteLogSink({
    required this.client,
    this.delegate,
  });

  final PocketRemoteLogClient client;
  final PocketDiagnosticsSink? delegate;

  @override
  Future<Object?> ensureCollector() async => delegate?.ensureCollector();

  @override
  void recordSessionLog({
    required String appId,
    required int generation,
    required String tag,
    required String message,
    Object? revision,
    String? runtimeId,
    Map<String, Object?>? data,
  }) {
    delegate?.recordSessionLog(
      appId: appId,
      generation: generation,
      tag: tag,
      message: message,
      revision: revision,
      runtimeId: runtimeId,
      data: data,
    );
    client.log(
      level: _inferSessionLogLevel(tag, message),
      source: 'pocket.session',
      tag: tag,
      appId: appId,
      message: message,
      data: <String, Object?>{
        'generation': generation,
        if (revision != null) 'revision': revision,
        if (runtimeId != null) 'runtimeId': runtimeId,
        if (data != null) ...data,
      },
    );
  }

  @override
  Future<Object?> recordSessionCrash({
    required String appId,
    required int generation,
    required String stage,
    required String event,
    required Object error,
    StackTrace? stackTrace,
    Object? revision,
    String? version,
    String? payloadSha256,
    String? runtimeId,
    bool unhandled = true,
  }) async {
    final delegatedFuture = delegate?.recordSessionCrash(
      appId: appId,
      generation: generation,
      stage: stage,
      event: event,
      error: error,
      stackTrace: stackTrace,
      revision: revision,
      version: version,
      payloadSha256: payloadSha256,
      runtimeId: runtimeId,
      unhandled: unhandled,
    );
    client.log(
      level: PocketRemoteLogLevel.crash,
      source: 'pocket.session',
      tag: event,
      appId: appId,
      message: '$error',
      data: <String, Object?>{
        'stage': stage,
        'event': event,
        'generation': generation,
        'unhandled': unhandled,
        if (revision != null) 'revision': revision,
        if (version != null) 'version': version,
        if (payloadSha256 != null) 'payloadSha256': payloadSha256,
        if (runtimeId != null) 'runtimeId': runtimeId,
        if (stackTrace != null) 'stack': stackTrace.toString(),
      },
    );
    unawaited(client.flush());
    if (delegatedFuture != null) {
      return delegatedFuture;
    }
    return null;
  }

  @override
  Future<void> flush() async {
    await Future.wait<void>(<Future<void>>[
      client.flush().then<void>((_) {}),
      if (delegate != null) delegate!.flush(),
    ]);
  }

  @override
  Future<void> close() async {
    await client.flush();
    if (delegate != null) {
      await delegate!.close();
    }
  }

  static PocketRemoteLogLevel _inferSessionLogLevel(String tag, String message) {
    final lowerTag = tag.toLowerCase();
    final lowerMsg = message.toLowerCase();
    if (lowerTag.contains('error') ||
        lowerTag.contains('fail') ||
        lowerMsg.contains('failed')) {
      return PocketRemoteLogLevel.error;
    }
    if (lowerTag.contains('warn') || lowerTag.contains('rollback')) {
      return PocketRemoteLogLevel.warn;
    }
    return PocketRemoteLogLevel.info;
  }
}

/// Optional host capability plugin exposing `remote_log.write` and
/// `remote_log.batch` so Guest JS `@pocket/remote_log` can stream `console.*`
/// and structured debug logs during LAN development.
final class PocketRemoteLogPlugin extends PocketPlugin {
  PocketRemoteLogPlugin(this.client, this.ownerAppId);

  static const String pluginId = 'pocket.remote_log';
  static const List<String> capabilityNames = <String>[
    'remote_log.write',
    'remote_log.batch',
  ];

  final PocketRemoteLogClient client;
  final String ownerAppId;

  @override
  bool get backgroundSafe => true;

  @override
  PocketPluginDescriptor get descriptor => PocketPluginDescriptor(
    id: pluginId,
    version: '1.0.0',
    capabilities: <String, PocketPluginCapability>{
      for (final name in capabilityNames)
        name: PocketPluginCapability(
          name: name,
          kind: PocketCapabilityKind.request,
        ),
    },
  );

  @override
  void register(PocketPluginContext context) {
    context.registerRequest('remote_log.write', (params) async {
      final rawMessage = params['message'];
      if (rawMessage is! String || rawMessage.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_params',
          'message must be a non-empty string',
        );
      }
      _recordEntry(params);
      return <String, Object?>{'accepted': 1, 'active': client.isActive};
    });

    context.registerRequest('remote_log.batch', (params) async {
      final rawEntries = params['entries'];
      if (rawEntries is! List) {
        throw const PocketCapabilityException(
          'invalid_params',
          'entries must be a list',
        );
      }
      var accepted = 0;
      for (final item in rawEntries.take(50)) {
        if (item is! Map) continue;
        final map = Map<String, Object?>.from(item);
        final msg = map['message'];
        if (msg is! String || msg.trim().isEmpty) continue;
        _recordEntry(map);
        accepted += 1;
      }
      return <String, Object?>{
        'accepted': accepted,
        'active': client.isActive,
      };
    });
  }

  void _recordEntry(Map<String, Object?> params) {
    final rawData = params['data'];
    Map<String, Object?>? data;
    if (rawData is Map) {
      data = <String, Object?>{
        for (final entry in rawData.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    }
    final rawSource = params['source'];
    final source = rawSource is String && rawSource.trim().isNotEmpty
        ? rawSource.trim()
        : 'guest.log';
    final rawTag = params['tag'];
    final tag = rawTag is String && rawTag.trim().isNotEmpty
        ? rawTag.trim()
        : null;
    client.log(
      level: PocketRemoteLogLevel.parse(params['level']),
      source: source,
      tag: tag,
      appId: ownerAppId,
      message: params['message'] as String,
      data: data,
    );
  }
}
