import UIAbility from '@ohos.app.ability.UIAbility';
import {
  BinaryMessenger,
  EventChannel,
  EventSink,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  StreamHandler,
} from '@ohos/flutter_ohos';
import { PocketSystemCapabilitiesHandler } from './PocketSystemCapabilitiesHandler';
import { PocketNativeBridgeDirectBridge } from './PocketNativeBridgeDirectBridge';

export type PocketOhosNativeRouteHandler = (
  entryId: string,
  uri: string,
  title: string | null,
  params: Record<string, Object | null>,
  complete: (payload: Record<string, Object | null>) => void,
) => boolean;

interface PresentedOhosRoute {
  entryId: string;
  uri: string;
  title: string | null;
  params: Record<string, Object | null>;
}

/**
 * Shared HarmonyOS hybrid router coordinating `native://` routes, `pocket://`
 * container handoff, and system back interception.
 */
export class PocketHybridRouter {
  private static readonly routeHandlers: Map<string, PocketOhosNativeRouteHandler> =
    new Map<string, PocketOhosNativeRouteHandler>();
  private static readonly presentedStack: Array<PresentedOhosRoute> = [];
  private static readonly completionCallbacks: Map<string, (payload: Record<string, Object | null>) => void> =
    new Map<string, (payload: Record<string, Object | null>) => void>();
  private static canPopInPocketFlag: boolean = false;
  private static sequence: number = 0;
  static bridge: PocketHybridRouterBridge | null = null;

  static registerNativeRoute(routeKey: string, handler: PocketOhosNativeRouteHandler): void {
    PocketHybridRouter.routeHandlers.set(routeKey, handler);
  }

  static unregisterNativeRoute(routeKey: string): void {
    PocketHybridRouter.routeHandlers.delete(routeKey);
  }

  static open(
    uri: string,
    title: string | null = null,
    params: Record<string, Object | null> = {},
    onResult?: (payload: Record<string, Object | null>) => void,
  ): string {
    PocketHybridRouter.sequence += 1;
    const entryId = `ohos-native-${PocketHybridRouter.sequence}`;
    if (onResult !== undefined) {
      PocketHybridRouter.completionCallbacks.set(entryId, onResult);
    }
    PocketHybridRouter.presentRoute(entryId, uri, title, params);
    return entryId;
  }

  static setCanPop(canPop: boolean, _routeId: string | null = null): void {
    PocketHybridRouter.canPopInPocketFlag = canPop;
  }

  static isCanPopInPocket(): boolean {
    return PocketHybridRouter.canPopInPocketFlag;
  }

  static handleSystemBack(): boolean {
    if (PocketHybridRouter.canPopInPocketFlag) {
      PocketHybridRouter.bridge?.emit({ type: 'backRequested' });
      return true;
    }
    if (PocketHybridRouter.presentedStack.length > 0) {
      const top = PocketHybridRouter.presentedStack[PocketHybridRouter.presentedStack.length - 1];
      PocketHybridRouter.finishRoute(top.entryId, {
        cancelled: true,
        reason: 'native_back',
      });
      return true;
    }
    return false;
  }

  static presentRoute(
    entryId: string,
    uri: string,
    title: string | null,
    params: Record<string, Object | null>,
  ): boolean {
    const ability = PocketHybridRouter.bridge?.currentAbility() ?? null;
    const handler = PocketHybridRouter.resolveHandler(uri);
    if (handler !== null) {
      const mounted = handler(entryId, uri, title, params, (payload: Record<string, Object | null>): void => {
        PocketHybridRouter.finishRoute(entryId, payload);
      });
      if (mounted) {
        PocketHybridRouter.presentedStack.push({ entryId, uri, title, params });
      }
      return mounted;
    }
    if (uri.startsWith('native://') && ability !== null) {
      PocketHybridRouter.presentedStack.push({ entryId, uri, title, params });
      return true;
    }
    return false;
  }

  static dismissRoute(entryId: string | null): boolean {
    if (PocketHybridRouter.presentedStack.length === 0) {
      return false;
    }
    let idx = -1;
    if (entryId === null || entryId.length === 0) {
      idx = PocketHybridRouter.presentedStack.length - 1;
    } else {
      idx = PocketHybridRouter.presentedStack.findIndex((item: PresentedOhosRoute) => item.entryId === entryId);
    }
    if (idx < 0) {
      return false;
    }
    const removed = PocketHybridRouter.presentedStack.splice(idx, 1)[0];
    PocketHybridRouter.completionCallbacks.delete(removed.entryId);
    return true;
  }

  static finishRoute(entryId: string, payload: Record<string, Object | null>): void {
    const idx = PocketHybridRouter.presentedStack.findIndex((item: PresentedOhosRoute) => item.entryId === entryId);
    if (idx >= 0) {
      PocketHybridRouter.presentedStack.splice(idx, 1);
    }
    const cb = PocketHybridRouter.completionCallbacks.get(entryId);
    PocketHybridRouter.completionCallbacks.delete(entryId);
    if (cb !== undefined) {
      cb(payload);
    }
    const event: Record<string, Object | null> = { ...payload };
    event['type'] = 'popRequest';
    event['entryId'] = entryId;
    PocketHybridRouter.bridge?.emit(event);
  }

