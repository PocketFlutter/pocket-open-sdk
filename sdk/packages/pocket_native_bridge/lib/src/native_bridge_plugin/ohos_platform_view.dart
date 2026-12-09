part of '../native_bridge_plugin.dart';

/// Coordination channel synchronizing `SURFACE_QUAD` slot bounds/clips,
/// method invocations, and native-to-guest events for HarmonyOS `OhosView` slots.
const String pocketOhosViewsChannelName = 'dev.pocketjs.native_bridge/ohos_views';

/// Default HarmonyOS `PlatformViewFactory` viewType registered by `PocketNativeBridgePlugin.ets`.
const String pocketOhosDefaultNativeViewType =
    'dev.pocketjs.native_bridge/ohos_view';

typedef _OhosSlotEventCallback =
    void Function(String event, Map<String, dynamic> payload);

final class _OhosViewsEventRouter {
  _OhosViewsEventRouter._();

  static final Map<MethodChannel, _OhosViewsChannelBinding> _bindings =
      <MethodChannel, _OhosViewsChannelBinding>{};

  static void register(
    MethodChannel channel,
    String instanceId,
    _OhosSlotEventCallback callback,
  ) {
    final binding = _bindings.putIfAbsent(
      channel,
      () => _OhosViewsChannelBinding(channel),
    );
    binding.register(instanceId, callback);
  }

  static void unregister(
    MethodChannel channel,
    String instanceId,
    _OhosSlotEventCallback callback,
  ) {
    final binding = _bindings[channel];
    if (binding == null) return;
    binding.unregister(instanceId, callback);
    if (binding.isEmpty) {
      binding.detach();
      _bindings.remove(channel);
    }
  }
}

final class _OhosViewsChannelBinding {
  _OhosViewsChannelBinding(this.channel) {
    channel.setMethodCallHandler(_handleCall);
  }

  final MethodChannel channel;
  final Map<String, _OhosSlotEventCallback> _listeners =
      <String, _OhosSlotEventCallback>{};

  bool get isEmpty => _listeners.isEmpty;

  void register(String instanceId, _OhosSlotEventCallback callback) {
    _listeners[instanceId] = callback;
  }

  void unregister(String instanceId, _OhosSlotEventCallback callback) {
    if (identical(_listeners[instanceId], callback)) {
      _listeners.remove(instanceId);
    }
  }

  void detach() {
    try {
      channel.setMethodCallHandler(null);
    } catch (_) {}
  }

  Future<Object?> _handleCall(MethodCall call) async {
    if (call.method != 'onViewEvent' || call.arguments is! Map) {
      return false;
    }
    final raw = call.arguments as Map<Object?, Object?>;
    final instanceId = raw['instanceId'];
    final event = raw['event'];
    if (instanceId is! String || event is! String || event.isEmpty) {
      return false;
    }
    final listener = _listeners[instanceId];
    if (listener == null) return false;
    final rawPayload = raw['payload'];
    final payload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : const <String, dynamic>{};
    listener(event, payload);
    return true;
  }
}

/// Upstream-Flutter-compatible HarmonyOS (`OhosView` / `PlatformView`) host
/// widget aligned to a `SURFACE_QUAD` [PocketNativeViewSlot].
///
/// Drives `SystemChannels.platform_views` (`create`, `resize`, `offset`,
/// `dispose`) so standard upstream Dart/Flutter SDKs analyze and test cleanly
/// without non-upstream `OhosView` symbols, while synchronizing exact
/// `bounds`, `visibleClip`, `radius`, `interactive`, and bidirectional RPC
/// over [pocketOhosViewsChannelName] on HarmonyOS NEXT hosts.
final class PocketOhosViewSlot extends StatefulWidget {
  const PocketOhosViewSlot({
    super.key,
    required this.slot,
    this.nativeViewType = pocketOhosDefaultNativeViewType,
    this.hostContext,
    this.viewsChannel,
    this.platformViewsChannel,
    this.fallbackBuilder,
    this.forceOhosPlatform,
  });

