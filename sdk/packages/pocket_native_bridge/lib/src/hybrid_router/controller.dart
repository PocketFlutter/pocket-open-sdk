part of '../hybrid_router.dart';

/// Coordinates a canonical LIFO stack across Pocket, Flutter, and Native routes.
final class PocketHybridRouterController {
  PocketHybridRouterController({
    GlobalKey<NavigatorState>? navigatorKey,
    Map<String, PocketHybridRouteWidgetBuilder> routeBuilders =
        const <String, PocketHybridRouteWidgetBuilder>{},
    PocketHybridRouterTransport? transport,
    String rootUri = 'pocket://showcase/root',
    String? rootTitle,
  }) : _navigatorKey = navigatorKey,
       _routeBuilders = Map<String, PocketHybridRouteWidgetBuilder>.unmodifiable(
         routeBuilders,
       ),
       _transport = transport {
    final rootKind = PocketHybridRouteTargetKind.fromUri(rootUri);
    _stack.add(
      PocketHybridRouteEntry(
        entryId: 'route-0',
        uri: rootUri.trim(),
        targetKind: rootKind,
        title: rootTitle,
      ),
    );
    _transportSub = _transport?.events.listen(_handleTransportEvent);
  }

  final GlobalKey<NavigatorState>? _navigatorKey;
  final Map<String, PocketHybridRouteWidgetBuilder> _routeBuilders;
  final PocketHybridRouterTransport? _transport;

  final List<PocketHybridRouteEntry> _stack = <PocketHybridRouteEntry>[];
  final Map<String, Completer<PocketHybridRouteResult>> _routeCompletions =
      <String, Completer<PocketHybridRouteResult>>{};
  final Map<String, Route<PocketHybridRouteResult>> _navigatorRoutes =
      <String, Route<PocketHybridRouteResult>>{};
  final Set<String> _nativePresentedEntries = <String>{};
  final Set<String> _programmaticPops = <String>{};
  final StreamController<Map<String, dynamic>> _eventsController =
      StreamController<Map<String, dynamic>>.broadcast(sync: true);
  StreamSubscription<Map<String, dynamic>>? _transportSub;

  int _seq = 0;
  bool _canPopInPocket = false;
  bool _disposed = false;

  /// Whether this controller has been disposed.
  bool get isDisposed => _disposed;

  /// Broadcast stream of hybrid router events (`stackChanged`, `result`,
  /// `nativeOpenRequest`, `backRequested`).
  Stream<Map<String, dynamic>> get events => _eventsController.stream;

  /// Whether Pocket currently owns internal back handling.
  bool get canPopInPocket => _canPopInPocket;

  /// Whether native swipe/system back gesture is enabled (`!canPopInPocket`).
  bool get nativeGestureEnabled => !_canPopInPocket;

  /// Immutable view of the current LIFO stack.
  List<PocketHybridRouteEntry> get stack =>
      List<PocketHybridRouteEntry>.unmodifiable(_stack);

  /// Snapshot of the current stack and gesture state.
  PocketHybridRouteStackSnapshot get stackSnapshot =>
      PocketHybridRouteStackSnapshot(
        entries: List<PocketHybridRouteEntry>.unmodifiable(_stack),
        canPopInPocket: _canPopInPocket,
        nativeGestureEnabled: nativeGestureEnabled,
      );

  /// Future resolving when [entryId] pops or is replaced.
  Future<PocketHybridRouteResult> waitForResult(String entryId) {
    final existing = _routeCompletions[entryId];
    if (existing != null) return existing.future;
    return Future<PocketHybridRouteResult>.error(
      StateError('No active route completion for "$entryId"'),
    );
  }

