import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'capabilities.dart';
import 'direct_transport.dart';
import 'native_registry.dart';

part 'external_display/pointer_and_simulation.dart';
part 'external_display/method_transport_and_module.dart';
part 'external_display/direct_transport.dart';
part 'external_display/remote_pointer_overlay.dart';

const String pocketExternalDisplayMethodChannelName =
    'dev.pocketjs.native_bridge/external_display_methods';
const String pocketExternalDisplayEventChannelName =
    'dev.pocketjs.native_bridge/external_display_events';
const String simulatedVrGlassesTargetId = 'sim-vr-glasses';
const String simulatedVrGlassesTargetName = 'Simulated VR Glasses (Dual-Screen)';
const String simulatedAirPlayTargetId = 'sim-airplay-4k';
const String simulatedAirPlayTargetName = 'Simulated AirPlay 4K Display';

/// External display presentation lifecycle states.
enum PocketExternalDisplayState {
  unavailable,
  available,
  presenting,
  phone,
  unsupported,
}

/// Discovered external display or simulated presentation target.
@immutable
final class PocketExternalDisplayTarget {
  const PocketExternalDisplayTarget({
    required this.id,
    required this.name,
    this.kind = 'display',
  });

  final String id;
  final String name;
  final String kind;

  factory PocketExternalDisplayTarget.fromMap(Object? value) {
    final map = Map<Object?, Object?>.from(value as Map);
    final id = map['id'] as String?;
    if (id == null || id.isEmpty) {
      throw const FormatException('External display target has no id');
    }
    return PocketExternalDisplayTarget(
      id: id,
      name: map['name'] as String? ?? id,
      kind: map['kind'] as String? ?? 'display',
    );
  }

  Map<String, String> toMap() => <String, String>{
    'id': id,
    'name': name,
    'kind': kind,
  };

  @override
  bool operator ==(Object other) =>
      other is PocketExternalDisplayTarget &&
      other.id == id &&
      other.name == name &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, name, kind);
}

/// Current status snapshot for external display discovery & handoff.
@immutable
final class PocketExternalDisplayStatus {
  const PocketExternalDisplayStatus({
    required this.state,
    required this.available,
    required this.presenting,
    this.simulated = false,
    this.targets = const <PocketExternalDisplayTarget>[],
    this.selectedTargetId,
    this.requestId,
  });

  final PocketExternalDisplayState state;
  final bool available;
  final bool presenting;
  final bool simulated;
  final List<PocketExternalDisplayTarget> targets;
  final String? selectedTargetId;
  final String? requestId;

  factory PocketExternalDisplayStatus.fromMap(Object? value) {
    final map = Map<Object?, Object?>.from(value as Map);
    final name = map['state'] as String? ?? 'unavailable';
    return PocketExternalDisplayStatus(
      state: PocketExternalDisplayState.values.firstWhere(
        (candidate) => candidate.name == name,
        orElse: () => PocketExternalDisplayState.unavailable,
      ),
      available: map['available'] == true,
      presenting: map['presenting'] == true,
      simulated: map['simulated'] == true,
      targets: _targetsFromMap(map['targets']),
      selectedTargetId: map['selectedTargetId'] as String?,
      requestId: map['requestId'] as String?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'state': state.name,
    'available': available,
    'presenting': presenting,
    'simulated': simulated,
    'targets': targets.map((t) => t.toMap()).toList(growable: false),
    'selectedTargetId': selectedTargetId,
    if (requestId != null) 'requestId': requestId,
  };
}

List<PocketExternalDisplayTarget> _targetsFromMap(Object? value) {
  if (value is! Iterable) return const <PocketExternalDisplayTarget>[];
  return <PocketExternalDisplayTarget>[
    for (final item in value)
      if (item is Map) PocketExternalDisplayTarget.fromMap(item),
  ];
}

/// Control state and dynamic `phoneSpec` pushed from PocketJS to the phone controller.
@immutable
final class PocketExternalDisplayControlState {
  const PocketExternalDisplayControlState({
    required this.connected,
    required this.paused,
    required this.bridgeGeneration,
    this.helpOpen = false,
    this.helpPage = 0,
    this.statusMessage,
    this.phoneSpec,
  });

  const PocketExternalDisplayControlState.initial()
    : connected = true,
      paused = false,
      bridgeGeneration = 0,
      helpOpen = false,
      helpPage = 0,
      statusMessage = null,
      phoneSpec = null;

  final bool connected;
  final bool paused;
  final int bridgeGeneration;
  final bool helpOpen;
  final int helpPage;
  final String? statusMessage;
  final Map<String, dynamic>? phoneSpec;

  Map<String, Object?> toMap() => <String, Object?>{
    'connected': connected,
    'paused': paused,
    'bridgeGeneration': bridgeGeneration,
    'helpOpen': helpOpen,
    'helpPage': helpPage,
    'statusMessage': statusMessage,
    if (phoneSpec != null) 'phoneSpec': phoneSpec,
  };

  factory PocketExternalDisplayControlState.fromMap(Object? value) {
    final map = Map<Object?, Object?>.from(value as Map);
    final rawSpec = map['phoneSpec'];
    return PocketExternalDisplayControlState(
      connected: map['connected'] != false,
      paused: map['paused'] == true,
      bridgeGeneration: (map['bridgeGeneration'] as num?)?.toInt() ?? 0,
      helpOpen: map['helpOpen'] == true,
      helpPage: (map['helpPage'] as num?)?.toInt() ?? 0,
      statusMessage: map['statusMessage'] as String?,
      phoneSpec: rawSpec is Map ? Map<String, dynamic>.from(rawSpec) : null,
    );
  }
}

/// Events emitted over `native.display.events`.
sealed class PocketExternalDisplayEvent {
  const PocketExternalDisplayEvent();

