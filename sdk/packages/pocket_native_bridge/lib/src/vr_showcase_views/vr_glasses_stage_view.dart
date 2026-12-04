part of '../vr_showcase_views.dart';

final class _VrGlassesStageController implements PocketNativeViewController {
  _VrGlassesStageController(this._state);

  final _VrGlassesStageViewState _state;

  @override
  Future<Object?> invoke(String method, Map<String, dynamic> args) =>
      _state._handleViewCommand(method, args);

  @override
  Future<void> dispose() async {
    _state._pulseTimer?.cancel();
  }
}

class _VrGlassesStageView extends StatefulWidget {
  const _VrGlassesStageView({required this.slot, required this.hostContext});

  final PocketNativeViewSlot slot;
  final PocketNativeBridgeHostContext hostContext;

  @override
  State<_VrGlassesStageView> createState() => _VrGlassesStageViewState();
}

class _VrGlassesStageViewState extends State<_VrGlassesStageView>
    with SingleTickerProviderStateMixin {
  static const List<({String title, String body})> _helpPages =
      <({String title, String body})>[
        (
          title: 'Tip 1/3 · Steer Laser Pointer',
          body: 'Slide on the Phone Touchpad to aim the VR laser cursor across controls.',
        ),
        (
          title: 'Tip 2/3 · Tap & Long-Press',
          body: 'Tap the Phone Touchpad to click the highlighted hotspot, or hold to drag.',
        ),
        (
          title: 'Tip 3/3 · Multi-Target Ownership',
          body: 'Switch between VR Glasses & AirPlay 4K, and stop safely with requestId tokens.',
        ),
      ];

  late final AnimationController _pulseController;
  late final _VrGlassesStageController _viewController =
      _VrGlassesStageController(this);
  final Map<String, dynamic> _overrides = <String, dynamic>{};
  String? _lastGuestAck;
  bool _pingBusy = false;
  bool _tapPulse = false;
  Timer? _pulseTimer;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);
    widget.hostContext.registerViewController(
      widget.slot.instanceId,
      _viewController,
    );
  }

  @override
  void didUpdateWidget(covariant _VrGlassesStageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_overrides.isNotEmpty) {
      final changedKeys = <String>[
        for (final key in _overrides.keys)
          if (widget.slot.props.containsKey(key) &&
              widget.slot.props[key] != oldWidget.slot.props[key])
            key,
      ];
      for (final key in changedKeys) {
        _overrides.remove(key);
      }
    }
    if (oldWidget.slot.instanceId != widget.slot.instanceId) {
      oldWidget.hostContext.unregisterViewController(
        oldWidget.slot.instanceId,
        _viewController,
      );
      widget.hostContext.registerViewController(
        widget.slot.instanceId,
        _viewController,
      );
    }
  }

  @override
  void dispose() {
    _pulseTimer?.cancel();
    widget.hostContext.unregisterViewController(
      widget.slot.instanceId,
      _viewController,
    );
    _pulseController.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _effectiveProps => <String, dynamic>{
    ...widget.slot.props,
    ..._overrides,
  };

  static String? _hitHotspot(double cx, double cy) {
    if (cy < 0.62 || cy > 0.92) return null;
    if (cx >= 0.04 && cx <= 0.34) return 'togglePause';
    if (cx >= 0.35 && cx <= 0.65) return 'nextProgram';
    if (cx >= 0.66 && cx <= 0.96) return 'pingGuest';
    return null;
  }

  void _flashTapPulse() {
    _pulseTimer?.cancel();
    if (!mounted) return;
    setState(() => _tapPulse = true);
    _pulseTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) {
        setState(() => _tapPulse = false);
      }
    });
  }

  Future<Object?> _handleViewCommand(
    String method,
    Map<String, dynamic> args,
  ) async {
    switch (method) {
      case 'getState':
        return _effectiveProps;
      case 'setState':
        if (mounted) {
          setState(() {
            _overrides.addAll(args);
          });
        }
        return _effectiveProps;
      case 'resetCursor':
        if (mounted) {
          setState(() {
            _overrides['cursorX'] = 0.5;
            _overrides['cursorY'] = 0.5;
          });
        }
        return _effectiveProps;
      case 'remoteTap':
        final props = _effectiveProps;
        final cx = ((props['cursorX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0);
        final cy = ((props['cursorY'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0);
        final hit = _hitHotspot(cx, cy);
        _flashTapPulse();
        if (hit == 'pingGuest') {
          widget.slot.sendEvent('stageAction', <String, dynamic>{
            'action': 'pingGuest',
            'cursorX': cx,
            'cursorY': cy,
          });
          final pingRes = await _triggerPing();
          return <String, dynamic>{'hit': 'pingGuest', ...pingRes};
        }
        if (hit != null) {
          widget.slot.sendEvent('stageAction', <String, dynamic>{
            'action': hit,
            'cursorX': cx,
            'cursorY': cy,
          });
          return <String, dynamic>{'hit': hit, 'cursorX': cx, 'cursorY': cy};
        }
        widget.slot.sendEvent('stageAction', <String, dynamic>{
          'action': 'canvasTap',
          'cursorX': cx,
          'cursorY': cy,
        });
        return <String, dynamic>{'hit': 'canvas', 'cursorX': cx, 'cursorY': cy};
      case 'pingGuest':
        return _triggerPing();
      default:
        throw PocketCapabilityException(
          'unsupported_method',
          'Unknown method "$method" on flutter.vr_glasses_stage',
        );
    }
  }

  Future<Map<String, dynamic>> _triggerPing() async {
    final props = _effectiveProps;
    final program = '${props['program'] ?? 'Orbital Horizon'}';
    widget.slot.sendEvent('pingPressed', <String, dynamic>{
      'source': PocketVrShowcaseModule.vrGlassesStageViewType,
      'program': program,
    });
    if (mounted) {
      setState(() => _pingBusy = true);
    }
    try {
      final reply = await widget.hostContext.invokeGuest(
        'vr.pingFromHost',
        <String, dynamic>{
          'source': PocketVrShowcaseModule.vrGlassesStageViewType,
          'program': program,
        },
      );
      if (mounted) {
        setState(() {
          _lastGuestAck = reply is Map
              ? '${reply['ack'] ?? reply['status'] ?? 'ACK'}'
              : '${reply ?? 'ACK'}';
        });
      }
      return <String, dynamic>{'ok': true, 'reply': reply};
    } catch (error) {
      if (mounted) {
        setState(() {
          _lastGuestAck = error is PocketCapabilityException
              ? error.code
              : 'unavailable';
        });
      }
      return <String, dynamic>{'ok': false, 'error': '$error'};
    } finally {
      if (mounted) {
        setState(() => _pingBusy = false);
      }
    }
  }

  void _emitStageAction(String action) {
    final props = _effectiveProps;
    widget.slot.sendEvent('stageAction', <String, dynamic>{
      'action': action,
      'cursorX': ((props['cursorX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      'cursorY': ((props['cursorY'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
    });
  }

  @override
  Widget build(BuildContext context) {
    final props = _effectiveProps;
    final program = '${props['program'] ?? 'Orbital Horizon'}';
    final resolution = '${props['resolution'] ?? '4K 90Hz'}';
    final paused = props['paused'] == true;
    final helpOpen = props['helpOpen'] == true;
    final helpIndex = ((props['helpPage'] as num?)?.toInt() ?? 0) % _helpPages.length;
    final bridgeGen = (props['bridgeGeneration'] as num?)?.toInt() ?? 0;
    final castState = '${props['castState'] ?? 'available'}';
    final statusText =
        '${props['statusText'] ?? (paused ? 'Paused' : 'Presenting')}';
    final cursorX = ((props['cursorX'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0);
    final cursorY = ((props['cursorY'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0);
    final cursorActive = props['cursorPressed'] == true || _tapPulse;
    final hovered = _hitHotspot(cursorX, cursorY);

    return Material(
      color: const Color(0xFF0E0922),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite ? constraints.maxWidth : 320.0;
          final height = constraints.maxHeight.isFinite ? constraints.maxHeight : 210.0;
          final dotX = cursorX * width;
          final dotY = cursorY * height;

          return AnimatedBuilder(
            animation: _pulseController,
            builder: (context, _) {
              final glow = paused ? 0.18 : 0.25 + 0.2 * _pulseController.value;
              final helpInfo = _helpPages[helpIndex < 0 ? 0 : helpIndex];
              return Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      const Color(0xFF140B34),
                      Color.lerp(
                        const Color(0xFF281063),
                        const Color(0xFF174578),
                        glow,
                      )!,
                    ],
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Padding(
                      padding: EdgeInsets.all(height < 140 ? 8 : 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Flexible(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: paused
                                        ? const Color(0x33FF6B8B)
                                        : const Color(0x3363EBB6),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '$castState · $statusText',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: paused
                                          ? const Color(0xFFFFA1B5)
                                          : const Color(0xFF63EBB6),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '$resolution · g$bridgeGen',
                                style: const TextStyle(
                                  color: Color(0xFFA799D1),
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const Expanded(child: SizedBox.shrink()),
                          Text(
                            program,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _lastGuestAck == null
                                ? 'Cursor (${cursorX.toStringAsFixed(2)}, ${cursorY.toStringAsFixed(2)})'
                                : 'Guest reply: $_lastGuestAck',
                            style: const TextStyle(
                              color: Color(0xFFBFAEE8),
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: _StageHotspotButton(
                                  label: paused ? 'Resume' : 'Pause',
                                  hovered: hovered == 'togglePause',
                                  onTap: () => _emitStageAction('togglePause'),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _StageHotspotButton(
                                  label: 'Next Scene',
                                  hovered: hovered == 'nextProgram',
                                  onTap: () => _emitStageAction('nextProgram'),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: ElevatedButton(
                                  onPressed: _pingBusy ? null : _triggerPing,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: hovered == 'pingGuest'
                                        ? const Color(0xFF63EBB6)
                                        : const Color(0xFF6B5CE7),
                                    foregroundColor: hovered == 'pingGuest'
                                        ? const Color(0xFF0E0922)
                                        : Colors.white,
                                    minimumSize: const Size(0, 32),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 6,
                                    ),
                                    textStyle: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  child: const Text(
                                    'Ping Pocket JS',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (helpOpen)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Container(
                            color: const Color(0xCC11092A),
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  helpInfo.title,
                                  style: const TextStyle(
                                    color: Color(0xFF63EBB6),
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  helpInfo.body,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      left: (dotX - (cursorActive ? 13 : 10)).clamp(
                        0.0,
                        width > 26 ? width - 26 : 0.0,
                      ),
                      top: (dotY - (cursorActive ? 13 : 10)).clamp(
                        0.0,
                        height > 26 ? height - 26 : 0.0,
                      ),
                      child: IgnorePointer(
                        child: Container(
                          width: cursorActive ? 26 : 20,
                          height: cursorActive ? 26 : 20,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: cursorActive
                                  ? const Color(0xFF93C5FD)
                                  : const Color(0xFF63EBB6),
                              width: 2,
                            ),
                            color: cursorActive
                                ? const Color(0x663B82F6)
                                : const Color(0x4463EBB6),
                          ),
                          child: Center(
                            child: Container(
                              width: 4,
                              height: 4,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _StageHotspotButton extends StatelessWidget {
  const _StageHotspotButton({
    required this.label,
    required this.hovered,
    required this.onTap,
  });

  final String label;
  final bool hovered;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: hovered ? const Color(0xFF0E0922) : Colors.white,
        backgroundColor: hovered
            ? const Color(0xFF63EBB6)
            : const Color(0x22FFFFFF),
        side: BorderSide(
          color: hovered ? const Color(0xFF63EBB6) : const Color(0x55FFFFFF),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
      ),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
