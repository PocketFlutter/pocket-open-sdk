part of '../pocket_view.dart';

extension _PocketViewStateSceneCapture on _PocketViewState {
  static ({double scale, int width, int height})? _computeBoundedCaptureTarget(
    double logicalWidth,
    double logicalHeight,
    double requestedScale, {
    required int maxWidth,
    required int maxHeight,
    required int maxPixels,
  }) {
    if (!logicalWidth.isFinite ||
        !logicalHeight.isFinite ||
        logicalWidth <= 0 ||
        logicalHeight <= 0 ||
        !requestedScale.isFinite ||
        requestedScale <= 0) {
      return null;
    }
    var pixelRatio = math.min(
      requestedScale,
      math.min(
        maxWidth / logicalWidth,
        math.min(
          maxHeight / logicalHeight,
          math.sqrt(maxPixels / (logicalWidth * logicalHeight)),
        ),
      ),
    );
    if (!pixelRatio.isFinite || pixelRatio <= 0) return null;

    // Surface/picture rasterization rounds fractional dimensions up. Shrink to
    // keep the actual allocation within all three caller-supplied bounds.
    var outputWidth = (logicalWidth * pixelRatio).ceil();
    var outputHeight = (logicalHeight * pixelRatio).ceil();
    for (
      var attempt = 0;
      attempt < 8 &&
          (outputWidth > maxWidth ||
              outputHeight > maxHeight ||
              outputWidth * outputHeight > maxPixels);
      attempt++
    ) {
      final widthScale = maxWidth / outputWidth;
      final heightScale = maxHeight / outputHeight;
      final pixelScale = math.sqrt(maxPixels / (outputWidth * outputHeight));
      pixelRatio *=
          math.min(widthScale, math.min(heightScale, pixelScale)) * 0.999999;
      outputWidth = (logicalWidth * pixelRatio).ceil();
      outputHeight = (logicalHeight * pixelRatio).ceil();
    }
    if (outputWidth <= 0 ||
        outputHeight <= 0 ||
        outputWidth > maxWidth ||
        outputHeight > maxHeight ||
        outputWidth * outputHeight > maxPixels) {
      return null;
    }
    return (scale: pixelRatio, width: outputWidth, height: outputHeight);
  }

  Future<PocketViewCapture?> _encodeCapturedImage(
    ui.Image image, {
    required int maxWidth,
    required int maxHeight,
    required int maxPixels,
    required double logicalWidth,
    required double logicalHeight,
    required double scale,
  }) async {
    if (image.width <= 0 ||
        image.height <= 0 ||
        image.width > maxWidth ||
        image.height > maxHeight ||
        image.width * image.height > maxPixels) {
      return null;
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null ||
        data.lengthInBytes == 0 ||
        data.lengthInBytes > PocketViewController.maxSceneCapturePngBytes) {
      return null;
    }
    // toByteData returns Dart-owned encoded bytes, independent from the
    // temporary engine image disposed by callers.
    final png = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (!mounted || _runtime == null || _loading || _error != null) {
      return null;
    }
    return PocketViewCapture._(
      pngBytes: png,
      width: image.width,
      height: image.height,
      logicalWidth: logicalWidth,
      logicalHeight: logicalHeight,
      scale: scale,
    );
  }

  Future<PocketViewCapture?> _capturePocketViewScene({
    required int maxWidth,
    required int maxHeight,
    required int maxPixels,
  }) async {
    if (!widget.enableSceneCapture ||
        !mounted ||
        _loading ||
        _error != null ||
        _runtime == null ||
        !_frame.width.isFinite ||
        !_frame.height.isFinite ||
        _frame.width <= 0 ||
        _frame.height <= 0) {
      return null;
    }

    // Capture only after Flutter has painted the current composed tree. This
    // also makes calls issued from onReady safe: startup has a real frame, not
    // just a newly attached runtime.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted ||
        !widget.enableSceneCapture ||
        _loading ||
        _error != null ||
        _runtime == null) {
      return null;
    }
    if (_hasUnsupportedSceneCaptureContent()) {
      throw UnsupportedError(
        'PocketView PNG capture cannot include external textures or host application surfaces',
      );
    }

