import 'dart:async';
import 'dart:collection';

import 'package:flutter/widgets.dart';

import 'pocket_config.dart';
import 'pocket_open_trace.dart';
import 'pocket_session.dart';

part 'pocket_session_pool/lease_and_scope.dart';

/// Asynchronous or synchronous builder producing a [PocketAppConfig] for a pool key.
typedef PocketSessionConfigBuilder = FutureOr<PocketAppConfig> Function();

/// Composite cache and isolation key for pooled [PocketSession] instances.
@immutable
final class PocketSessionKey {
  const PocketSessionKey({
    required this.environment,
    required this.appId,
    this.accountId = '',
    this.variant = '',
  });

  final String environment;
  final String appId;
  final String accountId;
  final String variant;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PocketSessionKey &&
          runtimeType == other.runtimeType &&
          environment == other.environment &&
          appId == other.appId &&
          accountId == other.accountId &&
          variant == other.variant;

  @override
  int get hashCode => Object.hash(environment, appId, accountId, variant);

  @override
  String toString() =>
      'PocketSessionKey(environment: $environment, appId: $appId, '
      'accountId: $accountId, variant: $variant)';
}

final class _PoolEntry {
  _PoolEntry(this.key);

  final PocketSessionKey key;
  PocketSession? session;
  Future<PocketSession>? inFlightInit;
  PocketSession? pendingCandidate;
  Future<bool>? inFlightCandidate;
  int pendingAcquirers = 0;
  final Set<PocketSessionLease> leases = <PocketSessionLease>{};
  bool evicted = false;

  bool get inUse => leases.isNotEmpty || pendingAcquirers > 0;
}

/// Bounded LRU pool of [PocketSession] instances with single-flight coalescing,
/// account isolation, and atomic background candidate updates.
final class PocketSessionPool {
  PocketSessionPool({this.maxEntries = 8}) {
    if (maxEntries < 1) {
      throw ArgumentError.value(maxEntries, 'maxEntries', 'Must be >= 1');
    }
  }

  /// Maximum number of retained sessions before idle LRU entries are evicted.
  final int maxEntries;

  final LinkedHashMap<PocketSessionKey, _PoolEntry> _entries =
      LinkedHashMap<PocketSessionKey, _PoolEntry>();
  bool _disposed = false;

  /// Number of entries currently tracked by this pool.
  int get length => _entries.length;

  /// Whether [dispose] has been called on this pool.
  bool get isDisposed => _disposed;

  /// Whether [key] currently exists in the pool.
  bool contains(PocketSessionKey key) => _entries.containsKey(key);

  /// Whether [key] currently has at least one active or pending lease.
  bool isInUse(PocketSessionKey key) => _entries[key]?.inUse ?? false;

