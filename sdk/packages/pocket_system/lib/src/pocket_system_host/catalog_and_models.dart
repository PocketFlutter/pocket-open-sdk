part of '../pocket_system_host.dart';

const Duration _platformRequestTimeout = Duration(seconds: 30);
const Duration _nativeBackRequestTimeout = Duration(milliseconds: 600);
const String _nativeBackRequestEvent = 'platform.back.request';
const String _nativeBackResponseEvent = 'platform.back.response';
const String _nativeBackGestureEvent = 'platform.back.gesture';
const String _nativeBackGestureResponseEvent = 'platform.back.gesture.response';
const String _nativeBackGestureReadyEvent = 'platform.back.gesture.ready';
const String _nativeBackGestureForwardEvent = 'platform.back.gesture.forward';

String _runtimeFailureCode(Object error, {String fallback = 'runtime_failed'}) {
  if (error is PocketCapabilityException) return error.code;
  final message = error.toString().toLowerCase();
  if (message.contains('memory_limits.') ||
      message.contains('out of memory') ||
      message.contains('allocation failed')) {
    return 'memory_limit_exceeded';
  }
  return fallback;
}

const int _maxPendingPlatformRequests = 64;
const String _systemInstanceId = 'system-ui';
const String _compositorSurfacesCapability = 'ui.compositor-surfaces';
const String _platformImagesCaptureCapability = 'platform.images.capture';
const String _platformImagesReadCapability = 'platform.images.read';
const String _platformImagesListCapability = 'platform.images.list';
const String _platformImagesRemoveCapability = 'platform.images.remove';
const int _maxPlatformImageWidth = PocketImageStore.maxWidth;
const int _maxPlatformImageHeight = PocketImageStore.maxHeight;
const int _maxPlatformImagePixels =
    _maxPlatformImageWidth * _maxPlatformImageHeight;
const List<String> _platformImageCapabilities = <String>[
  _platformImagesCaptureCapability,
  _platformImagesReadCapability,
  _platformImagesListCapability,
  _platformImagesRemoveCapability,
];
final RegExp _storageNamespacePattern = RegExp(
  r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
);

const List<String> _platformRequestCapabilities = <String>[
  'platform.apps.list',
  'platform.apps.open',
  'platform.apps.cancel',
  'platform.apps.return',
  'platform.apps.prewarm',
  'platform.apps.update.status',
  'platform.apps.update.prepare',
  'platform.storage.get',
  'platform.storage.set',
  'platform.storage.remove',
  'platform.storage.keys',
  'platform.storage.batch',
  'platform.messages.send',
  'platform.messages.receive',
];

const List<String> _systemRequestCapabilities = <String>[
  'system.container.close',
  'system.catalog.platformCommit',
  'system.runtime.configure',
  'system.runtime.create',
  'system.runtime.prepareOpen',
  'system.runtime.renewPermit',
  'system.runtime.revoke',
  'system.runtime.appUpdateStatus',
  'system.runtime.appUpdatePrepare',
  'system.runtime.awaitFirstFrame',
  'system.runtime.setViewport',
  'system.runtime.destroy',
  'system.runtime.post',
  'system.runtime.respond',
  'system.storage.get',
  'system.storage.set',
  'system.storage.remove',
  'system.storage.keys',
  'system.storage.batch',
  'system.open.session.set',
  'system.open.session.clear',
  'system.open.osPermission.inspect',
  'system.open.osPermission.report',
];

typedef PocketSystemHostCatalogLoader =
    Future<PocketSystemHostCatalog?> Function(String? rootPayloadSha256);

typedef PocketSystemHostSystemUIApprover =
    PocketAppConfig Function(PocketAppConfig config);

typedef PocketSystemHostApplicationApprover =
    PocketAppConfig Function(String appId, PocketAppConfig config);

typedef PocketSystemHostApplicationCatalogLoader =
    Future<PocketBundledApplicationCatalog> Function();

typedef PocketSystemHostSystemUIBuilder =
    PocketAppConfig Function(PocketBundledApplicationCatalog catalog);

typedef PocketSystemHostApplicationsBuilder =
    Map<String, PocketAppConfig> Function(
      PocketBundledApplicationCatalog catalog,
    );

typedef PocketSystemHostAppBuilder =
    Widget Function(BuildContext context, Widget child);

/// A verified, native-approved catalog selected for one signed root payload.
/// The loader must return a catalog whose [rootPayloadSha256] matches the
/// mounted root generation before the host installs its child registry.
final class PocketSystemHostCatalog {
  const PocketSystemHostCatalog({
    required this.systemUI,
    required this.applications,
    required this.rootPayloadSha256,
  });

  final PocketAppConfig systemUI;
  final Map<String, PocketAppConfig> applications;
  final String? rootPayloadSha256;
}

/// Host-originated launch intent delivered to the trusted SystemUI.
@immutable
final class PocketSystemLaunchRequest {
  const PocketSystemLaunchRequest({
    required this.appId,
    this.arguments,
    this.presentationStyle,
    this.closeContainerWhenEmpty = true,
  });

