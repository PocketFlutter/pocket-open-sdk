part of 'pocket_view.dart';

const int _pocketMeshSupersampleScale = int.fromEnvironment(
  'POCKET_MESH_SUPERSAMPLE',
  defaultValue: 1,
);

final class _PocketGestureRegion {
  const _PocketGestureRegion({
    required this.id,
    required this.surface,
    required this.rect,
    required this.axis,
  });

  final String id;
  final int surface;
  final Rect rect;
  final String axis;

  static _PocketGestureRegion? fromJson(Map<String, dynamic> json) {
    final rawRect = json['rect'];
    final rawSurface = json['surface'];
    final id = json['id'];
    final axis = json['axis'];
    if (rawRect is! Map ||
        rawSurface is! num ||
        id is! String ||
        id.isEmpty ||
        axis != 'x' && axis != 'y' && axis != 'any') {
      return null;
    }
    final rect = Map<String, dynamic>.from(rawRect);
    final x = rect['x'];
    final y = rect['y'];
    final width = rect['width'];
    final height = rect['height'];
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
      return null;
    }
    final surface = rawSurface.toInt();
    if (surface != 0 && surface != 1) return null;
    return _PocketGestureRegion(
      id: id,
      surface: surface,
      rect: Rect.fromLTWH(
        x.toDouble(),
        y.toDouble(),
        width.toDouble(),
        height.toDouble(),
      ),
      axis: axis as String,
    );
  }

  bool accepts(Offset point, Offset travel) {
    if (!rect.contains(point)) return false;
    if (axis == 'any') return true;
    final dx = travel.dx.abs();
    final dy = travel.dy.abs();
    return axis == 'x' ? dx >= dy : dy >= dx;
  }
}

typedef _PocketSurfacePointerHandler =
    bool Function(String phase, PointerEvent event);
typedef _PocketSurfaceGestureProbe =
    bool Function(int pointer, Offset localPosition, Offset travel);

final class _PocketGestureSequence {
  _PocketGestureSequence(this.startPosition, this.startLocalPosition);

  final Offset startPosition;
  final Offset startLocalPosition;
  PointerEvent? lastEvent;
  bool forwarded = false;
  bool arenaResolved = false;
  bool hostRejected = false;
  bool probed = false;
  bool held = false;
}

/// Defers a surface's arena decision until the guest has declared ownership
/// for the down point. The recognizer is generic: it never knows a component
/// or screen rectangle, only the logical region table emitted by PocketJS.
final class _PocketSurfaceGestureRecognizer
    extends OneSequenceGestureRecognizer {
  _PocketSurfaceGestureRecognizer({
    required this.surface,
    required this.size,
    required this.onPointer,
    required this.onProbe,
  });

  final int surface;
  final Size size;
  final _PocketSurfacePointerHandler onPointer;
  final _PocketSurfaceGestureProbe onProbe;
  final Map<int, _PocketGestureSequence> _sequences =
      <int, _PocketGestureSequence>{};

  @override
  String get debugDescription => 'PocketJS surface gesture';

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    final sequence = _PocketGestureSequence(
      event.position,
      event.localPosition,
    );
    sequence.lastEvent = event;
    _sequences[event.pointer] = sequence;
    GestureBinding.instance.gestureArena.hold(event.pointer);
    sequence.held = true;
    sequence.forwarded = onPointer('down', event);
    if (!sequence.forwarded) {
      _rejectHost(event.pointer);
    } else if (onProbe(event.pointer, event.localPosition, Offset.zero)) {
      // A declared guest region owns the contact from down. Holding an arena
      // cannot postpone an ancestor's explicit acceptance on its first move.
      _acceptGuest(event.pointer);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    final sequence = _sequences[event.pointer];
    if (sequence == null) return;
    sequence.lastEvent = event;

    if (event is PointerMoveEvent) {
      if (sequence.hostRejected || !sequence.forwarded) return;
      final inside =
          event.localPosition.dx >= 0 &&
          event.localPosition.dx <= size.width &&
          event.localPosition.dy >= 0 &&
          event.localPosition.dy <= size.height;
      final sent = onPointer('move', event);
      if (!inside) {
        sequence.forwarded = false;
        _rejectHost(event.pointer);
        return;
      }
      if (!sent) {
        sequence.forwarded = false;
        _rejectHost(event.pointer);
        return;
      }
      if (!sequence.probed &&
          (event.position - sequence.startPosition).distance > kTouchSlop) {
        sequence.probed = true;
        final guestOwns = onProbe(
          event.pointer,
          sequence.startLocalPosition,
          event.position - sequence.startPosition,
        );
        if (guestOwns) {
          _acceptGuest(event.pointer);
        } else {
          // Cancel the JS contact before releasing the arena to the ancestor
          // Scrollable. This is the handoff that prevents double scrolling.
          onPointer('cancel', event);
          sequence.forwarded = false;
          _rejectHost(event.pointer);
        }
      }
      return;
    }

    if (event is PointerUpEvent) {
      if (!sequence.hostRejected && sequence.forwarded) {
        onPointer('up', event);
        if (!sequence.arenaResolved) _acceptGuest(event.pointer);
      }
      stopTrackingPointer(event.pointer);
      return;
    }

    if (event is PointerCancelEvent) {
      if (sequence.forwarded) onPointer('cancel', event);
      if (!sequence.hostRejected) _rejectHost(event.pointer);
      stopTrackingPointer(event.pointer);
    }
  }

  void _acceptGuest(int pointer) {
    final sequence = _sequences[pointer];
    if (sequence == null || sequence.arenaResolved) return;
    sequence.arenaResolved = true;
    resolvePointer(pointer, GestureDisposition.accepted);
    if (sequence.held) {
      sequence.held = false;
      GestureBinding.instance.gestureArena.release(pointer);
    }
  }

  void _rejectHost(int pointer) {
    final sequence = _sequences[pointer];
    if (sequence == null || sequence.arenaResolved) return;
    sequence.arenaResolved = true;
    sequence.hostRejected = true;
    resolvePointer(pointer, GestureDisposition.rejected);
    if (sequence.held) {
      sequence.held = false;
      GestureBinding.instance.gestureArena.release(pointer);
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    final sequence = _sequences[pointer];
    if (sequence != null && sequence.forwarded) {
      onPointer('cancel', sequence.lastEvent!);
      sequence.forwarded = false;
    }
    if (sequence != null) {
      sequence.hostRejected = true;
      sequence.arenaResolved = true;
      if (sequence.held) {
        sequence.held = false;
        GestureBinding.instance.gestureArena.release(pointer);
      }
    } else {
      GestureBinding.instance.gestureArena.release(pointer);
    }
  }

  @override
  void dispose() {
    for (final entry in _sequences.entries.toList(growable: false)) {
      final sequence = entry.value;
      if (sequence.forwarded && sequence.lastEvent != null) {
        onPointer('cancel', sequence.lastEvent!);
      }
      if (sequence.held) {
        sequence.held = false;
        GestureBinding.instance.gestureArena.release(entry.key);
      }
    }
    _sequences.clear();
    super.dispose();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _sequences.remove(pointer);
  }
}

