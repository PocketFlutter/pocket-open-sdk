import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart' show VelocityTracker, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:pocket_flutter/pocket_flutter.dart' show PocketEvent;

import 'pocket_session.dart';

const Duration _standaloneBackTimeout = Duration(milliseconds: 600);
const String _backRequestEvent = 'platform.back.request';
const String _backResponseEvent = 'platform.back.response';
const String _backGestureEvent = 'platform.back.gesture';
const String _backGestureResponseEvent = 'platform.back.gesture.response';
const String _backGestureReadyEvent = 'platform.back.gesture.ready';

/// Recognizes iOS physical left-edge rightward swipes (`0..36` logical px)
/// without stealing Android's OS-owned edge-back gesture.
final class PocketEdgeBackListener extends StatefulWidget {
  const PocketEdgeBackListener({
    super.key,
    required this.onGesture,
    required this.child,
  });

  final ValueChanged<Map<String, dynamic>>? onGesture;
  final Widget child;

  @override
  State<PocketEdgeBackListener> createState() => _PocketEdgeBackListenerState();
}

final class _PocketEdgeBackListenerState extends State<PocketEdgeBackListener> {
  static int _sequence = 0;
  int? _pointer;
  Offset? _origin;
  Offset? _position;
  VelocityTracker? _velocity;
  String? _gestureId;
  double _width = 1;
  double _peakDx = 0.0;

  void _emit(
    String phase, {
    double velocity = 0,
    bool completed = false,
    bool? commit,
  }) {
    final origin = _origin;
    final position = _position;
    final id = _gestureId;
    if (origin == null || position == null || id == null) return;
    final dx = position.dx - origin.dx;
    widget.onGesture?.call(<String, dynamic>{
      'gestureId': id,
      'phase': phase,
      'dx': dx,
      'width': _width,
      'velocity': velocity,
      'progress': (dx / _width).clamp(0.0, 1.0),
      'origin': 'edge',
      'fallbackCompleted': completed,
      if (commit != null) 'commit': commit,
    });
  }

  void _onDown(PointerDownEvent event) {
    if (_pointer != null ||
        event.localPosition.dx < 0 ||
        event.localPosition.dx > 36) {
      return;
    }
    _pointer = event.pointer;
    _origin = _position = event.position;
    _gestureId = 'native-edge-${++_sequence}';
    _width = (context.size?.width ?? MediaQuery.sizeOf(context).width).clamp(
      1.0,
      double.infinity,
    );
    _peakDx = 0.0;
    _velocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    debugPrint(
      '[PocketBack] edge start x=${event.localPosition.dx.toStringAsFixed(1)}',
    );
    _emit('start');
  }

  void _onMove(PointerMoveEvent event) {
    if (_pointer != event.pointer) return;
    _position = event.position;
    _velocity?.addPosition(event.timeStamp, event.position);
    final delta = event.position - _origin!;
    _peakDx = math.max(_peakDx, math.max(0.0, delta.dx));
    // A vertical gesture belongs to the page and must not later turn into Back.
    if (delta.dy.abs() > kTouchSlop && delta.dy.abs() > delta.dx.abs()) {
      _emit('cancel');
      _clear();
      return;
    }
    _emit('update');
  }

  void _onUp(PointerUpEvent event) {
    if (_pointer != event.pointer) return;
    _position = event.position;
    // Match Flutter's drag recognizer: velocity uses down/move samples only.
    final velocity = _velocity?.getVelocity().pixelsPerSecond.dx ?? 0;
    final delta = event.position - _origin!;
    final horizontal = delta.dx > delta.dy.abs();
    final dx = math.max(0.0, delta.dx);
    _peakDx = math.max(_peakDx, dx);
    final reversed =
        dx < _peakDx - 18.0 ||
        velocity < -200.0 ||
        (velocity < -80.0 && dx < _peakDx - 4.0);
    final commit =
        horizontal &&
        !reversed &&
        (dx / _width > 0.5 ||
            (dx >= 24.0 && velocity >= 260.0) ||
            (dx + velocity * 0.22 > _width * 0.45 && velocity >= 180.0));
    final completed =
        horizontal &&
        !reversed &&
        (delta.dx >= 88 || (delta.dx >= kTouchSlop && velocity > 260));
    debugPrint(
      '[PocketBack] edge release dx=${delta.dx.toStringAsFixed(1)} vx=${velocity.toStringAsFixed(1)} accepted=$completed commit=$commit',
    );
    _emit(
      horizontal ? 'end' : 'cancel',
      velocity: velocity,
      completed: completed,
      commit: horizontal ? commit : null,
    );
    _clear();
  }