  /// Pushes a new route onto the hybrid LIFO stack.
  Future<Map<String, dynamic>> push({
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? presentation,
    String? title,
  }) async {
    _ensureNotDisposed();
    final trimmedUri = uri.trim();
    final targetKind = PocketHybridRouteTargetKind.fromUri(trimmedUri);
    final entryId = 'route-${++_seq}';
    final copiedParams = Map<String, dynamic>.unmodifiable(
      Map<String, dynamic>.from(params),
    );
    final entry = PocketHybridRouteEntry(
      entryId: entryId,
      uri: trimmedUri,
      targetKind: targetKind,
      title: title,
      params: copiedParams,
      presentation: presentation,
    );
    _stack.add(entry);
    _routeCompletions[entryId] = Completer<PocketHybridRouteResult>();

    await _syncCanPopFromTop(awaitTransport: true);
    if (_disposed) return _abortedRouteResult(entry);
    _emit(<String, dynamic>{
      'type': 'stackChanged',
      ...stackSnapshot.toJson(),
    });

    final hasCustomBuilder = _hasCustomBuilder(trimmedUri);
    var presentedByNative = false;
    if (targetKind == PocketHybridRouteTargetKind.native) {
      _emit(<String, dynamic>{
        'type': 'nativeOpenRequest',
        'entryId': entryId,
        'uri': trimmedUri,
        if (title != null) 'title': title,
        'params': copiedParams,
      });
      if (!hasCustomBuilder && _transport != null) {
        final response = await _transport.push(
          entryId: entryId,
          uri: trimmedUri,
          params: copiedParams,
          presentation: presentation,
          title: title,
        );
        if (_disposed) return _abortedRouteResult(entry);
        if (response['presented'] == true) {
          presentedByNative = true;
          _nativePresentedEntries.add(entryId);
        }
      }
    }

    final navState = _navigatorKey?.currentState;
    if (!presentedByNative && navState != null && navState.mounted) {
      final route = _buildMaterialRoute(entry);
      _navigatorRoutes[entry.entryId] = route;
      navState.push(route);
      _watchRoutePop(entry, route);
    }

    return <String, dynamic>{
      'entryId': entry.entryId,
      'uri': entry.uri,
      'targetKind': entry.targetKind.name,
      if (entry.title != null) 'title': entry.title,
      'stackDepth': _stack.length,
      'accepted': true,
    };
  }

  /// Pops the top route (or matching [entryId]) and emits its result.
  Future<Map<String, dynamic>> pop({
    String? entryId,
    Object? result,
    bool cancelled = false,
    String? reason,
  }) async {
    _ensureNotDisposed();
    if (_stack.length <= 1) {
      return <String, dynamic>{'popped': false, 'stackDepth': _stack.length};
    }
    final index = entryId == null
        ? _stack.length - 1
        : _stack.indexWhere((e) => e.entryId == entryId);
    if (index <= 0) {
      return <String, dynamic>{'popped': false, 'stackDepth': _stack.length};
    }

    final entry = _stack.removeAt(index);
    _nativePresentedEntries.remove(entry.entryId);
    final routeResult = PocketHybridRouteResult(
      entryId: entry.entryId,
      uri: entry.uri,
      cancelled: cancelled,
      value: result,
      reason: reason,
    );
    _completeRoute(entry.entryId, routeResult);

    final route = _navigatorRoutes.remove(entry.entryId);
    if (route != null && route.isActive) {
      _programmaticPops.add(entry.entryId);
      final navState = _navigatorKey?.currentState;
      if (navState != null && navState.mounted) {
        if (route.isCurrent) {
          navState.pop(routeResult);
        } else {
          navState.removeRoute(route);
        }
      }
    }

    await _transport?.pop(
      entryId: entry.entryId,
      result: result,
      cancelled: cancelled,
      reason: reason,
    );
    if (_disposed) {
      return <String, dynamic>{
        'popped': true,
        'entryId': entry.entryId,
        'uri': entry.uri,
        'cancelled': cancelled,
        'value': result,
        if (reason != null) 'reason': reason,
        'stackDepth': _stack.length,
      };
    }

    await _syncCanPopFromTop(awaitTransport: true);
    if (_disposed) {
      return <String, dynamic>{
        'popped': true,
        'entryId': entry.entryId,
        'uri': entry.uri,
        'cancelled': cancelled,
        'value': result,
        if (reason != null) 'reason': reason,
        'stackDepth': _stack.length,
      };
    }
    _emit(<String, dynamic>{'type': 'result', ...routeResult.toJson()});
    _emit(<String, dynamic>{
      'type': 'stackChanged',
      ...stackSnapshot.toJson(),
    });

    return <String, dynamic>{
      'popped': true,
      'entryId': entry.entryId,
      'uri': entry.uri,
      'cancelled': cancelled,
      'value': result,
      if (reason != null) 'reason': reason,
      'stackDepth': _stack.length,
    };
  }

