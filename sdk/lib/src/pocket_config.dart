import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pocket_flutter/pocket_flutter.dart';
import 'package:pocket_bridge/pocket_bridge.dart';
import 'pocket_distribution.dart';

/// A new provider instance is created for each verified guest generation.
typedef PocketPluginFactory =
    PocketPlugin Function(PocketViewController controller);

/// A fresh provider is owned and closed by each native guest generation.
typedef PocketOffloadProviderFactory = PocketOffloadProvider Function();

/// Package admission policy used when initializing or opening a [PocketSession].
enum PocketLaunchPolicy {
  /// Admits a verified local or cached package immediately when available and
  /// checks for signed remote updates in the background. Remote-only cold
  /// starts without a local cache still wait for signed package download.
  cacheFirst,

  /// Checks and downloads the latest signed package from the remote update
  /// source before opening when updates are configured.
  networkFirst,

  /// Admits only a verified local or embedded package without blocking on
  /// remote network requests.
  cacheOnly,
}

/// App-specific identity and admission policy, separate from the reusable host.
final class PocketAppConfig {
  const PocketAppConfig({
    required this.appId,
    this.bytecodeAsset = 'assets/app.qjbc',
    this.pakAsset = 'assets/app.pak',
    this.metadataAsset = 'assets/app.bytecode.json',
    this.manifestAsset = 'assets/guest-manifest.json',
    this.updates,
    this.downloadOnOpen = false,
    this.showFps = false,
    this.fontFamilyFallback = const <String>[],
    this.keyboardInputEnabled = false,
    this.keyboardAutofocus = false,
    this.rawTextInputEnabled = false,
    this.textLayoutCacheCapacity = 256,
    this.keyboardButtonMap = const <LogicalKeyboardKey, int>{},
    this.allowedPermissions = const {},
    this.pluginFactories = const [],
    this.defaultPluginFactories = const [],
    this.additionalCapabilities = const {},
    this.recordingFactory,
    this.diagnostics,
    this.compositorSurfaces = const {},
    this.workerHttpOrigins = const {},
    this.offloadProviderFactory,
    this.memoryLimits = const PocketMemoryLimits(),
    this.guestSecurity = const PocketGuestSecurityPolicy(),
    this.capabilityCeiling,
    this.disallowWorker = false,
    this.bootstrapMetadataJson,
    this.bootstrapManifestJson,
    this.runtimeDepResolver,
    this.hostBaseline,
    this.runtimeDepVersionOverrides,
    this.forceBaselineRuntimeDepsOnly = false,
  });

  factory PocketAppConfig.remote({
    required String appId,
    required PocketUpdateSpec updates,
    required String runtimeAbi,
    required int minBuild,
    Set<String>? capabilityCeiling,
    PocketGuestSecurityPolicy guestSecurity = const PocketGuestSecurityPolicy(),
    bool disallowWorker = true,
    PocketMemoryLimits memoryLimits = const PocketMemoryLimits(),
  }) => PocketAppConfig(
    appId: appId,
    downloadOnOpen: true,
    bytecodeAsset: '',
    pakAsset: '',
    metadataAsset: '',
    manifestAsset: '',
    bootstrapMetadataJson: jsonEncode(<String, Object?>{
      'runtimeAbi': runtimeAbi,
      'build': minBuild,
      'bindingGeneration': 0,
    }),
    bootstrapManifestJson: jsonEncode(<String, Object?>{
      'capabilities': <String, Object?>{
        'requires': const <String>[],
        'optional': capabilityCeiling?.toList() ?? const <String>[],
      },
    }),
    updates: updates,
    capabilityCeiling: capabilityCeiling == null
        ? null
        : Set<String>.unmodifiable(capabilityCeiling),
    guestSecurity: guestSecurity,
    disallowWorker: disallowWorker,
    memoryLimits: memoryLimits,
  );

