part of '../pocket_view.dart';

extension _PocketViewStateDisplayAndSafeArea on _PocketViewState {
  Animation<double>? _syncRouteAnimationListener(
    Animation<double>? current,
    Animation<double>? next,
    AnimationStatusListener listener,
  ) {
    if (identical(current, next)) return current;
    current?.removeStatusListener(listener);
    next?.addStatusListener(listener);
    return next;
  }

  void _observeRouteTransitions(ModalRoute<dynamic>? route) {
    _observedRouteAnimation = _syncRouteAnimationListener(
      _observedRouteAnimation,
      route?.animation,
      _routePrimaryStatusListener,
    );
    _observedRouteSecondaryAnimation = _syncRouteAnimationListener(
      _observedRouteSecondaryAnimation,
      route?.secondaryAnimation,
      _routeSecondaryStatusListener,
    );
  }

  void _detachRouteTransitions() {
    _observedRouteAnimation = _syncRouteAnimationListener(
      _observedRouteAnimation,
      null,
      _routePrimaryStatusListener,
    );
    _observedRouteSecondaryAnimation = _syncRouteAnimationListener(
      _observedRouteSecondaryAnimation,
      null,
      _routeSecondaryStatusListener,
    );
  }

  void _onPrimaryRouteAnimationStatusChanged(AnimationStatus status) {
    if (!mounted || _isDisposed) return;
    if (status == AnimationStatus.completed) {
      _scheduleSafeAreaReport();
    }
  }

