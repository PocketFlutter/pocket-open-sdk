part of '../external_display.dart';

/// Converts relative touchpad deltas into clamped pointer coordinates.
final class PocketRemotePointerController extends ChangeNotifier {
  PocketRemotePointerController({
    Size size = const Size(900, 506),
    Offset? initialPosition,
    this.pointer = 7001,
    this.viewId = 0,
    this.dispatchGestureBinding = false,
  }) : _size = size,
       _position = initialPosition ?? Offset(size.width / 2, size.height / 2);

  static const double _clickMoveThreshold = 8;

  final int pointer;
  final int viewId;
  final bool dispatchGestureBinding;

  Size _size;
  Offset _position;
  Size _viewportSize = Size.zero;
  Offset _viewportOrigin = Offset.zero;
  bool _cursorActive = false;
  bool _pressed = false;
  int? _rawSequence;
  int? _lastTapSequence;
  double _rawMoveDistance = 0;
  bool _rawMoved = false;
  bool _rawTapHandled = false;

  Size get size => _size;
  set size(Size next) {
    if (_size == next) return;
    _size = next;
    if (!next.isEmpty) {
      _position = Offset(
        _position.dx.clamp(0.0, next.width),
        _position.dy.clamp(0.0, next.height),
      );
    }
    notifyListeners();
  }

  Offset get position => _position;
  Size get viewportSize => _viewportSize;

  /// Cursor position mapped into the [PocketRemotePointerOverlayHost] box.
  Offset get localPosition {
    if (_size.isEmpty ||
        _viewportSize.isEmpty ||
        !_viewportSize.width.isFinite ||
        !_viewportSize.height.isFinite) {
      return _position;
    }
    return Offset(
      (_position.dx / _size.width) * _viewportSize.width,
      (_position.dy / _size.height) * _viewportSize.height,
    );
  }

  /// Global Flutter screen position used when dispatching [GestureBinding] events.
  Offset get globalPosition => _viewportOrigin + localPosition;

  /// Updates the host overlay dimensions and global top-left origin.
  void updateViewportGeometry(Size viewportSize, Offset globalOrigin) {
    if (_viewportSize == viewportSize && _viewportOrigin == globalOrigin) {
      return;
    }
    _viewportSize = viewportSize;
    _viewportOrigin = globalOrigin;
    notifyListeners();
  }

  bool get cursorActive => _cursorActive;
  bool get isPressed => _pressed;

  void reset({Offset? position, bool cursorActive = false}) {
    _cancel();
    _clearRawGesture();
    _lastTapSequence = null;
    _cursorActive = cursorActive;
    _position = position ?? Offset(_size.width / 2, _size.height / 2);
    notifyListeners();
  }

  void handle(PocketRemoteTouchEvent touch) {
    if (_size.isEmpty) return;
    switch (touch.action) {
      case 'down':
        _cursorActive = true;
        _rawSequence = touch.sequenceId;
        if (touch.sequenceId == 0 || _lastTapSequence != touch.sequenceId) {
          _lastTapSequence = null;
        }
        _rawMoveDistance = 0;
        _rawMoved = false;
        _rawTapHandled = false;
        notifyListeners();
      case 'move':
        if (_rawSequence != null &&
            touch.sequenceId != 0 &&
            touch.sequenceId != _rawSequence) {
          return;
        }
        _cursorActive = true;
        if (_rawSequence != null) {
          _rawMoveDistance += touch.deltaX.abs() + touch.deltaY.abs();
          _rawMoved = _rawMoveDistance > _clickMoveThreshold;
        }
        _position = Offset(
          (_position.dx + touch.deltaX).clamp(0.0, _size.width),
          (_position.dy + touch.deltaY).clamp(0.0, _size.height),
        );
        if (_pressed && dispatchGestureBinding) {
          GestureBinding.instance.handlePointerEvent(
            PointerMoveEvent(
              viewId: viewId,
              pointer: pointer,
              position: globalPosition,
            ),
          );
        }
        notifyListeners();
      case 'up':
        if (_rawSequence != null &&
            touch.sequenceId != 0 &&
            touch.sequenceId != _rawSequence) {
          return;
        }
        if (_pressed) {
          _up();
        } else if (!_rawMoved && !_rawTapHandled) {
          _down();
          _up();
          if (touch.sequenceId != 0) {
            _lastTapSequence = touch.sequenceId;
          }
        }
        _clearRawGesture();
      case 'cancel':
        if (_pressed) _cancel();
        _clearRawGesture();
      case 'tap':
        _cursorActive = true;
        final duplicateSequence =
            touch.sequenceId != 0 && _lastTapSequence == touch.sequenceId;
        if (!_rawTapHandled && !duplicateSequence) {
          _down();
          _up();
          _rawTapHandled = true;
          if (touch.sequenceId != 0) {
            _lastTapSequence = touch.sequenceId;
          }
        }
      case 'longPress':
        _cursorActive = true;
        if (touch.phase == 'down') {
          _down();
        } else if (touch.phase == 'up') {
          _up();
        }
    }
  }

  void _clearRawGesture() {
    _rawSequence = null;
    _rawMoveDistance = 0;
    _rawMoved = false;
    _rawTapHandled = false;
  }

  void _down() {
    if (_pressed) return;
    if (dispatchGestureBinding) {
      final pos = globalPosition;
      GestureBinding.instance.handlePointerEvent(
        PointerAddedEvent(viewId: viewId, pointer: pointer, position: pos),
      );
      GestureBinding.instance.handlePointerEvent(
        PointerDownEvent(viewId: viewId, pointer: pointer, position: pos),
      );
    }
    _pressed = true;
    notifyListeners();
  }

