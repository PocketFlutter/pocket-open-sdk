part of '../pocket_session.dart';

extension _PocketSessionPackageAdmission on PocketSession {
  /// phases have a 20-second idle budget; package verification and local
  /// extraction have two minutes for slower devices. The coordinator's HTTP
  /// transport also bounds each request and response-body gap.
  Future<PocketAdmittedPackage> _prepareOnOpen(
    PocketUpdateDriver updates, {
    PocketAdmittedPackage? mountedPackage,
    bool updateStage = true,
  }) async {
    // A new open or refresh owns a fresh progress lifetime. Do not expose a
    // completed or interrupted transfer from an earlier attempt.
    _clearTransferProgress();
    _setRemotePackagePreparationInProgress(true);
    final token = _download = PocketCancellationToken();
    final idleTimeoutReached = Completer<PocketAdmittedPackage>();
    var acceptProgress = true;
    PocketPackageException? timeoutError;
    PocketUpdateProgress? lastProgress;
    Timer? idleTimer;

    Duration timeoutFor(PocketUpdateStage? stage) => switch (stage) {
      PocketUpdateStage.verifying ||
      PocketUpdateStage.loading => PocketSession._downloadOnOpenPreparationTimeout,
      _ => PocketSession._downloadOnOpenIdleTimeout,
    };

    void restartIdleTimer(PocketUpdateStage? stage) {
      idleTimer?.cancel();
      final timeout = timeoutFor(stage);
      final phase = stage?.name ?? 'startup';
      idleTimer = Timer(timeout, () {
        if (!acceptProgress || timeoutError != null) return;
        final preparation = lastProgress?.preparationProgress;
        final detail = preparation == null
            ? ''
            : ', work: ${preparation.stage.name}, '
                  'bytes: ${preparation.processedBytes}/${preparation.totalBytes}, '
                  'files: ${preparation.processedFiles}/${preparation.totalFiles}';
        final error = timeoutError = PocketPackageException(
          'downloadOnOpen package preparation timed out without progress '
          '(stage: $phase, idle: ${timeout.inSeconds}s$detail)',
          code: 'download-timeout',
        );
        idleTimeoutReached.completeError(error, StackTrace.current);
        token.cancel();
      });
    }

    restartIdleTimer(null);
    final operation = updates.prepareFromParams(
      cancellation: token,
      mountedPackage: mountedPackage,
      onProgress: (progress) {
        if (!acceptProgress || _disposed) return;
        final previous = lastProgress;
        final advanced =
            previous == null ||
            progress.stage != previous.stage ||
            progress.downloadedBytes > previous.downloadedBytes ||
            progress.fileSha256 != previous.fileSha256 ||
            progress.attempt != previous.attempt ||
            progress.preparationProgress?.stage !=
                previous.preparationProgress?.stage ||
            (progress.preparationProgress?.processedBytes ?? 0) >
                (previous.preparationProgress?.processedBytes ?? 0) ||
            (progress.preparationProgress?.processedFiles ?? 0) >
                (previous.preparationProgress?.processedFiles ?? 0);
        lastProgress = progress;
        if (advanced) restartIdleTimer(progress.stage);
        if (!ready && progress.downloadedBytes > 0) {
          _activeOpenTrace?.recordDownloadedBytes(progress.downloadedBytes);
        }
        _recordTransferProgress(progress, updateStage: updateStage);
      },
    );
    try {
      final prepared = await Future.any<PocketAdmittedPackage>([
        operation,
        idleTimeoutReached.future,
      ]);
      if (timeoutError case final error?) throw error;
      return prepared;
    } on Object catch (error, stackTrace) {
      // Cancellation can make the coordinator finish at the same time as
      // the idle watchdog. Preserve the watchdog's diagnostic in that race.
      if (timeoutError case final timeoutError?) {
        Error.throwWithStackTrace(timeoutError, stackTrace);
      }
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      acceptProgress = false;
      idleTimer?.cancel();
      void releaseDownload() {
        if (identical(_download, token)) _download = null;
      }

      // Keep one settlement listener on the underlying operation so a late
      // transport completion releases the busy token after the bounded wait.
      final drained = operation.then<void>(
        (_) => releaseDownload(),
        onError: (Object _, StackTrace __) => releaseDownload(),
      );
      if (timeoutError != null) {
        try {
          await drained.timeout(PocketSession._downloadOnOpenCleanupTimeout);
        } on TimeoutException {
          // A transport may ignore cancellation; do not make cleanup unbounded.
        }
      } else {
        // Future.any only completes normally or with an operation error after
        // this preparation future has settled.
        unawaited(drained);
      }
      // Progress describes a live transfer only. Keep the broader session
      // phase in `stage`, but do not leave a completed download fact behind.
      _clearTransferProgress();
      _setRemotePackagePreparationInProgress(false);
    }
  }

