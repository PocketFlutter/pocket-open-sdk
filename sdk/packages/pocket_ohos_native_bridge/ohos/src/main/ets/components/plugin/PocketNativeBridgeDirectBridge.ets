import libPocketDirect from 'libpocket_native_bridge_direct.so';
import type PocketNativeBridgePlugin from './PocketNativeBridgePlugin';

interface DirectNativeModule {
  attachDispatcher: (
    cb: (
      isListenerAttach: boolean,
      callId: string,
      domain: string,
      method: string,
      payloadJson: string,
    ) => void,
  ) => boolean;
  detachDispatcher: () => void;
  emitEvent: (domain: string, payloadJson: string) => boolean;
}

/**
 * ArkTS side of `libpocket_native_bridge_direct.so` bridging the 5-symbol C ABI
 * (`pocket_native_bridge_direct_*`) with `PocketNativeBridgePlugin` on the
 * HarmonyOS main thread.
 */
export class PocketNativeBridgeDirectBridge {
  private static activePlugin: PocketNativeBridgePlugin | null = null;
  private static attached: boolean = false;

  private static getNativeModule(): DirectNativeModule | null {
    try {
      const mod = libPocketDirect as Object as DirectNativeModule | undefined;
      if (mod !== undefined && typeof mod.attachDispatcher === 'function') {
        return mod;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static attach(plugin: PocketNativeBridgePlugin): void {
    PocketNativeBridgeDirectBridge.activePlugin = plugin;
    const mod = PocketNativeBridgeDirectBridge.getNativeModule();
    if (mod === null) {
      PocketNativeBridgeDirectBridge.attached = false;
      return;
    }
    try {
      PocketNativeBridgeDirectBridge.attached = mod.attachDispatcher(
        (
          isListenerAttach: boolean,
          callId: string,
          domain: string,
          method: string,
          payloadJson: string,
        ): void => {
          PocketNativeBridgeDirectBridge.handleNativeDispatch(
            isListenerAttach,
            callId,
            domain,
            method,
            payloadJson,
          );
        },
      );
    } catch (_) {
      PocketNativeBridgeDirectBridge.attached = false;
    }
  }

  static detach(plugin: PocketNativeBridgePlugin): void {
    if (PocketNativeBridgeDirectBridge.activePlugin !== plugin) {
      return;
    }
    PocketNativeBridgeDirectBridge.activePlugin = null;
    if (PocketNativeBridgeDirectBridge.attached) {
      PocketNativeBridgeDirectBridge.attached = false;
      try {
        PocketNativeBridgeDirectBridge.getNativeModule()?.detachDispatcher();
      } catch (_) {}
    }
  }

  static emitEvent(domain: string, payload: Record<string, Object | null>): void {
    if (!PocketNativeBridgeDirectBridge.attached) {
      return;
    }
    const mod = PocketNativeBridgeDirectBridge.getNativeModule();
    if (mod === null) {
      return;
    }
    try {
      const serialized = PocketNativeBridgeDirectBridge.serializeJson(payload);
      mod.emitEvent(domain, serialized);
    } catch (_) {}
  }

  private static handleNativeDispatch(
    isListenerAttach: boolean,
    callId: string,
    domain: string,
    method: string,
    payloadJson: string,
  ): void {
    const plugin = PocketNativeBridgeDirectBridge.activePlugin;
    if (isListenerAttach) {
      plugin?.replayDirectInitialState();
      return;
    }
    if (plugin === null) {
      PocketNativeBridgeDirectBridge.emitEvent('response', {
        callId: callId,
        ok: false,
        error: {
          code: 'plugin_unavailable',
          message: 'PocketNativeBridgePlugin is not attached',
        },
      });
      return;
    }

    let parsedArgs: Record<string, Object | null> = {};
    if (payloadJson.trim().length > 0) {
      try {
        parsedArgs = JSON.parse(payloadJson) as Record<string, Object | null>;
      } catch (_) {
        parsedArgs = {};
      }
    }

    if (domain === 'system') {
      plugin.invokeSystemDirect(
        method,
        parsedArgs,
        (result: Record<string, Object | null>): void => {
          PocketNativeBridgeDirectBridge.emitEvent('response', {
            callId: callId,
            ok: true,
            result: result,
          });
        },
        (): void => {
          PocketNativeBridgeDirectBridge.emitEvent('response', {
            callId: callId,
            ok: false,
            error: {
              code: 'unsupported_method',
              message: `Unknown system method ${method}`,
            },
          });
        },
      );
      return;
    }

    if (domain === 'display') {
      plugin.invokeDisplayDirect(method, parsedArgs).then((envelope: Record<string, Object | null>): void => {
        PocketNativeBridgeDirectBridge.emitEvent('response', {
          callId: callId,
          ...envelope,
        });
      });
      return;
    }

    if (domain === 'router') {
      const envelope = plugin.invokeRouterDirect(method, parsedArgs);
      PocketNativeBridgeDirectBridge.emitEvent('response', {
        callId: callId,
        ...envelope,
      });
      return;
    }

    PocketNativeBridgeDirectBridge.emitEvent('response', {
      callId: callId,
      ok: false,
      error: {
        code: 'unsupported_domain',
        message: `Unknown direct bridge domain ${domain}`,
      },
    });
  }

  private static serializeJson(value: Object | null): string {
    return JSON.stringify(PocketNativeBridgeDirectBridge.normalizeForJson(value));
  }

  private static normalizeForJson(value: Object | null | undefined): Object | null {
    if (value === null || value === undefined) {
      return null;
    }
    if (value instanceof Map) {
      const out: Record<string, Object | null> = {};
      value.forEach((child: Object | null, key: Object): void => {
        if (typeof key === 'string') {
          out[key] = PocketNativeBridgeDirectBridge.normalizeForJson(child);
        }
      });
      return out;
    }
    if (Array.isArray(value)) {
      return value.map((item: Object | null) => PocketNativeBridgeDirectBridge.normalizeForJson(item));
    }
    if (typeof value === 'object') {
      const out: Record<string, Object | null> = {};
      const entries = Object.entries(value as Record<string, Object | null>);
      for (const pair of entries) {
        out[pair[0]] = PocketNativeBridgeDirectBridge.normalizeForJson(pair[1]);
      }
      return out;
    }
    return value;
  }
}
