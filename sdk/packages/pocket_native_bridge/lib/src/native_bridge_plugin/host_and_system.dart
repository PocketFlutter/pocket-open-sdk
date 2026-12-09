part of '../native_bridge_plugin.dart';

/// Host-to-guest RPC coordinator attached to a [PocketViewController].
final class PocketNativeBridgeHostController {
  PocketViewController? _viewController;
  final Set<String> _exposedGuestMethods = <String>{};
  final Map<String, Completer<Object?>> _pendingGuestCalls =
      <String, Completer<Object?>>{};
  int _nextCallId = 0;
  bool _disposed = false;

  PocketViewController? get viewController => _viewController;
  bool get isAttached => _viewController != null && !_disposed;
  bool get isDisposed => _disposed;

  Set<String> get exposedGuestMethods =>
      Set<String>.unmodifiable(_exposedGuestMethods);

  bool hasGuestMethod(String method) => _exposedGuestMethods.contains(method);

  void attach(PocketViewController controller) {
    if (_disposed) {
      throw StateError('PocketNativeBridgeHostController is disposed');
    }
    _viewController = controller;
  }

  void detach() {
    cancelPending('host controller detached');
    _exposedGuestMethods.clear();
    _viewController = null;
  }

  void registerGuestMethods(Iterable<String> methods) {
    _exposedGuestMethods
      ..clear()
      ..addAll(methods);
  }

