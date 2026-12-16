part of '../pocket_session.dart';

const Set<String> _pocketSessionAssetGroupCapabilities = <String>{
  'assets.groups.status',
  'assets.groups.ensureReady',
  'assets.groups.prefetch',
  'assets.groups.cancel',
};

const int _maxAssetGroupRequestIdsLength = 128;
const int _maxAssetGroupCountPerCall = 128;
const Duration _assetGroupProgressThrottleInterval = Duration(milliseconds: 48);

final class _PocketAssetGroupSessionTask {
  _PocketAssetGroupSessionTask({
    required this.taskId,
    required this.generation,
    required this.versionId,
    required this.groupIds,
    required this.priority,
    required this.token,
  });

  final String taskId;
  final int generation;
  final String versionId;
  final List<String> groupIds;
  final PocketAssetGroupPriority priority;
  final PocketCancellationToken token;
  DateTime? lastProgressSentAt;
  String? lastProgressStage;
  int lastProgressReadyFiles = -1;
  Future<PocketAssetGroupsFetchResult>? operation;
}

extension _PocketSessionAssetGroups on PocketSession {
  String? _resolveSessionPackageAssetPath(String asset) {
    final source = active?.source;
    if (source == null || asset.isEmpty) return null;
    final direct = source.pathForAsset(asset);
    if (direct != null) return direct;
    if (!asset.startsWith('assets/')) {
      return source.pathForAsset('assets/$asset');
    }
    return source.pathForAsset(asset.substring('assets/'.length));
  }

  void _registerAssetGroupCapabilities(PocketHostRegistry registry) {
    registry.registerRequest(
      'assets.groups.status',
      _handleAssetGroupsStatusRequest,
    );
    registry.registerRequest(
      'assets.groups.ensureReady',
      (params) => _handleAssetGroupsFetchRequest(
        params,
        priority: PocketAssetGroupPriority.high,
      ),
    );
    registry.registerRequest(
      'assets.groups.prefetch',
      (params) => _handleAssetGroupsFetchRequest(
        params,
        priority: PocketAssetGroupPriority.low,
      ),
    );
    registry.registerRequest(
      'assets.groups.cancel',
      _handleAssetGroupsCancelRequest,
    );
  }

  void _cancelAllAssetGroupTasks() {
    if (_assetGroupTasks.isEmpty) return;
    final activeTasks = _assetGroupTasks.values.toList(growable: false);
    _assetGroupTasks.clear();
    for (final task in activeTasks) {
      task.token.cancel();
    }
  }

  List<String> _parseRequestedGroupIds(Map<String, dynamic> params) {
    final rawList = params['groupIds'];
    final rawSingle = params['groupId'];
    if (rawList == null && rawSingle == null) {
      throw const PocketCapabilityException(
        'invalid_params',
        'groupIds must be a list of group id strings',
      );
    }
    if (rawList != null && rawList is! List) {
      throw const PocketCapabilityException(
        'invalid_params',
        'groupIds must be a list of strings',
      );
    }
    if (rawSingle != null && rawSingle is! String) {
      throw const PocketCapabilityException(
        'invalid_params',
        'groupId must be a string',
      );
    }
    final items = <Object?>[
      if (rawList is List) ...rawList,
      if (rawSingle is String) rawSingle,
    ];
    if (items.length > _maxAssetGroupCountPerCall) {
      throw const PocketCapabilityException(
        'invalid_params',
        'Too many groupIds in a single request (max 128)',
      );
    }
    final seen = <String>{};
    final parsed = <String>[];
    for (final item in items) {
      if (item is! String) {
        throw const PocketCapabilityException(
          'invalid_params',
          'Each groupId must be a string',
        );
      }
      final trimmed = item.trim();
      if (trimmed.isEmpty || trimmed.length > _maxAssetGroupRequestIdsLength) {
        throw const PocketCapabilityException(
          'invalid_params',
          'Each groupId must be a non-empty string (max 128 characters)',
        );
      }
      if (seen.add(trimmed)) {
        parsed.add(trimmed);
      }
    }
    return List<String>.unmodifiable(parsed);
  }