  final String appId;
  final String bytecodeAsset;
  final String pakAsset;
  final String metadataAsset;
  final String manifestAsset;
  final PocketMemoryLimits memoryLimits;
  final PocketGuestSecurityPolicy guestSecurity;
  final Set<String>? capabilityCeiling;
  final bool disallowWorker;

  /// Verified bootstrap metadata fetched from a single host config document.
  /// When present, [PocketSession] uses these bytes instead of pretending that
  /// a remote file exists in `rootBundle`.
  final String? bootstrapMetadataJson;

  /// Verified guest manifest fetched from the same host config document.
  final String? bootstrapManifestJson;

  /// Signed package source used by the native System runtime's optional
  /// before-open gate, including resident/prewarmed mini-apps. When omitted,
  /// the runtime keeps the local embedded/cache path and performs no remote
  /// check.
  final PocketUpdateSpec? updates;

  /// Downloads the signed mini-app package when the runtime is opened.
  ///
  /// The local metadata and guest manifest remain the small ABI/bootstrap
  /// assets, but the executable entry and PAK must come from a verified
  /// update package. This mode therefore requires a complete [updates]
  /// configuration and has no embedded bytecode fallback.
  final bool downloadOnOpen;

  final bool showFps;

  /// Additional Flutter font families tried after the fixed PocketJS slot
  /// family. Host-native vector font metrics drive both JS line layout and
  /// Flutter glyph painting.
  final List<String> fontFamilyFallback;

  /// Registers the real Flutter keyboard as an official button input source.
  /// Explicit host policy; does not grant analog/gamepad hardware capabilities.
  final bool keyboardInputEnabled;
  final bool keyboardAutofocus;

  /// Host opt-in for guest-requested raw key/IME sessions (`textInput.rawOpen`).
  /// See docs/STUDIO_TEXT_INPUT.md. Policy stays in the guest; this only allows it.
  final bool rawTextInputEnabled;

  /// Capacity of the native text-layout cache of this app's [PocketView]
  /// (see `PocketView.textLayoutCacheCapacity`). Raise it for text-heavy apps
  /// such as code editors; the default keeps the standard behaviour.
  final int textLayoutCacheCapacity;

  /// Per-app overrides for Flutter logical keys. Values are PocketJS `BTN`
  /// bits; omitted keys keep PocketView's standard mapping.
  final Map<LogicalKeyboardKey, int> keyboardButtonMap;
  final Set<String> allowedPermissions;
  final List<PocketPluginFactory> pluginFactories;

  /// Fallback plugin factories instantiated when no explicit entry in
  /// [pluginFactories] already registers the same plugin ID or overlapping
  /// capability, and when [capabilityCeiling] permits at least one capability.
  final List<PocketPluginFactory> defaultPluginFactories;
  final Set<String> additionalCapabilities;

  /// Trusted application handles (2..63) available to SystemUI CompositorSurface.
  final Map<String, int> compositorSurfaces;

  /// Exact trusted HTTP(S) origins granted to worker HTTP nodes.
  final Set<String> workerHttpOrigins;

  /// Trusted async methods exposed through the official io.offload protocol.
  /// No provider or network permission is enabled by default.
  final PocketOffloadProviderFactory? offloadProviderFactory;

  /// Creates a bounded debug recorder before each new native guest loads.
  /// Keep the callback stable across parent rebuilds, as with plugin factories.
  final PocketRecordingController Function()? recordingFactory;

  /// Optional host-owned diagnostics collector for durable crash and session
  /// boundary log persistence.
  final PocketDiagnosticsSink? diagnostics;

  /// Optional shared Layer 1-2 dependency resolver gated to Layer 3-4 host baseline.
  final PocketRuntimeDepResolver? runtimeDepResolver;

  /// Layer 3-4 host baseline identity for filtering Layer 1-2 hot updates.
  final PocketHostBaselineIdentity? hostBaseline;

  /// Optional version pins/overrides applied during runtime dep resolution.
  final Map<String, String>? runtimeDepVersionOverrides;