  private static resolveHandler(uri: string): PocketOhosNativeRouteHandler | null {
    const exact = PocketHybridRouter.routeHandlers.get(uri);
    if (exact !== undefined) {
      return exact;
    }
    const schemeSep = uri.indexOf('://');
    if (schemeSep > 0) {
      const rest = uri.slice(schemeSep + 3);
      const slashIdx = rest.indexOf('/');
      const host = slashIdx >= 0 ? rest.slice(0, slashIdx) : rest;
      const byHost = PocketHybridRouter.routeHandlers.get(host);
      if (byHost !== undefined) {
        return byHost;
      }
    }
    return null;
  }
}

/**
 * Channel adapter for `dev.pocketjs.native_bridge/hybrid_router_methods` and
 * `dev.pocketjs.native_bridge/hybrid_router_events`.
 */
export class PocketHybridRouterBridge implements MethodCallHandler, StreamHandler {
  static readonly METHOD_CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/hybrid_router_methods';
  static readonly EVENT_CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/hybrid_router_events';

  private readonly abilityProvider: () => UIAbility | null;
  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private eventSink: EventSink | null = null;

  constructor(abilityProvider: () => UIAbility | null) {
    this.abilityProvider = abilityProvider;
  }

  attach(messenger: BinaryMessenger): void {
    PocketHybridRouter.bridge = this;
    this.methodChannel = new MethodChannel(messenger, PocketHybridRouterBridge.METHOD_CHANNEL_NAME);
    this.methodChannel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(messenger, PocketHybridRouterBridge.EVENT_CHANNEL_NAME);
    this.eventChannel.setStreamHandler(this);
  }

  detach(): void {
    this.methodChannel?.setMethodCallHandler(null);
    this.eventChannel?.setStreamHandler(null);
    this.methodChannel = null;
    this.eventChannel = null;
    this.eventSink = null;
    if (PocketHybridRouter.bridge === this) {
      PocketHybridRouter.bridge = null;
    }
  }

  currentAbility(): UIAbility | null {
    return this.abilityProvider();
  }

  emit(payload: Record<string, Object | null>): void {
    if (this.eventSink !== null) {
      this.eventSink.success(PocketSystemCapabilitiesHandler.toFlutterMap(payload));
    }
    PocketNativeBridgeDirectBridge.emitEvent('router', payload);
  }

  onListen(_args: Object, events: EventSink): void {
    this.eventSink = events;
  }

  onCancel(_args: Object): void {
    this.eventSink = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const args = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
    const payload = this.dispatchSync(call.method, args);
    if (payload !== null) {
      result.success(PocketSystemCapabilitiesHandler.toFlutterMap(payload));
    } else {
      result.notImplemented();
    }
  }

  invokeDirect(method: string, args: Record<string, Object | null>): Record<string, Object | null> {
    const payload = this.dispatchSync(method, args);
    if (payload === null) {
      return {
        ok: false,
        error: {
          code: 'unsupported_method',
          message: `Unknown router method ${method}`,
        },
      };
    }
    return { ok: true, result: payload };
  }

  private dispatchSync(
    method: string,
    args: Record<string, Object | null>,
  ): Record<string, Object | null> | null {
    switch (method) {
      case 'push': {
        const entryId = typeof args['entryId'] === 'string' ? (args['entryId'] as string) : '';
        const uri = typeof args['uri'] === 'string' ? (args['uri'] as string) : '';
        const title = typeof args['title'] === 'string' ? (args['title'] as string) : null;
        const params = PocketSystemCapabilitiesHandler.extractArgsMap(args['params']);
        const presented = PocketHybridRouter.presentRoute(entryId, uri, title, params);
        return {
          accepted: true,
          presented: presented,
          entryId: entryId,
          uri: uri,
        };
      }
      case 'pop': {
        const entryId = typeof args['entryId'] === 'string' ? (args['entryId'] as string) : null;
        const popped = PocketHybridRouter.dismissRoute(entryId);
        return { popped: popped };
      }
      case 'replace': {
        const entryId = typeof args['entryId'] === 'string' ? (args['entryId'] as string) : '';
        const uri = typeof args['uri'] === 'string' ? (args['uri'] as string) : '';
        const title = typeof args['title'] === 'string' ? (args['title'] as string) : null;
        const params = PocketSystemCapabilitiesHandler.extractArgsMap(args['params']);
        PocketHybridRouter.dismissRoute(null);
        const presented = PocketHybridRouter.presentRoute(entryId, uri, title, params);
        return {
          accepted: true,
          presented: presented,
          entryId: entryId,
          uri: uri,
        };
      }
      case 'setCanPop': {
        const canPop = args['canPop'] === true;
        const routeId = typeof args['routeId'] === 'string' ? (args['routeId'] as string) : null;
        PocketHybridRouter.setCanPop(canPop, routeId);
        return {
          canPop: canPop,
          nativeGestureEnabled: !canPop,
        };
      }
      default:
        return null;
    }
  }
}
