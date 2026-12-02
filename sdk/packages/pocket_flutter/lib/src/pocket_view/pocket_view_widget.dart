part of '../pocket_view.dart';

class PocketView extends StatefulWidget {
  const PocketView({
    super.key,
    this.runtime,
    this.recordingFactory,
    this.memoryLimits = const PocketMemoryLimits(),
    this.guestSecurity = const PocketGuestSecurityPolicy(),
    this.controller,
    this.active = true,
    this.inputEnabled = true,
    this.keyboardInputEnabled = false,
    this.keyboardAutofocus = false,
    this.keyboardButtonMap = const <LogicalKeyboardKey, int>{},
    this.rawTextInputEnabled = false,
    this.textLayoutCacheCapacity = 256,
    this.backgroundColor,
    this.compositorSurfaces = const {},
    this.hostSurfaceBuilder,
    this.hostSurfaceResidents = const {},
    this.workerProgram,
    this.offloadProviderFactory,
    this.viewport,
    this.viewportReferenceWidth,
    this.viewportScale,
    this.simulatedSafeArea,
    this.simulatedReservedRegions,
    this.geometryRevision = 0,
    this.compositorBounds,
    this.compositorViewport,
    this.preserveCompositorDisplayGeometry = false,
    this.tickHz = 60,
    this.fontFamilyFallback = const <String>[],
    this.onBeforeFrame,
    String? jsAsset,
    this.bytecodeAsset,
    this.bytecodeMetadataAsset = 'assets/app.bytecode.json',
    this.bytecodeBytes,
    this.bytecodeMetadata,
    this.pakAsset,
    this.jsSource,
    this.pakBytes,
    this.packageSource,
    this.runtimeDepResolver,
    this.hostBaseline,
    this.runtimeDependencies = const <String, String>{},
    this.resourceDependencies = const <String, String>{},
    this.runtimeDepVersionOverrides,
    this.forceBaselineRuntimeDepsOnly = false,
    this.auxiliaryViewport,
    this.displayGeometry,
    this.initialEvents = const <Map<String, dynamic>>[],
    this.imageResourceDecoder,
    this.loadingBuilder,
    this.onReady,
    this.onEvent,
    this.onDuplexEvent,
    this.enableDuplexPointerInput = true,
    this.onError,
    this.onPerformanceSample,
    this.showDebugFps = true,
    this.enableSceneCapture = false,
    this.vectorRenderMode = PocketVectorRenderMode.cachedPicture,
  }) : assert(
         textLayoutCacheCapacity > 0,
         'textLayoutCacheCapacity must be positive',
       ),
       assert(
         viewportReferenceWidth == null ||
             (viewportReferenceWidth > 0 &&
                 viewportReferenceWidth < double.infinity &&
                 viewportScale == null &&
                 viewport == null &&
                 runtime == null),
         'viewportReferenceWidth requires a finite positive width and a live self-owned runtime',
       ),
       assert(
         viewportScale == null ||
             (viewportScale > 0 &&
                 viewportScale < double.infinity &&
                 viewport == null &&
                 runtime == null),
         'viewportScale requires a finite positive scale and a live self-owned runtime',
       ),
       jsAsset = jsAsset ?? 'assets/app.js',
       _jsAssetWasExplicit = jsAsset != null;

  final PocketRuntime? runtime;

  /// Optional debug capture created before each fresh native guest loads.
  /// Supplying it opts into bounded recording; an injected runtime must be
  /// configured for recording by its owner instead.
  final PocketRecordingController Function()? recordingFactory;
  final PocketMemoryLimits memoryLimits;
  final PocketGuestSecurityPolicy guestSecurity;

  /// Whether this surface is eligible to advance its guest. The effective
  /// gate also requires [PocketViewController.appActive] and a resumed OS
  /// lifecycle. A false value still permits one real startup load/first frame
  /// so prewarming can finish, then parks timers, media, IME and rendering.
  final bool active;

  /// Focus gate independent from visibility: unfocused visible children may
  /// animate but cannot own an IME or pointer sequence.
  final bool inputEnabled;

  /// Enables the official button bitmask path for desktop/keyboard hosts.
  /// This is opt-in so a normal PocketView does not claim a physical gamepad
  /// provider or steal focus from its surrounding Flutter UI.
  final bool keyboardInputEnabled;

  /// Requests keyboard focus when [keyboardInputEnabled] is true. A caller
  /// that owns focus traversal can set this false and focus the PocketView via
  /// the normal Flutter traversal system.
  final bool keyboardAutofocus;

  /// Optional bindings layered over PocketView's standard desktop bindings.
  /// Values are official PocketJS BTN bit values from the pinned contract.
  final Map<LogicalKeyboardKey, int> keyboardButtonMap;

  /// Lets the guest start raw text-input sessions (`textInput.rawOpen`).
  ///
  /// While a session is open, hardware key edges reach the guest as
  /// `input.text` keyDown/keyUp (with a modifier mask) and printable text and
  /// IME composition arrive through a platform text-input client as
  /// `commit`/`composition`/`compositionEnd`. The button bitmask path is not
  /// fed while a session is open. Off by default: a normal PocketView never
  /// claims keyboard focus or the platform IME for a guest-drawn editor.
  final bool rawTextInputEnabled;

