import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pocket_bridge/pocket_bridge.dart';

import 'capabilities.dart';
import 'direct_transport.dart';
import 'native_registry.dart';

part 'hybrid_router/controller.dart';
part 'hybrid_router/native_page.dart';
part 'hybrid_router/transport_and_module.dart';

/// MethodChannel name for hybrid router host transport.
const String pocketHybridRouterMethodChannelName =
    'dev.pocketjs.native_bridge/hybrid_router_methods';

/// EventChannel name for hybrid router host transport.
const String pocketHybridRouterEventChannelName =
    'dev.pocketjs.native_bridge/hybrid_router_events';

/// Route surface target parsed from a hybrid route URI scheme.
enum PocketHybridRouteTargetKind {
  pocket,
  flutter,
  native;

  /// Parses [uri] scheme (`pocket://`, `flutter://`, `native://`).
  static PocketHybridRouteTargetKind fromUri(String uri) {
    final trimmed = uri.trim();
    if (trimmed.isEmpty) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'uri must be a non-empty string',
      );
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || parsed.scheme.isEmpty) {
      throw PocketCapabilityException(
        'invalid_argument',
        'Invalid route URI "$uri": missing scheme',
      );
    }
    final scheme = parsed.scheme.toLowerCase();
    if (!trimmed.toLowerCase().startsWith('$scheme://')) {
      throw PocketCapabilityException(
        'invalid_argument',
        'Invalid route URI "$uri": expected "$scheme://" authority syntax',
      );
    }
    switch (scheme) {
      case 'pocket':
        return PocketHybridRouteTargetKind.pocket;
      case 'flutter':
        return PocketHybridRouteTargetKind.flutter;
      case 'native':
        return PocketHybridRouteTargetKind.native;
      default:
        throw PocketCapabilityException(
          'invalid_argument',
          'Unsupported route URI scheme "$scheme" in "$uri"',
        );
    }
  }
}

/// Entry stored on the canonical LIFO hybrid router stack.
@immutable
final class PocketHybridRouteEntry {
  const PocketHybridRouteEntry({
    required this.entryId,
    required this.uri,
    required this.targetKind,
    this.title,
    this.params = const <String, dynamic>{},
    this.presentation,
    this.canPopInPocket = false,
  });

  final String entryId;
  final String uri;
  final PocketHybridRouteTargetKind targetKind;
  final String? title;
  final Map<String, dynamic> params;
  final String? presentation;
  final bool canPopInPocket;

  PocketHybridRouteEntry copyWith({
    String? title,
    Map<String, dynamic>? params,
    String? presentation,
    bool? canPopInPocket,
  }) => PocketHybridRouteEntry(
    entryId: entryId,
    uri: uri,
    targetKind: targetKind,
    title: title ?? this.title,
    params: params ?? this.params,
    presentation: presentation ?? this.presentation,
    canPopInPocket: canPopInPocket ?? this.canPopInPocket,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'entryId': entryId,
    'uri': uri,
    'targetKind': targetKind.name,
    if (title != null) 'title': title,
    'params': Map<String, dynamic>.from(params),
    if (presentation != null) 'presentation': presentation,
    'canPopInPocket': canPopInPocket,
  };
}

/// Result delivered when a hybrid route pops or is replaced.
@immutable
final class PocketHybridRouteResult {
  const PocketHybridRouteResult({
    required this.entryId,
    required this.uri,
    this.cancelled = false,
    this.value,
    this.reason,
  });

  final String entryId;
  final String uri;
  final bool cancelled;
  final Object? value;
  final String? reason;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'entryId': entryId,
    'uri': uri,
    'cancelled': cancelled,
    'value': value,
    if (reason != null) 'reason': reason,
  };
}

/// Snapshot of the hybrid router stack and back-gesture coordination state.
@immutable
final class PocketHybridRouteStackSnapshot {
  const PocketHybridRouteStackSnapshot({
    required this.entries,
    required this.canPopInPocket,
    required this.nativeGestureEnabled,
  });

  final List<PocketHybridRouteEntry> entries;
  final bool canPopInPocket;
  final bool nativeGestureEnabled;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'depth': entries.length,
    'canPopInPocket': canPopInPocket,
    'nativeGestureEnabled': nativeGestureEnabled,
    'entries': entries.map((e) => e.toJson()).toList(growable: false),
  };
}

/// Custom Flutter widget builder for a hybrid route.
typedef PocketHybridRouteWidgetBuilder =
    Widget Function(
      BuildContext context,
      PocketHybridRouteEntry entry,
      PocketHybridRouterController router,
    );

/// Platform transport for native UIKit / Android hybrid route coordination.
abstract interface class PocketHybridRouterTransport {
  Future<Map<String, dynamic>> push({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? presentation,
    String? title,
  });

  Future<Map<String, dynamic>> pop({
    String? entryId,
    Object? result,
    bool cancelled = false,
    String? reason,
  });

  Future<Map<String, dynamic>> replace({
    required String entryId,
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? title,
  });

  Future<void> setCanPop(bool canPop, {String? routeId});

  Stream<Map<String, dynamic>> get events;

  Future<void> dispose();
}