  /// Returns the newest fully verified, non-pointer package that is newer
  /// than every trusted running/healthy identity. Staged directories are
  /// persistent package-store data; failed candidates are removed through the
  /// coordinator's existing fallback path and are never selected again.
  Future<PocketAdmittedPackage?> _verifiedStagedCandidate(
    PocketUpdateDriver updates, {
    PocketAdmittedPackage? mountedPackage,
  }) async {
    final versions = await (switch (updates) {
      PocketStagedVersionListing source => source.listStagedVersionCandidates(),
      _ => updates.listAdmittedVersions(),
    });
    var floorBuild = updates.minimumBuild;
    final establishedIdsAtFloor = <String>{};
    for (final version in versions) {
      if (!version.isActive && !version.isLastGood) continue;
      if (version.build > floorBuild) {
        floorBuild = version.build;
        establishedIdsAtFloor
          ..clear()
          ..add(version.versionId);
      } else if (version.build == floorBuild) {
        establishedIdsAtFloor.add(version.versionId);
      }
    }
    if (mountedPackage != null) {
      final build = mountedPackage.build;
      if (build > floorBuild) {
        floorBuild = build;
        establishedIdsAtFloor
          ..clear()
          ..add(mountedPackage.versionId);
      } else if (build == floorBuild) {
        establishedIdsAtFloor.add(mountedPackage.versionId);
      }
    }

    for (final version in versions) {
      // Active/lastGood are the already-running baseline. Previous is a
      // rollback-only target. Only unpointed staged releases are auto-opened.
      if (version.isActive || version.isLastGood || version.isPrevious) {
        continue;
      }
      if (version.build < _embeddedBuild || version.build < floorBuild) {
        continue;
      }
      if (version.build == floorBuild &&
          (establishedIdsAtFloor.isEmpty ||
              establishedIdsAtFloor.any((id) => id != version.versionId))) {
        continue;
      }
      final prepared = version.toPrepared(needsActivation: true);
      try {
        await updates.withVerifiedAdmitted(prepared, () {});
        return prepared;
      } on Object {
        // A damaged/revoked stage does not hide a healthy cache or bundled
        // runtime. A later signed prepare can repair the same version folder.
      }
    }
    return null;
  }

  void _scheduleCacheFirstPreparation() {
    final updates = _updates;
    if (_disposed ||
        updates == null ||
        _backgroundPreparation != null ||
        _download != null) {
      return;
    }
    final sourceGeneration = generation;
    final sourceVersionId = active?.versionId;
    late final Future<void> tracked;
    tracked =
        _prepareCacheFirstInBackground(
          updates,
          sourceGeneration: sourceGeneration,
          sourceVersionId: sourceVersionId,
        ).whenComplete(() {
          if (identical(_backgroundPreparation, tracked)) {
            _backgroundPreparation = null;
          }
        });
    _backgroundPreparation = tracked;
    unawaited(tracked);
  }

  Future<void> _prepareCacheFirstInBackground(
    PocketUpdateDriver updates, {
    required int sourceGeneration,
    required String? sourceVersionId,
  }) async {
    try {
      final prepared = await _prepareOnOpen(
        updates,
        mountedPackage: active,
        updateStage: false,
      );
      if (_disposed ||
          generation != sourceGeneration ||
          active?.versionId != sourceVersionId) {
        return;
      }
      if (!prepared.needsActivation ||
          prepared.versionId == sourceVersionId) {
        if (lastError != null) {
          lastError = null;
          _notifySessionChanged();
        }
        return;
      }
      await _withAdmittedPackage(prepared, () {});
      if (_disposed ||
          generation != sourceGeneration ||
          active?.versionId != sourceVersionId) {
        return;
      }
      _candidate = prepared;
      lastError = null;
      _notifySessionChanged();
    } on Object catch (error) {
      if (_disposed ||
          generation != sourceGeneration ||
          active?.versionId != sourceVersionId) {
        return;
      }
      // A failed refresh never invalidates the cached runtime or its healthy
      // pointer. The progress callback leaves the runtime phase untouched.
      lastError = 'Background update preparation failed: $error';
      _notifySessionChanged();
    }
  }

