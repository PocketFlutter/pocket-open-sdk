import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pocket_bridge/pocket_bridge.dart';
import 'package:pocket_flutter/pocket_flutter.dart';

import 'direct_transport.dart';
import 'hybrid_router.dart';
import 'native_bridge_plugin.dart';
import 'native_registry.dart';

part 'vr_showcase_views/vr_glasses_stage_view.dart';
part 'vr_showcase_views/vr_touchpad_view.dart';
part 'vr_showcase_views/vr_hybrid_routes.dart';

/// Showcase module registering `'flutter.vr_glasses_stage'`,
/// `'native.vr_touchpad'`, `'native.route_picker'`, and `'native.vr_session'`.
final class PocketVrShowcaseModule implements PocketNativeModule {
  const PocketVrShowcaseModule();

  static const String vrGlassesStageViewType = 'flutter.vr_glasses_stage';
  static const String vrTouchpadViewType = 'native.vr_touchpad';
  static const String routePickerViewType = 'native.route_picker';
  static const String vrSessionObjectType = 'native.vr_session';

  /// Built-in Material route builders (`flutter://vr-settings`,
  /// `native://vr-controller`) for interactive VR hybrid navigation demos.
  static Map<String, PocketHybridRouteWidgetBuilder> defaultRouteBuilders() =>
      _buildDefaultVrHybridRouteBuilders();

  @override
  String get id => 'pocket.native.vr_showcase';

  @override
  String get description =>
      'VR glasses stage, dynamic native touchpad, route picker, and session object.';

  @override
  void registerInto(PocketNativeRegistry registry) {
    registry.registerViewFactory(
      PocketNativeViewFactory(
        descriptor: const PocketNativeViewDescriptor(
          type: vrGlassesStageViewType,
          title: 'VR Glasses Stage',
          surfaceKind: 'flutter',
          interactive: true,
          description:
              'Material VR glasses viewport with live remote cursor and guest ping.',
        ),
        builder: (context, slot, hostContext) =>
            _VrGlassesStageView(slot: slot, hostContext: hostContext),
      ),
    );
    registry.registerViewFactory(
      PocketNativeViewFactory(
        descriptor: const PocketNativeViewDescriptor(
          type: vrTouchpadViewType,
          title: 'VR Touchpad Controller',
          surfaceKind: 'native',
          interactive: true,
          description:
              'Dynamic phone touchpad driven by PocketJS slot props.',
        ),
        builder: (context, slot, _) => _VrTouchpadView(slot: slot),
      ),
    );
    registry.registerViewFactory(
      PocketNativeViewFactory(
        descriptor: const PocketNativeViewDescriptor(
          type: routePickerViewType,
          title: 'External Display Route Picker',
          surfaceKind: 'native',
          interactive: true,
          description:
              'Native AirPlay route picker on iOS or interactive target selector.',
        ),
        builder: (context, slot, _) => _RoutePickerView(slot: slot),
      ),
    );
    registry.registerObjectFactory(
      PocketNativeObjectFactory(
        descriptor: const PocketNativeObjectDescriptor(
          type: vrSessionObjectType,
          methods: <String>[
            'getState',
            'setProgram',
            'togglePause',
            'pingGuest',
          ],
          events: <String>['stateChanged'],
          description: 'Stateful VR showcase session controller object.',
        ),
        creator: (handleId, args, hostContext) => _VrSessionObject(
          handleId: handleId,
          initialArgs: args,
          hostContext: hostContext,
        ),
      ),
    );
  }
}

class _RoutePickerView extends StatelessWidget {
  const _RoutePickerView({required this.slot});

  final PocketNativeViewSlot slot;

