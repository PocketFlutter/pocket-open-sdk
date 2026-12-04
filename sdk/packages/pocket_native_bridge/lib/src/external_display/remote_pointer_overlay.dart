part of '../external_display.dart';

/// Tracks the active [PocketRemotePointerController] rendered above routes
/// during external-display presentation.
final class PocketRemotePointerOverlayRegistry extends ChangeNotifier {
  PocketRemotePointerOverlayRegistry._();

  static final PocketRemotePointerOverlayRegistry instance =
      PocketRemotePointerOverlayRegistry._();

  PocketRemotePointerController? _controller;

  PocketRemotePointerController? get controller => _controller;

  void attach(PocketRemotePointerController controller) {
    if (identical(_controller, controller)) return;
    _controller?.reset();
    _controller = controller;
    notifyListeners();
  }

  void detach(PocketRemotePointerController controller) {
    if (!identical(_controller, controller)) return;
    controller.reset();
    _controller = null;
    notifyListeners();
  }
}

/// Renders an app-wide non-intercepting remote laser pointer above app routes
/// and syncs viewport geometry for [PocketRemotePointerController] pointer dispatch.
class PocketRemotePointerOverlayHost extends StatefulWidget {
  const PocketRemotePointerOverlayHost({required this.child, super.key});

  final Widget child;

  @override
  State<PocketRemotePointerOverlayHost> createState() =>
      _PocketRemotePointerOverlayHostState();
}

class _PocketRemotePointerOverlayHostState
    extends State<PocketRemotePointerOverlayHost> {
  final GlobalKey _stackKey = GlobalKey();
  PocketRemotePointerController? _controller;
  Size? _lastViewport;
  Offset? _lastOrigin;
  bool _geometryScheduled = false;

  @override
  void initState() {
    super.initState();
    PocketRemotePointerOverlayRegistry.instance.addListener(
      _handleRegistryChanged,
    );
    _setController(PocketRemotePointerOverlayRegistry.instance.controller);
  }

  @override
  void dispose() {
    PocketRemotePointerOverlayRegistry.instance.removeListener(
      _handleRegistryChanged,
    );
    _controller?.removeListener(_handleControllerChanged);
    super.dispose();
  }

  void _handleRegistryChanged() {
    _setController(PocketRemotePointerOverlayRegistry.instance.controller);
  }

  void _setController(PocketRemotePointerController? next) {
    if (identical(_controller, next)) return;
    _controller?.removeListener(_handleControllerChanged);
    _controller = next;
    _lastViewport = null;
    _lastOrigin = null;
    _geometryScheduled = false;
    _controller?.addListener(_handleControllerChanged);
    if (mounted) setState(() {});
  }

  void _handleControllerChanged() {
    if (mounted) setState(() {});
  }

  void _scheduleGeometrySync(
    PocketRemotePointerController controller,
    Size viewport,
  ) {
    if (_geometryScheduled) return;
    _geometryScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _geometryScheduled = false;
      if (!mounted || !identical(_controller, controller)) return;
      final renderObject = _stackKey.currentContext?.findRenderObject();
      if (renderObject is RenderBox && renderObject.hasSize) {
        final origin = renderObject.localToGlobal(Offset.zero);
        _lastViewport = viewport;
        _lastOrigin = origin;
        controller.updateViewportGeometry(renderObject.size, origin);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        if (controller != null &&
            viewport.width.isFinite &&
            viewport.height.isFinite) {
          final renderObject = _stackKey.currentContext?.findRenderObject();
          final measuredOrigin =
              renderObject is RenderBox && renderObject.hasSize
              ? renderObject.localToGlobal(Offset.zero)
              : null;
          if (_lastViewport != viewport ||
              (measuredOrigin != null && measuredOrigin != _lastOrigin)) {
            _scheduleGeometrySync(controller, viewport);
          }
        }

        final pos = controller?.localPosition ?? Offset.zero;
        final showPointer = controller != null && controller.cursorActive;
        final pressed = controller?.isPressed ?? false;

        return Stack(
          key: _stackKey,
          fit: StackFit.expand,
          children: <Widget>[
            widget.child,
            if (showPointer)
              Positioned(
                left: pos.dx - (pressed ? 14 : 11),
                top: pos.dy - (pressed ? 14 : 11),
                child: IgnorePointer(
                  child: Container(
                    width: pressed ? 28 : 22,
                    height: pressed ? 28 : 22,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pressed
                          ? const Color(0x663B82F6)
                          : const Color(0x4463EBB6),
                      border: Border.all(
                        color: pressed
                            ? const Color(0xFF93C5FD)
                            : const Color(0xFF63EBB6),
                        width: 2.2,
                      ),
                    ),
                    child: Center(
                      child: Container(
                        width: 5,
                        height: 5,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFFFFFFFF),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