  Future<void> _discardFailedStagedCandidate(
    PocketAdmittedPackage prepared,
  ) async {
    final updates = _updates;
    if (updates == null || _disposed) return;
    try {
      // The store's existing fallback operation removes the failed version
      // while restoring its healthy pointer. It creates no new pointer/state.
      await updates.fallbackForAdmitted(prepared);
    } on Object {
      // Preserve the original mount error; the next stage scan still checks
      // full package integrity before admitting any candidate.
    }
  }

  /// Prepares a hidden runtime for presentation. With [cacheFirst], it keeps
  /// the healthy package available when the network check fails, but joins or
  /// starts one bounded signed refresh before deciding whether to mount a
  /// verified staged candidate.
  ///
  /// This is deliberately separate from [updates.apply]. Applying through the
  /// guest API schedules a remount and keeps [_busy] set until the visible
  /// health window completes. A prewarmed runtime is hidden, so that health
  /// window cannot complete yet. This method performs the signed preparation
  /// and mount, then returns; normal [onReady] promotion still owns the
  /// healthy-package pointer once the runtime is actually visible.
  ///
  /// The host validates the instance owner, generation and hidden state before
  /// calling this method. A session may still be [_busy] because it is waiting
  /// for its first hidden health frame; only a real package operation or
  /// lifecycle transition is a conflict here.

  Future<Map<String, Object?>> _prepareForOpenImpl({
    bool cacheFirst = false,
    bool Function()? canMount,
  }) async {
    if (_disposed) {
      throw const PocketCapabilityException('host_closed', 'Session is closed');
    }
    final initialization = _initializeFuture;
    if (initialization != null) {
      await initialization;
    } else {
      await initialize();
    }

    final updates = _updates;
    if (updates == null) {
      // An embedded/local mini-app has no remote source to check. The caller
      // still receives a fact that the gate was handled, without inventing a
      // network operation or rejecting the existing local startup path.
      if (canMount != null && !canMount()) {
        throw const PocketCapabilityException(
          'runtime_busy',
          'Runtime became visible before its package was mounted',
        );
      }
      return const <String, Object?>{'configured': false, 'updated': false};
    }
    if (cacheFirst) {
      if (_download != null && _backgroundPreparation == null) {
        throw const PocketCapabilityException(
          'busy',
          'A package operation is in progress',
        );
      }
      return _prepareCacheFirstOpen(updates, canMount: canMount);
    }
    if (_download != null ||
        (_mountTimer?.isActive ?? false) ||
        _mountOperation != null ||
        _packageAdmissionInFlight ||
        _recovering ||
        _promotion != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }

    final previousBusy = _busy;
    final previousStage = stage;
    final previousError = lastError;
    final previousFailure = failure;
    final previousCandidate = _candidate;
    _busy = true;
    _packageAdmissionInFlight = true;
    _candidate = null;
    failure = null;
    lastError = null;
    var mounted = false;
    try {
      final next = await _prepareOnOpen(
        updates,
        mountedPackage: active,
      );
      if (_disposed) {
        throw const PocketCapabilityException(
          'host_closed',
          'Session is closed',
        );
      }
      if (canMount != null && !canMount()) {
        throw const PocketCapabilityException(
          'runtime_busy',
          'Runtime became visible before its package was mounted',
        );
      }
      final sameActivePackage =
          active?.versionId == next.versionId;
      if (sameActivePackage) {
        // A hidden prewarm can have loaded a package before its first health
        // promotion, so the coordinator's store may not yet know that the
        // session already runs this exact version. Re-admit it, but do not
        // remount or advance the generation.
        // Even a no-op must cross the final trust boundary again. This keeps a
        // changed trust policy or on-disk bytes from turning a stale cache into
        // an accepted open result.
        await _withAdmittedPackage(next, () {});
        _busy = previousBusy;
        stage = previousStage;
        lastError = previousError;
        failure = previousFailure;
        return const <String, Object?>{'configured': true, 'updated': false};
      }

      // _mount performs the same final admission and bridge teardown used by
      // the normal update path. It may restore the previous package when the
      // candidate fails; the identity check below makes that restoration a
      // failed prepareOpen rather than a false success.
      await _mount(next);
      mounted = true;
      final actual = active;
      if (actual == null ||
          actual.versionId != next.versionId) {
        throw const PocketCapabilityException(
          'update_mount_failed',
          'Prepared package was not mounted',
        );
      }
      return const <String, Object?>{'configured': true, 'updated': true};
    } catch (error) {
      if (!mounted) {
        // Preparation failed before changing the runtime. Restore the visible
        // state so a caller can retry without inheriting a stale loading/busy
        // marker from this gate.
        _busy = previousBusy;
        stage = previousStage;
        lastError = previousError;
        failure = previousFailure;
        _candidate = previousCandidate;
      } else {
        // A failed mount may have restored the old package internally. Do not
        // leave a newly started hidden runtime permanently locked; the caller
        // receives the failure and may retry the gate.
        _busy = active == null || failure != null ? false : previousBusy;
      }
      if (error is PocketCapabilityException) rethrow;
      if (error is PocketPackageException) {
        throw PocketCapabilityException(error.code, error.message);
      }
      throw PocketCapabilityException('update_mount_failed', '$error');
    } finally {
      _packageAdmissionInFlight = false;
    }
  }