    final boundaryContext = _sceneCaptureBoundaryKey.currentContext;
    if (boundaryContext == null ||
        boundaryContext.findAncestorWidgetOfExactType<Offstage>()?.offstage ==
            true) {
      return null;
    }
    final renderObject = boundaryContext.findRenderObject();
    if (renderObject is! RenderRepaintBoundary ||
        !renderObject.attached ||
        !renderObject.hasSize ||
        renderObject.size.width <= 0 ||
        renderObject.size.height <= 0 ||
        !renderObject.size.width.isFinite ||
        !renderObject.size.height.isFinite) {
      return null;
    }

    final logicalSize = renderObject.size;
    final devicePixelRatio = View.maybeOf(context)?.devicePixelRatio ?? 1.0;
    final target = _computeBoundedCaptureTarget(
      logicalSize.width,
      logicalSize.height,
      devicePixelRatio,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
    if (target == null) return null;

    ui.Image? image;
    try {
      image = await renderObject.toImage(pixelRatio: target.scale);
      return await _encodeCapturedImage(
        image,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxPixels: maxPixels,
        logicalWidth: logicalSize.width,
        logicalHeight: logicalSize.height,
        scale: target.scale,
      );
    } catch (error, stackTrace) {
      // A detach while the engine is reading back can invalidate its layer.
      // Treat that race as unavailable; surface active-view errors to callers.
      if (!mounted || _runtime == null || _isDisposed) return null;
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      image?.dispose();
    }
  }

  Future<PocketViewCapture?> _capturePocketViewOffscreenScene({
    required double scale,
    required Rect? clip,
    required int maxWidth,
    required int maxHeight,
    required int maxPixels,
  }) async {
    if (!mounted ||
        _loading ||
        _error != null ||
        _runtime == null ||
        !_frame.width.isFinite ||
        !_frame.height.isFinite ||
        _frame.width <= 0 ||
        _frame.height <= 0) {
      return null;
    }
    if (_hasUnsupportedSceneCaptureContent()) {
      throw UnsupportedError(
        'PocketView offscreen PNG capture cannot include external textures or host application surfaces',
      );
    }

    final fullBounds = Rect.fromLTWH(0, 0, _frame.width, _frame.height);
    final sourceRect = clip == null ? fullBounds : clip.intersect(fullBounds);
    if (sourceRect.isEmpty ||
        sourceRect.width <= 0 ||
        sourceRect.height <= 0) {
      return null;
    }

    final target = _computeBoundedCaptureTarget(
      sourceRect.width,
      sourceRect.height,
      scale,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      maxPixels: maxPixels,
    );
    if (target == null) return null;

    ui.Picture? picture;
    ui.Image? image;
    try {
      final outputSize = Size(
        target.width.toDouble(),
        target.height.toDouble(),
      );
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(
        recorder,
        Rect.fromLTWH(0, 0, outputSize.width, outputSize.height),
      );
      final sceneSize = Size(
        _frame.width * target.scale,
        _frame.height * target.scale,
      );
      final painter = PocketCanvasPainter(
        width: _frame.width,
        height: _frame.height,
        ops: _frame.ops,
        images: _images,
        vectors: _vectorCache.entries,
        vectorCache: _vectorCache,
        vectorRenderMode: widget.vectorRenderMode,
        meshImageLevels: _meshImageLevels,
        renderedSize: sceneSize,
        devicePixelRatio: 1.0,
        fontFamilyFallback: widget.fontFamilyFallback,
        textLayoutCache: _textLayoutCache,
      );
      canvas.save();
      canvas.clipRect(
        Rect.fromLTWH(0, 0, outputSize.width, outputSize.height),
      );
      canvas.translate(
        -sourceRect.left * target.scale,
        -sourceRect.top * target.scale,
      );
      painter.paint(canvas, sceneSize);
      canvas.restore();
      picture = recorder.endRecording();
      image = await picture.toImage(target.width, target.height);
      return await _encodeCapturedImage(
        image,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        maxPixels: maxPixels,
        logicalWidth: sourceRect.width,
        logicalHeight: sourceRect.height,
        scale: target.scale,
      );
    } catch (error, stackTrace) {
      if (!mounted || _runtime == null || _isDisposed) return null;
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      image?.dispose();
      picture?.dispose();
    }
  }