  final PocketNativeViewSlot slot;
  final String nativeViewType;
  final PocketNativeBridgeHostContext? hostContext;
  final MethodChannel? viewsChannel;
  final MethodChannel? platformViewsChannel;
  final WidgetBuilder? fallbackBuilder;
  final bool? forceOhosPlatform;

  @override
  State<PocketOhosViewSlot> createState() => _PocketOhosViewSlotState();
}

final class _PocketOhosViewSlotState extends State<PocketOhosViewSlot>
    implements PocketNativeViewController {
  static const StandardMessageCodec _codec = StandardMessageCodec();
  static const MethodChannel _defaultViewsChannel = MethodChannel(
    pocketOhosViewsChannelName,
  );

  late MethodChannel _viewsChannel;
  late MethodChannel _platformViewsChannel;
  int? _platformViewId;
  int? _textureId;
  bool _nativeMounted = false;
  bool _disposed = false;

  bool get _shouldMountOhosView =>
      widget.forceOhosPlatform ?? isPocketOhosHost;

  @override
  void initState() {
    super.initState();
    _viewsChannel = widget.viewsChannel ?? _defaultViewsChannel;
    _platformViewsChannel =
        widget.platformViewsChannel ?? SystemChannels.platform_views;
    widget.hostContext?.registerViewController(widget.slot.instanceId, this);
    if (_shouldMountOhosView) {
      _OhosViewsEventRouter.register(
        _viewsChannel,
        widget.slot.instanceId,
        _onNativeViewEvent,
      );
      unawaited(_createNativeView());
    }
  }

  @override
  void didUpdateWidget(covariant PocketOhosViewSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slot.instanceId != widget.slot.instanceId ||
        !identical(oldWidget.hostContext, widget.hostContext)) {
      oldWidget.hostContext?.unregisterViewController(
        oldWidget.slot.instanceId,
        this,
      );
      widget.hostContext?.registerViewController(widget.slot.instanceId, this);
      if (_shouldMountOhosView) {
        _OhosViewsEventRouter.unregister(
          _viewsChannel,
          oldWidget.slot.instanceId,
          _onNativeViewEvent,
        );
        _OhosViewsEventRouter.register(
          _viewsChannel,
          widget.slot.instanceId,
          _onNativeViewEvent,
        );
      }
    }
    if (_shouldMountOhosView && _nativeMounted) {
      final boundsChanged = oldWidget.slot.bounds != widget.slot.bounds;
      final clipChanged = oldWidget.slot.visibleClip != widget.slot.visibleClip;
      final radiusChanged = oldWidget.slot.radius != widget.slot.radius;
      final interactiveChanged =
          oldWidget.slot.interactive != widget.slot.interactive;
      final propsChanged = !mapEquals(oldWidget.slot.props, widget.slot.props);
      if (boundsChanged ||
          clipChanged ||
          radiusChanged ||
          interactiveChanged ||
          propsChanged) {
        unawaited(_syncGeometry(resizePlatformView: boundsChanged));
      }
    }
  }

  void _onNativeViewEvent(String event, Map<String, dynamic> payload) {
    if (_disposed) return;
    widget.slot.sendEvent(event, payload);
  }

  Map<String, dynamic> _slotGeometryPayload() {
    final slot = widget.slot;
    return <String, dynamic>{
      'slotId': slot.id,
      'instanceId': slot.instanceId,
      'viewType': slot.viewType,
      'nativeViewType': widget.nativeViewType,
      'surfaceHandle': slot.surfaceHandle,
      'x': slot.bounds.left,
      'y': slot.bounds.top,
      'width': slot.bounds.width,
      'height': slot.bounds.height,
      'clipX': slot.visibleClip.left,
      'clipY': slot.visibleClip.top,
      'clipWidth': slot.visibleClip.width,
      'clipHeight': slot.visibleClip.height,
      'viewportWidth': slot.logicalViewport.width,
      'viewportHeight': slot.logicalViewport.height,
      'radius': slot.radius,
      'interactive': slot.interactive,
      'visible': !slot.visibleClip.isEmpty,
      'props': Map<String, dynamic>.from(slot.props),
    };
  }

  Future<void> _createNativeView() async {
    final id = platformViewsRegistry.getNextPlatformViewId();
    _platformViewId = id;
    final slotPayload = _slotGeometryPayload();
    final encodedByteData = _codec.encodeMessage(slotPayload);
    final Uint8List? encodedBytes = encodedByteData == null
        ? null
        : encodedByteData.buffer.asUint8List(
            encodedByteData.offsetInBytes,
            encodedByteData.lengthInBytes,
          );
    try {
      final createReply = await _platformViewsChannel.invokeMethod<Object?>(
        'create',
        <String, dynamic>{
          'id': id,
          'viewType': widget.nativeViewType,
          'width': widget.slot.bounds.width > 0 ? widget.slot.bounds.width : 1.0,
          'height':
              widget.slot.bounds.height > 0 ? widget.slot.bounds.height : 1.0,
          'direction': 0,
          if (encodedBytes != null) 'params': encodedBytes,
        },
      );
      if (_disposed) {
        unawaited(_disposeNativePlatformView(id));
        return;
      }
      int? resolvedTextureId;
      if (createReply is int && createReply >= 0) {
        resolvedTextureId = createReply;
      } else if (createReply is Map && createReply['textureId'] is int) {
        resolvedTextureId = createReply['textureId'] as int;
      }
      _nativeMounted = true;
      await _syncSlotChannel(id);
      if (mounted && !_disposed) {
        setState(() {
          _textureId = resolvedTextureId;
        });
      }
    } on MissingPluginException {
      // Headless tests or hosts without native platform_views channel still sync
      // over `dev.pocketjs.native_bridge/ohos_views` if mocked.
      try {
        await _syncSlotChannel(id);
        if (mounted && !_disposed) {
          setState(() {
            _nativeMounted = true;
          });
        }
      } on MissingPluginException {
        _nativeMounted = false;
      }
    } on PlatformException {
      _nativeMounted = false;
    }
  }

  Future<void> _syncGeometry({required bool resizePlatformView}) async {
    final id = _platformViewId;
    if (id == null || _disposed) return;
    if (resizePlatformView) {
      try {
        await _platformViewsChannel.invokeMethod<Object?>(
          'resize',
          <String, dynamic>{
            'id': id,
            'width':
                widget.slot.bounds.width > 0 ? widget.slot.bounds.width : 1.0,
            'height':
                widget.slot.bounds.height > 0 ? widget.slot.bounds.height : 1.0,
          },
        );
        await _platformViewsChannel.invokeMethod<Object?>(
          'offset',
          <String, dynamic>{
            'id': id,
            'top': widget.slot.bounds.top,
            'left': widget.slot.bounds.left,
          },
        );
      } on MissingPluginException {
        // Ignore when testing with ohos_views mock channel only.
      } on PlatformException {
        // Ignore transient resize race during teardown.
      }
    }
    try {
      await _syncSlotChannel(id);
    } on MissingPluginException {
      // Ignore when native coordinator channel is absent.
    } on PlatformException {
      // Ignore teardown races.
    }
  }

  Future<void> _syncSlotChannel(int platformViewId) async {
    await _viewsChannel.invokeMethod<Object?>('syncSlot', <String, dynamic>{
      'platformViewId': platformViewId,
      ..._slotGeometryPayload(),
    });
  }

  Future<void> _disposeNativePlatformView(int id) async {
    try {
      await _viewsChannel.invokeMethod<Object?>('disposeSlot', <String, dynamic>{
        'platformViewId': id,
        'instanceId': widget.slot.instanceId,
        'surfaceHandle': widget.slot.surfaceHandle,
      });
    } catch (_) {}
    try {
      await _platformViewsChannel.invokeMethod<Object?>(
        'dispose',
        <String, dynamic>{'id': id, 'hybrid': false},
      );
    } catch (_) {}
  }

  @override
  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    if (_disposed) {
      throw const PocketCapabilityException(
        'view_disposed',
        'OHOS native view slot is disposed',
      );
    }
    if (!_shouldMountOhosView) {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'OhosView slot invocation is only available on HarmonyOS hosts',
      );
    }
    try {
      final raw = await _viewsChannel.invokeMethod<Object?>(
        'invokeView',
        <String, dynamic>{
          'instanceId': widget.slot.instanceId,
          'platformViewId': _platformViewId,
          'surfaceHandle': widget.slot.surfaceHandle,
          'method': method,
          'args': args,
        },
      );
      if (raw is Map) {
        return Map<String, dynamic>.from(raw);
      }
      return raw;
    } on MissingPluginException {
      throw const PocketCapabilityException(
        'capability_unavailable',
        'Native HarmonyOS view channel is unavailable',
      );
    } on PlatformException catch (error) {
      throw PocketCapabilityException(
        error.code.isEmpty ? 'native_error' : error.code,
        error.message ?? 'OHOS native view invocation failed',
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    widget.hostContext?.unregisterViewController(widget.slot.instanceId, this);
    if (_shouldMountOhosView) {
      _OhosViewsEventRouter.unregister(
        _viewsChannel,
        widget.slot.instanceId,
        _onNativeViewEvent,
      );
      final id = _platformViewId;
      _platformViewId = null;
      if (id != null) {
        unawaited(_disposeNativePlatformView(id));
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slot = widget.slot;
    Widget content;
    final textureId = _textureId;
    if (_shouldMountOhosView && textureId != null) {
      content = SizedBox(
        key: ValueKey<String>('ohos-view-texture-${slot.instanceId}-$textureId'),
        width: slot.bounds.width,
        height: slot.bounds.height,
        child: Texture(textureId: textureId),
      );
    } else if (_shouldMountOhosView && _nativeMounted) {
      content = SizedBox(
        key: ValueKey<String>('ohos-view-hybrid-${slot.instanceId}'),
        width: slot.bounds.width,
        height: slot.bounds.height,
      );
    } else if (widget.fallbackBuilder != null) {
      content = widget.fallbackBuilder!(context);
    } else {
      content = SizedBox(
        width: slot.bounds.width,
        height: slot.bounds.height,
      );
    }

    if (slot.radius > 0) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(slot.radius),
        child: content,
      );
    }
    return IgnorePointer(
      ignoring: !slot.interactive,
      child: content,
    );
  }
}

