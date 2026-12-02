part of '../pocket_view.dart';

final Expando<_PocketTextInputState> _deferredComposingTextUpdates =
    Expando<_PocketTextInputState>('pocketDeferredComposingTextUpdates');

extension _PocketViewStateTextInput on _PocketViewState {
  bool _hasActiveComposingRange(TextEditingValue value) =>
      value.composing.isValid && !value.composing.isCollapsed;
  void _syncTextController(
    TextEditingController controller,
    _PocketTextInputState state,
  ) {
    if (!state.hasExplicitTextOrSelection) {
      return;
    }
    final nextValue = state.value;
    if (controller.value == nextValue) return;
    _applyingTextInputValue = true;
    try {
      controller.value = nextValue;
    } finally {
      _applyingTextInputValue = false;
    }
  }

  String? _textInputEventId(Map<String, dynamic> params) {
    final rawId = params['id'];
    if (rawId == null) return null;
    final id = '$rawId';
    return id.isEmpty ? null : id;
  }

  String? _textInputEditingSessionFromParams(Map<String, dynamic> params) {
    final rawSession = params['editingSession'];
    if (rawSession == null) return null;
    final session = '$rawSession';
    return session.isEmpty ? null : session;
  }

  int? _textInputRevisionFromParams(
    Map<String, dynamic> params, {
    String key = 'revision',
  }) {
    final rawRevision = params[key];
    if (rawRevision is! num || !rawRevision.isFinite) return null;
    return rawRevision.toInt().clamp(0, 0x7fffffff);
  }

  int? _textInputJsRevisionFromParams(Map<String, dynamic> params) {
    return _textInputRevisionFromParams(params, key: 'jsRevision');
  }

  bool _textInputHasValueFields(Map<String, dynamic> params) {
    return params.containsKey('text') ||
        params.containsKey('selectionBase') ||
        params.containsKey('selectionExtent') ||
        params.containsKey('composingBase') ||
        params.containsKey('composingExtent');
  }

  Map<String, dynamic> _textInputNativePayload(Map<String, dynamic> payload) {
    final next = Map<String, dynamic>.from(payload)
      ..['revision'] = _textInputRevision
      ..['jsRevision'] = _textInputJsRevision
      ..['source'] = 'native';
    final session = _textInputEditingSession;
    if (session != null) next['editingSession'] = session;
    return next;
  }

  bool _isCurrentTextInput(Map<String, dynamic> params) {
    final currentId = _textInputId;
    final eventId = _textInputEventId(params);
    if (currentId == null || eventId == null || eventId != currentId) {
      return false;
    }
    final currentSession = _textInputEditingSession;
    // Once a guest supplies an editing epoch, a late event from a previous
    // overlay with the same id must not touch the active Flutter controller.
    // Legacy guests that never supplied a token remain compatible.
    return currentSession == null ||
        _textInputEditingSessionFromParams(params) == currentSession;
  }

  void _sendTextInputDismiss(String id, String reason) {
    _controller.send(
      method: 'textInput.dismiss',
      params: _textInputNativePayload(<String, dynamic>{
        'id': id,
        'reason': reason,
      }),
    );
  }

  void _dismissTextInput({required String reason, bool rebuild = true}) {
    _dismissRawTextInput(reason: reason, rebuild: rebuild);
    final id = _textInputId;
    if (id == null) return;
    _sendTextInputDismiss(id, reason);
    _closeTextInput(id: id, rebuild: rebuild);
  }