  bool _hasUnsupportedSceneCaptureContent() {
    if (_hasUnsupportedCaptureContent(
      _frame.ops,
      _frame.width,
      _frame.height,
    )) {
      return true;
    }
    final auxiliary = _auxiliaryFrame;
    return auxiliary != null &&
        _hasUnsupportedCaptureContent(
          auxiliary.ops,
          auxiliary.width,
          auxiliary.height,
        );
  }

  bool _hasUnsupportedCaptureContent(
    List<PocketOp> ops,
    double width,
    double height,
  ) {
    final viewport = Rect.fromLTWH(0, 0, width, height);
    for (final op in ops) {
      final bounds = Rect.fromLTWH(op.x, op.y, op.width, op.height);
      final clipped = op.clip == null
          ? bounds
          : bounds.intersect(
              Rect.fromLTWH(
                op.clip!.x,
                op.clip!.y,
                op.clip!.width,
                op.clip!.height,
              ),
            );
      if (clipped.intersect(viewport).isEmpty) continue;

      if (op is PocketVideoOp &&
          (_videos[op.id]?.value.isInitialized ?? false)) {
        return true;
      }
      if (op is PocketHostSurfaceOp) {
        if (op.kind == 'platformTexture') {
          final textureId = op.parameters['textureId'];
          if (textureId is int &&
              _controller._platformTextures.contains(textureId)) {
            return true;
          }
        }
        // A host surface builder may insert a platform view or external
        // texture. Without a declarative capture-safety contract, reject the
        // whole host surface rather than return a partial scene.
        if (op.kind == 'application' && widget.hostSurfaceBuilder != null) {
          return true;
        }
      }
    }
    return false;
  }