  /// Replaces the current top route with a new [uri].
  Future<Map<String, dynamic>> replace({
    required String uri,
    Map<String, dynamic> params = const <String, dynamic>{},
    String? title,
  }) async {
    _ensureNotDisposed();
    final trimmedUri = uri.trim();
    final targetKind = PocketHybridRouteTargetKind.fromUri(trimmedUri);
    final copiedParams = Map<String, dynamic>.unmodifiable(
      Map<String, dynamic>.from(params),
    );

    if (_stack.length <= 1) {
      final root = _stack.first;
      final oldWasNativePresented = _nativePresentedEntries.remove(
        root.entryId,
      );
      final hasCustomBuilder = _hasCustomBuilder(trimmedUri);
      final updated = PocketHybridRouteEntry(
        entryId: root.entryId,
        uri: trimmedUri,
        targetKind: targetKind,
        title: title,
        params: copiedParams,
        canPopInPocket: root.canPopInPocket,
      );
      _stack[0] = updated;
      if (targetKind == PocketHybridRouteTargetKind.native) {
        _emit(<String, dynamic>{
          'type': 'nativeOpenRequest',
          'entryId': updated.entryId,
          'uri': trimmedUri,
          if (title != null) 'title': title,
          'params': copiedParams,
        });
      }
      if (targetKind == PocketHybridRouteTargetKind.native &&
          !hasCustomBuilder &&
          _transport != null) {
        final response = oldWasNativePresented
            ? await _transport.replace(
                entryId: updated.entryId,
                uri: trimmedUri,
                params: copiedParams,
                title: title,
              )
            : await _transport.push(
                entryId: updated.entryId,
                uri: trimmedUri,
                params: copiedParams,
                title: title,
              );
        if (_disposed) {
          return _abortedRouteResult(updated, replacedEntryId: root.entryId);
        }
        if (response['presented'] == true) {
          _nativePresentedEntries.add(updated.entryId);
        } else if (oldWasNativePresented) {
          await _transport.pop(
            entryId: root.entryId,
            cancelled: true,
            reason: 'replaced',
          );
          if (_disposed) {
            return _abortedRouteResult(updated, replacedEntryId: root.entryId);
          }
        }
      } else if (oldWasNativePresented) {
        await _transport?.pop(
          entryId: root.entryId,
          cancelled: true,
          reason: 'replaced',
        );
        if (_disposed) {
          return _abortedRouteResult(updated, replacedEntryId: root.entryId);
        }
      }
      await _syncCanPopFromTop(awaitTransport: true);
      if (_disposed) {
        return _abortedRouteResult(updated, replacedEntryId: root.entryId);
      }
      _emit(<String, dynamic>{
        'type': 'stackChanged',
        ...stackSnapshot.toJson(),
      });
      return <String, dynamic>{
        'entryId': updated.entryId,
        'uri': updated.uri,
        'targetKind': updated.targetKind.name,
        if (updated.title != null) 'title': updated.title,
        'replacedEntryId': root.entryId,
        'stackDepth': _stack.length,
        'accepted': true,
      };
    }

    final oldEntry = _stack.removeLast();
    final oldWasNativePresented = _nativePresentedEntries.remove(
      oldEntry.entryId,
    );
    final oldResult = PocketHybridRouteResult(
      entryId: oldEntry.entryId,
      uri: oldEntry.uri,
      cancelled: true,
      reason: 'replaced',
    );
    _completeRoute(oldEntry.entryId, oldResult);
    _emit(<String, dynamic>{'type': 'result', ...oldResult.toJson()});

    final newEntryId = 'route-${++_seq}';
    final newEntry = PocketHybridRouteEntry(
      entryId: newEntryId,
      uri: trimmedUri,
      targetKind: targetKind,
      title: title,
      params: copiedParams,
    );
    _stack.add(newEntry);
    _routeCompletions[newEntryId] = Completer<PocketHybridRouteResult>();

    final hasCustomBuilder = _hasCustomBuilder(trimmedUri);
    var presentedByNative = false;
    if (targetKind == PocketHybridRouteTargetKind.native) {
      _emit(<String, dynamic>{
        'type': 'nativeOpenRequest',
        'entryId': newEntryId,
        'uri': trimmedUri,
        if (title != null) 'title': title,
        'params': copiedParams,
      });
      if (!hasCustomBuilder && _transport != null) {
        final response = oldWasNativePresented
            ? await _transport.replace(
                entryId: newEntryId,
                uri: trimmedUri,
                params: copiedParams,
                title: title,
              )
            : await _transport.push(
                entryId: newEntryId,
                uri: trimmedUri,
                params: copiedParams,
                title: title,
              );
        if (_disposed) {
          return _abortedRouteResult(newEntry, replacedEntryId: oldEntry.entryId);
        }
        if (response['presented'] == true) {
          presentedByNative = true;
          _nativePresentedEntries.add(newEntryId);
        } else if (oldWasNativePresented) {
          await _transport.pop(
            entryId: oldEntry.entryId,
            cancelled: true,
            reason: 'replaced',
          );
          if (_disposed) {
            return _abortedRouteResult(
              newEntry,
              replacedEntryId: oldEntry.entryId,
            );
          }
        }
      } else if (oldWasNativePresented) {
        await _transport?.pop(
          entryId: oldEntry.entryId,
          cancelled: true,
          reason: 'replaced',
        );
        if (_disposed) {
          return _abortedRouteResult(newEntry, replacedEntryId: oldEntry.entryId);
        }
      }
    } else if (oldWasNativePresented) {
      await _transport?.pop(
        entryId: oldEntry.entryId,
        cancelled: true,
        reason: 'replaced',
      );
      if (_disposed) {
        return _abortedRouteResult(newEntry, replacedEntryId: oldEntry.entryId);
      }
    }

    final oldRoute = _navigatorRoutes.remove(oldEntry.entryId);
    final navState = _navigatorKey?.currentState;
    if (navState != null && navState.mounted && !presentedByNative) {
      final newRoute = _buildMaterialRoute(newEntry);
      _navigatorRoutes[newEntry.entryId] = newRoute;
      if (oldRoute != null && oldRoute.isActive) {
        _programmaticPops.add(oldEntry.entryId);
        navState.replace(oldRoute: oldRoute, newRoute: newRoute);
      } else {
        navState.push(newRoute);
      }
      _watchRoutePop(newEntry, newRoute);
    } else if (oldRoute != null &&
        oldRoute.isActive &&
        navState != null &&
        navState.mounted) {
      _programmaticPops.add(oldEntry.entryId);
      navState.removeRoute(oldRoute);
    }

    await _syncCanPopFromTop(awaitTransport: true);
    if (_disposed) {
      return _abortedRouteResult(newEntry, replacedEntryId: oldEntry.entryId);
    }
    _emit(<String, dynamic>{
      'type': 'stackChanged',
      ...stackSnapshot.toJson(),
    });
    return <String, dynamic>{
      'entryId': newEntry.entryId,
      'uri': newEntry.uri,
      'targetKind': newEntry.targetKind.name,
      if (newEntry.title != null) 'title': newEntry.title,
      'replacedEntryId': oldEntry.entryId,
      'stackDepth': _stack.length,
      'accepted': true,
    };
  }

