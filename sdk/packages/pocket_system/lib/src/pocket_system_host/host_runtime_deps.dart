part of '../pocket_system_host.dart';

extension _PocketSystemHostRuntimeDeps on _PocketSystemHostState {
  static const Set<String> _coreHostCapabilities = <String>{
    'platform.apps.cancel',
    'platform.apps.list',
    'platform.apps.open',
    'platform.apps.prewarm',
    'platform.apps.return',
    'platform.apps.update.prepare',
    'platform.apps.update.status',
    'platform.messages.receive',
    'platform.messages.send',
    'platform.storage.batch',
    'platform.storage.get',
    'platform.storage.keys',
    'platform.storage.remove',
    'platform.storage.set',
    'runtime.offload',
    'runtime.worker',
    'text.layout.native',
  };

  PocketHostBaselineIdentity _resolveHostBaselineIdentity(
    PocketAppConfig appConfig,
  ) {
    final explicit = widget.hostBaseline;
    if (explicit != null) return explicit;
    final caps = <String>{
      ..._coreHostCapabilities,
      ...appConfig.additionalCapabilities,
      if (widget.openPlatform != null) widget.openPlatform!.capability,
      'system.catalog.platformCommit',
      'system.container.close',
      'system.open.osPermission.inspect',
      'system.open.osPermission.report',
      'system.open.session.clear',
      'system.open.session.set',
      'system.runtime.appUpdatePrepare',
      'system.runtime.appUpdateStatus',
      'system.runtime.awaitFirstFrame',
      'system.runtime.configure',
      'system.runtime.create',
      'system.runtime.destroy',
      'system.runtime.post',
      'system.runtime.prepareOpen',
      'system.runtime.renewPermit',
      'system.runtime.respond',
      'system.runtime.revoke',
      'system.runtime.setViewport',
      'system.storage.batch',
      'system.storage.get',
      'system.storage.keys',
      'system.storage.remove',
      'system.storage.set',
    };
    return PocketHostBaselineIdentity(
      hostSdkVersion: kPocketHostSdkVersion,
      bytecodeAbi: kPocketHostBytecodeAbi,
      bindingGeneration: 12,
      installedCapabilities: Set<String>.unmodifiable(caps),
      installedHostPackages: kPocketHostPackageVersions,
    );
  }

  PocketAppConfig _attachRuntimeDepsConfig(
    PocketAppConfig config, {
    required bool isSystemUI,
  }) {
    final resolver = widget.runtimeDepResolver;
    if (resolver == null) return config;
    final forceBaseline =
        config.forceBaselineRuntimeDepsOnly ||
        (isSystemUI && _systemUiHotDepFailures >= 2);
    return config.copyWith(
      runtimeDepResolver: resolver,
      hostBaseline: _resolveHostBaselineIdentity(config),
      runtimeDepVersionOverrides: widget.runtimeDepVersionOverrides,
      forceBaselineRuntimeDepsOnly: forceBaseline,
    );
  }

  void _recordSystemUiRuntimeDepFailure() {
    _systemUiHotDepFailures += 1;
  }
}