  Widget _buildContent(BuildContext context) {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            'PocketJS runtime unavailable\n$_error',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    }
    if (_loading) {
      return widget.loadingBuilder?.call(context, _startupProgress) ??
          const SizedBox.expand();
    }
    final content = _retainedSceneWidget ??= ValueListenableBuilder<int>(
      valueListenable: _sceneRevision,
      builder: (context, _, __) {
        _sceneBuildCount++;
        return LayoutBuilder(
          builder: (context, constraints) {
            // A null viewport is the live host-viewport mode. During a keyboard
            // resize Flutter rebuilds this widget before the post-frame native
            // resize has returned the new PocketFrame. Fitting the old frame into
            // the new, shorter constraints here applies a temporary contain scale
            // (and Center adds a horizontal offset), which makes the whole page
            // wobble while the IME animates. Keep the old logical frame at 1:1 and
            // clip it from the top-left until the resize frame arrives. A supplied
            // viewport remains the fixed preview mode and keeps its contain fit.
            // Injected runtimes retain their established fixed-frame preview
            // semantics. Only a self-owned runtime with no explicit viewport can
            // follow changing host constraints.
            final automaticViewport =
                widget.runtime == null &&
                widget.viewport == null &&
                !_resizeUnavailable;
            final primarySize = automaticViewport
                ? _liveCanvasSize(constraints.maxWidth)
                : _fitSurfaceSize(_frame.width, _frame.height, constraints);
            Widget placeSurface(Widget surface, Size surfaceSize) {
              if (!automaticViewport) return Center(child: surface);
              return ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  // Null OverflowBox bounds inherit the keyboard-shortened
                  // parent constraints and would compress the old frame again.
                  // Keep the logical surface at its exact frame size; ClipRect
                  // supplies the temporary viewport until native returns resize.
                  minWidth: surfaceSize.width,
                  maxWidth: surfaceSize.width,
                  minHeight: surfaceSize.height,
                  maxHeight: surfaceSize.height,
                  child: surface,
                ),
              );
            }

            final auxiliary = _auxiliaryFrame;
            if (auxiliary == null || auxiliary.ops.isEmpty) {
              return Builder(
                builder: (surfaceContext) => placeSurface(
                  _buildSurface(
                    width: _frame.width,
                    height: _frame.height,
                    ops: _frame.ops,
                    size: primarySize,
                    devicePixelRatio: View.of(surfaceContext).devicePixelRatio,
                    surface: 0,
                    allowHostArena: Scrollable.maybeOf(surfaceContext) != null,
                  ),
                  primarySize,
                ),
              );
            }
            // Auxiliary output remains the original scrollable preview layout.
            // Its vertical SingleChildScrollView intentionally gives the Column an
            // unbounded height; do not put the live-mode OverflowBox there because
            // OverflowBoxFit.max would inherit an infinite parent extent.
            final auxiliarySize = _fitSurfaceSize(
              auxiliary.width,
              auxiliary.height,
              constraints,
            );
            // The auxiliary output is an independent logical surface. Keep it
            // below the primary in a scrollable host layout so both canvases
            // remain real, fully sized DrawList targets even when their aspect
            // ratios do not fit the parent side by side.
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Builder(
                    builder: (surfaceContext) => Center(
                      child: _buildSurface(
                        width: _frame.width,
                        height: _frame.height,
                        ops: _frame.ops,
                        size: primarySize,
                        devicePixelRatio: View.of(
                          surfaceContext,
                        ).devicePixelRatio,
                        surface: 0,
                        allowHostArena:
                            Scrollable.maybeOf(surfaceContext) != null,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Builder(
                    builder: (surfaceContext) => Center(
                      child: _buildSurface(
                        width: auxiliary.width,
                        height: auxiliary.height,
                        ops: auxiliary.ops,
                        size: auxiliarySize,
                        devicePixelRatio: View.of(
                          surfaceContext,
                        ).devicePixelRatio,
                        surface: 1,
                        allowHostArena:
                            Scrollable.maybeOf(surfaceContext) != null,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (!widget.showDebugFps) return content;
    return FlutterFrameMonitor(child: content);
  }

  Size _fitSurfaceSize(
    double logicalWidth,
    double logicalHeight,
    BoxConstraints constraints,
  ) {
    if (!logicalWidth.isFinite ||
        !logicalHeight.isFinite ||
        logicalWidth <= 0 ||
        logicalHeight <= 0) {
      return Size.zero;
    }
    final maxWidth = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : logicalWidth;
    final maxHeight = constraints.maxHeight.isFinite
        ? constraints.maxHeight
        : logicalHeight;
    if (maxWidth <= 0 || maxHeight <= 0) return Size.zero;
    final scale = math.min(maxWidth / logicalWidth, maxHeight / logicalHeight);
    return Size(logicalWidth * scale, logicalHeight * scale);
  }

  BoxFit _videoBoxFit(String value) {
    return switch (value.toLowerCase()) {
      'contain' => BoxFit.contain,
      'fill' => BoxFit.fill,
      _ => BoxFit.cover,
    };
  }

  Widget _buildVideoTexture(VideoPlayerController video, PocketVideoOp op) {
    final source = video.value.size;
    final sourceWidth = source.width.isFinite && source.width > 0
        ? source.width
        : op.width;
    final sourceHeight = source.height.isFinite && source.height > 0
        ? source.height
        : op.height;
    // VideoPlayer is a Flutter Texture widget. Keep the source aspect ratio
    // explicit and let FittedBox perform cover/contain/fill inside the DrawOp
    // destination; passing a tight destination straight to VideoPlayer would
    // silently stretch the decoded media.
    return FittedBox(
      fit: _videoBoxFit(op.fit),
      alignment: Alignment.center,
      clipBehavior: Clip.hardEdge,
      child: SizedBox(
        width: sourceWidth,
        height: sourceHeight,
        child: VideoPlayer(video),
      ),
    );
  }

  Widget _buildTextInputOverlay({
    required double scaleX,
    required double scaleY,
  }) {
    _editorBuildCount++;
    _rawTextScale = Size(scaleX, scaleY);
    if (_rawTextInputId != null) {
      // Zero-size anchor at the scene origin: its transform places the IME.
      return Positioned(
        left: 0,
        top: 0,
        width: 0,
        height: 0,
        child: SizedBox.shrink(key: _rawTextAnchorKey),
      );
    }
    final textInputId = _textInputId;
    final textInputRect = _textInputRect;
    final textInputClipRect = _textInputClipRect;
    final textInputController = _textInputController;
    final textInputFocusNode = _textInputFocusNode;
    if (!widget.inputEnabled ||
        textInputId == null ||
        textInputRect == null ||
        textInputController == null ||
        textInputFocusNode == null) {
      return const SizedBox.shrink();
    }
    final viewportScale = _projectsViewport ? math.min(scaleX, scaleY) : 1.0;
    final appearanceScale = viewportScale * _textInputVisualScale;
    final singleLine =
        _textInputMaxLines == 1 &&
        _textInputKeyboardType != TextInputType.multiline;
    final fontSize = _textInputFontSize * appearanceScale;
    final paddingVertical = _textInputPaddingVertical * appearanceScale;
    final textOffsetY = singleLine
        ? math.min(_textInputPaddingVertical, _textInputOffsetY) *
              appearanceScale
        : 0.0;
    // Use the same typeface as PocketCanvasPainter and align both the native
    // hint and editor from the first line's content origin. The guest paints
    // each em box separately, so distribute the additional leading evenly.
    final textStyle =
        pocketTextStyleForSlot(
          slot: null,
          fontSize: fontSize,
          color: _textInputTextColor,
          fontFamilyFallback: widget.fontFamilyFallback,
          height: singleLine ? 1.0 : _textInputLineHeight(),
        ).copyWith(
          inherit: false,
          textBaseline: TextBaseline.alphabetic,
          fontWeight: _textInputFontWeight,
          letterSpacing: 0.0,
          leadingDistribution: TextLeadingDistribution.even,
        );
    final textInputField = Material(
      type: MaterialType.transparency,
      child: TextField(
        key: ValueKey<String>('pocket-text-input-$textInputId'),
        controller: textInputController,
        focusNode: textInputFocusNode,
        keyboardType: _textInputKeyboardType,
        inputFormatters: _textInputDigitsOnly
            ? [FilteringTextInputFormatter.digitsOnly]
            : null,
        textInputAction: _textInputAction,
        obscureText: _textInputObscure,
        autocorrect: _textInputAutocorrect,
        enableSuggestions: !_textInputObscure,
        maxLines: _textInputMaxLines,
        minLines: _textInputMinLines,
        textAlignVertical: TextAlignVertical.top,
        scrollPadding: EdgeInsets.zero,
        onEditingComplete: () {},
        onSubmitted: (_) => _submitTextInput(),
        // A down-outside callback would close the overlay before the
        // surrounding Pocket surface can deliver its matching up edge.
        // Keep down as a no-op and dismiss after the complete tap.
        onTapOutside: _onTextInputTapOutside,
        onTapUpOutside: _onTextInputTapUpOutside,
        style: textStyle,
        cursorColor:
            _textInputCaretColor ??
            (_textInputFocusedBorderColor.a == 0
                ? _textInputTextColor
                : _textInputFocusedBorderColor),
        cursorWidth: 2 * appearanceScale,
        decoration: InputDecoration(
          isDense: true,
          // A multiline field starts at the field's padding edge, regardless
          // of how many lines it currently contains or can display.
          isCollapsed: !singleLine || textOffsetY > 0,
          filled: _textInputFillColor.a != 0,
          fillColor: _textInputFillColor,
          hintText: _textInputHintText,
          hintStyle: textStyle.copyWith(color: _textInputHintColor),
          contentPadding: EdgeInsets.fromLTRB(
            _textInputPaddingHorizontal * appearanceScale,
            paddingVertical + textOffsetY,
            _textInputPaddingHorizontal * appearanceScale,
            paddingVertical - textOffsetY,
          ),
          border: OutlineInputBorder(
            // Material 3 adds OutlineInputBorder.gapPadding to the
            // horizontal origin even without a floating label.
            gapPadding: 0,
            borderRadius: BorderRadius.circular(
              _textInputBorderRadius * appearanceScale,
            ),
            borderSide: BorderSide(
              color: _textInputBorderColor,
              width: appearanceScale,
            ),
          ),
          enabledBorder: OutlineInputBorder(
            gapPadding: 0,
            borderRadius: BorderRadius.circular(
              _textInputBorderRadius * appearanceScale,
            ),
            borderSide: BorderSide(
              color: _textInputBorderColor,
              width: appearanceScale,
            ),
          ),
          focusedBorder: OutlineInputBorder(
            gapPadding: 0,
            borderRadius: BorderRadius.circular(
              _textInputBorderRadius * appearanceScale,
            ),
            borderSide: BorderSide(
              color: _textInputFocusedBorderColor,
              width: appearanceScale,
            ),
          ),
        ),
      ),
    );
    // Keep the TextField in one stable Element tree even when the page scrolls
    // it outside the viewport. Only the editor ValueListenableBuilder above
    // rebuilds this branch; value-only IME edits never reach it.
    final overlayBounds = textInputClipRect ?? textInputRect;
    return Positioned(
      key: ValueKey<String>('pocket-text-overlay-$textInputId'),
      left: overlayBounds.left * scaleX,
      top: overlayBounds.top * scaleY,
      width: overlayBounds.width * scaleX,
      height: overlayBounds.height * scaleY,
      // PocketCanvasPainter renders every text run with TextScaler.noScaling.
      // Match that unscaled typography inside the TextField overlay so Android
      // / iOS system text scaling never enlarges text upon focus.
      child: MediaQuery.withNoTextScaling(
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Positioned(
                left: (textInputRect.left - overlayBounds.left) * scaleX,
                top: (textInputRect.top - overlayBounds.top) * scaleY,
                width: textInputRect.width * scaleX,
                height: textInputRect.height * scaleY,
                child: textInputField,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSurface({
    required double width,
    required double height,
    required List<PocketOp> ops,
    required Size size,
    required double devicePixelRatio,
    required int surface,
    required bool allowHostArena,
  }) {
    final stopwatch = _performanceCollectionEnabled
        ? (Stopwatch()..start())
        : null;
    try {
      return developer.Timeline.timeSync(
        'pocket.build',
        () => _buildSurfaceBody(
          width: width,
          height: height,
          ops: ops,
          size: size,
          devicePixelRatio: devicePixelRatio,
          surface: surface,
          allowHostArena: allowHostArena,
        ),
      );
    } finally {
      if (stopwatch != null) {
        stopwatch.stop();
        _currentFrameBuildMicroseconds += stopwatch.elapsedMicroseconds;
        _hasCurrentFrameBuild = true;
        _scheduleFrameStageFlush();
      }
    }
  }
}