  /// Updates whether Pocket handles back navigation internally.
  Future<Map<String, dynamic>> setPocketCanPop(
    bool canPop, {
    String? routeId,
  }) async {
    _ensureNotDisposed();
    if (_stack.isEmpty) {
      _canPopInPocket = canPop;
      await _transport?.setCanPop(canPop, routeId: routeId);
    } else {
      final targetIndex = routeId != null
          ? _stack.indexWhere((e) => e.entryId == routeId)
          : _stack.length - 1;
      if (targetIndex >= 0) {
        _stack[targetIndex] = _stack[targetIndex].copyWith(
          canPopInPocket: canPop,
        );
        if (targetIndex == _stack.length - 1) {
          _canPopInPocket = canPop;
          await _transport?.setCanPop(canPop, routeId: routeId);
        } else {
          await _syncCanPopFromTop(awaitTransport: true);
        }
      } else {
        await _syncCanPopFromTop(awaitTransport: true);
      }
    }
    _emit(<String, dynamic>{
      'type': 'stackChanged',
      ...stackSnapshot.toJson(),
    });
    return <String, dynamic>{
      'canPop': _canPopInPocket,
      'nativeGestureEnabled': nativeGestureEnabled,
    };
  }

  /// Coordinates a native/system back press against Pocket & stack state.
  Future<bool> handleNativeBack() async {
    _ensureNotDisposed();
    if (_canPopInPocket) {
      _emit(<String, dynamic>{
        'type': 'backRequested',
        'stackDepth': _stack.length,
      });
      return true;
    }
    if (_stack.length > 1) {
      await pop(cancelled: true, reason: 'native_back');
      return true;
    }
    return false;
  }

