part of '../platform_plugin.dart';

/// Controlled orientation enum names accepted by `platform.orientation.set`.
abstract final class PocketPlatformOrientations {
  static const String portrait = 'portrait';
  static const String landscape = 'landscape';
  static const String landscapeLeft = 'landscapeLeft';
  static const String landscapeRight = 'landscapeRight';
  static const String sensorLandscape = 'sensorLandscape';
  static const String unspecified = 'unspecified';
  static const String auto = 'auto';

  static const Set<String> all = <String>{
    portrait,
    landscape,
    landscapeLeft,
    landscapeRight,
    sensorLandscape,
    unspecified,
    auto,
  };
}

/// System bar visibility modes accepted by `platform.systemUi.setMode`.
abstract final class PocketPlatformSystemUiModes {
  static const String immersiveSticky = 'immersiveSticky';
  static const String edgeToEdge = 'edgeToEdge';
  static const String manual = 'manual';

  static const Set<String> all = <String>{
    immersiveSticky,
    edgeToEdge,
    manual,
  };
}

/// Logical viewport geometry snapshot reported by the host window.
final class PocketPlatformViewport {
  const PocketPlatformViewport({
    required this.width,
    required this.height,
    this.orientation,
  });

  final double width;
  final double height;
  final String? orientation;

  bool get isValid =>
      width.isFinite && height.isFinite && width > 0 && height > 0;

  bool get isLandscape => isValid && width > height;

  bool get isPortrait => isValid && height > width;

  String get effectiveOrientation {
    final explicit = orientation;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return isLandscape
        ? PocketPlatformOrientations.landscape
        : PocketPlatformOrientations.portrait;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'width': width,
    'height': height,
    'orientation': effectiveOrientation,
  };
}

/// Display-orientation and system-bar mode service boundary.
///
/// Kept separate from [PocketPlatformUi] so existing consumers implementing
/// only system overlay style and haptics remain source-compatible.
abstract interface class PocketPlatformDisplayUi {
  Future<void> setPreferredOrientations(List<DeviceOrientation> orientations);

  Future<void> setEnabledSystemUIMode(
    SystemUiMode mode, {
    List<SystemUiOverlay>? overlays,
  });
}

/// Default Flutter [SystemChrome] implementation of [PocketPlatformDisplayUi].
final class FlutterPocketPlatformDisplayUi implements PocketPlatformDisplayUi {
  const FlutterPocketPlatformDisplayUi();

  @override
  Future<void> setPreferredOrientations(List<DeviceOrientation> orientations) =>
      SystemChrome.setPreferredOrientations(orientations);

  @override
  Future<void> setEnabledSystemUIMode(
    SystemUiMode mode, {
    List<SystemUiOverlay>? overlays,
  }) => SystemChrome.setEnabledSystemUIMode(mode, overlays: overlays);
}

enum _AxisRequirement { any, portrait, landscape }

const int _maxOrientationTimeoutMs = 10000;
const int _maxOrientationListLength = 8;

bool? _parseDisplayOptionalBool(Object? raw, String key) {
  if (raw == null) return null;
  if (raw is! bool) {
    throw PocketCapabilityException(
      'invalid_argument',
      '$key must be a boolean',
    );
  }
  return raw;
}

int _parseDisplayTimeoutMs(Object? raw, int fallback) {
  if (raw == null) return fallback;
  if (raw is! num || !raw.isFinite || raw != raw.round()) {
    throw const PocketCapabilityException(
      'invalid_argument',
      'timeoutMs must be an integer between 0 and $_maxOrientationTimeoutMs',
    );
  }
  final value = raw.toInt();
  if (value < 0 || value > _maxOrientationTimeoutMs) {
    throw const PocketCapabilityException(
      'invalid_argument',
      'timeoutMs must be an integer between 0 and $_maxOrientationTimeoutMs',
    );
  }
  return value;
}

