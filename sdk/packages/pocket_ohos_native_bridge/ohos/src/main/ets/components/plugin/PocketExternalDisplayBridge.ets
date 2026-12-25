import display from '@ohos.display';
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

interface OhosDisplayTarget {
  id: string;
  name: string;
  kind: string;
  displayId: number;
}

/**
 * HarmonyOS NEXT external display discovery & handoff bridge for
 * `dev.pocketjs.native_bridge/external_display_methods` and
 * `dev.pocketjs.native_bridge/external_display_events`.
 */
export class PocketExternalDisplayBridge implements MethodCallHandler, StreamHandler {
  static readonly METHOD_CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/external_display_methods';
  static readonly EVENT_CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/external_display_events';

  private methodChannel: MethodChannel | null = null;
  private eventChannel: EventChannel | null = null;
  private eventSink: EventSink | null = null;
  private displayListenersAttached: boolean = false;

  private cachedTargets: Array<OhosDisplayTarget> = [];
  private selectedTargetId: string | null = null;
  private presenting: boolean = false;
  private displayState: string = 'unavailable';
  private requestId: string | null = null;
  private previewVisible: boolean = false;
  private controlState: Record<string, Object | null> = {};

  attach(messenger: BinaryMessenger): void {
    this.methodChannel = new MethodChannel(messenger, PocketExternalDisplayBridge.METHOD_CHANNEL_NAME);
    this.methodChannel.setMethodCallHandler(this);
    this.eventChannel = new EventChannel(messenger, PocketExternalDisplayBridge.EVENT_CHANNEL_NAME);
    this.eventChannel.setStreamHandler(this);
    this.attachDisplayListeners();
    this.refreshDisplays(false);
  }

  detach(): void {
    this.detachDisplayListeners();
    this.presenting = false;
    this.previewVisible = false;
    this.methodChannel?.setMethodCallHandler(null);
    this.eventChannel?.setStreamHandler(null);
    this.methodChannel = null;
    this.eventChannel = null;
    this.eventSink = null;
  }

  onListen(_args: Object, events: EventSink): void {
    this.eventSink = events;
    this.refreshDisplays(true);
  }