  /// Maximum number of laid-out text runs retained by this view's text layout
  /// cache (default 256). Raise it for text-heavy guests such as editors;
  /// read the counters through [PocketViewController.textLayoutCacheStats].
  /// Fixed for the lifetime of the view.
  final int textLayoutCacheCapacity;

  /// Backing color for the entire viewport, including uncovered/letterboxed
  /// regions. Set an opaque color on a standalone root surface. Null preserves
  /// transparency for embedded surfaces and compositor overlays.
  ///
  /// This is painted once beneath the scene, never inside individual retained
  /// canvas blocks, so later blocks cannot cover earlier DrawOps.
  final Color? backgroundColor;
  final Map<String, int> compositorSurfaces;
  final PocketHostSurfaceBuilder? hostSurfaceBuilder;

  /// Live handles kept offstage when absent from the parent's DrawOps.
  final Set<int> hostSurfaceResidents;
  final PocketWorkerProgram? workerProgram;

  /// Creates a trusted provider before evaluation. The runtime owns teardown.
  final PocketOffloadProvider Function()? offloadProviderFactory;

  /// Shows the fixed top-right guest tick-rate diagnostic when enabled. This is
  /// available in debug, profile and release builds; keep it false for a
  /// production surface that does not want the overlay.
  final bool showDebugFps;

  /// Adds one scene-level repaint boundary for controller PNG capture.
  ///
  /// This is false by default so ordinary PocketView instances gain no extra
  /// layer. Set it before the first build when [PocketViewController.captureScene]
  /// will be used; changing it requires remounting the view.
  final bool enableSceneCapture;

  /// Vector rendering strategy used by [PocketCanvasPainter] for [PocketVectorOp]s.
  /// Defaults to [PocketVectorRenderMode.cachedPicture].
  final PocketVectorRenderMode vectorRenderMode;
  final PocketViewController? controller;

  /// Optional logical primary viewport used when this widget creates its own
  /// FFI runtime. When omitted, the first finite LayoutBuilder constraints
  /// become the logical viewport and later constraint changes use the native
  /// live-resize ABI without recreating the guest.
  ///
  /// Injected runtimes keep their own dimensions for tests/hosts, preserving
  /// the old fixed-runtime behavior when no explicit size is supplied.
  final Size? viewport;

  /// Projects a live self-owned runtime to this logical width. Height follows
  /// the host aspect ratio. Mutually exclusive with [viewport], [viewportScale]
  /// and [runtime].
  final double? viewportReferenceWidth;

  /// Uniform host pixels per guest logical pixel for a live child surface.
  /// Use [PocketCompositorSlot.viewportScale] to inherit its parent's scale.
  /// Mutually exclusive with [viewport] and [runtime].
  final double? viewportScale;

  /// Optional simulated device safe-area insets in guest logical pixels.
  ///
  /// Used by preview/sandbox hosts (such as Pocket Studio) when projecting a
  /// target hardware profile (Dynamic Island, notch, punch-hole, macOS window)
  /// onto a desktop window that otherwise reports zero physical viewPadding.
  final EdgeInsets? simulatedSafeArea;

  /// Optional simulated occlusion/division regions in guest logical pixels.
  final List<PocketDisplayRegion>? simulatedReservedRegions;

  /// Host compositor geometry revision. This is a notification only: the
  /// child still measures its own RenderBox after layout and reports the
  /// existing display.viewport contract, rather than inheriting root insets.
  final int geometryRevision;

  /// Optional parent compositor reference for a translated full-viewport
  /// child. This stabilizes display/safe-area/occlusion coordinates during a
  /// sheet transition without changing the physical slot used for input.
  final Rect? compositorBounds;
  final Size? compositorViewport;
  final bool preserveCompositorDisplayGeometry;

  /// Fixed PocketJS core/bundle rate. This must match the `--hz` value used
  /// when [jsAsset] was compiled. The Flutter ticker may run at 60 or 120 Hz;
  /// the native runtime converts each real elapsed delta into one or more
  /// fixed guest/core ticks, so a 120-Hz bundle remains one-second accurate
  /// on a 60-Hz display.
  final int tickHz;

  /// Additional font families tried after the host system UI / monospace slot
  /// font stack, synchronized with native text measurement.
  final List<String> fontFamilyFallback;

  /// Called on the view's ticker immediately before [PocketRuntime.frame].
  /// Hosts can flush transport batches here without creating a second ticker.
  final VoidCallback? onBeforeFrame;

  /// Legacy source entry used only for an explicit source/debug host. When
  /// the default value is left untouched and no package/source override is
  /// supplied, [PocketView] loads `assets/app.qjbc` + `assets/app.pak`.
  final String jsAsset;
  final bool _jsAssetWasExplicit;