  @override
  Widget build(BuildContext context) {
    final useNativeAirPlay =
        slot.props['useNativeAirPlayPicker'] == true &&
        defaultTargetPlatform == TargetPlatform.iOS;
    if (useNativeAirPlay) {
      return UiKitView(
        viewType: 'dev.pocketjs.native_bridge/airplay_picker',
        creationParams: Map<String, dynamic>.from(slot.props),
        creationParamsCodec: const StandardMessageCodec(),
      );
    }
    if ((slot.props['useNativeOhosPicker'] == true ||
            slot.props['useNativeOhosView'] == true) &&
        isPocketOhosHost) {
      return PocketOhosViewSlot(
        slot: slot,
        nativeViewType: 'dev.pocketjs.native_bridge/route_picker',
      );
    }
    final rawTargets = slot.props['targets'];
    final targets = rawTargets is List
        ? rawTargets.whereType<Map>().map(Map<String, dynamic>.from).toList()
        : const <Map<String, dynamic>>[];
    final selectedId = slot.props['selectedTargetId'] as String?;

    return Material(
      color: const Color(0xFF151226),
      child: targets.isEmpty
          ? const Center(
              child: Text(
                'No external display targets',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(8),
              itemCount: targets.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final item = targets[index];
                final id = '${item['id'] ?? ''}';
                final name = '${item['name'] ?? id}';
                final selected = id == selectedId;
                return InkWell(
                  onTap: () {
                    slot.sendEvent('targetSelected', <String, dynamic>{
                      'targetId': id,
                      'name': name,
                    });
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      color: selected
                          ? const Color(0x336B76F1)
                          : const Color(0x1FFFFFFF),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFF6B76F1)
                            : Colors.white24,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          selected ? Icons.cast_connected : Icons.cast,
                          size: 16,
                          color: selected
                              ? const Color(0xFF63EBB6)
                              : Colors.white70,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

final class _VrSessionObject extends PocketNativeObject {
  _VrSessionObject({
    required this.handleId,
    required Map<String, dynamic> initialArgs,
    required this.hostContext,
  }) : _program = '${initialArgs['program'] ?? 'Orbital Horizon'}',
       _paused = initialArgs['paused'] == true,
       _cursorX = (initialArgs['cursorX'] as num?)?.toDouble() ?? 0.5,
       _cursorY = (initialArgs['cursorY'] as num?)?.toDouble() ?? 0.5;

  @override
  final String handleId;
  @override
  String get type => PocketVrShowcaseModule.vrSessionObjectType;

  final PocketNativeBridgeHostContext hostContext;
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);

  String _program;
  bool _paused;
  final double _cursorX;
  final double _cursorY;
  int _pingCount = 0;
  bool _disposed = false;

  @override
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  Map<String, dynamic> _snapshot() => <String, dynamic>{
    'program': _program,
    'paused': _paused,
    'cursorX': _cursorX,
    'cursorY': _cursorY,
    'pingCount': _pingCount,
  };

  void _emitStateChanged() {
    if (_disposed || _eventsController.isClosed) return;
    _eventsController.add(<String, dynamic>{
      'event': 'stateChanged',
      'state': _snapshot(),
    });
  }

  @override
  Future<Object?> invoke(String method, Map<String, dynamic> args) async {
    switch (method) {
      case 'getState':
        return _snapshot();
      case 'setProgram':
        final program = args['program'];
        if (program is! String || program.trim().isEmpty) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'program must be a non-empty string',
          );
        }
        _program = program.trim();
        _emitStateChanged();
        return _snapshot();
      case 'togglePause':
        _paused = args['paused'] is bool ? args['paused'] as bool : !_paused;
        _emitStateChanged();
        return _snapshot();
      case 'pingGuest':
        final reply = await hostContext.invokeGuest(
          'vr.pingFromHost',
          <String, dynamic>{
            'source': PocketVrShowcaseModule.vrSessionObjectType,
            'program': _program,
            ...args,
          },
        );
        _pingCount++;
        _emitStateChanged();
        return <String, dynamic>{
          'ok': true,
          'pingCount': _pingCount,
          'guestResult': reply,
        };
      default:
        throw PocketCapabilityException(
          'unsupported_method',
          'Unknown method "$method" on native.vr_session',
        );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }
}
