part of '../pocket_update.dart';

final class _AssetGroupWaiter {
  _AssetGroupWaiter({
    required this.priority,
    required this.token,
    required this.onProgress,
  });

  final PocketAssetGroupPriority priority;
  final PocketCancellationToken token;
  final void Function(String sha256, int receivedBytes) onProgress;
  final Completer<File> completer = Completer<File>();
}

final class _SharedAssetBlobJob {
  _SharedAssetBlobJob({
    required this.file,
    required this.originManifestUri,
    required this.artifactManifestUri,
    required this.enqueueOrder,
  });

  final PocketManifestFile file;
  final Uri originManifestUri;
  final Uri artifactManifestUri;
  final int enqueueOrder;
  final Set<_AssetGroupWaiter> waiters = <_AssetGroupWaiter>{};
  PocketCancellationToken? transportToken;
  bool started = false;
  bool finished = false;
  int currentReceivedBytes = 0;

  bool get hasHighPriorityWaiter =>
      waiters.any((w) => w.priority == PocketAssetGroupPriority.high);
}

final class _PocketAssetGroupScheduler {
  _PocketAssetGroupScheduler(this.coordinator);

  final PocketUpdateCoordinator coordinator;
  final Map<String, _SharedAssetBlobJob> _jobsBySha =
      <String, _SharedAssetBlobJob>{};
  int _nextEnqueueOrder = 0;
  bool _disposed = false;

  bool isDownloading(String sha256) => _jobsBySha.containsKey(sha256);

