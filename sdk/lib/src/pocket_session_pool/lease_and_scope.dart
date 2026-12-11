part of '../pocket_session_pool.dart';

/// Active page/surface lease on a pooled [PocketSession].
///
/// Page-scoped listeners and subscriptions registered on the lease are
/// automatically detached when [release] runs or when the owning account is
/// evicted.
final class PocketSessionLease {
  PocketSessionLease._({
    required PocketSessionPool pool,
    required _PoolEntry entry,
    required this.session,
    required this.trace,
  }) : _pool = pool,
       _entry = entry,
       key = entry.key;

  final PocketSessionPool _pool;
  final _PoolEntry _entry;

  /// Key identifying the leased session slot.
  final PocketSessionKey key;

  /// Leased [PocketSession] instance ready for mounting in a guest widget.
  final PocketSession session;

  /// Timing trace associated with this `acquire` call.
  final PocketOpenTrace trace;

  final List<VoidCallback> _scopedListeners = <VoidCallback>[];
  final List<PocketSessionEventListener> _scopedEventListeners =
      <PocketSessionEventListener>[];
  final List<StreamSubscription<dynamic>> _scopedSubscriptions =
      <StreamSubscription<dynamic>>[];
  final List<VoidCallback> _scopedCleanups = <VoidCallback>[];
  bool _released = false;

  /// Whether this lease has already been released or evicted.
  bool get isReleased => _released;

  /// Attaches a [ChangeNotifier] listener to [session] scoped to this lease.
  void addScopedListener(VoidCallback listener) {
    if (_released) return;
    _scopedListeners.add(listener);
    session.addListener(listener);
  }

  /// Attaches a bridge [PocketEvent] listener to [session] scoped to this lease.
  void addScopedEventListener(PocketSessionEventListener listener) {
    if (_released) return;
    _scopedEventListeners.add(listener);
    session.addEventListener(listener);
  }

  /// Registers a [StreamSubscription] to be cancelled when this lease releases.
  void addScopedSubscription(StreamSubscription<dynamic> subscription) {
    if (_released) {
      unawaited(subscription.cancel());
      return;
    }
    _scopedSubscriptions.add(subscription);
  }

  /// Registers an arbitrary cleanup callback to run when this lease releases.
  void addScopedCleanup(VoidCallback cleanup) {
    if (_released) return;
    _scopedCleanups.add(cleanup);
  }

  void _detachScopedResources() {
    for (final listener in _scopedListeners) {
      session.removeListener(listener);
    }
    _scopedListeners.clear();
    for (final listener in _scopedEventListeners) {
      session.removeEventListener(listener);
    }
    _scopedEventListeners.clear();
    for (final subscription in _scopedSubscriptions) {
      unawaited(subscription.cancel());
    }
    _scopedSubscriptions.clear();
    for (final cleanup in _scopedCleanups) {
      try {
        cleanup();
      } catch (_) {}
    }
    _scopedCleanups.clear();
  }

  void _forceDetachOnEviction() {
    if (_released) return;
    _released = true;
    _detachScopedResources();
  }

  /// Detaches scoped listeners, backgrounds an idle session, promotes any
  /// staged candidate, and retains the session warm in the pool.
  Future<void> release() {
    if (_released) return Future<void>.value();
    _released = true;
    _detachScopedResources();
    return _pool._releaseLease(_entry, this);
  }
}

/// Widget owning or exposing a [PocketSessionPool] tied to the subtree lifecycle.
final class PocketSessionScope extends StatefulWidget {
  const PocketSessionScope({
    super.key,
    this.pool,
    this.maxEntries = 8,
    required this.child,
  });

  /// Optional externally-owned pool. When omitted, [PocketSessionScope]
  /// creates and disposes its own [PocketSessionPool] with [maxEntries].
  final PocketSessionPool? pool;

  /// Maximum entries for the owned pool when [pool] is omitted.
  final int maxEntries;

  /// Descendant subtree.
  final Widget child;

  /// Returns the nearest ancestor [PocketSessionPool], throwing if absent.
  static PocketSessionPool of(BuildContext context) {
    final pool = maybeOf(context);
    if (pool == null) {
      throw FlutterError('No PocketSessionScope found in widget tree.');
    }
    return pool;
  }

  /// Returns the nearest ancestor [PocketSessionPool], or `null` if absent.
  static PocketSessionPool? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_PocketSessionScopeInherited>()
      ?.pool;

  @override
  State<PocketSessionScope> createState() => _PocketSessionScopeState();
}

final class _PocketSessionScopeState extends State<PocketSessionScope> {
  PocketSessionPool? _ownedPool;

  PocketSessionPool get _effectivePool =>
      widget.pool ??
      (_ownedPool ??= PocketSessionPool(maxEntries: widget.maxEntries));

  @override
  void didUpdateWidget(covariant PocketSessionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pool == null && widget.pool != null && _ownedPool != null) {
      unawaited(_ownedPool!.dispose());
      _ownedPool = null;
    }
  }

  @override
  void dispose() {
    if (_ownedPool != null) {
      unawaited(_ownedPool!.dispose());
      _ownedPool = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PocketSessionScopeInherited(
    pool: _effectivePool,
    child: widget.child,
  );
}

final class _PocketSessionScopeInherited extends InheritedWidget {
  const _PocketSessionScopeInherited({
    required this.pool,
    required super.child,
  });

  final PocketSessionPool pool;

  @override
  bool updateShouldNotify(covariant _PocketSessionScopeInherited oldWidget) =>
      !identical(pool, oldWidget.pool);
}