/// Optional module registering embedded HarmonyOS `OhosView` (`native.ohos_view`)
/// slots aligned to `SURFACE_QUAD` bounds, clips, and corner radii.
final class PocketOhosViewModule implements PocketNativeModule {
  const PocketOhosViewModule({
    this.viewType = defaultGuestViewType,
    this.nativeViewType = pocketOhosDefaultNativeViewType,
    this.viewsChannel,
    this.platformViewsChannel,
    this.forceOhosPlatform,
  });

  static const String defaultGuestViewType = 'native.ohos_view';

  final String viewType;
  final String nativeViewType;
  final MethodChannel? viewsChannel;
  final MethodChannel? platformViewsChannel;
  final bool? forceOhosPlatform;

  @override
  String get id => 'pocket.native.ohos_view';

  @override
  String get description =>
      'HarmonyOS OhosView / ArkUI PlatformView slot adapter aligned to SURFACE_QUAD.';

  @override
  void registerInto(PocketNativeRegistry registry) {
    registry.registerViewFactory(
      PocketNativeViewFactory(
        descriptor: PocketNativeViewDescriptor(
          type: viewType,
          title: 'HarmonyOS Native View',
          surfaceKind: 'native',
          interactive: true,
          description:
              'Embedded HarmonyOS ArkUI PlatformView aligned to SURFACE_QUAD bounds and visibleClip.',
        ),
        builder: (context, slot, hostContext) => PocketOhosViewSlot(
          slot: slot,
          nativeViewType: slot.props['nativeViewType'] is String
              ? slot.props['nativeViewType'] as String
              : nativeViewType,
          hostContext: hostContext,
          viewsChannel: viewsChannel,
          platformViewsChannel: platformViewsChannel,
          forceOhosPlatform: forceOhosPlatform,
        ),
      ),
    );
  }
}