  void _onTextInputFocusChangedImpl() {
    if (_suppressTextInputFocusEvents ||
        _textInputFocusNode?.hasFocus != false) {
      return;
    }
    final id = _textInputId;
    final focusNode = _textInputFocusNode;
    if (id == null || focusNode == null) return;
    if (identical(_scheduledTextInputBlurNode, focusNode)) return;
    _scheduledTextInputBlurNode = focusNode;
    // FocusManager notifies listeners while iterating its focus set. Dispose
    // the controller/node after that notification completes; synchronous
    // disposal mutates the listener set and triggers Flutter assertions.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_scheduledTextInputBlurNode, focusNode)) {
        _scheduledTextInputBlurNode = null;
      }
      if (!mounted ||
          _textInputId != id ||
          !identical(_textInputFocusNode, focusNode) ||
          focusNode.hasFocus) {
        return;
      }
      _dismissTextInput(reason: 'blur');
    });
  }

  void _openTextInput(Map<String, dynamic> params) {
    _wakeTicker();
    final id = _textInputEventId(params);
    final rect = _textInputRectFromParams(params);
    if (id == null || rect == null) return;
    // A TextField session and a raw session never coexist.
    _dismissRawTextInput(reason: 'replaced', rebuild: false);

    final incomingSession = _textInputEditingSessionFromParams(params);
    if (_textInputId == id &&
        _textInputEditingSession != null &&
        incomingSession != _textInputEditingSession) {
      // A delayed open from an earlier guest generation is indistinguishable
      // by id alone. Ignore it until the active session has been closed.
      return;
    }

    if (_textInputId != null) {
      _dismissTextInput(reason: 'replaced', rebuild: false);
    }
    final inputState = _PocketTextInputState.fromJson(
      params,
      fallback: const TextEditingValue(),
      isOpen: true,
    );
    final controller = TextEditingController.fromValue(inputState.value);
    final focusNode = FocusNode(debugLabel: 'PocketJS textInput $id');
    controller.addListener(_onTextInputChanged);
    focusNode.addListener(_onTextInputFocusChanged);
    _textInputId = id;
    _textInputEditingSession = incomingSession;
    _textInputRevision =
        _textInputRevisionFromParams(params) ??
        _textInputRevisionFromParams(params, key: 'observedRevision') ??
        0;
    _textInputJsRevision = _textInputJsRevisionFromParams(params) ?? 0;
    _textInputRect = rect;
    _textInputClipRect = _textInputClipRectFromParams(params);
    _textInputController = controller;
    _textInputFocusNode = focusNode;
    _updateTextInputAppearance(params);
    _textInputKeyboardType = _textInputKeyboardTypeFromParams(params);
    _textInputAction = _textInputActionFromParams(params);
    _textInputObscure =
        params['obscureText'] == true || params['obscure'] == true;
    _textInputAutocorrect = params['autocorrect'] != false;
    _textInputDigitsOnly = params['digitsOnly'] == true;
    _textInputMaxLines = _textInputLineCount(
      params,
      max: true,
      fallback: _textInputKeyboardType == TextInputType.multiline ? null : 1,
    );
    _textInputMinLines = _textInputLineCount(params, max: false);
    if (_textInputObscure) {
      _textInputMaxLines = 1;
      _textInputMinLines = null;
    }
    _clampTextInputLineRange();
    _markEditorNeedsBuild();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _textInputId != id ||
          !identical(_textInputFocusNode, focusNode)) {
        return;
      }
      focusNode.requestFocus();
      // The guest keeps its text as a visible fallback until this existing
      // editor has actually been attached to the overlay tree. A successful
      // outbound `textInput.open` alone only proves that the message was sent.
      if (focusNode.context != null) {
        _controller.send(
          method: 'textInput.opened',
          params: _textInputNativePayload(<String, dynamic>{'id': id}),
        );
      }
    });
  }

  void _updateTextInput(Map<String, dynamic> params) {
    if (!_isCurrentTextInput(params)) return;
    final controller = _textInputController;
    if (controller == null) return;
    final incomingRevision = _textInputRevisionFromParams(params);
    final incomingJsRevision = _textInputJsRevisionFromParams(params);
    final source = params['source'];
    // `programmatic` is the legacy explicit override. The JS component now
    // uses `source: 'js', force: true` for the same operation so a delayed
    // native IME echo cannot overwrite a newer JS-controlled value.
    final isJsCommand =
        source == 'programmatic' || (source == 'js' && params['force'] == true);
    final hasValueFields = _textInputHasValueFields(params);
    final staleNativeValue =
        incomingRevision != null &&
        incomingRevision < _textInputRevision &&
        !isJsCommand;
    // Rect-only updates deliberately remain applicable even when they arrive
    // out of order. Only a stale command carrying text/selection/composing
    // data is stripped; its geometry and visual metadata still flow through.
    final staleJsValue =
        hasValueFields &&
        incomingJsRevision != null &&
        incomingJsRevision < _textInputJsRevision;
    final staleValue = staleNativeValue || staleJsValue;
    final valueParams = staleValue
        ? (Map<String, dynamic>.from(params)
            ..remove('text')
            ..remove('selectionBase')
            ..remove('selectionExtent')
            ..remove('composingBase')
            ..remove('composingExtent'))
        : params;
    final state = _PocketTextInputState.fromJson(
      valueParams,
      fallback: controller.value,
      isOpen: false,
    );
    final shouldDeferForComposing =
        !staleValue &&
        isJsCommand &&
        state.hasExplicitTextOrSelection &&
        _hasActiveComposingRange(controller.value) &&
        !_hasActiveComposingRange(state.value);
    if (shouldDeferForComposing) {
      if (state.value.text == controller.value.text) {
        _deferredComposingTextUpdates[controller] = null;
      } else {
        _deferredComposingTextUpdates[controller] = state;
      }
    } else {
      if (state.hasExplicitTextOrSelection && !staleValue) {
        _deferredComposingTextUpdates[controller] = null;
      }
      _syncTextController(controller, state);
    }
    if (incomingRevision != null &&
        (isJsCommand || incomingRevision >= _textInputRevision)) {
      _textInputRevision = math.max(_textInputRevision, incomingRevision);
    }
    if (incomingJsRevision != null &&
        (!staleJsValue || incomingJsRevision >= _textInputJsRevision)) {
      _textInputJsRevision = math.max(_textInputJsRevision, incomingJsRevision);
    }
    final observedRevision = _textInputRevisionFromParams(
      params,
      key: 'observedRevision',
    );
    if (observedRevision != null) {
      _textInputRevision = math.max(_textInputRevision, observedRevision);
    }
    var metadataChanged = _updateTextInputAppearance(params);
    if (params.containsKey('digitsOnly')) {
      final digitsOnly = params['digitsOnly'] == true;
      if (_textInputDigitsOnly != digitsOnly) {
        _textInputDigitsOnly = digitsOnly;
        metadataChanged = true;
      }
    }
    if (params.containsKey('keyboardType') || params.containsKey('inputType')) {
      _textInputKeyboardType = _textInputKeyboardTypeFromParams(
        params,
        fallback: _textInputKeyboardType,
      );
      metadataChanged = true;
    }
    if (params.containsKey('action') || params.containsKey('textInputAction')) {
      _textInputAction = _textInputActionFromParams(
        params,
        fallback: _textInputAction,
      );
      metadataChanged = true;
    }
    if (params.containsKey('obscureText') || params.containsKey('obscure')) {
      _textInputObscure =
          params['obscureText'] == true || params['obscure'] == true;
      metadataChanged = true;
    }
    if (params.containsKey('autocorrect')) {
      _textInputAutocorrect = params['autocorrect'] != false;
      metadataChanged = true;
    }
    if (params.containsKey('maxLines')) {
      _textInputMaxLines = _textInputLineCount(
        params,
        max: true,
        fallback: _textInputMaxLines,
      );
      metadataChanged = true;
    }
    if (params.containsKey('minLines')) {
      _textInputMinLines = _textInputLineCount(
        params,
        max: false,
        fallback: _textInputMinLines,
      );
      metadataChanged = true;
    }
    if (_textInputObscure) {
      _textInputMaxLines = 1;
      _textInputMinLines = null;
    }
    _clampTextInputLineRange();
    final rect = _textInputRectFromParams(params);
    if (rect != null) {
      _textInputRect = rect;
      metadataChanged = true;
    }
    if (params.containsKey('clip')) {
      _textInputClipRect = _textInputClipRectFromParams(params);
      metadataChanged = true;
    }
    if (metadataChanged) _markEditorNeedsBuild();
  }

  void _onTextInputChangedImpl() {
    if (_applyingTextInputValue || !mounted) return;
    final id = _textInputId;
    final controller = _textInputController;
    if (id == null || controller == null) return;
    final value = controller.value;
    final deferred = _deferredComposingTextUpdates[controller];
    if (deferred != null) {
      if (_hasActiveComposingRange(value)) {
        // A newer programmatic JS replacement is pending commit; do not emit
        // provisional preedit stamped with the newer _textInputJsRevision or it
        // will overwrite the authoritative JS state before commit.
        return;
      }
      _deferredComposingTextUpdates[controller] = null;
      _syncTextController(controller, deferred);
      _textInputRevision++;
      return;
    }
    _textInputRevision++;
    _controller.send(
      method: 'textInput.edit',
      params: _textInputNativePayload(<String, dynamic>{
        'id': id,
        'text': value.text,
        'selectionBase': value.selection.baseOffset,
        'selectionExtent': value.selection.extentOffset,
        'composingBase': value.composing.start,
        'composingExtent': value.composing.end,
      }),
    );
  }

  void _submitTextInput() {
    final id = _textInputId;
    final controller = _textInputController;
    if (id == null || controller == null) return;
    final deferred = _deferredComposingTextUpdates[controller];
    if (deferred != null) {
      _deferredComposingTextUpdates[controller] = null;
      _syncTextController(controller, deferred);
      _textInputRevision++;
    }
    final value = controller.value;
    _controller.send(
      method: 'textInput.submit',
      params: _textInputNativePayload(<String, dynamic>{
        'id': id,
        'text': value.text,
        'selectionBase': value.selection.baseOffset,
        'selectionExtent': value.selection.extentOffset,
        'composingBase': value.composing.start,
        'composingExtent': value.composing.end,
        'action': _textInputActionName(_textInputAction),
      }),
    );
    final focusNode = _textInputFocusNode;
    // EditableText is still servicing TextInputClient.performAction when
    // onSubmitted runs. Defer disposal until the frame callback so the
    // controller/focus node cannot be disposed during that platform callback.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _textInputId != id ||
          !identical(_textInputFocusNode, focusNode)) {
        return;
      }
      _closeTextInput(id: id);
    });
  }

  void _scheduleOutsideTextInputDismiss() {
    final id = _textInputId;
    if (id == null || _scheduledOutsideTextInputId == id) return;
    _scheduledOutsideTextInputId = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scheduledOutsideTextInputId == id) {
        _scheduledOutsideTextInputId = null;
      }
      if (!mounted || _textInputId != id) return;
      _dismissTextInput(reason: 'outside');
    });
    // Pointer-up normally schedules a frame, but explicitly request one so a
    // post-frame close is not stranded when the host is otherwise idle.
    WidgetsBinding.instance.scheduleFrame();
  }

  void _onTextInputTapOutside(PointerDownEvent event) {
    if (_textInputId == null) return;
    _textInputTapRegionDowns[event.pointer] = event.position;
  }

  void _onTextInputTapUpOutside(PointerUpEvent event) {
    final origin = _textInputTapRegionDowns.remove(event.pointer);
    if (origin == null || (event.position - origin).distance > kTouchSlop) {
      return;
    }
    _scheduleOutsideTextInputDismiss();
  }

  void _closeTextInput({String? id, bool rebuild = true}) {
    if (_textInputId == null || (id != null && id != _textInputId)) return;
    _wakeTicker();
    final controller = _textInputController;
    final focusNode = _textInputFocusNode;
    controller?.removeListener(_onTextInputChanged);
    focusNode?.removeListener(_onTextInputFocusChanged);
    if (identical(_scheduledTextInputBlurNode, focusNode)) {
      _scheduledTextInputBlurNode = null;
    }
    _suppressTextInputFocusEvents = true;
    focusNode?.unfocus();
    _suppressTextInputFocusEvents = false;
    if (controller != null) {
      _deferredComposingTextUpdates[controller] = null;
    }
    controller?.dispose();
    focusNode?.dispose();
    _outsideTextInputPointerOrigins.clear();
    _textInputTapRegionDowns.clear();
    _scheduledOutsideTextInputId = null;
    _textInputId = null;
    _textInputEditingSession = null;
    _textInputRevision = 0;
    _textInputJsRevision = 0;
    _textInputRect = null;
    _textInputClipRect = null;
    _textInputController = null;
    _textInputFocusNode = null;
    _textInputKeyboardType = TextInputType.text;
    _textInputAction = TextInputAction.done;
    _textInputObscure = false;
    _textInputAutocorrect = true;
    _textInputDigitsOnly = false;
    _textInputMaxLines = 1;
    _textInputMinLines = null;
    _textInputHintText = null;
    _textInputTextColor = const Color(0xff283444);
    _textInputHintColor = const Color(0xff667485);
    _textInputFillColor = Colors.white;
    _textInputBorderColor = const Color(0xff9aa5b2);
    _textInputFocusedBorderColor = const Color(0xff2676cb);
    _textInputCaretColor = null;
    _textInputBorderRadius = 8;
    _textInputFontSize = 14;
    _textInputVisualScale = 1;
    _textInputFontWeight = FontWeight.normal;
    _textInputPaddingHorizontal = 12;
    _textInputPaddingVertical = 8;
    _textInputOffsetY = 0;
    // `rebuild` used to suppress the parent setState while a caller was about
    // to apply another frame. The editor now has its own invalidation lane;
    // every mounted close must remove the overlay, including rebuild:false
    // compositor/lifecycle paths. The argument remains for call-site intent
    // and compatibility with those paths.
    if (mounted) _markEditorNeedsBuild();
  }

  void _handleGestureRegions(PocketEvent event) {
    if (event.method != 'input.gesture.regions') return;
    final rawRegions = event.params['regions'];
    if (rawRegions is! List) return;
    final next = <_PocketGestureRegion>[];
    for (final raw in rawRegions) {
      if (raw is! Map) continue;
      final region = _PocketGestureRegion.fromJson(
        Map<String, dynamic>.from(raw),
      );
      if (region != null) next.add(region);
    }
    _guestGestureRegions
      ..clear()
      ..addAll(next);
  }

  void _sendRawDismiss(String id, String reason) {
    _controller.send(
      method: 'textInput.rawDismiss',
      params: <String, dynamic>{'id': id, 'reason': reason},
    );
  }

  void _emitRawText(PocketRawTextOutput output) {
    if (_rawTextInputId == null) return;
    _sendRawText(
      () => _controller.sendTextEvent(
        kind: output.kind,
        text: output.kind == 'compositionEnd' ? null : output.text,
        selectionStart: output.kind == 'composition'
            ? output.selectionStart
            : null,
        selectionEnd: output.kind == 'composition' ? output.selectionEnd : null,
      ),
    );
  }

  void _openRawTextInput(Map<String, dynamic> params) {
    _wakeTicker();
    final id = _textInputEventId(params);
    final rect = _textInputRectFromParams(params);
    if (id == null || rect == null) return;
    if (!widget.rawTextInputEnabled || !widget.inputEnabled) {
      _sendRawDismiss(id, 'unavailable');
      return;
    }
    if (_rawTextInputId == id) {
      _updateRawTextInput(params);
      return;
    }
    _dismissRawTextInput(reason: 'replaced', rebuild: false);
    if (_textInputId != null) {
      _dismissTextInput(reason: 'replaced', rebuild: false);
    }
    _clearKeyboardButtons();
    final client = PocketRawTextClient(
      emit: _emitRawText,
      onConnectionClosed: () {
        if (_rawTextInputId == id) {
          _dismissRawTextInput(reason: 'platform');
        }
      },
    );
    _rawTextInputId = id;
    _rawTextInputRect = rect;
    _rawTextClient = client;
    client.attach();
    _keyboardFocusNode.requestFocus();
    _markEditorNeedsBuild();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _rawTextInputId != id) return;
      _syncRawTextGeometry();
      _controller.send(
        method: 'textInput.rawOpened',
        params: <String, dynamic>{'id': id},
      );
    });
  }

  void _updateRawTextInput(Map<String, dynamic> params) {
    final id = _textInputEventId(params);
    if (id == null || id != _rawTextInputId) return;
    final rect = _textInputRectFromParams(params);
    if (rect == null) return;
    _rawTextInputRect = rect;
    _markEditorNeedsBuild();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _rawTextInputId == id) _syncRawTextGeometry();
    });
  }

  /// Tells the platform where the caret is so the IME candidate window opens
  /// next to the guest's caret instead of at the view corner.
  void _syncRawTextGeometry() {
    final client = _rawTextClient;
    final rect = _rawTextInputRect;
    final anchor = _rawTextAnchorKey.currentContext?.findRenderObject();
    if (client == null || rect == null || anchor is! RenderBox) return;
    final scale = _rawTextScale;
    final caret = Rect.fromLTWH(
      rect.left * scale.width,
      rect.top * scale.height,
      rect.width * scale.width,
      rect.height * scale.height,
    );
    client.setGeometry(
      size: Size(caret.right, caret.bottom),
      transform: anchor.getTransformTo(null),
      caretRect: caret,
    );
  }

  void _dismissRawTextInput({required String reason, bool rebuild = true}) {
    final id = _rawTextInputId;
    if (id == null) return;
    _closeRawTextInput(id: id, rebuild: rebuild);
    _sendRawDismiss(id, reason);
  }

  void _closeRawTextInput({String? id, bool rebuild = true}) {
    if (_rawTextInputId == null || (id != null && id != _rawTextInputId)) {
      return;
    }
    _rawTextClient?.detach();
    _rawTextClient = null;
    _rawKeyNames.clear();
    _rawTextInputId = null;
    _rawTextInputRect = null;
    if (mounted) _markEditorNeedsBuild();
  }

  void _handleTextInputEvent(PocketEvent event) {
    switch (event.method) {
      case 'textInput.rawOpen':
        _openRawTextInput(event.params);
      case 'textInput.rawUpdate':
        _updateRawTextInput(event.params);
      case 'textInput.rawClose':
        _closeRawTextInput(id: _textInputEventId(event.params));
      case 'textInput.open':
        _openTextInput(event.params);
      case 'textInput.update':
        _updateTextInput(event.params);
      case 'textInput.close':
        final id = _textInputEventId(event.params);
        if (id != null && _isCurrentTextInput(event.params)) {
          _closeTextInput(id: id);
        }
    }
  }
}