  Future<Map<String, Object?>> _prepareCacheFirstOpen(
    PocketUpdateDriver updates, {
    bool Function()? canMount,
  }) async {
    if ((_mountTimer?.isActive ?? false) ||
        _mountOperation != null ||
        _packageAdmissionInFlight ||
        _recovering ||
        _promotion != null) {
      throw const PocketCapabilityException(
        'busy',
        'A package operation is in progress',
      );
    }
    if (canMount != null && !canMount()) {
      throw const PocketCapabilityException(
        'runtime_busy',
        'Runtime became visible before its package was mounted',
      );
    }
    final previousBusy = _busy;
    _busy = true;
    _packageAdmissionInFlight = true;
    try {
      // A remote-only MiniApp has no local runtime to present, so wait for its
      // in-flight cache-first preparation before deciding whether it can open.
      // Bundled runtimes keep their presentable-cache behavior while their
      // background lane checks for updates.
      if (_backgroundPreparation == null) {
        _scheduleCacheFirstPreparation();
      }
      final backgroundPreparation = _backgroundPreparation;
      if (_downloadOnOpen && backgroundPreparation != null) {
        await backgroundPreparation;
        if (_disposed) {
          throw const PocketCapabilityException(
            'host_closed',
            'Session is closed',
          );
        }
        if (canMount != null && !canMount()) {
          throw const PocketCapabilityException(
            'runtime_busy',
            'Runtime became visible before its package was mounted',
          );
        }
      }

      final staged = await _verifiedStagedCandidate(
        updates,
        mountedPackage: active,
      );
      if (_disposed) {
        throw const PocketCapabilityException(
          'host_closed',
          'Session is closed',
        );
      }
      if (canMount != null && !canMount()) {
        throw const PocketCapabilityException(
          'runtime_busy',
          'Runtime became visible before its package was mounted',
        );
      }
      if (staged == null ||
          staged.versionId == active?.versionId) {
        await _withAdmittedPackage(staged ?? active, () {});
        _busy = previousBusy;
        return const <String, Object?>{'configured': true, 'updated': false};
      }

      final previous = active;
      _candidate = staged;
      await _mount(staged);
      final actual = active;
      if (actual?.versionId == staged.versionId) {
        return const <String, Object?>{'configured': true, 'updated': true};
      }

      await _discardFailedStagedCandidate(staged);
      if (_candidate?.versionId == staged.versionId) {
        _candidate = null;
      }
      if (failure != null || (_downloadOnOpen && actual == null)) {
        _busy = false;
        throw const PocketCapabilityException(
          'update_mount_failed',
          'Prepared package could not be mounted and no local runtime remains',
        );
      }
      // _mount restored the prior healthy package or immutable embedded app.
      // Keep that runtime presentable and report that this open used its cache.
      if (previous == null && !_downloadOnOpen && actual == null) {
        lastError ??= 'Staged update mount failed; using bundled package';
      }
      _busy = previousBusy;
      return const <String, Object?>{'configured': true, 'updated': false};
    } on Object catch (error) {
      _busy = failure != null && active == null ? false : previousBusy;
      if (error is PocketCapabilityException) rethrow;
      if (error is PocketPackageException) {
        throw PocketCapabilityException(error.code, error.message);
      }
      throw PocketCapabilityException('update_mount_failed', '$error');
    } finally {
      _packageAdmissionInFlight = false;
    }
  }