  final String appId;
  final Object? arguments;
  final String? presentationStyle;
  final bool closeContainerWhenEmpty;

  Map<String, dynamic> toEventParams() => <String, dynamic>{
    'appId': appId,
    if (arguments != null) 'arguments': arguments,
    if (presentationStyle != null) 'presentationStyle': presentationStyle,
    'closeContainerWhenEmpty': closeContainerWhenEmpty,
  };

  void validate({
    String? systemUIAppId,
    Map<String, PocketAppConfig>? applications,
  }) {
    if (appId.trim().isEmpty) {
      throw ArgumentError.value(
        appId,
        'appId',
        'must be a non-empty application ID',
      );
    }
    if (systemUIAppId != null && appId == systemUIAppId) {
      throw ArgumentError.value(
        appId,
        'appId',
        'must target a child application, not SystemUI',
      );
    }
    if (applications != null && !applications.containsKey(appId)) {
      throw ArgumentError.value(
        appId,
        'appId',
        'must be present in the trusted applications map',
      );
    }
    if (presentationStyle != null && presentationStyle!.trim().isEmpty) {
      throw ArgumentError.value(
        presentationStyle,
        'presentationStyle',
        'must be a non-empty string when provided',
      );
    }
    if (arguments != null) {
      final String encoded;
      try {
        encoded = jsonEncode(arguments);
      } on Object catch (error) {
        throw ArgumentError.value(
          arguments,
          'arguments',
          'must be JSON-encodable: $error',
        );
      }
      if (utf8.encode(encoded).length > 65536) {
        throw ArgumentError.value(
          arguments,
          'arguments',
          'encoded launch arguments must not exceed 65536 UTF-8 bytes',
        );
      }
    }
  }
}

/// Optional launch result delivered when the SystemUI closes the host container.
@immutable
final class PocketSystemLaunchResult {
  const PocketSystemLaunchResult({
    required this.appId,
    required this.cancelled,
    this.value,
    this.reason,
  });

  final String appId;
  final bool cancelled;
  final Object? value;
  final String? reason;
}

final class _SystemHostLoadResult<T> {
  const _SystemHostLoadResult(this.value, this.error);

  final T? value;
  final Object? error;
}

final class _SystemHostBootstrap {
  const _SystemHostBootstrap({required this.host, required this.catalog});

  final _SystemHostLoadResult<PocketHostConfig?> host;
  final _SystemHostLoadResult<PocketBundledApplicationCatalog> catalog;
}

final class _BundledCatalogAssetSource {
  _BundledCatalogAssetSource({
    required this.catalogAsset,
    required this.assetPrefix,
    required this.firstCompositorHandle,
    required this.lastCompositorHandle,
    required this.bundle,
    required Set<String> reservedAppIds,
  }) : reservedAppIds = Set<String>.unmodifiable(reservedAppIds);

  final String catalogAsset;
  final String assetPrefix;
  final int firstCompositorHandle;
  final int lastCompositorHandle;
  final AssetBundle? bundle;
  final Set<String> reservedAppIds;

  Future<PocketBundledApplicationCatalog> load() =>
      PocketBundledApplicationCatalog.loadFromBundle(
        catalogAsset,
        bundle: bundle,
        assetPrefix: assetPrefix,
        firstCompositorHandle: firstCompositorHandle,
        lastCompositorHandle: lastCompositorHandle,
        reservedAppIds: reservedAppIds,
      );

  @override
  bool operator ==(Object other) =>
      other is _BundledCatalogAssetSource &&
      catalogAsset == other.catalogAsset &&
      assetPrefix == other.assetPrefix &&
      firstCompositorHandle == other.firstCompositorHandle &&
      lastCompositorHandle == other.lastCompositorHandle &&
      identical(bundle, other.bundle) &&
      reservedAppIds.length == other.reservedAppIds.length &&
      reservedAppIds.containsAll(other.reservedAppIds);

  @override
  int get hashCode => Object.hash(
    catalogAsset,
    assetPrefix,
    firstCompositorHandle,
    lastCompositorHandle,
    identityHashCode(bundle),
    Object.hashAll(reservedAppIds.toList()..sort()),
  );
}

/// Generic Material app shell for a trusted Pocket System host.
///
/// Consumers supply their own catalog loader and native config builders. This
/// widget owns only bootstrap/error presentation and the local-versus-signed
/// host selection; it introduces no application IDs or capability policy.

final class _PendingSystemHostCatalog {
  const _PendingSystemHostCatalog({
    required this.generation,
    required this.catalog,
  });

  final int generation;
  final PocketSystemHostCatalog catalog;
}

/// Flutter's thin runtime surface for a trusted SystemUI and guest apps.
///
/// The consuming application owns the root MaterialApp. SystemUI emits child
/// surfaces into its ordinary DrawOps tree; this widget resolves those slots
/// to independent resident Pocket sessions.