  String _parseOrGenerateTaskId(Map<String, dynamic> params) {
    final raw = params['requestId'] ?? params['taskId'];
    if (raw == null) {
      return 'ag-$generation-${_nextAssetGroupTaskSeq++}';
    }
    if (raw is! String) {
      throw const PocketCapabilityException(
        'invalid_params',
        'requestId/taskId must be a string',
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > _maxAssetGroupRequestIdsLength) {
      throw const PocketCapabilityException(
        'invalid_params',
        'requestId/taskId must be 1..128 characters',
      );
    }
    return trimmed;
  }

  PocketAssetGroupStatus _unconfiguredAssetGroupStatus(List<String> groupIds) =>
      PocketAssetGroupStatus(
        configured: false,
        groupIds: groupIds,
        resolvedGroupIds: const <String>[],
        state: PocketAssetGroupAvailability.ready,
        readyBytes: 0,
        totalBytes: 0,
        remainingBytes: 0,
        readyFiles: 0,
        totalFiles: 0,
      );

  Future<PocketAssetGroupStatus> _inspectAssetGroupsImpl(
    List<String> groupIds,
  ) async {
    final mountedPackage = active;
    final updates = _updates;
    if (_disposed) {
      throw const PocketCapabilityException('host_closed', 'Session is closed');
    }
    if (mountedPackage == null || updates == null) {
      return _unconfiguredAssetGroupStatus(groupIds);
    }
    return updates.inspectAssetGroups(
      mountedPackage: mountedPackage,
      groupIds: groupIds,
    );
  }

  Future<Map<String, dynamic>> _handleAssetGroupsStatusRequest(
    Map<String, dynamic> params,
  ) async {
    final groupIds = _parseRequestedGroupIds(params);
    final status = await _inspectAssetGroupsImpl(groupIds);
    return status.toJson();
  }

  void _emitThrottledAssetGroupProgress(
    _PocketAssetGroupSessionTask task,
    PocketAssetGroupsProgress progress,
  ) {
    if (_disposed ||
        generation != task.generation ||
        active?.versionId != task.versionId) {
      return;
    }
    final now = DateTime.now();
    final isMilestone =
        progress.stage != task.lastProgressStage ||
        progress.readyFiles != task.lastProgressReadyFiles ||
        (progress.totalBytes > 0 &&
            progress.downloadedBytes >= progress.totalBytes);
    if (!isMilestone && task.lastProgressSentAt != null) {
      final elapsed = now.difference(task.lastProgressSentAt!);
      if (elapsed < _assetGroupProgressThrottleInterval) {
        return;
      }
    }
    task.lastProgressSentAt = now;
    task.lastProgressStage = progress.stage;
    task.lastProgressReadyFiles = progress.readyFiles;
    _send('assets.groups.progress', progress.toJson(requestId: task.taskId));
  }

  Future<PocketAssetGroupsFetchResult> _ensureAssetGroupsImpl(
    List<String> groupIds, {
    PocketAssetGroupPriority priority = PocketAssetGroupPriority.high,
    String? requestId,
    PocketCancellationToken? cancellation,
    PocketAssetGroupsProgressCallback? onProgress,
    bool emitBridgeProgress = false,
  }) async {
    if (_disposed) {
      throw const PocketCapabilityException('host_closed', 'Session is closed');
    }
    final mountedPackage = active;
    final updates = _updates;
    if (mountedPackage == null || updates == null) {
      return PocketAssetGroupsFetchResult(
        code: PocketAssetGroupFetchCode.ready,
        status: _unconfiguredAssetGroupStatus(groupIds),
      );
    }
    final taskId =
        requestId ?? 'ag-$generation-${_nextAssetGroupTaskSeq++}';
    final existing = _assetGroupTasks[taskId];
    if (existing != null) {
      throw PocketCapabilityException(
        'duplicate_request_id',
        'An asset group task with requestId "$taskId" is already active',
      );
    }
    final token = cancellation ?? PocketCancellationToken();
    final taskGeneration = generation;
    final taskVersionId = mountedPackage.versionId;
    final task = _PocketAssetGroupSessionTask(
      taskId: taskId,
      generation: taskGeneration,
      versionId: taskVersionId,
      groupIds: groupIds,
      priority: priority,
      token: token,
    );
    _assetGroupTasks[taskId] = task;

    final future = updates.ensureAssetGroups(
      mountedPackage: mountedPackage,
      groupIds: groupIds,
      priority: priority,
      cancellation: token,
      onProgress: (progress) {
        if (_disposed ||
            generation != taskGeneration ||
            active?.versionId != taskVersionId) {
          return;
        }
        onProgress?.call(progress);
        if (emitBridgeProgress) {
          _emitThrottledAssetGroupProgress(task, progress);
        }
      },
      onAssetsMaterialized: (_) {
        if (_disposed ||
            generation != taskGeneration ||
            active?.versionId != taskVersionId) {
          return;
        }
        _notifySessionChanged();
      },
    );
    task.operation = future;
    try {
      final result = await future;
      if (!_disposed &&
          generation == taskGeneration &&
          active?.versionId == taskVersionId &&
          result.downloadedFiles > 0) {
        _notifySessionChanged();
      }
      return result;
    } finally {
      if (identical(_assetGroupTasks[taskId], task)) {
        _assetGroupTasks.remove(taskId);
      }
    }
  }

  Future<Map<String, dynamic>> _handleAssetGroupsFetchRequest(
    Map<String, dynamic> params, {
    required PocketAssetGroupPriority priority,
  }) async {
    final groupIds = _parseRequestedGroupIds(params);
    final taskId = _parseOrGenerateTaskId(params);
    final background =
        priority == PocketAssetGroupPriority.low &&
        params['background'] == true;
    if (background) {
      unawaited(
        _ensureAssetGroupsImpl(
          groupIds,
          priority: priority,
          requestId: taskId,
          emitBridgeProgress: true,
        ).catchError((Object _) => PocketAssetGroupsFetchResult(
          code: PocketAssetGroupFetchCode.cancelled,
          status: _unconfiguredAssetGroupStatus(groupIds),
        )),
      );
      return <String, dynamic>{
        'requestId': taskId,
        'taskId': taskId,
        'groupIds': groupIds,
        'accepted': true,
      };
    }
    final result = await _ensureAssetGroupsImpl(
      groupIds,
      priority: priority,
      requestId: taskId,
      emitBridgeProgress: true,
    );
    return <String, dynamic>{
      'requestId': taskId,
      'taskId': taskId,
      ...result.toJson(),
    };
  }

  bool _cancelAssetGroupTaskImpl(String requestId) {
    final task = _assetGroupTasks[requestId];
    if (task == null) return false;
    task.token.cancel();
    return true;
  }

  Future<Map<String, dynamic>> _handleAssetGroupsCancelRequest(
    Map<String, dynamic> params,
  ) async {
    final rawId = params['requestId'] ?? params['taskId'];
    final rawGroupIds = params['groupIds'];
    if (rawId == null && rawGroupIds == null) {
      throw const PocketCapabilityException(
        'invalid_params',
        'cancel requires requestId/taskId or groupIds',
      );
    }
    var cancelledCount = 0;
    final cancelledTaskIds = <String>[];
    if (rawId != null) {
      if (rawId is! String || rawId.trim().isEmpty) {
        throw const PocketCapabilityException(
          'invalid_params',
          'requestId/taskId must be a non-empty string',
        );
      }
      final id = rawId.trim();
      if (_cancelAssetGroupTaskImpl(id)) {
        cancelledCount++;
        cancelledTaskIds.add(id);
      }
    }
    if (rawGroupIds != null) {
      final targetGroups = _parseRequestedGroupIds(params).toSet();
      for (final task in _assetGroupTasks.values.toList(growable: false)) {
        if (task.priority == PocketAssetGroupPriority.low &&
            task.groupIds.any(targetGroups.contains) &&
            !cancelledTaskIds.contains(task.taskId)) {
          task.token.cancel();
          cancelledCount++;
          cancelledTaskIds.add(task.taskId);
        }
      }
    }
    return <String, dynamic>{
      'ok': true,
      'cancelled': cancelledCount > 0,
      'cancelledCount': cancelledCount,
      'cancelledTaskIds': cancelledTaskIds,
    };
  }
}
