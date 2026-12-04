part of '../pocket_view.dart';

extension _PocketViewStateSurfaceBuilders on _PocketViewState {
  static bool _matchesCompositorViewport(Size surface, Size viewport) {
    bool matches(double extent, double reference) =>
        (extent - reference).abs() <= 0.001 ||
        (extent - reference.roundToDouble()).abs() <= 0.001;
    // Native host surfaces may round their bounds to logical pixels while
    // the viewport still has the fractional size from Flutter's projection.
    return matches(surface.width, viewport.width) &&
        matches(surface.height, viewport.height);
  }

  Widget _buildSurfaceBody({
    required double width,
    required double height,
    required List<PocketOp> ops,
    required Size size,
    required double devicePixelRatio,
    required int surface,
    required bool allowHostArena,
  }) {
    if (size.width <= 0 || size.height <= 0) return const SizedBox.shrink();
    final scaleX = width == 0 ? 1.0 : size.width / width;
    final scaleY = height == 0 ? 1.0 : size.height / height;
    final sceneChildren = <Widget>[];
    final canvasOps = <PocketOp>[];
    final roundedClipTracker = _PocketRoundedClipTracker(
      viewportRect: Rect.fromLTWH(0, 0, width, height),
    );
    final fadeOnly = _PocketViewState._fadeOnlyForTranslatedCompositor(widget);
    var needsOpticalLayer = false;
    var lastGlassSceneIndex = -1;
    var hasApplicationAboveGlass = false;
    void flushCanvas() {
      if (canvasOps.isEmpty) return;
      // Each block remains a full-size transparent canvas. Stacking the
      // blocks preserves Canvas order while RepaintBoundary lets unchanged
      // blocks retain their raster layer when another block changes. Keep a
      // complete mesh layer group in one painter: saveLayer/mask state belongs
      // to a single Canvas and cannot continue across CustomPaint delegates.
      final supersampledPartitions = <PocketCanvasPainter>[];
      void flushSupersampledPartitions() {
        if (supersampledPartitions.isEmpty) return;
        sceneChildren.add(
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: PocketMeshSpanPainter(
                  partitions: supersampledPartitions,
                  sampleScale: _pocketMeshSupersampleScale,
                ),
              ),
            ),
          ),
        );
        supersampledPartitions.clear();
      }

      void addDirectCanvasPainter(PocketCanvasPainter painter) {
        sceneChildren.add(
          Positioned.fill(
            child: RepaintBoundary(child: CustomPaint(painter: painter)),
          ),
        );
      }

      final paintCallback = _performanceCollectionEnabled
          ? _paintMicrosecondsCallback
          : null;
      void addCanvasBlock(int start, int end, _PocketRoundedClipTracker tracker) {
        final subOps = canvasOps.sublist(start, end);
        final blockInitialClips = tracker.snapshot();
        for (var k = 0; k < subOps.length; k++) {
          tracker.beforeOp(subOps, k);
          tracker.afterOp(subOps, k);
        }
        final painter = PocketCanvasPainter(
          width: width,
          height: height,
          ops: subOps,
          images: _images,
          imageLinear: _imageLinear,
          vectors: _vectorCache.entries,
          vectorCache: _vectorCache,
          vectorRenderMode: widget.vectorRenderMode,
          meshImageLevels: _meshImageLevels,
          renderedSize: size,
          devicePixelRatio: devicePixelRatio,
          fontFamilyFallback: widget.fontFamilyFallback,
          textLayoutCache: _textLayoutCache,
          onPaintMicroseconds: paintCallback,
          initialRoundedClips: blockInitialClips,
        );
        if (_pocketMeshSupersampleScale > 1 &&
            _isEligibleMeshSpan(<PocketCanvasPainter>[painter])) {
          supersampledPartitions.add(painter);
        } else {
          flushSupersampledPartitions();
          addDirectCanvasPainter(painter);
        }
      }

      var start = 0;
      var meshLayerDepth = 0;
      for (var index = 0; index < canvasOps.length; index++) {
        final op = canvasOps[index];
        if (op is PocketMeshLayerBeginOp) meshLayerDepth++;
        if (op is PocketMeshLayerRestoreOp && meshLayerDepth > 0) {
          meshLayerDepth--;
        }
        final blockSize = index + 1 - start;
        if (meshLayerDepth == 0 &&
            blockSize >= _PocketViewState._canvasBlockSize &&
            !_isPocketBorderFillPairStart(canvasOps, index)) {
          final end = index + 1;
          addCanvasBlock(start, end, roundedClipTracker);
          start = end;
        }
      }
      if (start < canvasOps.length) {
        addCanvasBlock(start, canvasOps.length, roundedClipTracker);
      }
      flushSupersampledPartitions();
      canvasOps.clear();
    }

    final mountedSurfaces = <int>{};
    final backdropGroups = _PocketBackdropGrouper(
      _glassBackdropKeys.putIfAbsent(surface, () => <BackdropKey>[]),
      Rect.fromLTWH(0, 0, width, height),
    );
    for (var drawIndex = 0; drawIndex < ops.length; drawIndex++) {
      final op = ops[drawIndex];
      // Glass members register their own paint inside `glass(op)`.
      if (op is! PocketHostSurfaceOp || op.kind != 'glass') {
        backdropGroups.paint(op);
      }
      if (op is PocketHostSurfaceOp) {
        flushCanvas();
        // Opt-in glass controls use an expanded compositor quad. `opticalInset`
        // identifies the original shape inside that paint quad. JS retains
        // the original interaction shell and marks the optical node hit-pass.
        final glassOpticalInset = op.kind == 'glass'
            ? _surfaceNumber(op.parameters, 'opticalInset', 0, 0, 64)
            : 0.0;
        final surfaceClip = op.clip;
        final surfaceBounds = Rect.fromLTWH(op.x, op.y, op.width, op.height);
        final surfaceClipBounds = surfaceClip == null
            ? null
            : Rect.fromLTWH(
                surfaceClip.x,
                surfaceClip.y,
                surfaceClip.width,
                surfaceClip.height,
              );
        final visible =
            (surfaceClipBounds == null
                    ? surfaceBounds
                    : surfaceBounds.intersect(surfaceClipBounds))
                .intersect(Rect.fromLTWH(0, 0, width, height));
        Widget? child;
        var opSamplesBackdrop = false;
        if (op.kind == 'application' && widget.hostSurfaceBuilder != null) {
          if (!mountedSurfaces.add(op.surfaceHandle)) {
            throw StateError(
              'Duplicate compositor surface ${op.surfaceHandle}',
            );
          }
          final slot = PocketCompositorSlot(
            surfaceHandle: op.surfaceHandle,
            bounds: surfaceBounds,
            visibleClip: visible,
            logicalViewport: Size(width, height),
            viewportScale: _projectsViewport ? math.min(scaleX, scaleY) : null,
            visible: !visible.isEmpty,
            focused: op.focused && !visible.isEmpty,
            drawIndex: drawIndex,
            // A full logical-viewport application surface may be translated
            // during presentation. Keep its display reference anchored while
            // retaining physical slot bounds for clipping and pointer
            // routing. Smaller embedded surfaces keep physical intersection.
            preserveDisplayGeometry: _matchesCompositorViewport(
              surfaceBounds.size,
              Size(width, height),
            ),
          );
          _lastCompositorSlots[op.surfaceHandle] = slot;
          child = widget.hostSurfaceBuilder!(slot);
        } else if (op.kind == 'glass') {
          final shapeBounds = glassOpticalInset > 0
              ? Rect.fromLTWH(
                  op.x + glassOpticalInset,
                  op.y + glassOpticalInset,
                  math.max(0, op.width - glassOpticalInset * 2),
                  math.max(0, op.height - glassOpticalInset * 2),
                )
              : Rect.fromLTWH(op.x, op.y, op.width, op.height);
          final gradient = op.parameters['effect'] == 'gradientBlur';
          final parameters = gradient && fadeOnly
              ? <String, dynamic>{...op.parameters, 'blur': 0}
              : op.parameters;
          final glassOpacity = _surfaceNumber(parameters, 'opacity', 1, 0, 1);
          final samplesBackdrop =
              glassOpacity > 0.002 &&
              (!gradient ||
                  _surfaceNumber(parameters, 'blur', 12, 0, 24) > 0);
          if (samplesBackdrop) {
            needsOpticalLayer = true;
            opSamplesBackdrop = true;
          } else if (glassOpacity > 0.002) {
            backdropGroups.paint(op);
          }
          child = _PocketGlassFilter(
            key: ValueKey('glass-${op.id}'),
            backdropKey: samplesBackdrop ? backdropGroups.glass(op) : null,
            parameters: parameters,
            geometry: Rect.fromLTWH(
              shapeBounds.left * scaleX,
              shapeBounds.top * scaleY,
              shapeBounds.width * scaleX,
              shapeBounds.height * scaleY,
            ),
            surfaceSize: size,
            scale: math.min(scaleX, scaleY),
          );
        } else if (op.kind == 'platformTexture') {
          final textureId = op.parameters['textureId'];
          if (textureId is int &&
              _controller._platformTextures.contains(textureId)) {
            const maxSourceDimension = 8192.0;
            final sourceWidth = _surfaceNumber(
              op.parameters,
              'sourceWidth',
              640,
              1,
              double.maxFinite,
            );
            final sourceHeight = _surfaceNumber(
              op.parameters,
              'sourceHeight',
              480,
              1,
              double.maxFinite,
            );
            // Fit uses this layout aspect ratio. Scale both axes together
            // and keep each layout dimension at least one logical pixel.
            final sourceScale = math.max(
              1.0,
              math.max(sourceWidth, sourceHeight) / maxSourceDimension,
            );
            // Camera2 returns explicit transform metadata. Keep this
            // optional so non-camera platform textures and iOS remain
            // unchanged. RotatedBox swaps layout dimensions before FittedBox
            // scales the texture into its JS-owned surface bounds.
            final rotationDegrees = _surfaceNumber(
              op.parameters,
              'rotationDegrees',
              0,
              -360,
              360,
            );
            final quarterTurns = ((rotationDegrees / 90).round() % 4 + 4) % 4;
            Widget texture = SizedBox(
              width: math.max(1.0, sourceWidth / sourceScale),
              height: math.max(1.0, sourceHeight / sourceScale),
              child: Texture(textureId: textureId),
            );
            if (quarterTurns != 0) {
              texture = RotatedBox(quarterTurns: quarterTurns, child: texture);
            }
            if (op.parameters['mirrorX'] == true) {
              texture = Transform(
                alignment: Alignment.center,
                transform: Matrix4.diagonal3Values(-1, 1, 1),
                child: texture,
              );
            }
            child = FittedBox(
              fit: op.parameters['fit'] == 'contain'
                  ? BoxFit.contain
                  : BoxFit.cover,
              child: texture,
            );
          }
        } else if (op.kind == 'nativeView') {
          final viewType = op.parameters['viewType'];
          if (viewType is String && viewType.isNotEmpty) {
            final builder = _controller._nativeViews.builderFor(viewType);
            if (builder != null) {
              final rawInstanceId = op.parameters['instanceId'];
              final instanceId =
                  rawInstanceId is String && rawInstanceId.isNotEmpty
                  ? rawInstanceId
                  : op.id;
              final rawProps = op.parameters['props'];
              final props = rawProps is Map
                  ? Map<String, dynamic>.unmodifiable(
                      Map<String, dynamic>.from(rawProps),
                    )
                  : const <String, dynamic>{};
              final interactive = op.parameters['interactive'] != false;
              final radius = _surfaceNumber(
                op.parameters,
                'radius',
                0,
                0,
                math.max(0.0, math.min(op.width, op.height) / 2),
              );
              final slot = PocketNativeViewSlot(
                id: op.id,
                instanceId: instanceId,
                viewType: viewType,
                surfaceHandle: op.surfaceHandle,
                bounds: surfaceBounds,
                visibleClip: visible,
                logicalViewport: Size(width, height),
                parameters: Map<String, dynamic>.unmodifiable(op.parameters),
                props: props,
                radius: radius,
                interactive: interactive,
                sendEvent: (event, payload) => _controller.send(
                  method: 'native.view.event',
                  params: <String, dynamic>{
                    'instanceId': instanceId,
                    'viewType': viewType,
                    'event': event,
                    'payload': payload,
                  },
                ),
              );
              child = Builder(
                key: ValueKey<String>('surface-nativeView-$instanceId'),
                builder: (context) =>
                    builder(context, slot) ?? const SizedBox.shrink(),
              );
            }
          }
        }
        final inheritedRRects = roundedClipTracker.beforeOp(
          ops,
          drawIndex,
          targetBoundsOverride: visible,
        );
        roundedClipTracker.afterOp(ops, drawIndex);
        if (child != null) {
          if (visible.isEmpty && op.kind == 'application') {
            sceneChildren.add(
              Positioned(
                key: ValueKey('surface-application-${op.surfaceHandle}'),
                left: 0,
                top: 0,
                width: op.width * scaleX,
                height: op.height * scaleY,
                child: Offstage(offstage: true, child: child),
              ),
            );
          }
          if (!visible.isEmpty) {
            final radius =
                _surfaceNumber(
                  op.parameters,
                  'radius',
                  0,
                  0,
                  math.min(op.width, op.height) / 2,
                ) *
                math.min(scaleX, scaleY);
            // Apply the rounded mask in the surface's original bounds.
            // The visible rectangle is only a viewport clip: applying the
            // RRect after intersecting it would manufacture new rounded
            // corners whenever a scrolling surface is partially visible.
            final roundedChild =
                radius > 0 && !(op.kind == 'glass' && glassOpticalInset > 0)
                ? ClipRRect(
                    clipBehavior: Clip.antiAlias,
                    borderRadius: BorderRadius.circular(radius),
                    child: child,
                  )
                : child;
            final isolatedChild = op.kind == 'application'
                ? RepaintBoundary(
                    key: ValueKey<String>(
                      'surface-repaint-${op.surfaceHandle}',
                    ),
                    child: roundedChild,
                  )
                : roundedChild;
            final surfaceStack = Stack(
              children: [
                Positioned(
                  left: (op.x - visible.left) * scaleX,
                  top: (op.y - visible.top) * scaleY,
                  width: op.width * scaleX,
                  height: op.height * scaleY,
                  child: isolatedChild,
                ),
              ],
            );
            // Clip to the rectangular scissor plus any active rounded
            // `overflow-hidden` ancestor scopes.
            final clippedSurface = _wrapWithPocketRoundedClips(
              ClipRect(child: surfaceStack),
              rrects: inheritedRRects,
              originX: visible.left,
              originY: visible.top,
              scaleX: scaleX,
              scaleY: scaleY,
            );
            if (op.kind == 'glass' && opSamplesBackdrop) {
              lastGlassSceneIndex = sceneChildren.length;
              hasApplicationAboveGlass = false;
            } else if (op.kind == 'application' && lastGlassSceneIndex >= 0) {
              hasApplicationAboveGlass = true;
            }
            sceneChildren.add(
              Positioned(
                key: ValueKey(
                  'surface-${op.kind}-${op.kind == 'application' ? op.surfaceHandle : op.id}',
                ),
                left: visible.left * scaleX,
                top: visible.top * scaleY,
                width: visible.width * scaleX,
                height: visible.height * scaleY,
                child: IgnorePointer(
                  ignoring:
                      !(op.kind == 'application' && op.focused) &&
                      !(op.kind == 'nativeView' &&
                          op.parameters['interactive'] != false),
                  child: clippedSurface,
                ),
              ),
            );
          }
        }
        continue;
      }
      if (op is! PocketVideoOp) {
        canvasOps.add(op);
        continue;
      }
      flushCanvas();
      final videoClip = op.clip;
      final videoBounds = Rect.fromLTWH(op.x, op.y, op.width, op.height);
      final videoVisible = videoClip == null
          ? videoBounds.intersect(Rect.fromLTWH(0, 0, width, height))
          : videoBounds
                .intersect(
                  Rect.fromLTWH(
                    videoClip.x,
                    videoClip.y,
                    videoClip.width,
                    videoClip.height,
                  ),
                )
                .intersect(Rect.fromLTWH(0, 0, width, height));
      final videoRRects = roundedClipTracker.beforeOp(
        ops,
        drawIndex,
        targetBoundsOverride: videoVisible,
      );
      roundedClipTracker.afterOp(ops, drawIndex);
      final video = _videos[op.id];
      if (video?.value.isInitialized ?? false) {
        final clip = op.clip;
        if (clip == null) {
          sceneChildren.add(
            Positioned(
              left: op.x * scaleX,
              top: op.y * scaleY,
              width: op.width * scaleX,
              height: op.height * scaleY,
              child: _wrapWithPocketRoundedClips(
                ClipRect(child: _buildVideoTexture(video!, op)),
                rrects: videoRRects,
                originX: op.x,
                originY: op.y,
                scaleX: scaleX,
                scaleY: scaleY,
              ),
            ),
          );
        } else {
          // Keep the video in the same logical op order, while clipping the
          // Flutter texture to the clip rectangle and any rounded ancestor.
          sceneChildren.add(
            Positioned(
              left: clip.x * scaleX,
              top: clip.y * scaleY,
              width: clip.width * scaleX,
              height: clip.height * scaleY,
              child: _wrapWithPocketRoundedClips(
                ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      Positioned(
                        left: (op.x - clip.x) * scaleX,
                        top: (op.y - clip.y) * scaleY,
                        width: op.width * scaleX,
                        height: op.height * scaleY,
                        child: _buildVideoTexture(video!, op),
                      ),
                    ],
                  ),
                ),
                rrects: videoRRects,
                originX: clip.x,
                originY: clip.y,
                scaleX: scaleX,
                scaleY: scaleY,
              ),
            ),
          );
        }
      }
    }
    flushCanvas();
    if (surface == 0 && widget.hostSurfaceBuilder != null) {
      _lastCompositorSlots.removeWhere(
        (handle, _) => !widget.hostSurfaceResidents.contains(handle),
      );
      for (final handle in widget.hostSurfaceResidents.difference(
        mountedSurfaces,
      )) {
        final prior = _lastCompositorSlots[handle];
        final bounds = prior?.bounds ?? Rect.fromLTWH(0, 0, width, height);
        final child = widget.hostSurfaceBuilder!(
          PocketCompositorSlot(
            surfaceHandle: handle,
            bounds: bounds,
            visibleClip: Rect.zero,
            logicalViewport: Size(width, height),
            viewportScale: _projectsViewport ? math.min(scaleX, scaleY) : null,
            visible: false,
            focused: false,
            drawIndex: -1,
            preserveDisplayGeometry:
                prior?.preserveDisplayGeometry ??
                _matchesCompositorViewport(bounds.size, Size(width, height)),
          ),
        );
        if (child != null) {
          sceneChildren.add(
            Positioned(
              key: ValueKey('surface-application-$handle'),
              left: 0,
              top: 0,
              width: bounds.width * scaleX,
              height: bounds.height * scaleY,
              child: Offstage(offstage: true, child: child),
            ),
          );
        }
      }
    }
    // Backdrop shaders sample their current render target. Isolate only the
    // prefix containing glass surfaces when an application compositor surface is
    // rendered above it, so sliding child surfaces do not force a full-scene
    // saveLayer on every transition frame while preserving sibling Z-order
    // otherwise. Ordinary pages keep cached layers and incur no extra
    // saveLayer.
    final Widget renderedScene;
    final bool wrapWholeSceneInSaveLayer;
    if (!needsOpticalLayer || lastGlassSceneIndex < 0) {
      renderedScene = Stack(fit: StackFit.expand, children: sceneChildren);
      wrapWholeSceneInSaveLayer = needsOpticalLayer;
    } else if (!hasApplicationAboveGlass ||
        lastGlassSceneIndex == sceneChildren.length - 1) {
      renderedScene = Stack(fit: StackFit.expand, children: sceneChildren);
      wrapWholeSceneInSaveLayer = true;
    } else {
      final glassPrefix = sceneChildren.sublist(0, lastGlassSceneIndex + 1);
      final aboveGlass = sceneChildren.sublist(lastGlassSceneIndex + 1);
      renderedScene = Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned.fill(
            child: RepaintBoundary(
              child: ClipRect(
                clipBehavior: Clip.antiAliasWithSaveLayer,
                child: Stack(fit: StackFit.expand, children: glassPrefix),
              ),
            ),
          ),
          ...aboveGlass,
        ],
      );
      wrapWholeSceneInSaveLayer = false;
    }
    final Widget scene = surface == 0 && _semanticSnapshot.nodes.isNotEmpty
        ? PocketSemanticsOverlay(
            snapshot: _semanticSnapshot,
            scaleX: scaleX,
            scaleY: scaleY,
            sendEvent: (method, params) =>
                _controller.send(method: method, params: params),
            child: renderedScene,
          )
        : renderedScene;
    final Widget sceneClip = ClipRect(
      clipBehavior: wrapWholeSceneInSaveLayer
          ? Clip.antiAliasWithSaveLayer
          : Clip.none,
      child: scene,
    );
    // Anchor the text input overlay outside the conditional save-layer and
    // semantics wrappers while keeping it bounded by an outer viewport ClipRect,
    // so glass isolation, application surface splits, or semantics updates
    // never reparent or dismiss the active editor.
    final Widget stack = surface == 0
        ? ClipRect(
            child: Stack(
              fit: StackFit.passthrough,
              children: <Widget>[
                sceneClip,
                if (widget.inputEnabled)
                  ValueListenableBuilder<int>(
                    key: const ValueKey<String>(
                      'pocket-editor-overlay-builder',
                    ),
                    valueListenable: _editorRevision,
                    builder: (context, _, __) =>
                        _buildTextInputOverlay(scaleX: scaleX, scaleY: scaleY),
                  ),
              ],
            ),
          )
        : sceneClip;
    final gestureChild = allowHostArena
        ? RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            gestures: <Type, GestureRecognizerFactory>{
              _PocketSurfaceGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _PocketSurfaceGestureRecognizer
                  >(
                    () => _PocketSurfaceGestureRecognizer(
                      surface: surface,
                      size: size,
                      onPointer: (phase, event) => _dispatchSurfacePointer(
                        surface: surface,
                        size: size,
                        phase: phase,
                        event: event,
                      ),
                      onProbe: (pointer, localPosition, travel) =>
                          _guestGestureForPointer(
                            surface: surface,
                            localPosition: localPosition,
                            travel: travel,
                            size: size,
                          ),
                    ),
                    (_PocketSurfaceGestureRecognizer recognizer) {},
                  ),
            },
            child: stack,
          )
        : stack;
    return SizedBox(
      width: size.width,
      height: size.height,
      child: Listener(
        key: ValueKey<String>('pocket-surface-$surface'),
        behavior: HitTestBehavior.opaque,
        onPointerSignal: (event) =>
            _onSurfacePointerSignal(surface: surface, size: size, event: event),
        onPointerPanZoomStart: (event) =>
            _onSurfacePanZoomStart(surface: surface, size: size, event: event),
        onPointerPanZoomUpdate: (event) =>
            _onSurfacePanZoomUpdate(surface: surface, size: size, event: event),
        onPointerPanZoomEnd: (event) =>
            _onSurfacePanZoomEnd(surface: surface, size: size, event: event),
        onPointerDown: allowHostArena
            ? null
            : (event) => _sendPointer(
                surface: surface,
                phase: 'down',
                id: event.pointer,
                localPosition: event.localPosition,
                actualWidth: size.width,
                actualHeight: size.height,
              ),
        onPointerMove: allowHostArena
            ? null
            : (event) => _sendPointer(
                surface: surface,
                phase: 'move',
                id: event.pointer,
                localPosition: event.localPosition,
                actualWidth: size.width,
                actualHeight: size.height,
              ),
        onPointerUp: allowHostArena
            ? null
            : (event) => _sendPointer(
                surface: surface,
                phase: 'up',
                id: event.pointer,
                localPosition: event.localPosition,
                actualWidth: size.width,
                actualHeight: size.height,
              ),
        onPointerCancel: allowHostArena
            ? null
            : (event) => _sendPointer(
                surface: surface,
                phase: 'cancel',
                id: event.pointer,
                localPosition: event.localPosition,
                actualWidth: size.width,
                actualHeight: size.height,
              ),
        child: gestureChild,
      ),
    );
  }
}