  void _onSecondaryRouteAnimationStatusChanged(AnimationStatus status) {
    if (!mounted || _isDisposed) return;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _scheduleSafeAreaReport();
    }
  }

  bool _isRouteTransitionAnimating() {
    bool isActive(AnimationStatus? status) =>
        status == AnimationStatus.forward || status == AnimationStatus.reverse;
    return isActive(_observedRouteAnimation?.status) ||
        isActive(_observedRouteSecondaryAnimation?.status);
  }

  void _scheduleSafeAreaReport() {
    if (_safeAreaReportScheduled || !mounted) return;
    _safeAreaReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _safeAreaReportScheduled = false;
      _reportSafeArea();
    });
  }

  void _scheduleAccessibilityPreferencesReport() {
    if (_accessibilityPreferencesReportScheduled || !mounted) return;
    _accessibilityPreferencesReportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _accessibilityPreferencesReportScheduled = false;
      _reportAccessibilityPreferences();
    });
  }

  MediaQueryData? _accessibilityMediaQueryData() {
    final inherited = MediaQuery.maybeOf(context);
    if (inherited != null) return inherited;
    final view = View.maybeOf(context);
    return view == null ? null : MediaQueryData.fromView(view);
  }

  void _reportAccessibilityPreferences() {
    final runtime = _runtime;
    if (runtime == null || _loading || !mounted) return;
    final media = _accessibilityMediaQueryData();
    if (media == null) return;
    // TextScaler may be nonlinear (Dynamic Type). The wire carries the
    // canonical 17 logical-pixel typography baseline; JS text layout remains
    // responsible for applying its own type ramp around this fact.
    const textBaseline = 17.0;
    final textScale = media.textScaler.scale(textBaseline) / textBaseline;
    if (!textScale.isFinite || textScale <= 0) return;
    // Flutter exposes reduce motion, high contrast, text scaling and
    // VoiceOver/TalkBack navigation state through MediaQuery. It has no
    // cross-platform reduce-transparency field, so null is intentional and
    // means unknown rather than false. The JS guest owns the policy.
    final payload = <String, dynamic>{
      'reduceMotion': media.disableAnimations,
      'increaseContrast': media.highContrast,
      'textScale': textScale,
      'accessibleNavigation': media.accessibleNavigation,
      'reduceTransparency': _displayGeometrySnapshot.reduceTransparency,
    };
    final key = [
      payload['reduceMotion'],
      payload['increaseContrast'],
      payload['textScale'],
      payload['accessibleNavigation'],
      payload['reduceTransparency'],
    ].join('|');
    if (_reportedAccessibilityPreferencesKey == key) return;
    try {
      if (_controller.send(
        method: 'accessibility.preferences',
        params: payload,
      )) {
        _reportedAccessibilityPreferencesKey = key;
      }
    } catch (error) {
      _failRuntime(error);
    }
  }

  /// Geometry actually used by the primary surface in [_buildContent].
  ///
  /// A self-owned runtime without an explicit preview viewport is the live
  /// host mode. During a native resize it deliberately keeps the old frame at
  /// 1:1, top-left anchored, and clipped by the host until the next frame
  /// arrives. Safe-area and keyboard coordinates must use that same geometry;
  /// independently aspect-fitting the old frame would report a fictitious
  /// inset while the IME or a Duo fold is animating.
  _PocketCanvasGeometry _canvasGeometryForHost(RenderBox host) {
    final automaticViewport =
        widget.runtime == null &&
        widget.viewport == null &&
        !_resizeUnavailable;
    final canvasSize = automaticViewport
        ? _liveCanvasSize(host.size.width)
        : _fitSurfaceSize(
            _frame.width,
            _frame.height,
            BoxConstraints.tight(host.size),
          );
    final origin = automaticViewport
        ? Offset.zero
        : Offset(
            (host.size.width - canvasSize.width) / 2,
            (host.size.height - canvasSize.height) / 2,
          );
    return _PocketCanvasGeometry(size: canvasSize, origin: origin);
  }

  /// Returns the safe-area overlap in the guest canvas's logical coordinates.
  /// Using the render box instead of blindly forwarding the whole device
  /// padding matters when PocketView is nested or is already below a Flutter
  /// SafeArea: the latter exposes a reduced viewPadding and the former only
  /// receives the portion of the system bars that overlaps this host
  /// rectangle. Mapping through the actual aspect-fitted canvas also keeps a
  /// fixed logical preview from receiving host-DP values in a different
  /// coordinate space.
  EdgeInsets _safeAreaForHost(
    RenderBox host,
    BuildContext context, {
    _PocketCanvasGeometry? geometry,
    Rect? referenceRect,
  }) {
    final simulated = widget.simulatedSafeArea;
    if (simulated != null) {
      return EdgeInsets.only(
        top: simulated.top.isFinite ? math.max(0.0, simulated.top) : 0.0,
        right: simulated.right.isFinite ? math.max(0.0, simulated.right) : 0.0,
        bottom: simulated.bottom.isFinite
            ? math.max(0.0, simulated.bottom)
            : 0.0,
        left: simulated.left.isFinite ? math.max(0.0, simulated.left) : 0.0,
      );
    }
    if (!host.size.width.isFinite ||
        !host.size.height.isFinite ||
        host.size.width <= 0 ||
        host.size.height <= 0) {
      return EdgeInsets.zero;
    }
    final view = View.of(context);
    final devicePixelRatio = view.devicePixelRatio;
    final viewSize = devicePixelRatio > 0
        ? view.physicalSize / devicePixelRatio
        : Size.zero;
    final media = MediaQuery.maybeOf(context);
    final viewPadding =
        media?.viewPadding ?? MediaQueryData.fromView(view).viewPadding;
    final canvasGeometry = geometry ?? _canvasGeometryForHost(host);
    final canvasSize = canvasGeometry.size;
    if (canvasSize.width <= 0 || canvasSize.height <= 0) {
      return EdgeInsets.zero;
    }
    final canvasOrigin = host.localToGlobal(canvasGeometry.origin);
    final rect = referenceRect ?? (canvasOrigin & canvasSize);
    final scaleX = canvasSize.width / _frame.width;
    final scaleY = canvasSize.height / _frame.height;

    double maxOverlapFor(double edgePadding) =>
        edgePadding.isFinite ? math.max(0.0, edgePadding) : 0.0;

    double clampedOverlap(
      double rawOverlap,
      double length,
      double maxOverlap,
    ) {
      if (!rawOverlap.isFinite ||
          !length.isFinite ||
          length <= 0 ||
          maxOverlap <= 0) {
        return 0;
      }
      return rawOverlap.clamp(0.0, math.min(length, maxOverlap)).toDouble();
    }

    return EdgeInsets.only(
      top:
          clampedOverlap(
            viewPadding.top - rect.top,
            rect.height,
            maxOverlapFor(viewPadding.top),
          ) /
          scaleY,
      right:
          clampedOverlap(
            rect.right - (viewSize.width - viewPadding.right),
            rect.width,
            maxOverlapFor(viewPadding.right),
          ) /
          scaleX,
      bottom:
          clampedOverlap(
            rect.bottom - (viewSize.height - viewPadding.bottom),
            rect.height,
            maxOverlapFor(viewPadding.bottom),
          ) /
          scaleY,
      left:
          clampedOverlap(
            viewPadding.left - rect.left,
            rect.width,
            maxOverlapFor(viewPadding.left),
          ) /
          scaleX,
    );
  }

  /// UIKit can publish a new ReservedRegion snapshot one frame before the
  /// FlutterView metrics settle. Do not pair that snapshot with the previous
  /// viewPadding: on Duo this briefly reports the closed/open edge as a huge
  /// safe area and makes JS resize its whole page. The next Flutter metrics
  /// callback schedules the report again once both coordinate spaces agree.
  bool _displayGeometryMatchesView(BuildContext context, RenderBox host) {
    final snapshotViewport = _displayGeometrySnapshot.viewport;
    if (!_displayGeometrySnapshot.supported || snapshotViewport == null) {
      // A native snapshot is optional on older platforms. The self-owned
      // runtime still needs the frame/host check below during a resize,
      // because a stale renderer frame can otherwise be paired with the new
      // Flutter layout even when no ReservedRegion snapshot is available.
    } else {
      final view = View.of(context);
      final devicePixelRatio = view.devicePixelRatio;
      if (!devicePixelRatio.isFinite || devicePixelRatio <= 0) return false;
      final viewSize = view.physicalSize / devicePixelRatio;
      if (!viewSize.width.isFinite || !viewSize.height.isFinite) return false;
      const tolerance = 1.0;
      if ((snapshotViewport.width - viewSize.width).abs() > tolerance ||
          (snapshotViewport.height - viewSize.height).abs() > tolerance) {
        return false;
      }
    }

    // In live self-owned mode Flutter can lay out the host one frame before
    // the native resize call returns the first frame at the new viewport.
    // Do not convert safe-area/reserved-region coordinates with the old
    // _frame in that interval. Fixed preview/injected runtimes intentionally
    // fit their logical frame, so this guard is limited to automatic mode.
    final automaticViewport =
        widget.runtime == null &&
        widget.viewport == null &&
        !_resizeUnavailable;
    if (!automaticViewport || !host.hasSize) return true;
    final frame = Size(_frame.width, _frame.height);
    final expectedViewport = _desiredRuntimeViewport ?? host.size;
    const tolerance = 1.0;
    return frame.width.isFinite &&
        frame.height.isFinite &&
        frame.width > 0 &&
        frame.height > 0 &&
        expectedViewport.width.isFinite &&
        expectedViewport.height.isFinite &&
        (frame.width - expectedViewport.width).abs() <= tolerance &&
        (frame.height - expectedViewport.height).abs() <= tolerance;
  }

  /// Returns the portion of the software keyboard that overlaps the actual
  /// guest canvas, in guest logical pixels. `viewInsets` is measured against
  /// the FlutterView, not against an already padded/nested PocketView. Using
  /// the host/canvas intersection prevents a SafeArea or split-window host
  /// from forwarding the whole display inset a second time.
  double _keyboardInsetForHost(
    RenderBox host,
    BuildContext context, {
    _PocketCanvasGeometry? geometry,
    Rect? referenceRect,
  }) {
    final canvasGeometry = geometry ?? _canvasGeometryForHost(host);
    final canvasSize = canvasGeometry.size;
    if (canvasSize.width <= 0 ||
        canvasSize.height <= 0 ||
        !_frame.width.isFinite ||
        !_frame.height.isFinite ||
        _frame.width <= 0 ||
        _frame.height <= 0) {
      return 0;
    }
    final view = View.of(context);
    final devicePixelRatio = view.devicePixelRatio;
    if (!devicePixelRatio.isFinite || devicePixelRatio <= 0) return 0;
    final viewSize = view.physicalSize / devicePixelRatio;
    final inset = view.viewInsets.bottom / devicePixelRatio;
    if (!viewSize.height.isFinite ||
        !inset.isFinite ||
        inset <= 0 ||
        viewSize.height <= 0) {
      return 0;
    }
    final canvasOrigin = host.localToGlobal(canvasGeometry.origin);
    final canvasRect = referenceRect ?? (canvasOrigin & canvasSize);
    final keyboardTop = viewSize.height - inset;
    final overlap = (canvasRect.bottom - keyboardTop)
        .clamp(0.0, canvasRect.height)
        .toDouble();
    final scaleY = canvasSize.height / _frame.height;
    if (!scaleY.isFinite || scaleY <= 0) return 0;
    return overlap / scaleY;
  }

  /// Converts platform-view ReservedRegion frames and Flutter DisplayFeatures
  /// into the current guest canvas coordinates. UIKit and Flutter report these
  /// in the Flutter root view; a PocketView may be nested, padded, clipped, or
  /// aspect-fitted, so sending raw window rectangles would move JS controls to
  /// the wrong place.
  List<Map<String, dynamic>> _reservedRegionsForHost(
    RenderBox host,
    BuildContext context,
    _PocketCanvasGeometry geometry, {
    Rect? referenceRect,
  }) {
    final simulated = widget.simulatedReservedRegions;
    if (simulated != null) {
      if (simulated.isEmpty || _frame.width <= 0 || _frame.height <= 0) {
        return const <Map<String, dynamic>>[];
      }
      final bounds = Rect.fromLTWH(0, 0, _frame.width, _frame.height);
      final simulatedResult = <Map<String, dynamic>>[];
      for (final region in simulated) {
        final visible = region.frame.intersect(bounds);
        if (visible.isEmpty) continue;
        simulatedResult.add(<String, dynamic>{
          'id': region.id,
          'kind': region.kind,
          'frame': <String, double>{
            'left': visible.left,
            'top': visible.top,
            'width': visible.width,
            'height': visible.height,
          },
          'margins': <String, double>{
            'top': math.max(0.0, region.margins.top),
            'right': math.max(0.0, region.margins.right),
            'bottom': math.max(0.0, region.margins.bottom),
            'left': math.max(0.0, region.margins.left),
          },
          'active': region.active,
        });
      }
      return simulatedResult;
    }
    final canvasSize = geometry.size;
    if (canvasSize.width <= 0 || canvasSize.height <= 0) {
      return const <Map<String, dynamic>>[];
    }
    final scaleX = canvasSize.width / _frame.width;
    final scaleY = canvasSize.height / _frame.height;
    if (!scaleX.isFinite || !scaleY.isFinite || scaleX <= 0 || scaleY <= 0) {
      return const <Map<String, dynamic>>[];
    }
    final canvasOrigin = host.localToGlobal(geometry.origin);
    final canvasRect = referenceRect ?? (canvasOrigin & canvasSize);
    final regions = List<PocketDisplayRegion>.of(
      _displayGeometrySnapshot.regions,
    );
    final view = View.of(context);
    final media = MediaQuery.maybeOf(context);
    final displayFeatures =
        media?.displayFeatures ?? MediaQueryData.fromView(view).displayFeatures;
    for (var i = 0; i < displayFeatures.length; i++) {
      final feature = displayFeatures[i];
      final String? kind = switch (feature.type) {
        ui.DisplayFeatureType.cutout => 'occlusion',
        ui.DisplayFeatureType.hinge || ui.DisplayFeatureType.fold => 'division',
        ui.DisplayFeatureType.unknown => null,
      };
      if (kind == null) continue;
      final rawBounds = feature.bounds;
      if (!rawBounds.left.isFinite ||
          !rawBounds.top.isFinite ||
          !rawBounds.width.isFinite ||
          !rawBounds.height.isFinite ||
          rawBounds.width < 0 ||
          rawBounds.height < 0) {
        continue;
      }
      final active = switch (feature.type) {
        ui.DisplayFeatureType.cutout || ui.DisplayFeatureType.hinge => true,
        ui.DisplayFeatureType.fold =>
          feature.state == ui.DisplayFeatureState.postureHalfOpened,
        ui.DisplayFeatureType.unknown => false,
      };
      // Zero-thickness half-opened folds have a 0px width or height line;
      // give that division a 1px logical seam so intersection preserves it.
      final Rect bounds;
      if (rawBounds.width > 0 && rawBounds.height > 0) {
        bounds = rawBounds;
      } else if (kind == 'division' &&
          active &&
          (rawBounds.width > 0 || rawBounds.height > 0)) {
        bounds = Rect.fromLTWH(
          rawBounds.left,
          rawBounds.top,
          rawBounds.width > 0 ? rawBounds.width : 1.0,
          rawBounds.height > 0 ? rawBounds.height : 1.0,
        );
      } else {
        continue;
      }
      const matchTolerance = 1.0;
      final existingIndex = regions.indexWhere((existing) {
        if (existing.kind != kind) return false;
        final expandedExisting = Rect.fromLTRB(
          existing.frame.left - existing.margins.left,
          existing.frame.top - existing.margins.top,
          existing.frame.right + existing.margins.right,
          existing.frame.bottom + existing.margins.bottom,
        );
        final containsBounds =
            bounds.left >= expandedExisting.left - matchTolerance &&
            bounds.top >= expandedExisting.top - matchTolerance &&
            bounds.right <= expandedExisting.right + matchTolerance &&
            bounds.bottom <= expandedExisting.bottom + matchTolerance;
        return containsBounds;
      });
      if (existingIndex >= 0) {
        final existing = regions[existingIndex];
        if (!existing.active && active) {
          regions[existingIndex] = PocketDisplayRegion(
            id: existing.id,
            kind: existing.kind,
            frame: existing.frame,
            margins: existing.margins,
            active: true,
          );
        }
        continue;
      }
      regions.add(
        PocketDisplayRegion(
          id: 'display-feature-$kind-$i',
          kind: kind,
          frame: bounds,
          margins: EdgeInsets.zero,
          active: active,
        ),
      );
    }
    final result = <Map<String, dynamic>>[];
    for (final region in regions) {
      final visible = region.frame.intersect(canvasRect);
      if (visible.isEmpty) continue;
      final local = Rect.fromLTRB(
        ((visible.left - canvasRect.left) / scaleX).clamp(0.0, _frame.width),
        ((visible.top - canvasRect.top) / scaleY).clamp(0.0, _frame.height),
        ((visible.right - canvasRect.left) / scaleX).clamp(0.0, _frame.width),
        ((visible.bottom - canvasRect.top) / scaleY).clamp(0.0, _frame.height),
      );
      if (local.isEmpty) continue;
      final clippedTop = (visible.top - region.frame.top).clamp(
        0.0,
        double.infinity,
      );
      final clippedRight = (region.frame.right - visible.right).clamp(
        0.0,
        double.infinity,
      );
      final clippedBottom = (region.frame.bottom - visible.bottom).clamp(
        0.0,
        double.infinity,
      );
      final clippedLeft = (visible.left - region.frame.left).clamp(
        0.0,
        double.infinity,
      );
      final marginTop = clippedTop > 0
          ? 0.0
          : math.min(
              region.margins.top,
              math.max(0.0, visible.top - canvasRect.top),
            );
      final marginRight = clippedRight > 0
          ? 0.0
          : math.min(
              region.margins.right,
              math.max(0.0, canvasRect.right - visible.right),
            );
      final marginBottom = clippedBottom > 0
          ? 0.0
          : math.min(
              region.margins.bottom,
              math.max(0.0, canvasRect.bottom - visible.bottom),
            );
      final marginLeft = clippedLeft > 0
          ? 0.0
          : math.min(
              region.margins.left,
              math.max(0.0, visible.left - canvasRect.left),
            );
      result.add(<String, dynamic>{
        'id': region.id,
        'kind': region.kind,
        'frame': <String, double>{
          'left': local.left,
          'top': local.top,
          'width': local.width,
          'height': local.height,
        },
        'margins': <String, double>{
          'top': marginTop / scaleY,
          'right': marginRight / scaleX,
          'bottom': marginBottom / scaleY,
          'left': marginLeft / scaleX,
        },
        'active': region.active,
      });
    }
    return result;
  }

  String _reservedRegionsKey(List<Map<String, dynamic>> regions) {
    final buffer = StringBuffer();
    for (final region in regions) {
      buffer
        ..write(region['id'])
        ..write('|')
        ..write(region['kind'])
        ..write('|')
        ..write(region['active'])
        ..write('|');
      final frame = region['frame'] as Map<String, double>;
      buffer
        ..write(frame['left'])
        ..write(',')
        ..write(frame['top'])
        ..write(',')
        ..write(frame['width'])
        ..write(',')
        ..write(frame['height'])
        ..write('|');
      final margins = region['margins'] as Map<String, double>;
      buffer
        ..write(margins['top'])
        ..write(',')
        ..write(margins['right'])
        ..write(',')
        ..write(margins['bottom'])
        ..write(',')
        ..write(margins['left'])
        ..write(';');
    }
    return buffer.toString();
  }

  /// Reconstruct the parent's stable logical viewport for a translated
  /// fullscreen compositor child. The child RenderBox remains the source of
  /// physical input/layout coordinates; only environmental display facts use
  /// this anchored reference.
  Rect? _compositorDisplayReferenceRect(
    RenderBox host,
    _PocketCanvasGeometry geometry,
  ) {
    if (!widget.preserveCompositorDisplayGeometry) return null;
    final bounds = widget.compositorBounds;
    final viewport = widget.compositorViewport;
    if (bounds == null ||
        viewport == null ||
        !viewport.width.isFinite ||
        !viewport.height.isFinite ||
        viewport.width <= 0 ||
        viewport.height <= 0 ||
        !_frame.width.isFinite ||
        !_frame.height.isFinite ||
        _frame.width <= 0 ||
        _frame.height <= 0 ||
        geometry.size.width <= 0 ||
        geometry.size.height <= 0) {
      return null;
    }
    final scaleX = geometry.size.width / _frame.width;
    final scaleY = geometry.size.height / _frame.height;
    if (!scaleX.isFinite || !scaleY.isFinite || scaleX <= 0 || scaleY <= 0) {
      return null;
    }
    final currentOrigin = host.localToGlobal(geometry.origin);
    final parentOrigin = Offset(
      currentOrigin.dx - bounds.left * scaleX,
      currentOrigin.dy - bounds.top * scaleY,
    );
    final referenceSize = Size(
      viewport.width * scaleX,
      viewport.height * scaleY,
    );
    if (!referenceSize.width.isFinite ||
        !referenceSize.height.isFinite ||
        referenceSize.width <= 0 ||
        referenceSize.height <= 0) {
      return null;
    }
    return parentOrigin & referenceSize;
  }

  /// Sends the current host geometry through the existing guest event lane.
  /// Returns true only when a new event was sent immediately; a hidden-view
  /// queue acceptance is not proof that a zero-time frame consumed it.
  bool _reportSafeArea() {
    final runtime = _runtime;
    if (runtime == null || _loading || !mounted) return false;
    if (_isRouteTransitionAnimating()) return false;
    final hostContext = _hostKey.currentContext;
    if (hostContext == null) return false;
    final renderObject = hostContext.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return false;
    if (!_displayGeometryMatchesView(hostContext, renderObject)) return false;
    final geometry = _canvasGeometryForHost(renderObject);
    final referenceRect = _compositorDisplayReferenceRect(
      renderObject,
      geometry,
    );
    final safeArea = _safeAreaForHost(
      renderObject,
      hostContext,
      geometry: geometry,
      referenceRect: referenceRect,
    );
    final viewport = Size(_frame.width, _frame.height);
    if (!viewport.width.isFinite ||
        !viewport.height.isFinite ||
        viewport.width <= 0 ||
        viewport.height <= 0) {
      return false;
    }
    final keyboardInset = _keyboardInsetForHost(
      renderObject,
      hostContext,
      geometry: geometry,
      referenceRect: referenceRect,
    );
    final reservedRegions = _reservedRegionsForHost(
      renderObject,
      hostContext,
      geometry,
      referenceRect: referenceRect,
    );
    final reservedRegionsKey = _reservedRegionsKey(reservedRegions);
    if (_reportedViewport == viewport &&
        _reportedSafeArea == safeArea &&
        _reportedKeyboardInset == keyboardInset &&
        _reportedReservedRegionsKey == reservedRegionsKey) {
      return false;
    }
    // Native already owns the canonical resize ABI. This is an additive host
    // event sent through the existing FFI bridge so the guest receives the
    // same display.viewport contract with Flutter's logical safe-area data,
    // without remounting or adding a second runtime channel.
    try {
      final payload = <String, dynamic>{
        'width': viewport.width,
        'height': viewport.height,
        'safeArea': <String, double>{
          'top': safeArea.top,
          'right': safeArea.right,
          'bottom': safeArea.bottom,
          'left': safeArea.left,
        },
        'keyboardInset': keyboardInset,
        'reservedRegions': reservedRegions,
        'platform': _hostPlatformName(defaultTargetPlatform),
      };
      if (_controller.send(method: 'display.viewport', params: payload)) {
        _reportedViewport = viewport;
        _reportedSafeArea = safeArea;
        _reportedKeyboardInset = keyboardInset;
        _reportedReservedRegionsKey = reservedRegionsKey;
        return _effectiveActive;
      }
    } catch (error) {
      _failRuntime(error);
    }
    return false;
  }

  bool _sendInitialEvents() {
    final runtime = _runtime;
    final events = widget.initialEvents;
    if (runtime == null || events.isEmpty) return false;
    var sent = false;
    try {
      for (var index = 0; index < events.length; index++) {
        final entry = events[index];
        final rawMethod = entry['method'] ?? entry['name'] ?? entry['event'];
        if (rawMethod is! String || rawMethod.isEmpty) continue;
        final rawParams = entry['params'] ?? entry['payload'];
        final params = rawParams is Map
            ? Map<String, dynamic>.from(rawParams)
            : const <String, dynamic>{};
        runtime.send(<String, dynamic>{
          'type': 'event',
          'id': 'dart-init-${DateTime.now().microsecondsSinceEpoch}-$index',
          'name': rawMethod,
          'payload': params,
        });
        sent = true;
      }
    } catch (error) {
      _failRuntime(error);
      return false;
    }
    return sent;
  }
}

String _hostPlatformName(TargetPlatform platform) {
  if (kIsWeb) return 'web';
  return switch (platform) {
    TargetPlatform.iOS => 'ios',
    TargetPlatform.android => 'android',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.windows => 'windows',
    TargetPlatform.linux => 'linux',
    TargetPlatform.fuchsia => 'fuchsia',
  };
}
