part of '../vr_showcase_views.dart';

class _VrTouchpadView extends StatefulWidget {
  const _VrTouchpadView({required this.slot});

  final PocketNativeViewSlot slot;

  @override
  State<_VrTouchpadView> createState() => _VrTouchpadViewState();
}

class _VrTouchpadViewState extends State<_VrTouchpadView> {
  int _sequence = 0;
  String _gestureLabel = 'READY';

  Color _parseHexColor(Object? raw, Color fallback) {
    if (raw is! String) return fallback;
    final hex = raw.trim().replaceFirst('#', '');
    if (hex.length != 6 && hex.length != 8) return fallback;
    final parsed = int.tryParse(hex, radix: 16);
    if (parsed == null) return fallback;
    return Color(hex.length == 6 ? (0xFF000000 | parsed) : parsed);
  }

  List<Map<String, String>> _actionsFromProps(Map<String, dynamic> props) {
    final raw = props['actions'];
    if (raw is List && raw.isNotEmpty) {
      return <Map<String, String>>[
        for (final item in raw)
          if (item is Map && item['id'] is String)
            <String, String>{
              'id': item['id'] as String,
              'label': '${item['label'] ?? item['id']}',
            },
      ];
    }
    final paused = props['paused'] == true;
    final helpOpen = props['helpOpen'] == true;
    return <Map<String, String>>[
      <String, String>{
        'id': paused ? 'resume' : 'pause',
        'label': paused ? 'Resume' : 'Pause',
      },
      const <String, String>{'id': 'recenter', 'label': 'Recenter'},
      const <String, String>{'id': 'help', 'label': 'Help'},
      if (helpOpen)
        const <String, String>{'id': 'helpNext', 'label': 'Next Tip'},
      const <String, String>{'id': 'end', 'label': 'End'},
    ];
  }

  void _emitTouch(
    String action, {
    double deltaX = 0,
    double deltaY = 0,
    String? phase,
  }) {
    widget.slot.sendEvent('touch', <String, dynamic>{
      'action': action,
      'deltaX': deltaX,
      'deltaY': deltaY,
      if (phase != null) 'phase': phase,
      'pointerId': 1,
      'sequenceId': _sequence,
    });
  }

  @override
  Widget build(BuildContext context) {
    final props = widget.slot.props;
    final paused = props['paused'] == true;
    final connected = props['connected'] != false;
    final helpOpen = props['helpOpen'] == true;
    final title = '${props['title'] ?? (paused ? 'Tap to Resume' : 'Touchpad')}';
    final subtitle =
        '${props['subtitle'] ?? (paused ? 'Session paused' : 'Slide to move glasses cursor')}';
    final hint = '${props['hint'] ?? 'Lift to pause · Tap to click'}';
    final statusText =
        '${props['statusText'] ?? (connected ? (paused ? 'Paused' : 'Connected') : 'Disconnected')}';
    final sensitivity = ((props['sensitivity'] as num?)?.toDouble() ?? 1.0)
        .clamp(0.3, 3.0);
    final accent = _parseHexColor(
      props['accentHex'],
      const Color(0xFF6B76F1),
    );
    final actions = _actionsFromProps(props);

    return Material(
      color: const Color(0xFF140630),
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: paused
                          ? const Color(0xFFFFA1B5)
                          : const Color(0xFF63EBB6),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '$_gestureLabel · ${sensitivity.toStringAsFixed(1)}x',
                  style: const TextStyle(
                    color: Color(0xFFC5AEDF),
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (helpOpen) ...<Widget>[
                  const SizedBox(width: 6),
                  const Icon(
                    Icons.help_outline,
                    size: 16,
                    color: Colors.white70,
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  _sequence++;
                  setState(() => _gestureLabel = 'SLIDING');
                  _emitTouch('down');
                },
                onPanUpdate: (details) {
                  _emitTouch(
                    'move',
                    deltaX: details.delta.dx * sensitivity,
                    deltaY: details.delta.dy * sensitivity,
                  );
                },
                onPanEnd: (_) {
                  setState(() => _gestureLabel = 'READY');
                  _emitTouch('up');
                },
                onPanCancel: () {
                  setState(() => _gestureLabel = 'READY');
                  _emitTouch('cancel');
                },
                onLongPressStart: (_) {
                  _sequence++;
                  setState(() => _gestureLabel = 'LONG-PRESS');
                  _emitTouch('longPress', phase: 'down');
                },
                onLongPressEnd: (_) {
                  setState(() => _gestureLabel = 'READY');
                  _emitTouch('longPress', phase: 'up');
                },
                onTap: () {
                  _sequence++;
                  _emitTouch('tap');
                },
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: accent.withValues(alpha: 0.65)),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: <Color>[Color(0xFF290866), Color(0xFF19123F)],
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        hint,
                        style: const TextStyle(
                          color: Color(0xFFC5AEDF),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                for (final action in actions)
                  OutlinedButton(
                    onPressed: () {
                      widget.slot.sendEvent('control', <String, dynamic>{
                        'action': action['id'],
                      });
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: accent.withValues(alpha: 0.5)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      minimumSize: const Size(0, 30),
                    ),
                    child: Text(
                      action['label']!,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
