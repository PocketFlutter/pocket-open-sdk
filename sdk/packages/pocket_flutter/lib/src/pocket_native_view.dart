import 'dart:ui' show Rect, Size;

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/widgets.dart' show BuildContext, Widget;

/// Dispatches an event from an embedded host widget back to the PocketJS guest.
typedef PocketNativeViewEventCallback =
    void Function(String event, Map<String, dynamic> payload);

/// One `<NativeView />` surface slot emitted by the PocketJS guest.
///
/// Geometry is expressed in the owning [PocketView]'s logical viewport.
/// [bounds] holds the unclipped surface rectangle while [visibleClip] holds
/// the visible intersection with inherited clips and the viewport.
@immutable
final class PocketNativeViewSlot {
  const PocketNativeViewSlot({
    required this.id,
    required this.instanceId,
    required this.viewType,
    required this.surfaceHandle,
    required this.bounds,
    required this.visibleClip,
    required this.logicalViewport,
    required this.parameters,
    required this.props,
    this.radius = 0,
    this.interactive = true,
    required this.sendEvent,
  });

  /// Registered compositor surface id emitted by `pocket.registerSurface`.
  final String id;

  /// Stable guest instance identifier for keying and event correlation.
  final String instanceId;

  /// Registered native view type identifier.
  final String viewType;

  /// Native compositor surface handle emitted by `SURFACE_QUAD`.
  final int surfaceHandle;

  /// Full, unclipped bounds in logical viewport coordinates.
  final Rect bounds;

  /// Visible portion of [bounds] after clipping to ancestors and viewport.
  final Rect visibleClip;

  /// Logical size of the parent [PocketView] frame.
  final Size logicalViewport;

  /// Full unmodifiable surface parameters map decoded from the guest.
  final Map<String, dynamic> parameters;

  /// Unmodifiable custom properties bag forwarded from `<NativeView props={...} />`.
  final Map<String, dynamic> props;

  /// Corner radius in logical pixels.
  final double radius;

  /// Whether pointer input inside the unoccluded slot targets the host widget.
  final bool interactive;

  /// Emits a `native.view.event` notification to the owning guest runtime.
  final PocketNativeViewEventCallback sendEvent;
}

/// Builds the opt-in Flutter widget mounted for a [PocketNativeViewSlot].
typedef PocketNativeViewBuilder =
    Widget? Function(BuildContext context, PocketNativeViewSlot slot);

/// Opt-in host registry mapping validated `viewType` names to widget builders.
///
/// A guest can only mount widgets for view types explicitly registered by the
/// host app; unregistered view types render nothing.
final class PocketNativeViewRegistry {
  static final RegExp _viewTypePattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
  );

  final Map<String, PocketNativeViewBuilder> _builders =
      <String, PocketNativeViewBuilder>{};

  static bool isValidViewType(String viewType) =>
      viewType.isNotEmpty && _viewTypePattern.hasMatch(viewType);

  static void _validateViewType(String viewType) {
    if (!isValidViewType(viewType)) {
      throw ArgumentError.value(
        viewType,
        'viewType',
        'must be 1..128 characters matching ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\$',
      );
    }
  }

  /// Registers [builder] for [viewType], replacing any existing registration.
  void register(String viewType, PocketNativeViewBuilder builder) {
    _validateViewType(viewType);
    _builders[viewType] = builder;
  }

  /// Unregisters [viewType], returning true if a builder was removed.
  bool unregister(String viewType) {
    if (!isValidViewType(viewType)) return false;
    return _builders.remove(viewType) != null;
  }

  /// Whether [viewType] currently has a registered builder.
  bool contains(String viewType) =>
      isValidViewType(viewType) && _builders.containsKey(viewType);

  /// Returns the registered builder for [viewType], or null when unregistered.
  PocketNativeViewBuilder? builderFor(String viewType) =>
      isValidViewType(viewType) ? _builders[viewType] : null;

  /// Unmodifiable snapshot of currently registered view types.
  Set<String> get registeredTypes => Set<String>.unmodifiable(_builders.keys);

  /// Removes all registered view builders.
  void clear() => _builders.clear();
}