  /// Forces resolution to bundled baseline dependencies only.
  final bool forceBaselineRuntimeDepsOnly;

  /// Copy this config while replacing extensions or the memory allowance.
  ///
  /// The constructor below is the single field-preserving copy boundary used
  /// by host composition and plugin attachment. Omitted lists retain their
  /// existing instances; supplied iterables are snapshotted.
  PocketAppConfig copyWith({
    Iterable<PocketPluginFactory>? pluginFactories,
    Iterable<PocketPluginFactory>? defaultPluginFactories,
    Iterable<String>? additionalCapabilities,
    PocketMemoryLimits? memoryLimits,
    PocketUpdateSpec? updates,
    PocketRecordingController Function()? recordingFactory,
    PocketDiagnosticsSink? diagnostics,
    bool? downloadOnOpen,
    Iterable<String>? fontFamilyFallback,
    bool? keyboardInputEnabled,
    bool? keyboardAutofocus,
    bool? rawTextInputEnabled,
    int? textLayoutCacheCapacity,
    Map<LogicalKeyboardKey, int>? keyboardButtonMap,
    String? bootstrapMetadataJson,
    String? bootstrapManifestJson,
    Map<String, int>? compositorSurfaces,
    PocketGuestSecurityPolicy? guestSecurity,
    Iterable<String>? capabilityCeiling,
    bool? disallowWorker,
    PocketRuntimeDepResolver? runtimeDepResolver,
    PocketHostBaselineIdentity? hostBaseline,
    Map<String, String>? runtimeDepVersionOverrides,
    bool? forceBaselineRuntimeDepsOnly,
  }) => PocketAppConfig(
    appId: appId,
    bytecodeAsset: bytecodeAsset,
    pakAsset: pakAsset,
    metadataAsset: metadataAsset,
    manifestAsset: manifestAsset,
    updates: updates ?? this.updates,
    downloadOnOpen: downloadOnOpen ?? this.downloadOnOpen,
    showFps: showFps,
    fontFamilyFallback: fontFamilyFallback == null
        ? this.fontFamilyFallback
        : List<String>.unmodifiable(fontFamilyFallback),
    keyboardInputEnabled: keyboardInputEnabled ?? this.keyboardInputEnabled,
    keyboardAutofocus: keyboardAutofocus ?? this.keyboardAutofocus,
    rawTextInputEnabled: rawTextInputEnabled ?? this.rawTextInputEnabled,
    textLayoutCacheCapacity:
        textLayoutCacheCapacity ?? this.textLayoutCacheCapacity,
    keyboardButtonMap: keyboardButtonMap ?? this.keyboardButtonMap,
    allowedPermissions: allowedPermissions,
    pluginFactories: pluginFactories == null
        ? this.pluginFactories
        : List<PocketPluginFactory>.unmodifiable(pluginFactories),
    defaultPluginFactories: defaultPluginFactories == null
        ? this.defaultPluginFactories
        : List<PocketPluginFactory>.unmodifiable(defaultPluginFactories),
    additionalCapabilities: additionalCapabilities == null
        ? this.additionalCapabilities
        : Set<String>.unmodifiable(additionalCapabilities),
    recordingFactory: recordingFactory ?? this.recordingFactory,
    diagnostics: diagnostics ?? this.diagnostics,
    compositorSurfaces: compositorSurfaces ?? this.compositorSurfaces,
    workerHttpOrigins: workerHttpOrigins,
    offloadProviderFactory: offloadProviderFactory,
    memoryLimits: memoryLimits ?? this.memoryLimits,
    guestSecurity: guestSecurity ?? this.guestSecurity,
    capabilityCeiling: capabilityCeiling == null
        ? this.capabilityCeiling
        : Set<String>.unmodifiable(capabilityCeiling),
    disallowWorker: disallowWorker ?? this.disallowWorker,
    bootstrapMetadataJson: bootstrapMetadataJson ?? this.bootstrapMetadataJson,
    bootstrapManifestJson: bootstrapManifestJson ?? this.bootstrapManifestJson,
    runtimeDepResolver: runtimeDepResolver ?? this.runtimeDepResolver,
    hostBaseline: hostBaseline ?? this.hostBaseline,
    runtimeDepVersionOverrides:
        runtimeDepVersionOverrides ?? this.runtimeDepVersionOverrides,
    forceBaselineRuntimeDepsOnly:
        forceBaselineRuntimeDepsOnly ?? this.forceBaselineRuntimeDepsOnly,
  );