final class _PocketTextInputState {
  const _PocketTextInputState({
    required this.value,
    required this.hasExplicitTextOrSelection,
  });

  final TextEditingValue value;
  final bool hasExplicitTextOrSelection;

  static int _textInputOffset(
    Object? value,
    int fallback,
    int textLength, {
    bool allowUnset = false,
  }) {
    final number = value is num && value.isFinite ? value.toInt() : fallback;
    if (allowUnset && number < 0) return -1;
    return number.clamp(0, textLength);
  }

  static _PocketTextInputState fromJson(
    Map<String, dynamic> params, {
    TextEditingValue? fallback,
    bool isOpen = false,
  }) {
    final effectiveFallback = fallback ?? const TextEditingValue();
    final text = params.containsKey('text')
        ? '${params['text'] ?? ''}'
        : effectiveFallback.text;
    final fallbackSelectionBase = effectiveFallback.selection.baseOffset < 0
        ? text.length
        : effectiveFallback.selection.baseOffset;
    final fallbackSelectionExtent = effectiveFallback.selection.extentOffset < 0
        ? text.length
        : effectiveFallback.selection.extentOffset;
    final selectionBase = _textInputOffset(
      params['selectionBase'],
      fallbackSelectionBase,
      text.length,
      allowUnset: true,
    );
    final selectionExtent = _textInputOffset(
      params['selectionExtent'],
      fallbackSelectionExtent,
      text.length,
      allowUnset: true,
    );
    final hasComposing =
        params.containsKey('composingBase') ||
        params.containsKey('composingExtent');
    final composingBase = _textInputOffset(
      params['composingBase'],
      effectiveFallback.composing.start,
      text.length,
      allowUnset: true,
    );
    final composingExtent = _textInputOffset(
      params['composingExtent'],
      effectiveFallback.composing.end,
      text.length,
      allowUnset: true,
    );
    final composing = hasComposing
        ? (composingBase >= 0 &&
                  composingExtent >= 0 &&
                  composingBase <= composingExtent)
              ? TextRange(start: composingBase, end: composingExtent)
              : TextRange.empty
        : (effectiveFallback.composing.start >= 0 &&
              effectiveFallback.composing.end >=
                  effectiveFallback.composing.start &&
              effectiveFallback.composing.end <= text.length)
        ? effectiveFallback.composing
        : TextRange.empty;

    final TextSelection selection;
    if (fallback != null &&
        params['selectionBase'] == null &&
        params['selectionExtent'] == null &&
        selectionBase == fallback.selection.baseOffset &&
        selectionExtent == fallback.selection.extentOffset) {
      selection = fallback.selection;
    } else {
      selection = TextSelection(
        baseOffset: selectionBase,
        extentOffset: selectionExtent,
      );
    }

    final hasExplicitTextOrSelection =
        isOpen ||
        params.containsKey('text') ||
        params.containsKey('selectionBase') ||
        params.containsKey('selectionExtent') ||
        params.containsKey('composingBase') ||
        params.containsKey('composingExtent');

    return _PocketTextInputState(
      value: TextEditingValue(
        text: text,
        selection: selection,
        composing: composing,
      ),
      hasExplicitTextOrSelection: hasExplicitTextOrSelection,
    );
  }
}