  Future<Object?> invokeGuest(
    String method, [
    Map<String, dynamic> params = const <String, dynamic>{},
    Duration timeout = const Duration(seconds: 15),
  ]) {
    final controller = _viewController;
    if (_disposed || controller == null) {
      return Future<Object?>.error(
        StateError('PocketNativeBridgeHostController is detached or disposed'),
      );
    }
    if (method.trim().isEmpty) {
      return Future<Object?>.error(
        const PocketCapabilityException(
          'invalid_argument',
          'Guest method name must be non-empty',
        ),
      );
    }
    if (!_exposedGuestMethods.contains(method)) {
      return Future<Object?>.error(
        PocketCapabilityException(
          'guest_method_unavailable',
          'Guest method "$method" is not registered',
        ),
      );
    }
    final callId = 'native-call-${++_nextCallId}';
    final completer = Completer<Object?>();
    _pendingGuestCalls[callId] = completer;
    final sent = controller.send(
      method: 'native.guest.invoke',
      params: <String, dynamic>{
        'callId': callId,
        'method': method,
        'params': Map<String, dynamic>.from(params),
      },
    );
    if (!sent) {
      _pendingGuestCalls.remove(callId);
      return Future<Object?>.error(
        const PocketCapabilityException(
          'guest_transport_unavailable',
          'Failed to deliver native.guest.invoke to guest runtime',
        ),
      );
    }
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pendingGuestCalls.remove(callId);
        throw PocketCapabilityException(
          'guest_timeout',
          'Guest method "$method" timed out',
        );
      },
    );
  }

  bool handleGuestResponse({
    required String callId,
    required bool ok,
    Object? result,
    String? errorCode,
    String? errorMessage,
  }) {
    final completer = _pendingGuestCalls.remove(callId);
    if (completer == null || completer.isCompleted) return false;
    if (ok) {
      completer.complete(result);
    } else {
      completer.completeError(
        PocketCapabilityException(
          errorCode ?? 'guest_error',
          errorMessage ?? 'Guest invocation failed',
        ),
      );
    }
    return true;
  }

  void cancelPending([String reason = 'cancelled']) {
    if (_pendingGuestCalls.isEmpty) return;
    final entries = _pendingGuestCalls.values.toList(growable: false);
    _pendingGuestCalls.clear();
    for (final completer in entries) {
      if (!completer.isCompleted) {
        completer.completeError(PocketCapabilityException('cancelled', reason));
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    detach();
  }
}

/// Platform channel boundary for `native.system.*` host calls.
abstract interface class PocketNativeSystemTransport {
  Future<Map<String, dynamic>> deviceInfo();
  Future<Map<String, dynamic>> openUrl(String url);
  Future<Map<String, dynamic>> share({String? title, String? text, String? url});
  Future<Map<String, dynamic>> alert({
    required String title,
    String? message,
    List<String> actions = const <String>['OK'],
  });
}

const String pocketNativeSystemChannelName = 'dev.pocketjs.native_bridge/system';

/// Default [MethodChannel]-backed system transport with safe fallback when
/// running in headless widget tests or desktop targets without native plugins.
final class MethodChannelPocketNativeSystemTransport
    implements PocketNativeSystemTransport {
  MethodChannelPocketNativeSystemTransport({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(pocketNativeSystemChannelName);

  final MethodChannel _channel;

  Future<Map<String, dynamic>> _invoke(
    String method,
    Map<String, dynamic> args,
    Map<String, dynamic> fallback,
  ) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(method, args);
      if (raw is Map) return Map<String, dynamic>.from(raw);
      return fallback;
    } on MissingPluginException {
      return fallback;
    }
  }

  @override
  Future<Map<String, dynamic>> deviceInfo() => _invoke(
    'deviceInfo',
    const <String, dynamic>{},
    <String, dynamic>{
      'available': false,
      'platform': isPocketOhosHost ? 'ohos' : defaultTargetPlatform.name,
      'reason': 'native_channel_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> openUrl(String url) => _invoke(
    'openUrl',
    <String, dynamic>{'url': url},
    <String, dynamic>{
      'opened': false,
      'available': false,
      'url': url,
      'reason': 'native_channel_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> share({
    String? title,
    String? text,
    String? url,
  }) => _invoke(
    'share',
    <String, dynamic>{
      if (title != null) 'title': title,
      if (text != null) 'text': text,
      if (url != null) 'url': url,
    },
    <String, dynamic>{
      'shared': false,
      'available': false,
      'reason': 'native_channel_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> alert({
    required String title,
    String? message,
    List<String> actions = const <String>['OK'],
  }) => _invoke(
    'alert',
    <String, dynamic>{
      'title': title,
      if (message != null) 'message': message,
      'actions': actions,
    },
    <String, dynamic>{
      'dismissed': true,
      'available': false,
      'selectedIndex': -1,
      'reason': 'native_channel_unavailable',
    },
  );
}

/// Direct zero-`MethodChannel` FFI/JNI transport for `native.system.*` calls.
final class DirectPocketNativeSystemTransport
    implements PocketNativeSystemTransport {
  DirectPocketNativeSystemTransport({
    required PocketNativeDirectChannel directChannel,
  }) : _channel = directChannel;

  final PocketNativeDirectChannel _channel;

  Future<Map<String, dynamic>> _invoke(
    String method,
    Map<String, dynamic> args,
    Map<String, dynamic> fallback,
  ) async {
    if (!_channel.isAvailable) return fallback;
    try {
      return await _channel.invoke('system', method, args);
    } on PocketCapabilityException catch (error) {
      if (error.code == 'direct_transport_unavailable' ||
          error.code == 'plugin_unavailable') {
        return fallback;
      }
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> deviceInfo() => _invoke(
    'deviceInfo',
    const <String, dynamic>{},
    <String, dynamic>{
      'available': false,
      'platform': isPocketOhosHost ? 'ohos' : defaultTargetPlatform.name,
      'reason': 'direct_transport_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> openUrl(String url) => _invoke(
    'openUrl',
    <String, dynamic>{'url': url},
    <String, dynamic>{
      'opened': false,
      'available': false,
      'url': url,
      'reason': 'direct_transport_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> share({
    String? title,
    String? text,
    String? url,
  }) => _invoke(
    'share',
    <String, dynamic>{
      if (title != null) 'title': title,
      if (text != null) 'text': text,
      if (url != null) 'url': url,
    },
    <String, dynamic>{
      'shared': false,
      'available': false,
      'reason': 'direct_transport_unavailable',
    },
  );

  @override
  Future<Map<String, dynamic>> alert({
    required String title,
    String? message,
    List<String> actions = const <String>['OK'],
  }) => _invoke(
    'alert',
    <String, dynamic>{
      'title': title,
      if (message != null) 'message': message,
      'actions': actions,
    },
    <String, dynamic>{
      'dismissed': true,
      'available': false,
      'selectedIndex': -1,
      'reason': 'direct_transport_unavailable',
    },
  );
}

/// Selects direct FFI/JNI or `MethodChannel` transport for `native.system.*`.
PocketNativeSystemTransport createPocketNativeSystemTransport({
  PocketNativeTransportMode mode = PocketNativeTransportMode.auto,
  PocketNativeDirectChannel? directChannel,
  MethodChannel? channel,
}) {
  final direct =
      directChannel ??
      (mode == PocketNativeTransportMode.methodChannel
          ? null
          : PocketNativeDirectChannel.shared);
  final useDirect =
      mode == PocketNativeTransportMode.direct ||
      (mode == PocketNativeTransportMode.auto && (direct?.isAvailable ?? false));
  if (useDirect && direct != null) {
    return DirectPocketNativeSystemTransport(directChannel: direct);
  }
  return MethodChannelPocketNativeSystemTransport(channel: channel);
}

/// Built-in module providing `native.system.deviceInfo`, `openUrl`, `share`, and `alert`.
final class PocketSystemCapabilitiesModule implements PocketNativeModule {
  PocketSystemCapabilitiesModule({
    PocketNativeSystemTransport? transport,
    PocketNativeTransportMode transportMode = PocketNativeTransportMode.auto,
    PocketNativeDirectChannel? directChannel,
  }) : _transport =
           transport ??
           createPocketNativeSystemTransport(
             mode: transportMode,
             directChannel: directChannel,
           );

  final PocketNativeSystemTransport _transport;

  @override
  String get id => 'pocket.native.system';

  @override
  String get description =>
      'Host device info, URL launch, share sheet, and native alert dialogs.';

  @override
  void registerInto(PocketNativeRegistry registry) {
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.systemDeviceInfo,
      (_) => _transport.deviceInfo(),
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.systemOpenUrl,
      _handleOpenUrl,
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.systemShare,
      _handleShare,
    );
    registry.registerRequestHandler(
      PocketNativeBridgeCapabilities.systemAlert,
      _handleAlert,
    );
  }

  Future<Object?> _handleOpenUrl(Map<String, dynamic> params) {
    final url = params['url'];
    if (url is! String || url.trim().isEmpty) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'url must be a non-empty string',
      );
    }
    final parsed = Uri.tryParse(url.trim());
    if (parsed == null || parsed.scheme.isEmpty) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'url must be a valid URI with scheme',
      );
    }
    return _transport.openUrl(url.trim());
  }

  Future<Object?> _handleShare(Map<String, dynamic> params) {
    final title = params['title'] as String?;
    final text = params['text'] as String?;
    final url = params['url'] as String?;
    if ((title == null || title.isEmpty) &&
        (text == null || text.isEmpty) &&
        (url == null || url.isEmpty)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'share requires at least one of title, text, or url',
      );
    }
    return _transport.share(title: title, text: text, url: url);
  }

  Future<Object?> _handleAlert(Map<String, dynamic> params) {
    final title = params['title'];
    if (title is! String || title.trim().isEmpty) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'alert title must be a non-empty string',
      );
    }
    final message = params['message'] as String?;
    final rawActions = params['actions'];
    final actions = rawActions is List
        ? rawActions.whereType<String>().where((s) => s.isNotEmpty).toList()
        : const <String>['OK'];
    return _transport.alert(
      title: title,
      message: message,
      actions: actions.isEmpty ? const <String>['OK'] : actions,
    );
  }
}