  void _up() {
    if (!_pressed) return;
    if (dispatchGestureBinding) {
      final pos = globalPosition;
      GestureBinding.instance.handlePointerEvent(
        PointerUpEvent(viewId: viewId, pointer: pointer, position: pos),
      );
      GestureBinding.instance.handlePointerEvent(
        PointerRemovedEvent(viewId: viewId, pointer: pointer, position: pos),
      );
    }
    _pressed = false;
    notifyListeners();
  }

  void _cancel() {
    if (!_pressed) return;
    if (dispatchGestureBinding) {
      final pos = globalPosition;
      GestureBinding.instance.handlePointerEvent(
        PointerCancelEvent(viewId: viewId, pointer: pointer, position: pos),
      );
      GestureBinding.instance.handlePointerEvent(
        PointerRemovedEvent(viewId: viewId, pointer: pointer, position: pos),
      );
    }
    _pressed = false;
    notifyListeners();
  }
}

/// Platform boundary for external display presentation and touchpad handoff.
abstract interface class PocketExternalDisplayTransport {
  Stream<PocketExternalDisplayEvent> get events;
  Future<PocketExternalDisplayStatus> status();
  Future<PocketExternalDisplayStatus> selectTarget(String targetId);
  Future<PocketExternalDisplayStatus> start({String? requestId});
  Future<PocketExternalDisplayStatus> stop({String? requestId});
  Future<void> setControlState(PocketExternalDisplayControlState state);
  Future<void> showControllerPreview();
  Future<void> hideControllerPreview();
  Future<void> dispose();
}

/// Built-in simulated external display transport for simulators, emulators, and desktop hosts.
final class SimulatedExternalDisplayTransport
    implements PocketExternalDisplayTransport {
  SimulatedExternalDisplayTransport({
    List<PocketExternalDisplayTarget>? targets,
  }) : _targets =
           targets ??
           const <PocketExternalDisplayTarget>[
             PocketExternalDisplayTarget(
               id: simulatedVrGlassesTargetId,
               name: simulatedVrGlassesTargetName,
               kind: 'simulated',
             ),
           ] {
    _selectedTargetId = _targets.isNotEmpty ? _targets.first.id : null;
  }

  final List<PocketExternalDisplayTarget> _targets;
  final StreamController<PocketExternalDisplayEvent> _controller =
      StreamController<PocketExternalDisplayEvent>.broadcast(sync: true);

  String? _selectedTargetId;
  String? _requestId;
  bool _presenting = false;
  bool _stoppedToPhone = false;
  bool _previewVisible = false;
  PocketExternalDisplayControlState _controlState =
      const PocketExternalDisplayControlState.initial();

  PocketExternalDisplayControlState get controlState => _controlState;
  bool get previewVisible => _previewVisible;
  bool hasTarget(String targetId) => _targets.any((t) => t.id == targetId);

  PocketExternalDisplayStatus currentStatus() {
    final state = _presenting
        ? PocketExternalDisplayState.presenting
        : _targets.isEmpty
        ? PocketExternalDisplayState.unavailable
        : _stoppedToPhone
        ? PocketExternalDisplayState.phone
        : PocketExternalDisplayState.available;
    return PocketExternalDisplayStatus(
      state: state,
      available: _targets.isNotEmpty,
      presenting: _presenting,
      simulated: true,
      targets: _targets,
      selectedTargetId: _selectedTargetId,
      requestId: _requestId,
    );
  }

  void _emitDisplay() {
    if (_controller.isClosed) return;
    final snap = currentStatus();
    _controller.add(
      PocketDisplayChangedEvent(
        snap.state,
        targets: snap.targets,
        selectedTargetId: snap.selectedTargetId,
        requestId: snap.requestId,
        simulated: true,
      ),
    );
  }

  void emitEvent(PocketExternalDisplayEvent event) {
    if (!_controller.isClosed) _controller.add(event);
  }

  @override
  Stream<PocketExternalDisplayEvent> get events => _controller.stream;

  @override
  Future<PocketExternalDisplayStatus> status() async => currentStatus();

  @override
  Future<PocketExternalDisplayStatus> selectTarget(String targetId) async {
    if (_targets.any((t) => t.id == targetId) && !_presenting) {
      _selectedTargetId = targetId;
      _stoppedToPhone = false;
      _emitDisplay();
    }
    return currentStatus();
  }

  @override
  Future<PocketExternalDisplayStatus> start({String? requestId}) async {
    if (_targets.isEmpty) return currentStatus();
    _selectedTargetId ??= _targets.first.id;
    _requestId = requestId;
    _presenting = true;
    _stoppedToPhone = false;
    _emitDisplay();
    return currentStatus();
  }

  @override
  Future<PocketExternalDisplayStatus> stop({String? requestId}) async {
    if (requestId != null && requestId != _requestId) {
      return currentStatus();
    }
    _presenting = false;
    _requestId = null;
    _stoppedToPhone = _targets.isNotEmpty;
    _emitDisplay();
    return currentStatus();
  }

  @override
  Future<void> setControlState(PocketExternalDisplayControlState state) async {
    _controlState = state;
  }

  @override
  Future<void> showControllerPreview() async {
    _previewVisible = true;
  }

  @override
  Future<void> hideControllerPreview() async {
    if (!_previewVisible) return;
    _previewVisible = false;
    emitEvent(
      PocketPreviewLifecycleEvent(
        action: 'closed',
        bridgeGeneration: _controlState.bridgeGeneration,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    await _controller.close();
  }
}