  /// Attach compiled providers without changing the app's assets or policy.
  PocketAppConfig withPlugins(Iterable<PocketPluginFactory> factories) =>
      copyWith(pluginFactories: factories);

  /// Keep this remotely selected package while applying host-approved native
  /// policy. Remote data owns identity, artifacts, updates and bootstrap
  /// metadata; [policy] owns permissions, plugins, native providers and
  /// resource limits. This is the single boundary used by aggregate host
  /// configuration so consumers do not duplicate a field-by-field merge.
  PocketAppConfig withNativePolicy(PocketAppConfig policy) => PocketAppConfig(
    appId: appId,
    bytecodeAsset: bytecodeAsset,
    pakAsset: pakAsset,
    metadataAsset: metadataAsset,
    manifestAsset: manifestAsset,
    updates: updates,
    downloadOnOpen: downloadOnOpen,
    showFps: policy.showFps,
    fontFamilyFallback: policy.fontFamilyFallback,
    keyboardInputEnabled: policy.keyboardInputEnabled,
    keyboardAutofocus: policy.keyboardAutofocus,
    rawTextInputEnabled: policy.rawTextInputEnabled,
    textLayoutCacheCapacity: policy.textLayoutCacheCapacity,
    keyboardButtonMap: policy.keyboardButtonMap,
    allowedPermissions: policy.allowedPermissions,
    pluginFactories: policy.pluginFactories,
    defaultPluginFactories: policy.defaultPluginFactories.isNotEmpty
        ? policy.defaultPluginFactories
        : defaultPluginFactories,
    additionalCapabilities: policy.additionalCapabilities,
    recordingFactory: policy.recordingFactory,
    diagnostics: policy.diagnostics ?? diagnostics,
    compositorSurfaces: compositorSurfaces,
    workerHttpOrigins: policy.workerHttpOrigins,
    offloadProviderFactory: policy.offloadProviderFactory,
    memoryLimits: policy.memoryLimits,
    guestSecurity: policy.guestSecurity.isDefault
        ? guestSecurity
        : policy.guestSecurity,
    capabilityCeiling: policy.capabilityCeiling ?? capabilityCeiling,
    disallowWorker: disallowWorker || policy.disallowWorker,
    bootstrapMetadataJson: bootstrapMetadataJson,
    bootstrapManifestJson: bootstrapManifestJson,
    runtimeDepResolver: policy.runtimeDepResolver ?? runtimeDepResolver,
    hostBaseline: policy.hostBaseline ?? hostBaseline,
    runtimeDepVersionOverrides:
        policy.runtimeDepVersionOverrides ?? runtimeDepVersionOverrides,
    forceBaselineRuntimeDepsOnly:
        forceBaselineRuntimeDepsOnly || policy.forceBaselineRuntimeDepsOnly,
  );