  /// Disposes stream controllers, subscriptions, and owned transport state.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final entry in _stack.skip(1)) {
      _completeRoute(
        entry.entryId,
        PocketHybridRouteResult(
          entryId: entry.entryId,
          uri: entry.uri,
          cancelled: true,
          reason: 'disposed',
        ),
      );
    }
    _routeCompletions.clear();
    _navigatorRoutes.clear();
    _nativePresentedEntries.clear();
    _programmaticPops.clear();
    final transportSub = _transportSub;
    _transportSub = null;
    if (transportSub != null) {
      unawaited(transportSub.cancel());
    }
    await _transport?.dispose();
    if (!_eventsController.isClosed) {
      unawaited(_eventsController.close());
    }
  }

  bool _hasCustomBuilder(String uri) {
    if (_routeBuilders.containsKey(uri)) return true;
    final parsed = Uri.tryParse(uri);
    return parsed != null &&
        parsed.host.isNotEmpty &&
        _routeBuilders.containsKey(parsed.host);
  }

  MaterialPageRoute<PocketHybridRouteResult> _buildMaterialRoute(
    PocketHybridRouteEntry entry,
  ) {
    final parsedUri = Uri.tryParse(entry.uri);
    final builder =
        _routeBuilders[entry.uri] ??
        (parsedUri != null && parsedUri.host.isNotEmpty
            ? _routeBuilders[parsedUri.host]
            : null);
    return MaterialPageRoute<PocketHybridRouteResult>(
      settings: RouteSettings(name: entry.uri, arguments: entry.params),
      builder: (context) => builder != null
          ? builder(context, entry, this)
          : _PocketHybridNativePage(entry: entry, router: this),
    );
  }

  Map<String, dynamic> _abortedRouteResult(
    PocketHybridRouteEntry entry, {
    String? replacedEntryId,
  }) => <String, dynamic>{
    'entryId': entry.entryId,
    'uri': entry.uri,
    'targetKind': entry.targetKind.name,
    if (entry.title != null) 'title': entry.title,
    if (replacedEntryId != null) 'replacedEntryId': replacedEntryId,
    'stackDepth': _stack.length,
    'accepted': false,
  };

  void _watchRoutePop(
    PocketHybridRouteEntry entry,
    Route<PocketHybridRouteResult> route,
  ) {
    unawaited(
      route.popped.then((routeResult) {
        _navigatorRoutes.remove(entry.entryId);
        if (_programmaticPops.remove(entry.entryId) || _disposed) {
          return;
        }
        final idx = _stack.indexWhere((e) => e.entryId == entry.entryId);
        if (idx <= 0) {
          return;
        }
        _stack.removeAt(idx);
        _nativePresentedEntries.remove(entry.entryId);
        unawaited(_syncCanPopFromTop(awaitTransport: false));
        final resolved =
            routeResult ??
            PocketHybridRouteResult(
              entryId: entry.entryId,
              uri: entry.uri,
              cancelled: true,
              reason: 'navigator_pop',
            );
        _completeRoute(entry.entryId, resolved);
        if (!_disposed && !_eventsController.isClosed) {
          _emit(<String, dynamic>{'type': 'result', ...resolved.toJson()});
          _emit(<String, dynamic>{
            'type': 'stackChanged',
            ...stackSnapshot.toJson(),
          });
        }
      }),
    );
  }

  void _handleTransportEvent(Map<String, dynamic> event) {
    if (_disposed) return;
    final type = event['type'];
    if (type == 'popRequest') {
      final entryId = event['entryId'] as String?;
      if (entryId != null && _stack.any((e) => e.entryId == entryId)) {
        unawaited(
          pop(
            entryId: entryId,
            result: event.containsKey('value') ? event['value'] : event['result'],
            cancelled: event['cancelled'] == true,
            reason: event['reason'] as String?,
          ),
        );
      }
      return;
    }
    if (type == 'pushRequest') {
      final uri = event['uri'];
      if (uri is String && uri.trim().isNotEmpty) {
        final rawParams = event['params'];
        unawaited(
          push(
            uri: uri,
            title: event['title'] as String?,
            presentation: event['presentation'] as String?,
            params: rawParams is Map
                ? Map<String, dynamic>.from(rawParams)
                : const <String, dynamic>{},
          ),
        );
      }
      return;
    }
    _emit(event);
  }

  Future<void> _syncCanPopFromTop({bool awaitTransport = false}) async {
    final next = _stack.isNotEmpty ? _stack.last.canPopInPocket : false;
    if (_canPopInPocket == next) return;
    _canPopInPocket = next;
    final future = _transport?.setCanPop(next);
    if (future == null) return;
    if (awaitTransport) {
      await future;
    } else {
      unawaited(future);
    }
  }

  void _completeRoute(String entryId, PocketHybridRouteResult result) {
    final completer = _routeCompletions.remove(entryId);
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
  }

  void _emit(Map<String, dynamic> event) {
    if (_disposed || _eventsController.isClosed) return;
    _eventsController.add(event);
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('PocketHybridRouterController is disposed');
    }
  }
}