  /// Optional real QuickJS bytecode entry. When set, [jsAsset]/[jsSource]
  /// are ignored and no source fallback is attempted.
  final String? bytecodeAsset;

  /// JSON metadata emitted beside [bytecodeAsset]. It binds the asset to the
  /// linked native QuickJS ABI before native admission.
  final String? bytecodeMetadataAsset;

  /// Remote/test bytecode bytes and metadata can be supplied directly instead
  /// of loading the two Flutter assets.
  final Uint8List? bytecodeBytes;
  final String? bytecodeMetadata;

  /// Optional remotely prepared source. When supplied, [jsAsset] is not read.
  final String? jsSource;

  /// Optional PocketJS `.pak` loaded together with [jsAsset].
  ///
  /// Keeping this nullable preserves source-only hosts and injected fake
  /// runtimes; the real Solid page supplies the package explicitly.
  final String? pakAsset;

  /// Optional remotely prepared package bytes. When supplied, [pakAsset] is
  /// not read. [packageSource] is preferred for the real FFI runtime because
  /// it lets native load verified files without copying a large PAK through
  /// Dart memory.
  final Uint8List? pakBytes;

  /// Paths from [PocketPreparedPackage.source]. FfiPocketRuntime uses the
  /// optional pocket_load_files ABI; injected/older runtimes fall back to
  /// reading these two files and calling PocketRuntime.load.
  final PocketPackageSource? packageSource;

  /// Optional Layer 1-2 shared dependency resolver (implemented by `pocket_updates`).
  final PocketRuntimeDepResolver? runtimeDepResolver;

  /// Layer 3-4 host baseline identity used to gate Layer 1-2 hot updates.
  final PocketHostBaselineIdentity? hostBaseline;

  /// Explicit Layer 1 shared bytecode dependency ranges when not supplied in
  /// `packageSource` or `bytecodeMetadata`.
  final Map<String, String> runtimeDependencies;

  /// Explicit Layer 2 shared resource pack ranges.
  final Map<String, String> resourceDependencies;

  /// Optional version pins/overrides (e.g. from signed `platform-catalog`).
  final Map<String, String>? runtimeDepVersionOverrides;

  /// Forces resolution against bundled baseline dependencies only.
  final bool forceBaselineRuntimeDepsOnly;

  /// Optional logical viewport for PocketJS's second DrawList output.
  ///
  /// The native auxiliary surface must be enabled before the guest is
  /// evaluated. When omitted, the primary-only path remains unchanged.
  final Size? auxiliaryViewport;

  /// Optional UIKit ReservedRegion source. When omitted, PocketView uses the
  /// optional host channel and silently falls back to an empty region list on
  /// platforms that do not register it.
  final PocketDisplayGeometrySource? displayGeometry;

  /// Opaque host events delivered to the guest at zero elapsed time alongside
  /// initial `display.viewport` publication, before [onReady] admits the first
  /// frame. Each entry must contain a non-empty string `method` (or `name`) and
  /// an optional map `params` (or `payload`).
  final List<Map<String, dynamic>> initialEvents;

  /// Test-only override for decoding a native resource.
  @visibleForTesting
  final PocketImageResourceDecoder? imageResourceDecoder;

  /// Builds a custom loading surface from observed startup facts. It is used
  /// until the existing first-frame [onReady] gate opens. When null, PocketView
  /// stays blank until that frame; errors still render their error surface.
  final PocketLoadingBuilder? loadingBuilder;
  final ValueChanged<PocketViewController>? onReady;
  final PocketEventCallback? onEvent;
  final PocketDuplexEventCallback? onDuplexEvent;

  /// Routes pointer records through the ABI v2 numeric channel. The native
  /// owner translates the reserved pointer record into the canonical
  /// `input.pointer` path, so existing guests do not need a second JS handler.
  /// Set this to false only for hosts that intentionally reserve the duplex
  /// endpoint for another input producer.
  final bool enableDuplexPointerInput;
  final ValueChanged<Object>? onError;

  /// Receives one immutable renderer performance sample approximately every
  /// second while the view is ticking. Startup loading is excluded: the first
  /// window begins with the first ticker callback after [onReady]. The window
  /// is reset after an app lifecycle pause/resume so background time cannot
  /// become a false slow-frame gap. Hosts own any persistent history.
  final PocketPerformanceSampleCallback? onPerformanceSample;

  /// Asynchronously preloads Pocket's Liquid Glass (`liquid_glass.frag`) and
  /// progressive edge-blur (`progressive_blur.frag`) fragment programs into
  /// memory so newly opened overlays and controls bind `FragmentShader`
  /// synchronously on their very first frame without a frosted fallback flash.
  static Future<void> prewarmShaders() =>
      _PocketGlassFilterState.prewarmShaders();

  /// Whether `liquid_glass.frag` has finished asynchronous preloading on a
  /// shader-filter-capable host (Impeller).
  static bool get areShadersWarm =>
      _PocketGlassFilterState.isOpticalShaderReady;

  @override
  State<PocketView> createState() => _PocketViewState();
}