  onCancel(_args: Object): void {
    this.eventSink = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'status': {
        this.refreshDisplays(false).then((): void => {
          result.success(PocketSystemCapabilitiesHandler.toFlutterMap(this.statusSnapshot()));
        });
        return;
      }
      case 'selectTarget': {
        const targetId = typeof call.args === 'string'
          ? call.args
          : (typeof call.argument('targetId') === 'string' ? (call.argument('targetId') as string) : null);
        if (targetId !== null) {
          this.selectTarget(targetId);
        }
        result.success(PocketSystemCapabilitiesHandler.toFlutterMap(this.statusSnapshot()));
        return;
      }
      case 'start': {
        const args = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
        const reqId = typeof args['requestId'] === 'string' ? (args['requestId'] as string) : null;
        this.startPresentation(reqId).then((snap: Record<string, Object | null>): void => {
          result.success(PocketSystemCapabilitiesHandler.toFlutterMap(snap));
        });
        return;
      }
      case 'stop': {
        const args = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
        const reqId = typeof args['requestId'] === 'string' ? (args['requestId'] as string) : null;
        const snap = this.stopPresentation(reqId);
        result.success(PocketSystemCapabilitiesHandler.toFlutterMap(snap));
        return;
      }
      case 'setControlState': {
        this.controlState = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
        result.success(null);
        return;
      }
      case 'showControllerPreview': {
        this.previewVisible = true;
        this.emitPayload({ type: 'previewLifecycle', state: 'open', timestampMs: Date.now() });
        result.success(null);
        return;
      }
      case 'hideControllerPreview': {
        if (this.previewVisible) {
          this.previewVisible = false;
          this.emitPayload({ type: 'previewLifecycle', state: 'closed', timestampMs: Date.now() });
        }
        result.success(null);
        return;
      }
      default:
        result.notImplemented();
    }
  }

  async invokeDirect(
    method: string,
    args: Record<string, Object | null>,
  ): Promise<Record<string, Object | null>> {
    switch (method) {
      case 'status':
        await this.refreshDisplays(false);
        return { ok: true, result: this.statusSnapshot() };
      case 'selectTarget': {
        const targetId = typeof args['targetId'] === 'string' ? (args['targetId'] as string) : null;
        if (targetId !== null) {
          this.selectTarget(targetId);
        }
        return { ok: true, result: this.statusSnapshot() };
      }
      case 'start': {
        const reqId = typeof args['requestId'] === 'string' ? (args['requestId'] as string) : null;
        const snap = await this.startPresentation(reqId);
        return { ok: true, result: snap };
      }
      case 'stop': {
        const reqId = typeof args['requestId'] === 'string' ? (args['requestId'] as string) : null;
        return { ok: true, result: this.stopPresentation(reqId) };
      }
      case 'setControlState':
        this.controlState = args;
        return { ok: true, result: { updated: true } };
      case 'showControllerPreview':
        this.previewVisible = true;
        this.emitPayload({ type: 'previewLifecycle', state: 'open', timestampMs: Date.now() });
        return { ok: true, result: { visible: true } };
      case 'hideControllerPreview':
        if (this.previewVisible) {
          this.previewVisible = false;
          this.emitPayload({ type: 'previewLifecycle', state: 'closed', timestampMs: Date.now() });
        }
        return { ok: true, result: { visible: false } };
      default:
        return {
          ok: false,
          error: { code: 'unsupported_method', message: `Unknown display method ${method}` },
        };
    }
  }

  async replayDirectInitialState(): Promise<void> {
    await this.refreshDisplays(false);
    const snap = this.statusSnapshot();
    PocketNativeBridgeDirectBridge.emitEvent('display', {
      type: 'display',
      ...snap,
    });
  }

  private attachDisplayListeners(): void {
    if (this.displayListenersAttached) {
      return;
    }
    this.displayListenersAttached = true;
    try {
      display.on('add', (): void => {
        this.refreshDisplays(true);
      });
      display.on('remove', (): void => {
        this.refreshDisplays(true);
      });
      display.on('change', (): void => {
        this.refreshDisplays(true);
      });
    } catch (_) {
      // Display hotplug events may be restricted in headless shells.
    }
  }

  private detachDisplayListeners(): void {
    if (!this.displayListenersAttached) {
      return;
    }
    this.displayListenersAttached = false;
    try {
      display.off('add');
      display.off('remove');
      display.off('change');
    } catch (_) {}
  }

  private async refreshDisplays(emitEvent: boolean): Promise<void> {
    try {
      const defaultId = display.getDefaultDisplaySync().id;
      const allDisplays = await display.getAllDisplays();
      const externalTargets: Array<OhosDisplayTarget> = [];
      for (const item of allDisplays) {
        if (item.id !== defaultId) {
          const cleanName = typeof item.name === 'string' && item.name.trim().length > 0
            ? item.name.trim()
            : `HarmonyOS Display ${item.id}`;
          externalTargets.push({
            id: `ohos-display-${item.id}`,
            name: cleanName,
            kind: 'external',
            displayId: item.id,
          });
        }
      }
      this.cachedTargets = externalTargets;
    } catch (_) {
      this.cachedTargets = [];
    }

    if (this.cachedTargets.length === 0) {
      this.presenting = false;
      this.selectedTargetId = null;
      this.displayState = 'unavailable';
      this.requestId = null;
    } else {
      const stillPresent = this.selectedTargetId !== null &&
        this.cachedTargets.some((t: OhosDisplayTarget) => t.id === this.selectedTargetId);
      if (!stillPresent) {
        this.presenting = false;
        this.selectedTargetId = this.cachedTargets[0].id;
      }
      this.displayState = this.presenting ? 'presenting' : 'available';
    }

    if (emitEvent) {
      this.emitDisplaySnapshot();
    }
  }

  private selectTarget(targetId: string): boolean {
    if (this.presenting && this.selectedTargetId !== targetId) {
      return false;
    }
    const found = this.cachedTargets.find((item: OhosDisplayTarget) => item.id === targetId);
    if (found === undefined) {
      return false;
    }
    this.selectedTargetId = found.id;
    if (!this.presenting) {
      this.displayState = 'available';
    }
    this.emitDisplaySnapshot();
    return true;
  }

  private async startPresentation(reqId: string | null): Promise<Record<string, Object | null>> {
    await this.refreshDisplays(false);
    if (this.cachedTargets.length === 0) {
      this.presenting = false;
      this.displayState = 'unavailable';
      this.emitDisplaySnapshot();
      return this.statusSnapshot();
    }
    if (this.selectedTargetId === null) {
      this.selectedTargetId = this.cachedTargets[0].id;
    }
    this.requestId = reqId;
    this.presenting = true;
    this.displayState = 'presenting';
    this.emitDisplaySnapshot();
    return this.statusSnapshot();
  }

  private stopPresentation(reqId: string | null): Record<string, Object | null> {
    if (reqId !== null && this.requestId !== null && reqId !== this.requestId) {
      return this.statusSnapshot();
    }
    this.presenting = false;
    this.requestId = null;
    this.displayState = this.cachedTargets.length > 0 ? 'phone' : 'unavailable';
    this.emitDisplaySnapshot();
    return this.statusSnapshot();
  }

  private statusSnapshot(): Record<string, Object | null> {
    const targetsOut: Array<Map<string, Object>> = this.cachedTargets.map(
      (item: OhosDisplayTarget): Map<string, Object> => {
        const m = new Map<string, Object>();
        m.set('id', item.id);
        m.set('name', item.name);
        m.set('kind', item.kind);
        return m;
      },
    );
    return {
      state: this.presenting ? 'presenting' : this.displayState,
      available: this.cachedTargets.length > 0,
      presenting: this.presenting,
      simulated: false,
      targets: targetsOut,
      selectedTargetId: this.selectedTargetId,
      requestId: this.requestId,
    };
  }

  private emitDisplaySnapshot(): void {
    const snap = this.statusSnapshot();
    this.emitPayload({
      type: 'display',
      ...snap,
    });
  }

  private emitPayload(payload: Record<string, Object | null>): void {
    if (this.eventSink !== null) {
      this.eventSink.success(PocketSystemCapabilitiesHandler.toFlutterMap(payload));
    }
    PocketNativeBridgeDirectBridge.emitEvent('display', payload);
  }
}