  void _onCancel(PointerCancelEvent event) {
    if (_pointer != event.pointer) return;
    _emit('cancel');
    _clear();
  }

  void _clear() {
    _pointer = null;
    _origin = _position = null;
    _velocity = null;
    _gestureId = null;
    _peakDx = 0.0;
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        widget.onGesture == null) {
      return widget.child;
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onCancel,
      child: widget.child,
    );
  }
}

/// Default back and iOS left-edge swipe boundary for standalone [PocketApp] /
/// [PocketGuest] embeddings. [PocketSystemHost] supplies its own compositor-aware
/// boundary and does not mount this widget.
final class PocketStandaloneBackBoundary extends StatefulWidget {
  const PocketStandaloneBackBoundary({
    super.key,
    required this.session,
    required this.enabled,
    required this.firstFrameReady,
    this.nativeEdgeExitEnabled = true,
    this.nativeExitRoute,
    required this.child,
  });

  final PocketSession session;
  final bool enabled;
  final bool firstFrameReady;
  final bool nativeEdgeExitEnabled;
  final TransitionRoute<dynamic>? nativeExitRoute;
  final Widget child;

  @override
  State<PocketStandaloneBackBoundary> createState() =>
      _PocketStandaloneBackBoundaryState();
}

final class _PocketStandaloneBackBoundaryState
    extends State<PocketStandaloneBackBoundary> {
  static int _requestSequence = 0;

  PocketSession? _observedSession;
  int? _readyGeneration;
  int? _activeGestureGeneration;
  String? _gestureId;
  Future<bool>? _gestureAcceptance;
  bool? _gestureHandled;
  Map<String, dynamic>? _latestGesture;
  TransitionRoute<dynamic>? _gestureExitRoute;
  TransitionRoute<dynamic>? _nativePreviewRoute;
  bool _backPending = false;

  Completer<bool>? _pendingGestureCompleter;
  String? _pendingGestureCompleterId;
  int? _pendingGestureCompleterGeneration;

  Completer<bool>? _pendingRequestCompleter;
  String? _pendingRequestCompleterId;
  int? _pendingRequestCompleterGeneration;

  @override
  void initState() {
    super.initState();
    _attachSession(widget.session);
  }

  @override
  void didUpdateWidget(covariant PocketStandaloneBackBoundary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _cancelActiveGesture();
      _detachSession();
      _attachSession(widget.session);
    } else if (oldWidget.enabled && !widget.enabled) {
      _cancelActiveGesture();
    } else if ((oldWidget.nativeEdgeExitEnabled &&
            !widget.nativeEdgeExitEnabled) ||
        oldWidget.nativeExitRoute != widget.nativeExitRoute) {
      _cancelNativePreview();
    }
  }

  void _attachSession(PocketSession session) {
    _observedSession = session;
    session.addEventListener(_onSessionEvent);
  }

  void _detachSession() {
    _observedSession?.removeEventListener(_onSessionEvent);
    _observedSession = null;
    _readyGeneration = null;
  }

  void _onSessionEvent(PocketEvent event) {
    final session = _observedSession;
    if (session == null || !mounted) return;
    if (event.method == _backGestureReadyEvent &&
        event.params['ready'] is bool) {
      _readyGeneration = event.params['ready'] == true
          ? session.generation
          : null;
      return;
    }
    if (event.method == _backGestureResponseEvent &&
        _pendingGestureCompleter != null &&
        !_pendingGestureCompleter!.isCompleted &&
        event.params['gestureId'] == _pendingGestureCompleterId &&
        event.params['handled'] is bool &&
        session.generation == _pendingGestureCompleterGeneration) {
      _pendingGestureCompleter!.complete(event.params['handled'] as bool);
      return;
    }
    if (event.method == _backResponseEvent &&
        _pendingRequestCompleter != null &&
        !_pendingRequestCompleter!.isCompleted &&
        event.params['requestId'] == _pendingRequestCompleterId &&
        event.params['handled'] is bool &&
        session.generation == _pendingRequestCompleterGeneration) {
      _pendingRequestCompleter!.complete(event.params['handled'] as bool);
    }
  }

  bool get _sessionDispatchReady {
    final session = widget.session;
    return widget.firstFrameReady &&
        session.ready &&
        session.failure == null &&
        session.controller.isReady;
  }

  Future<bool> _beginGesture(Map<String, dynamic> input) async {
    final session = widget.session;
    final generation = session.generation;
    if (!_sessionDispatchReady || _readyGeneration != generation) {
      return false;
    }
    final completer = Completer<bool>();
    _pendingGestureCompleter = completer;
    _pendingGestureCompleterId = input['gestureId'] as String?;
    _pendingGestureCompleterGeneration = generation;
    try {
      if (!session.controller.send(method: _backGestureEvent, params: input)) {
        return false;
      }
      final handled = await completer.future.timeout(
        _standaloneBackTimeout,
        onTimeout: () => false,
      );
      if (!mounted ||
          !identical(widget.session, session) ||
          session.generation != generation ||
          _gestureId != input['gestureId']) {
        if (handled &&
            identical(widget.session, session) &&
            session.generation == generation &&
            session.controller.isReady) {
          session.controller.send(
            method: _backGestureEvent,
            params: <String, dynamic>{...input, 'phase': 'cancel'},
          );
        }
        return true;
      }
      if (!handled) {
        if (session.controller.isReady) {
          session.controller.send(
            method: _backGestureEvent,
            params: <String, dynamic>{...input, 'phase': 'cancel'},
          );
        }
        return false;
      }
      _activeGestureGeneration = generation;
      final latest = _latestGesture;
      if (latest != null &&
          latest['gestureId'] == input['gestureId'] &&
          latest['phase'] != 'start') {
        _sendGestureUpdate(latest);
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (identical(_pendingGestureCompleter, completer)) {
        _pendingGestureCompleter = null;
        _pendingGestureCompleterId = null;
        _pendingGestureCompleterGeneration = null;
      }
    }
  }

  void _sendGestureUpdate(Map<String, dynamic> input) {
    final session = widget.session;
    if (_activeGestureGeneration != session.generation ||
        !session.controller.isReady ||
        session.failure != null) {
      return;
    }
    session.controller.send(method: _backGestureEvent, params: input);
  }

  void _cancelActiveGesture() {
    final id = _gestureId;
    final latest = _latestGesture;
    if (id != null &&
        _gestureHandled == true &&
        latest != null &&
        _activeGestureGeneration == widget.session.generation &&
        widget.session.controller.isReady) {
      widget.session.controller.send(
        method: _backGestureEvent,
        params: <String, dynamic>{...latest, 'phase': 'cancel'},
      );
    }
    _gestureId = null;
    _gestureAcceptance = null;
    _gestureHandled = null;
    _activeGestureGeneration = null;
    _latestGesture = null;
    _gestureExitRoute = null;
    _cancelNativePreview();
  }

  void _onGesture(Map<String, dynamic> input) {
    final id = input['gestureId'] as String;
    final phase = input['phase'];
    if (phase == 'start') {
      if (_backPending) return;
      _cancelActiveGesture();
      _gestureId = id;
      _gestureHandled = null;
      _gestureExitRoute = widget.nativeExitRoute;
      _latestGesture = Map<String, dynamic>.of(input);
      final acceptance = _beginGesture(input);
      _gestureAcceptance = acceptance;
      unawaited(_startNativePreviewAfterDecline(id, acceptance));
      return;
    }
    if (_gestureId != id) return;
    _latestGesture = Map<String, dynamic>.of(input);
    if (_gestureHandled == true) {
      _sendGestureUpdate(input);
    } else if (_gestureHandled == false &&
        (phase == 'update' || phase == 'end')) {
      _updateNativePreview(input);
    }
    if (phase != 'end' && phase != 'cancel') return;
    final acceptance = _gestureAcceptance;
    unawaited(() async {
      final handled = await _resolvedAcceptance(
        acceptance ?? Future<bool>.value(false),
      );
      if (!mounted || _gestureId != id) return;
      _gestureHandled = handled;
      _gestureId = null;
      _gestureAcceptance = null;
      _activeGestureGeneration = null;
      _latestGesture = null;
      if (handled || phase == 'cancel') {
        _cancelNativePreview();
        _gestureExitRoute = null;
        return;
      }
      _updateNativePreview(input);
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (input['fallbackCompleted'] == true &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
        await _requestBack(source: 'edgeGesture');
      } else {
        _cancelNativePreview();
        _gestureExitRoute = null;
      }
    }());
  }

  Future<void> _startNativePreviewAfterDecline(
    String gestureId,
    Future<bool> acceptance,
  ) async {
    final handled = await _resolvedAcceptance(acceptance);
    if (!mounted || _gestureId != gestureId) return;
    _gestureHandled = handled;
    if (handled) return;
    final latest = _latestGesture;
    if (latest != null && latest['phase'] != 'cancel') {
      _updateNativePreview(latest);
    }
  }

  Future<bool> _resolvedAcceptance(Future<bool> acceptance) async {
    try {
      return await acceptance;
    } on Object {
      return false;
    }
  }

  void _updateNativePreview(Map<String, dynamic> input) {
    if (!widget.nativeEdgeExitEnabled || input['phase'] == 'cancel') return;
    final rawProgress = input['progress'];
    final progress = rawProgress is num
        ? rawProgress.toDouble().clamp(0.0, 1.0)
        : 0.0;
    var route = _nativePreviewRoute;
    if (route == null) {
      route = _gestureExitRoute ?? widget.nativeExitRoute;
      if (route == null ||
          !route.isCurrent ||
          route.navigator?.canPop() != true ||
          route.animation?.isCompleted != true) {
        return;
      }
      route.handleStartBackGesture(progress: 1.0 - progress);
      _nativePreviewRoute = route;
      return;
    }
    if (!route.isCurrent) {
      _cancelNativePreview();
      return;
    }
    route.handleUpdateBackGestureProgress(progress: 1.0 - progress);
  }

  void _cancelNativePreview() {
    final route = _nativePreviewRoute;
    _nativePreviewRoute = null;
    route?.handleCancelBackGesture();
  }

  Future<bool> _sendBackRequest() async {
    final session = widget.session;
    if (!_sessionDispatchReady) return false;
    final generation = session.generation;
    final requestId = 'native-back-${++_requestSequence}';
    final completer = Completer<bool>();
    _pendingRequestCompleter = completer;
    _pendingRequestCompleterId = requestId;
    _pendingRequestCompleterGeneration = generation;
    try {
      final accepted = session.controller.send(
        method: _backRequestEvent,
        params: <String, dynamic>{
          'requestId': requestId,
          'deadlineAtMs':
              DateTime.now().millisecondsSinceEpoch +
              _standaloneBackTimeout.inMilliseconds,
        },
      );
      if (!accepted) return false;
      final handled = await completer.future.timeout(
        _standaloneBackTimeout,
        onTimeout: () => false,
      );
      return handled &&
          mounted &&
          identical(widget.session, session) &&
          session.generation == generation;
    } finally {
      if (identical(_pendingRequestCompleter, completer)) {
        _pendingRequestCompleter = null;
        _pendingRequestCompleterId = null;
        _pendingRequestCompleterGeneration = null;
      }
    }
  }

  Future<void> _requestBack({required String source}) async {
    if (_backPending) return;
    _backPending = true;
    try {
      var handled = false;
      try {
        handled = await _sendBackRequest();
      } catch (_) {
        handled = false;
      }
      if (source == 'edgeGesture') {
        try {
          final exitRoute = _gestureExitRoute;
          if (mounted &&
              !handled &&
              widget.nativeEdgeExitEnabled &&
              (exitRoute == null || exitRoute.isCurrent)) {
            _handleUnhandledBack();
          }
        } finally {
          _cancelNativePreview();
          _gestureExitRoute = null;
        }
      } else if (mounted && !handled) {
        _handleUnhandledBack();
      }
    } finally {
      _backPending = false;
    }
  }

  void _handleUnhandledBack() {
    final navigator = Navigator.maybeOf(context);
    if (navigator?.canPop() ?? false) {
      navigator!.pop();
    } else {
      unawaited(SystemNavigator.pop());
    }
  }

  @override
  void dispose() {
    _cancelActiveGesture();
    _detachSession();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<Object?>(
    canPop: !widget.enabled,
    onPopInvokedWithResult: (didPop, _) {
      if (widget.enabled && !didPop) unawaited(_requestBack(source: 'popScope'));
    },
    child: PocketEdgeBackListener(
      onGesture: widget.enabled ? _onGesture : null,
      child: widget.child,
    ),
  );
}