  Map<String, dynamic> toJson();

  factory PocketExternalDisplayEvent.fromMap(Object? value) {
    final map = Map<Object?, Object?>.from(value as Map);
    switch (map['type']) {
      case 'display':
        return PocketDisplayChangedEvent(
          PocketExternalDisplayState.values.firstWhere(
            (s) => s.name == map['state'],
            orElse: () => PocketExternalDisplayState.unavailable,
          ),
          targets: _targetsFromMap(map['targets']),
          selectedTargetId: map['selectedTargetId'] as String?,
          requestId: map['requestId'] as String?,
          simulated: map['simulated'] == true,
        );
      case 'touch':
        return PocketRemoteTouchEvent(
          action: map['action'] as String? ?? '',
          pointerId: (map['pointerId'] as num?)?.toInt() ?? 1,
          sequenceId:
              (map['sequenceId'] as num?)?.toInt() ??
              (map['sequence'] as num?)?.toInt() ??
              0,
          bridgeGeneration: (map['bridgeGeneration'] as num?)?.toInt() ?? 0,
          eventTime: _durationFromMap(map),
          deltaX:
              (map['deltaX'] as num?)?.toDouble() ??
              (map['dx'] as num?)?.toDouble() ??
              0,
          deltaY:
              (map['deltaY'] as num?)?.toDouble() ??
              (map['dy'] as num?)?.toDouble() ??
              0,
          phase: map['phase'] as String?,
        );
      case 'control':
        return PocketNativeControlActionEvent(
          action: map['action'] as String? ?? '',
          sequenceId:
              (map['sequenceId'] as num?)?.toInt() ??
              (map['sequence'] as num?)?.toInt() ??
              0,
          bridgeGeneration: (map['bridgeGeneration'] as num?)?.toInt() ?? 0,
          eventTime: _durationFromMap(map),
        );
      case 'preview':
        return PocketPreviewLifecycleEvent(
          action: map['action'] as String? ?? '',
          bridgeGeneration: (map['bridgeGeneration'] as num?)?.toInt() ?? 0,
          eventTime: _durationFromMap(map),
        );
      default:
        throw FormatException('Unknown external display event: ${map['type']}');
    }
  }

  static Duration _durationFromMap(Map<Object?, Object?> map) {
    final milliseconds =
        (map['eventTimeMs'] as num?)?.toInt() ??
        (map['eventTime'] as num?)?.toInt() ??
        0;
    return Duration(milliseconds: milliseconds);
  }
}

final class PocketDisplayChangedEvent extends PocketExternalDisplayEvent {
  const PocketDisplayChangedEvent(
    this.state, {
    this.targets = const <PocketExternalDisplayTarget>[],
    this.selectedTargetId,
    this.requestId,
    this.simulated = false,
  });

  final PocketExternalDisplayState state;
  final List<PocketExternalDisplayTarget> targets;
  final String? selectedTargetId;
  final String? requestId;
  final bool simulated;

  bool get presenting => state == PocketExternalDisplayState.presenting;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': 'display',
    'state': state.name,
    'available': targets.isNotEmpty,
    'presenting': presenting,
    'simulated': simulated,
    'targets': targets.map((t) => t.toMap()).toList(growable: false),
    'selectedTargetId': selectedTargetId,
    if (requestId != null) 'requestId': requestId,
  };
}

final class PocketRemoteTouchEvent extends PocketExternalDisplayEvent {
  const PocketRemoteTouchEvent({
    required this.action,
    this.deltaX = 0,
    this.deltaY = 0,
    this.pointerId = 1,
    this.sequenceId = 0,
    this.bridgeGeneration = 0,
    this.eventTime = Duration.zero,
    this.phase,
  });

  final String action;
  final int pointerId;
  final int sequenceId;
  final int bridgeGeneration;
  final Duration eventTime;
  final double deltaX;
  final double deltaY;
  final String? phase;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': 'touch',
    'action': action,
    'pointerId': pointerId,
    'sequenceId': sequenceId,
    'bridgeGeneration': bridgeGeneration,
    'eventTimeMs': eventTime.inMilliseconds,
    'deltaX': deltaX,
    'deltaY': deltaY,
    if (phase != null) 'phase': phase,
  };
}

final class PocketNativeControlActionEvent extends PocketExternalDisplayEvent {
  const PocketNativeControlActionEvent({
    required this.action,
    this.sequenceId = 0,
    this.bridgeGeneration = 0,
    this.eventTime = Duration.zero,
  });

  final String action;
  final int sequenceId;
  final int bridgeGeneration;
  final Duration eventTime;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': 'control',
    'action': action,
    'sequenceId': sequenceId,
    'bridgeGeneration': bridgeGeneration,
    'eventTimeMs': eventTime.inMilliseconds,
  };
}

final class PocketPreviewLifecycleEvent extends PocketExternalDisplayEvent {
  const PocketPreviewLifecycleEvent({
    required this.action,
    this.bridgeGeneration = 0,
    this.eventTime = Duration.zero,
  });

  final String action;
  final int bridgeGeneration;
  final Duration eventTime;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': 'preview',
    'action': action,
    'bridgeGeneration': bridgeGeneration,
    'eventTimeMs': eventTime.inMilliseconds,
  };
}