  Future<PocketAdmittedPackage?> _verifiedFallback(
    PocketAdmittedPackage failed,
  ) async {
    final updates = _updates;
    if (updates == null || _disposed) return null;
    try {
      final fallback = await updates.fallbackForAdmitted(failed);
      if (_downloadOnOpen &&
          fallback != null &&
          fallback.build < _embeddedBuild) {
        return null;
      }
      return fallback;
    } catch (error) {
      if (!_disposed) lastError = 'Package rollback rejected: $error';
      return null;
    }
  }

  void _failWithoutEmbedded(Object error) {
    if (_disposed) return;
    active = null;
    _candidate = null;
    failure = error;
    lastError = '$error';
    stage = 'error';
    ready = false;
    _busy = false;
    _activeOpenTrace?.markFailure(stage: stage, error: error);
    _notifySessionChanged();
  }

  Future<void> _initializeBody({
    bool prepareForOpen = false,
    bool cacheFirst = false,
    PocketLaunchPolicy? launchPolicy,
  }) async {
    final cacheOnly = launchPolicy == PocketLaunchPolicy.cacheOnly;
    final effectiveCacheFirst = switch (launchPolicy) {
      PocketLaunchPolicy.cacheFirst => true,
      PocketLaunchPolicy.networkFirst => false,
      PocketLaunchPolicy.cacheOnly => false,
      null => cacheFirst,
    };
    final effectivePrepareForOpen = switch (launchPolicy) {
      PocketLaunchPolicy.cacheFirst => true,
      PocketLaunchPolicy.networkFirst => true,
      PocketLaunchPolicy.cacheOnly => false,
      null => prepareForOpen,
    };
    var scheduleCacheFirstPreparation = false;
    var coldDownloadRequired = false;
    var cacheHit = false;
    late final List<String> sources;
    await Future.wait<void>([
      performance.initialize(),
      if (config.diagnostics != null)
        config.diagnostics!.ensureCollector().then<void>((_) {}),
      Future.wait<String>([
        config.bootstrapMetadataJson != null
            ? Future.value(config.bootstrapMetadataJson!)
            : rootBundle.loadString(config.metadataAsset),
        config.bootstrapManifestJson != null
            ? Future.value(config.bootstrapManifestJson!)
            : rootBundle.loadString(config.manifestAsset),
      ]).then<void>((loaded) {
        sources = loaded;
      }),
    ]);
    final metadataSource = sources[0];
    _metadata = Map<String, dynamic>.from(jsonDecode(metadataSource) as Map);
    final manifestSource = sources[1];
    final manifestJson = jsonDecode(manifestSource);
    _embeddedManifest = PocketGuestManifest.fromJson(manifestJson);
    final updateConfig = config.updates;
    final embeddedBuild = resolvePocketEmbeddedBuild(
      _metadata,
      manifestJson,
      requireBuild: updateConfig?.configured == true,
    );
    _embeddedBuild = embeddedBuild;
    if (!_downloadOnOpen) {
      final manifestVersion = manifestJson is Map
          ? manifestJson['version']
          : null;
      _embeddedVersion =
          _metadata['version'] as String? ??
          (manifestVersion is String ? manifestVersion : null) ??
          'embedded';
    }
    if (updateConfig != null && updateConfig.configured) {
      final updates = await updateConfig.createUpdateDriver(
        appId: appId,
        metadata: _downloadOnOpen
            ? (Map<String, dynamic>.from(_metadata)..remove('bytecodeBytes'))
            : _metadata,
        manifest: manifestJson,
      );
      if (updates == null) {
        throw StateError('configured app updates did not create a coordinator');
      }
      if (_disposed) {
        updates.dispose();
        return;
      }
      _updates = updates;
      if (_downloadOnOpen ||
          effectivePrepareForOpen ||
          effectiveCacheFirst ||
          cacheOnly) {
        try {
          if (cacheOnly || effectiveCacheFirst) {
            active = await updates.lastGood(allowActiveFallback: false);
            if (_disposed) return;
            if (active != null && active!.build < _embeddedBuild) {
              active = null;
            }
            final staged = await _verifiedStagedCandidate(
              updates,
              mountedPackage: active,
            );
            if (_disposed) return;
            if (staged != null) active = staged;
            if (active == null && _downloadOnOpen) {
              if (cacheOnly) {
                throw const PocketPackageException(
                  'No verified cached package available for cacheOnly launch',
                  code: 'cache-missing',
                );
              }
              coldDownloadRequired = true;
              active = await _prepareOnOpen(updates);
            } else {
              cacheHit = true;
              scheduleCacheFirstPreparation = effectiveCacheFirst;
            }
          } else if (effectivePrepareForOpen) {
            coldDownloadRequired = true;
            active = await _prepareOnOpen(updates, mountedPackage: active);
          } else {
            active = await updates.lastGood(allowActiveFallback: false);
            if (_disposed) return;
            if (active != null && active!.build < _embeddedBuild) {
              active = null;
            }
            if (active == null) {
              coldDownloadRequired = true;
              active = await _prepareOnOpen(updates, mountedPackage: active);
            } else {
              cacheHit = true;
            }
          }
        } catch (error) {
          if (_disposed) return;
          _failWithoutEmbedded(error);
          rethrow;
        }
      } else {
        cacheHit = true;
        try {
          active = await updates.lastGood();
          if (active != null && embeddedBuild > active!.build) {
            await updates.resetToEmbedded();
            active = null;
          }
        } catch (error) {
          lastError = 'Cached package rejected: $error';
        }
      }
    } else {
      cacheHit = true;
    }
    if (_disposed) return;
    if (_downloadOnOpen && active == null) {
      throw StateError('downloadOnOpen did not produce a verified package');
    }
    void publishInitial() {
      if (_disposed) return;
      stage = 'loading';
      ready = true;
      final build = active?.build ?? _embeddedBuild;
      final trace = _activeOpenTrace;
      if (trace != null) {
        if (!_launchKindExplicit) {
          trace.updateLaunchDetails(
            launchKind: coldDownloadRequired
                ? PocketLaunchKind.coldInstall
                : PocketLaunchKind.cachedRestart,
            cacheHit: cacheHit,
            actualBuild: build,
          );
        }
        trace.markReady(actualBuild: build);
      }
      config.diagnostics?.recordSessionLog(
        appId: appId,
        generation: generation,
        tag: 'session.ready',
        message:
            'Session generation $generation initialized (${active?.version ?? _embeddedVersion})',
        revision: build,
        data: _traceLogData(trace),
      );
      _notifySessionChanged();
      _watchStartup();
    }

    try {
      await _withAdmittedPackage(active, () {});
      await _configureBridge(active);
      await _prepareBeforeGenerationMount(active, generation);
      await _withAdmittedPackage(active, publishInitial);
      if (scheduleCacheFirstPreparation) {
        withoutPackageVerificationTrace(_scheduleCacheFirstPreparation);
      }
    } catch (error, stackTrace) {
      _logCandidateFailure(
        'initialize-admission-failure',
        active,
        error,
        targetGeneration: generation,
        stackTrace: stackTrace,
      );
      if (_downloadOnOpen ||
          effectivePrepareForOpen ||
          effectiveCacheFirst ||
          cacheOnly) {
        final failed = active;
        if ((effectiveCacheFirst || cacheOnly) &&
            failed?.needsActivation == true) {
          final fallback = _downloadOnOpen
              ? await _verifiedFallback(failed!)
              : null;
          if (!_downloadOnOpen) {
            await _discardFailedStagedCandidate(failed!);
            active = null;
            _candidate = null;
            _resetCacheOnHealth = true;
            try {
              await _configureBridge(null);
              await _prepareBeforeGenerationMount(null, generation);
              await _withAdmittedPackage(null, publishInitial);
              return;
            } catch (_) {}
          }
          if (fallback != null && !_disposed) {
            active = fallback;
            _candidate = null;
            try {
              await _configureBridge(fallback);
              await _prepareBeforeGenerationMount(fallback, generation);
              await _withAdmittedPackage(fallback, publishInitial);
              return;
            } catch (_) {}
          }
        } else if (_downloadOnOpen && !effectivePrepareForOpen) {
          final fallback = failed == null
              ? null
              : await _verifiedFallback(failed);
          if (fallback != null && !_disposed) {
            active = fallback;
            try {
              await _configureBridge(fallback);
              await _prepareBeforeGenerationMount(fallback, generation);
              await _withAdmittedPackage(fallback, publishInitial);
              return;
            } catch (_) {}
          }
        }
        _failWithoutEmbedded(error);
        rethrow;
      }
      if (active == null) rethrow;
      lastError = 'Cached capabilities rejected: $error';
      active = null;
      _resetCacheOnHealth = true;
      await _configureBridge(null);
      publishInitial();
    }
  }
}