  /// Returns the current [PocketSession] for [key], if any.
  PocketSession? sessionFor(PocketSessionKey key) => _entries[key]?.session;

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('PocketSessionPool has been disposed');
    }
  }

  void _touch(PocketSessionKey key) {
    final entry = _entries.remove(key);
    if (entry != null) _entries[key] = entry;
  }

  /// Prewarms a hidden background [PocketSession] for [key], coalescing
  /// duplicate in-flight initialization requests onto a single task.
  Future<PocketSession> prewarm(
    PocketSessionKey key,
    PocketSessionConfigBuilder configBuilder, {
    PocketLaunchPolicy launchPolicy = PocketLaunchPolicy.cacheFirst,
    String? hostVersion,
  }) {
    _ensureNotDisposed();
    final existing = _entries[key];
    if (existing != null) {
      _touch(key);
      final inFlight = existing.inFlightInit;
      if (inFlight != null) return inFlight;
      final session = existing.session;
      if (session != null && session.ready && session.failure == null) {
        return Future<PocketSession>.value(session);
      }
      _entries.remove(key);
      existing.evicted = true;
      if (session != null) unawaited(_closeQuietly(session));
      if (existing.pendingCandidate != null) {
        unawaited(_closeQuietly(existing.pendingCandidate!));
      }
    }
    final entry = _PoolEntry(key);
    _entries[key] = entry;
    final initFuture = _runInit(
      entry,
      configBuilder,
      launchPolicy: launchPolicy,
      hostVersion: hostVersion,
      forForeground: false,
    );
    entry.inFlightInit = initFuture;
    return initFuture;
  }

  /// Acquires an active [PocketSessionLease] for [key], coalescing onto any
  /// matching in-flight initialization or reusing an existing warm session.
  Future<PocketSessionLease> acquire(
    PocketSessionKey key,
    PocketSessionConfigBuilder configBuilder, {
    PocketLaunchPolicy launchPolicy = PocketLaunchPolicy.cacheFirst,
    String? hostVersion,
  }) async {
    _ensureNotDisposed();
    var entry = _entries[key];
    if (entry != null &&
        entry.inFlightInit == null &&
        (entry.session == null ||
            !entry.session!.ready ||
            entry.session!.failure != null)) {
      _entries.remove(key);
      entry.evicted = true;
      if (entry.session != null) unawaited(_closeQuietly(entry.session!));
      if (entry.pendingCandidate != null) {
        unawaited(_closeQuietly(entry.pendingCandidate!));
      }
      entry = null;
    }

    if (entry == null) {
      entry = _PoolEntry(key);
      _entries[key] = entry;
      entry.pendingAcquirers++;
      try {
        final initFuture = _runInit(
          entry,
          configBuilder,
          launchPolicy: launchPolicy,
          hostVersion: hostVersion,
          forForeground: true,
        );
        entry.inFlightInit = initFuture;
        final session = await initFuture;
        if (_disposed || entry.evicted) {
          throw StateError('Session for $key was evicted before acquire');
        }
        if (!session.foreground) {
          await session.setForeground(true);
        }
        final trace =
            session.activeOpenTrace ??
            session.beginOpenTrace(
              environment: key.environment,
              accountId: key.accountId,
              launchKind: PocketLaunchKind.cachedRestart,
              hostVersion: hostVersion,
              cacheHit: true,
            );
        _touch(key);
        final lease = PocketSessionLease._(
          pool: this,
          entry: entry,
          session: session,
          trace: trace,
        );
        entry.leases.add(lease);
        return lease;
      } finally {
        entry.pendingAcquirers--;
      }
    }

    _touch(key);
    entry.pendingAcquirers++;
    try {
      if (entry.leases.isEmpty && entry.pendingCandidate != null) {
        await _promoteCandidate(entry);
      }
      final inFlight = entry.inFlightInit;
      final PocketSession session;
      final PocketOpenTrace trace;
      if (inFlight != null) {
        session = await inFlight;
        if (_disposed || entry.evicted) {
          throw StateError('Session for $key was evicted before acquire');
        }
        trace =
            session.activeOpenTrace ??
            session.beginOpenTrace(
              environment: key.environment,
              accountId: key.accountId,
              hostVersion: hostVersion,
            );
      } else {
        final existingSession = entry.session;
        if (existingSession == null ||
            !existingSession.ready ||
            existingSession.failure != null) {
          throw StateError('Pool entry for $key is not ready');
        }
        session = existingSession;
        trace = session.beginOpenTrace(
          environment: key.environment,
          accountId: key.accountId,
          launchKind: PocketLaunchKind.warmReuse,
          hostVersion: hostVersion,
          cacheHit: true,
        );
        trace.markReady(actualBuild: session.active?.build);
      }
      if (!session.foreground) {
        await session.setForeground(true);
      }
      if (_disposed || entry.evicted) {
        await _closeQuietly(session);
        throw StateError('Session for $key was evicted before acquire');
      }
      final lease = PocketSessionLease._(
        pool: this,
        entry: entry,
        session: session,
        trace: trace,
      );
      entry.leases.add(lease);
      return lease;
    } finally {
      entry.pendingAcquirers--;
    }
  }

  Future<PocketSession> _runInit(
    _PoolEntry entry,
    PocketSessionConfigBuilder configBuilder, {
    required PocketLaunchPolicy launchPolicy,
    required String? hostVersion,
    required bool forForeground,
  }) async {
    PocketSession? created;
    try {
      final config = await configBuilder();
      if (_disposed || entry.evicted) {
        throw StateError('Session pool entry ${entry.key} was evicted');
      }
      if (config.appId != entry.key.appId) {
        throw ArgumentError.value(
          config.appId,
          'config.appId',
          'Must match PocketSessionKey.appId (${entry.key.appId})',
        );
      }
      final session = PocketSession(config: config);
      created = session;
      entry.session = session;
      if (!forForeground) {
        unawaited(session.setForeground(false).catchError((Object _) {}));
      }
      session.beginOpenTrace(
        environment: entry.key.environment,
        accountId: entry.key.accountId,
        hostVersion: hostVersion,
      );
      await session.initialize(launchPolicy: launchPolicy);
      if (_disposed || entry.evicted) {
        await _closeQuietly(session);
        throw StateError('Session pool entry ${entry.key} was evicted');
      }
      entry.inFlightInit = null;
      _evictOverflow();
      return session;
    } catch (_) {
      entry.inFlightInit = null;
      if (identical(_entries[entry.key], entry)) {
        _entries.remove(entry.key);
      }
      entry.evicted = true;
      if (created != null) {
        await _closeQuietly(created);
      }
      rethrow;
    }
  }

  /// Prepares an update in an isolated background candidate session without
  /// disturbing an active foreground session.
  ///
  /// When the active session is currently leased (`inUse`), the candidate is
  /// staged and swapped in atomically once the lease is released; otherwise it
  /// swaps immediately. If preparation fails, the candidate is discarded and
  /// the healthy session remains untouched (`false`).
  Future<bool> stageCandidateUpdate(
    PocketSessionKey key,
    PocketSessionConfigBuilder configBuilder, {
    PocketLaunchPolicy launchPolicy = PocketLaunchPolicy.networkFirst,
    String? hostVersion,
  }) {
    _ensureNotDisposed();
    final entry = _entries[key];
    if (entry == null) {
      return prewarm(
        key,
        configBuilder,
        launchPolicy: launchPolicy,
        hostVersion: hostVersion,
      ).then((_) => true, onError: (Object _) => false);
    }
    final existingCandidateTask = entry.inFlightCandidate;
    if (existingCandidateTask != null) return existingCandidateTask;
    final task = _prepareCandidate(
      entry,
      configBuilder,
      launchPolicy: launchPolicy,
      hostVersion: hostVersion,
    );
    entry.inFlightCandidate = task;
    return task;
  }

  Future<bool> _prepareCandidate(
    _PoolEntry entry,
    PocketSessionConfigBuilder configBuilder, {
    required PocketLaunchPolicy launchPolicy,
    required String? hostVersion,
  }) async {
    PocketSession? candidate;
    try {
      if (entry.inFlightInit != null) {
        try {
          await entry.inFlightInit;
        } catch (_) {}
      }
      if (_disposed || entry.evicted || !identical(_entries[entry.key], entry)) {
        return false;
      }
      final config = await configBuilder();
      if (_disposed || entry.evicted || !identical(_entries[entry.key], entry)) {
        return false;
      }
      candidate = PocketSession(config: config);
      unawaited(candidate.setForeground(false).catchError((Object _) {}));
      candidate.beginOpenTrace(
        environment: entry.key.environment,
        accountId: entry.key.accountId,
        hostVersion: hostVersion,
      );
      await candidate.initialize(launchPolicy: launchPolicy);
      if (_disposed ||
          entry.evicted ||
          !identical(_entries[entry.key], entry) ||
          !candidate.ready ||
          candidate.failure != null) {
        await _closeQuietly(candidate);
        return false;
      }
      final previousPending = entry.pendingCandidate;
      entry.pendingCandidate = candidate;
      candidate = null;
      if (previousPending != null) {
        await _closeQuietly(previousPending);
      }
      if (!entry.inUse) {
        await _promoteCandidate(entry);
      }
      return true;
    } catch (_) {
      if (candidate != null) {
        await _closeQuietly(candidate);
      }
      return false;
    } finally {
      entry.inFlightCandidate = null;
    }
  }

  Future<void> _promoteCandidate(_PoolEntry entry) async {
    final candidate = entry.pendingCandidate;
    if (candidate == null ||
        entry.leases.isNotEmpty ||
        entry.evicted ||
        _disposed) {
      return;
    }
    entry.pendingCandidate = null;
    final previous = entry.session;
    entry.session = candidate;
    if (previous != null) {
      await _closeQuietly(previous);
    }
  }

  Future<void> _releaseLease(_PoolEntry entry, PocketSessionLease lease) async {
    entry.leases.remove(lease);
    if (_disposed || entry.evicted || !identical(_entries[entry.key], entry)) {
      return;
    }
    _touch(entry.key);
    if (!entry.inUse) {
      final session = entry.session;
      if (session != null && session.foreground) {
        try {
          await session.setForeground(false);
        } catch (_) {}
      }
      if (!_disposed &&
          !entry.evicted &&
          !entry.inUse &&
          entry.pendingCandidate != null) {
        await _promoteCandidate(entry);
      }
      _evictOverflow();
    }
  }

  void _evictOverflow() {
    while (_entries.length > maxEntries) {
      PocketSessionKey? victimKey;
      for (final candidate in _entries.entries) {
        final entry = candidate.value;
        if (!entry.inUse &&
            entry.inFlightInit == null &&
            entry.inFlightCandidate == null) {
          victimKey = candidate.key;
          break;
        }
      }
      if (victimKey == null) break;
      final victim = _entries.remove(victimKey);
      if (victim != null) {
        victim.evicted = true;
        if (victim.pendingCandidate != null) {
          unawaited(_closeQuietly(victim.pendingCandidate!));
        }
        if (victim.session != null) {
          unawaited(_closeQuietly(victim.session!));
        }
      }
    }
  }

  Future<void> _evictEntry(_PoolEntry entry) async {
    entry.evicted = true;
    for (final lease in List<PocketSessionLease>.of(entry.leases)) {
      lease._forceDetachOnEviction();
    }
    entry.leases.clear();
    final pendingCandidate = entry.pendingCandidate;
    entry.pendingCandidate = null;
    final session = entry.session;
    entry.session = null;
    await Future.wait<void>(<Future<void>>[
      if (pendingCandidate != null) _closeQuietly(pendingCandidate),
      if (session != null) _closeQuietly(session),
    ]);
  }

  /// Evicts and disposes the pooled session for [key], if present.
  Future<void> evict(PocketSessionKey key) async {
    final entry = _entries.remove(key);
    if (entry == null) return;
    await _evictEntry(entry);
  }

  /// Disposes and removes all pooled sessions belonging to [accountId].
  Future<void> evictAccount(String accountId) async {
    final matching = _entries.entries
        .where((e) => e.key.accountId == accountId)
        .map((e) => e.key)
        .toList(growable: false);
    await Future.wait<void>(matching.map(evict));
  }

  /// Disposes and removes all pooled sessions that do not belong to [nextAccountId].
  Future<void> switchAccount(String nextAccountId) async {
    final staleKeys = _entries.entries
        .where((e) => e.key.accountId != nextAccountId)
        .map((e) => e.key)
        .toList(growable: false);
    await Future.wait<void>(staleKeys.map(evict));
  }

  /// Evicts and disposes every session currently held by this pool.
  Future<void> clear() async {
    final entries = _entries.values.toList(growable: false);
    _entries.clear();
    await Future.wait<void>(entries.map(_evictEntry));
  }

  /// Permanently disposes this pool and all retained sessions.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await clear();
  }

  static Future<void> _closeQuietly(PocketSession session) async {
    try {
      await session.close();
    } catch (_) {}
  }
}