  void validate() {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$').hasMatch(appId)) {
      throw const FormatException('Invalid Pocket application ID');
    }
    final handles = <int>{};
    for (final entry in compositorSurfaces.entries) {
      if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$').hasMatch(entry.key) ||
          entry.value < 2 ||
          entry.value > 63 ||
          !handles.add(entry.value)) {
        throw const FormatException('Invalid compositor application registry');
      }
    }
    if (updates?.configured == true || downloadOnOpen) {
      requirePocketRemoteCode('Remote package loading');
    }
    if (recordingFactory != null) requirePocketSessionRecording();
    for (final capability in additionalCapabilities) {
      if (const {
        'updates.check',
        'updates.apply',
        'updates.rollback',
      }.contains(capability)) {
        requirePocketRemoteCode('Update capability $capability');
      }
      if (capability.startsWith('diagnostics.recording.')) {
        requirePocketSessionRecording();
      }
    }
    updates?.validate();
    if (downloadOnOpen && !(updates?.configured ?? false)) {
      throw const FormatException(
        'downloadOnOpen requires a complete signed update configuration',
      );
    }
    memoryLimits.validate();
    guestSecurity.validate();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PocketAppConfig &&
          runtimeType == other.runtimeType &&
          appId == other.appId &&
          bytecodeAsset == other.bytecodeAsset &&
          pakAsset == other.pakAsset &&
          metadataAsset == other.metadataAsset &&
          manifestAsset == other.manifestAsset &&
          bootstrapMetadataJson == other.bootstrapMetadataJson &&
          bootstrapManifestJson == other.bootstrapManifestJson &&
          updates == other.updates &&
          downloadOnOpen == other.downloadOnOpen &&
          listEquals(fontFamilyFallback, other.fontFamilyFallback) &&
          memoryLimits == other.memoryLimits &&
          guestSecurity == other.guestSecurity &&
          setEquals(capabilityCeiling, other.capabilityCeiling) &&
          disallowWorker == other.disallowWorker &&
          showFps == other.showFps &&
          keyboardInputEnabled == other.keyboardInputEnabled &&
          keyboardAutofocus == other.keyboardAutofocus &&
          rawTextInputEnabled == other.rawTextInputEnabled &&
          textLayoutCacheCapacity == other.textLayoutCacheCapacity &&
          mapEquals(keyboardButtonMap, other.keyboardButtonMap) &&
          recordingFactory == other.recordingFactory &&
          diagnostics == other.diagnostics &&
          offloadProviderFactory == other.offloadProviderFactory &&
          mapEquals(compositorSurfaces, other.compositorSurfaces) &&
          setEquals(workerHttpOrigins, other.workerHttpOrigins) &&
          setEquals(allowedPermissions, other.allowedPermissions) &&
          listEquals(pluginFactories, other.pluginFactories) &&
          listEquals(defaultPluginFactories, other.defaultPluginFactories) &&
          setEquals(additionalCapabilities, other.additionalCapabilities) &&
          runtimeDepResolver == other.runtimeDepResolver &&
          hostBaseline == other.hostBaseline &&
          mapEquals(runtimeDepVersionOverrides, other.runtimeDepVersionOverrides) &&
          forceBaselineRuntimeDepsOnly == other.forceBaselineRuntimeDepsOnly;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    appId,
    bytecodeAsset,
    pakAsset,
    metadataAsset,
    manifestAsset,
    bootstrapMetadataJson,
    bootstrapManifestJson,
    updates,
    downloadOnOpen,
    Object.hashAll(fontFamilyFallback),
    memoryLimits,
    guestSecurity,
    capabilityCeiling == null
        ? null
        : Object.hashAllUnordered(capabilityCeiling!),
    disallowWorker,
    showFps,
    keyboardInputEnabled,
    keyboardAutofocus,
    rawTextInputEnabled,
    textLayoutCacheCapacity,
    Object.hashAllUnordered(
      keyboardButtonMap.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    recordingFactory,
    diagnostics,
    offloadProviderFactory,
    Object.hashAllUnordered(workerHttpOrigins),
    Object.hashAllUnordered(
      compositorSurfaces.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAllUnordered(allowedPermissions),
    Object.hashAll(pluginFactories),
    Object.hashAll(defaultPluginFactories),
    Object.hashAllUnordered(additionalCapabilities),
    runtimeDepResolver,
    hostBaseline,
    runtimeDepVersionOverrides == null
        ? null
        : Object.hashAllUnordered(
            runtimeDepVersionOverrides!.entries.map(
              (e) => Object.hash(e.key, e.value),
            ),
          ),
    forceBaselineRuntimeDepsOnly,
  ]);
}