  int currentReceivedBytes(String sha256) =>
      _jobsBySha[sha256]?.currentReceivedBytes ?? 0;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final jobs = _jobsBySha.values.toList(growable: false);
    _jobsBySha.clear();
    for (final job in jobs) {
      job.finished = true;
      job.transportToken?.cancel();
      for (final waiter in job.waiters.toList(growable: false)) {
        if (!waiter.completer.isCompleted) {
          waiter.completer.completeError(const PocketUpdateCancellation());
        }
      }
      job.waiters.clear();
    }
  }

  Future<File> acquireBlob({
    required PocketManifestFile file,
    required Uri originManifestUri,
    required Uri artifactManifestUri,
    required PocketAssetGroupPriority priority,
    required PocketCancellationToken token,
    required void Function(String sha256, int receivedBytes) onProgress,
  }) {
    if (_disposed || token.isCancelled) {
      return Future<File>.error(const PocketUpdateCancellation());
    }
    final existingCached = coordinator._store.validBlob(
      file,
      cancellation: token,
    );
    return existingCached.then((cached) {
      if (cached != null) {
        onProgress(file.sha256, file.size);
        return cached;
      }
      if (_disposed || token.isCancelled) {
        throw const PocketUpdateCancellation();
      }
      final job = _jobsBySha.putIfAbsent(
        file.sha256,
        () => _SharedAssetBlobJob(
          file: file,
          originManifestUri: originManifestUri,
          artifactManifestUri: artifactManifestUri,
          enqueueOrder: _nextEnqueueOrder++,
        ),
      );
      final waiter = _AssetGroupWaiter(
        priority: priority,
        token: token,
        onProgress: onProgress,
      );
      job.waiters.add(waiter);
      if (job.currentReceivedBytes > 0) {
        onProgress(file.sha256, job.currentReceivedBytes);
      }
      unawaited(
        token.whenCancelled.then((_) {
          _detachWaiter(job, waiter);
        }),
      );
      _pumpQueue();
      return waiter.completer.future;
    });
  }

  void _detachWaiter(_SharedAssetBlobJob job, _AssetGroupWaiter waiter) {
    if (!job.waiters.remove(waiter)) return;
    if (!waiter.completer.isCompleted) {
      waiter.completer.completeError(const PocketUpdateCancellation());
    }
    if (job.finished) return;
    if (job.waiters.isEmpty) {
      // Reference count for this sha256 reached 0: cancel underlying transfer
      // (preserving .partial-<sha256> for future HTTP 206 resume) or drop from queue.
      job.finished = true;
      _jobsBySha.remove(job.file.sha256);
      job.transportToken?.cancel();
    }
    _pumpQueue();
  }

  void _pumpQueue() {
    if (_disposed) return;
    final maxHigh = math.max(1, coordinator.assetGroupHighConcurrency);
    final maxLow = math.max(1, coordinator.assetGroupLowConcurrency);

    var activeHigh = 0;
    var activeLowOnly = 0;
    final pendingHigh = <_SharedAssetBlobJob>[];
    final pendingLowOnly = <_SharedAssetBlobJob>[];

    for (final job in _jobsBySha.values) {
      if (job.finished || job.waiters.isEmpty) continue;
      if (job.started) {
        if (job.hasHighPriorityWaiter) {
          activeHigh++;
        } else {
          activeLowOnly++;
        }
      } else {
        if (job.hasHighPriorityWaiter) {
          pendingHigh.add(job);
        } else {
          pendingLowOnly.add(job);
        }
      }
    }

    pendingHigh.sort((a, b) => a.enqueueOrder.compareTo(b.enqueueOrder));
    for (final job in pendingHigh) {
      if (activeHigh >= maxHigh) break;
      activeHigh++;
      _startJob(job);
    }

    // Pause queued low-priority prefetches whenever any high-priority
    // ensureReady work is active or still queued.
    final hasHighDemand =
        activeHigh > 0 ||
        _jobsBySha.values.any(
          (j) => !j.finished && !j.started && j.hasHighPriorityWaiter,
        );
    if (hasHighDemand) return;

    pendingLowOnly.sort((a, b) => a.enqueueOrder.compareTo(b.enqueueOrder));
    for (final job in pendingLowOnly) {
      if (activeLowOnly >= maxLow) break;
      activeLowOnly++;
      _startJob(job);
    }
  }

  void _startJob(_SharedAssetBlobJob job) {
    if (job.started || job.finished) return;
    job.started = true;
    final transportToken = PocketCancellationToken();
    job.transportToken = transportToken;
    unawaited(_executeJob(job, transportToken));
  }

  Future<void> _executeJob(
    _SharedAssetBlobJob job,
    PocketCancellationToken transportToken,
  ) async {
    try {
      final cached = await coordinator._store.validBlob(
        job.file,
        cancellation: transportToken,
      );
      final File verifiedFile;
      if (cached != null) {
        verifiedFile = cached;
      } else {
        final partialStart = await coordinator._store.partialBlobLength(
          job.file,
        );
        if (partialStart > 0) {
          job.currentReceivedBytes = partialStart;
          for (final waiter in job.waiters.toList(growable: false)) {
            waiter.onProgress(job.file.sha256, partialStart);
          }
        }
        verifiedFile = await coordinator._downloadSingleAssetGroupBlob(
          originManifestUri: job.originManifestUri,
          artifactManifestUri: job.artifactManifestUri,
          file: job.file,
          token: transportToken,
          onFileBytesReceived: (received) {
            job.currentReceivedBytes = math.max(
              job.currentReceivedBytes,
              math.min(received, job.file.size),
            );
            for (final waiter in job.waiters.toList(growable: false)) {
              waiter.onProgress(job.file.sha256, job.currentReceivedBytes);
            }
          },
        );
      }
      job.currentReceivedBytes = job.file.size;
      job.finished = true;
      _jobsBySha.remove(job.file.sha256);
      final listeners = job.waiters.toList(growable: false);
      job.waiters.clear();
      for (final waiter in listeners) {
        if (waiter.token.isCancelled) {
          if (!waiter.completer.isCompleted) {
            waiter.completer.completeError(const PocketUpdateCancellation());
          }
          continue;
        }
        waiter.onProgress(job.file.sha256, job.file.size);
        if (!waiter.completer.isCompleted) {
          waiter.completer.complete(verifiedFile);
        }
      }
    } catch (error, stackTrace) {
      job.finished = true;
      _jobsBySha.remove(job.file.sha256);
      final listeners = job.waiters.toList(growable: false);
      job.waiters.clear();
      for (final waiter in listeners) {
        if (!waiter.completer.isCompleted) {
          if (waiter.token.isCancelled || error is PocketUpdateCancellation) {
            waiter.completer.completeError(const PocketUpdateCancellation());
          } else {
            waiter.completer.completeError(error, stackTrace);
          }
        }
      }
    } finally {
      _pumpQueue();
    }
  }
}