({
  List<String> names,
  List<DeviceOrientation> deviceOrientations,
  _AxisRequirement axis,
}) _parseOrientationRequest(Map<String, dynamic> params) {
  final rawSingle = params['orientation'];
  final rawList = params['orientations'];
  if (rawSingle != null && rawList != null) {
    throw const PocketCapabilityException(
      'invalid_argument',
      'provide either orientation or orientations, not both',
    );
  }
  final names = <String>[];
  if (rawSingle != null) {
    if (rawSingle is! String ||
        !PocketPlatformOrientations.all.contains(rawSingle)) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'orientation must be one of portrait, landscape, landscapeLeft, '
            'landscapeRight, sensorLandscape, unspecified, auto',
      );
    }
    names.add(rawSingle);
  } else if (rawList != null) {
    if (rawList is! List ||
        rawList.isEmpty ||
        rawList.length > _maxOrientationListLength) {
      throw const PocketCapabilityException(
        'invalid_argument',
        'orientations must be a non-empty list of at most '
            '$_maxOrientationListLength orientation names',
      );
    }
    for (final entry in rawList) {
      if (entry is! String || !PocketPlatformOrientations.all.contains(entry)) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'orientations entries must be valid orientation names',
        );
      }
      if (!names.contains(entry)) {
        names.add(entry);
      }
    }
  } else {
    throw const PocketCapabilityException(
      'invalid_argument',
      'orientation or orientations is required unless reset is true',
    );
  }

  var hasPortrait = false;
  var hasLandscape = false;
  var hasAny = false;
  final devices = <DeviceOrientation>[];
  void addDevice(DeviceOrientation orientation) {
    if (!devices.contains(orientation)) devices.add(orientation);
  }

  for (final name in names) {
    switch (name) {
      case PocketPlatformOrientations.portrait:
        hasPortrait = true;
        addDevice(DeviceOrientation.portraitUp);
      case PocketPlatformOrientations.landscape:
      case PocketPlatformOrientations.sensorLandscape:
        hasLandscape = true;
        addDevice(DeviceOrientation.landscapeLeft);
        addDevice(DeviceOrientation.landscapeRight);
      case PocketPlatformOrientations.landscapeLeft:
        hasLandscape = true;
        addDevice(DeviceOrientation.landscapeLeft);
      case PocketPlatformOrientations.landscapeRight:
        hasLandscape = true;
        addDevice(DeviceOrientation.landscapeRight);
      case PocketPlatformOrientations.unspecified:
      case PocketPlatformOrientations.auto:
        hasAny = true;
    }
  }

  final _AxisRequirement axis;
  final List<DeviceOrientation> resolvedDevices;
  if (hasAny || (hasPortrait && hasLandscape)) {
    axis = _AxisRequirement.any;
    resolvedDevices = hasAny ? const <DeviceOrientation>[] : devices;
  } else if (hasLandscape) {
    axis = _AxisRequirement.landscape;
    resolvedDevices = devices;
  } else {
    axis = _AxisRequirement.portrait;
    resolvedDevices = devices;
  }

  return (names: names, deviceOrientations: resolvedDevices, axis: axis);
}

({
  String modeName,
  SystemUiMode mode,
  List<SystemUiOverlay>? overlays,
  List<String>? overlayNames,
}) _parseSystemUiModeRequest(Map<String, dynamic> params) {
  final rawMode = params['mode'];
  if (rawMode is! String ||
      !PocketPlatformSystemUiModes.all.contains(rawMode)) {
    throw const PocketCapabilityException(
      'invalid_argument',
      'mode must be one of immersiveSticky, edgeToEdge, manual',
    );
  }
  switch (rawMode) {
    case PocketPlatformSystemUiModes.immersiveSticky:
      return (
        modeName: rawMode,
        mode: SystemUiMode.immersiveSticky,
        overlays: null,
        overlayNames: null,
      );
    case PocketPlatformSystemUiModes.edgeToEdge:
      return (
        modeName: rawMode,
        mode: SystemUiMode.edgeToEdge,
        overlays: null,
        overlayNames: null,
      );
    case PocketPlatformSystemUiModes.manual:
      final rawOverlays = params['overlays'];
      final statusVisible = _parseDisplayOptionalBool(
        params['statusBarVisible'],
        'statusBarVisible',
      );
      final navVisible = _parseDisplayOptionalBool(
        params['navigationBarVisible'],
        'navigationBarVisible',
      );
      if (rawOverlays != null &&
          (statusVisible != null || navVisible != null)) {
        throw const PocketCapabilityException(
          'invalid_argument',
          'provide either overlays or statusBarVisible/navigationBarVisible, '
              'not both',
        );
      }
      final overlays = <SystemUiOverlay>[];
      final overlayNames = <String>[];
      if (rawOverlays != null) {
        if (rawOverlays is! List || rawOverlays.length > 4) {
          throw const PocketCapabilityException(
            'invalid_argument',
            'overlays must be a list of top/bottom/statusBar/navigationBar',
          );
        }
        for (final item in rawOverlays) {
          switch (item) {
            case 'top':
            case 'statusBar':
              if (!overlays.contains(SystemUiOverlay.top)) {
                overlays.add(SystemUiOverlay.top);
                overlayNames.add('top');
              }
            case 'bottom':
            case 'navigationBar':
              if (!overlays.contains(SystemUiOverlay.bottom)) {
                overlays.add(SystemUiOverlay.bottom);
                overlayNames.add('bottom');
              }
            default:
              throw const PocketCapabilityException(
                'invalid_argument',
                'overlays entries must be top, bottom, statusBar, or '
                    'navigationBar',
              );
          }
        }
      } else {
        if (statusVisible ?? true) {
          overlays.add(SystemUiOverlay.top);
          overlayNames.add('top');
        }
        if (navVisible ?? true) {
          overlays.add(SystemUiOverlay.bottom);
          overlayNames.add('bottom');
        }
      }
      return (
        modeName: rawMode,
        mode: SystemUiMode.manual,
        overlays: overlays,
        overlayNames: overlayNames,
      );
    default:
      throw const PocketCapabilityException(
        'invalid_argument',
        'mode must be one of immersiveSticky, edgeToEdge, manual',
      );
  }
}
