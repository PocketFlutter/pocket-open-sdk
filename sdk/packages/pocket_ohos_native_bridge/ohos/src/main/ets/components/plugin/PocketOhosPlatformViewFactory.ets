import common from '@ohos.app.ability.common';
import {
  BinaryMessenger,
  MessageCodec,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  PlatformView,
  PlatformViewFactory,
  StandardMessageCodec,
} from '@ohos/flutter_ohos';
import { Params } from '@ohos/flutter_ohos/src/main/ets/plugin/platform/PlatformView';
import { PocketSystemCapabilitiesHandler } from './PocketSystemCapabilitiesHandler';

export interface OhosSlotState {
  platformViewId: number;
  slotId: string;
  instanceId: string;
  viewType: string;
  nativeViewType: string;
  surfaceHandle: number;
  x: number;
  y: number;
  width: number;
  height: number;
  clipX: number;
  clipY: number;
  clipWidth: number;
  clipHeight: number;
  radius: number;
  interactive: boolean;
  visible: boolean;
  props: Record<string, Object | null>;
}

export type OhosViewMethodInvoker = (
  method: string,
  args: Record<string, Object | null>,
  slot: OhosSlotState,
) => Record<string, Object | null>;

/**
 * Coordinates `SURFACE_QUAD` bounds, `visibleClip`, corner `radius`, method
 * dispatch, and ArkUI-to-guest events across all active `OhosView` slots.
 */
export class PocketOhosViewsCoordinator implements MethodCallHandler {
  static readonly CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/ohos_views';

  static shared: PocketOhosViewsCoordinator | null = null;

  private channel: MethodChannel | null = null;
  private readonly slotsByInstanceId: Map<string, OhosSlotState> = new Map<string, OhosSlotState>();
  private readonly slotsByPlatformId: Map<number, OhosSlotState> = new Map<number, OhosSlotState>();
  private readonly invokers: Map<string, OhosViewMethodInvoker> = new Map<string, OhosViewMethodInvoker>();

  attach(messenger: BinaryMessenger): void {
    this.channel = new MethodChannel(messenger, PocketOhosViewsCoordinator.CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
    PocketOhosViewsCoordinator.shared = this;
  }

  detach(): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.slotsByInstanceId.clear();
    this.slotsByPlatformId.clear();
    this.invokers.clear();
    if (PocketOhosViewsCoordinator.shared === this) {
      PocketOhosViewsCoordinator.shared = null;
    }
  }

  registerInvoker(instanceId: string, invoker: OhosViewMethodInvoker): void {
    this.invokers.set(instanceId, invoker);
  }

  unregisterInvoker(instanceId: string): void {
    this.invokers.delete(instanceId);
  }

  slotForPlatformId(viewId: number): OhosSlotState | undefined {
    return this.slotsByPlatformId.get(viewId);
  }

  emitViewEvent(instanceId: string, event: string, payload: Record<string, Object | null>): void {
    if (this.channel === null || instanceId.length === 0 || event.length === 0) {
      return;
    }
    const envelope = new Map<string, Object | null>();
    envelope.set('instanceId', instanceId);
    envelope.set('event', event);
    envelope.set('payload', PocketSystemCapabilitiesHandler.toFlutterMap(payload));
    this.channel.invokeMethod('onViewEvent', envelope);
  }

  upsertSlotFromMap(viewId: number, args: Record<string, Object | null>): OhosSlotState {
    const instanceId = typeof args['instanceId'] === 'string' && (args['instanceId'] as string).length > 0
      ? (args['instanceId'] as string)
      : `ohos-slot-${viewId}`;
    const x = PocketOhosViewsCoordinator.numOr(args['x'], 0);
    const y = PocketOhosViewsCoordinator.numOr(args['y'], 0);
    const width = PocketOhosViewsCoordinator.numOr(args['width'], 0);
    const height = PocketOhosViewsCoordinator.numOr(args['height'], 0);
    const state: OhosSlotState = {
      platformViewId: viewId,
      slotId: typeof args['slotId'] === 'string' ? (args['slotId'] as string) : instanceId,
      instanceId: instanceId,
      viewType: typeof args['viewType'] === 'string' ? (args['viewType'] as string) : 'native.ohos_view',
      nativeViewType: typeof args['nativeViewType'] === 'string'
        ? (args['nativeViewType'] as string)
        : 'dev.pocketjs.native_bridge/ohos_view',
      surfaceHandle: PocketOhosViewsCoordinator.numOr(args['surfaceHandle'], 0),
      x: x,
      y: y,
      width: width,
      height: height,
      clipX: PocketOhosViewsCoordinator.numOr(args['clipX'], x),
      clipY: PocketOhosViewsCoordinator.numOr(args['clipY'], y),
      clipWidth: PocketOhosViewsCoordinator.numOr(args['clipWidth'], width),
      clipHeight: PocketOhosViewsCoordinator.numOr(args['clipHeight'], height),
      radius: PocketOhosViewsCoordinator.numOr(args['radius'], 0),
      interactive: args['interactive'] !== false,
      visible: args['visible'] !== false,
      props: PocketSystemCapabilitiesHandler.extractArgsMap(args['props']),
    };
    this.slotsByInstanceId.set(instanceId, state);
    this.slotsByPlatformId.set(viewId, state);
    return state;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    const args = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
    switch (call.method) {
      case 'syncSlot': {
        const viewId = PocketOhosViewsCoordinator.numOr(args['platformViewId'], -1);
        const state = this.upsertSlotFromMap(viewId, args);
        result.success(
          PocketSystemCapabilitiesHandler.toFlutterMap({
            synced: true,
            instanceId: state.instanceId,
            surfaceHandle: state.surfaceHandle,
            visible: state.visible,
          }),
        );
        return;
      }
      case 'invokeView': {
        const instanceId = typeof args['instanceId'] === 'string' ? (args['instanceId'] as string) : '';
        const method = typeof args['method'] === 'string' ? (args['method'] as string) : '';
        const callArgs = PocketSystemCapabilitiesHandler.extractArgsMap(args['args']);
        const slot = this.slotsByInstanceId.get(instanceId);
        if (slot === undefined) {
          result.error('view_not_found', `No active OHOS view slot for ${instanceId}`, null);
          return;
        }
        const invoker = this.invokers.get(instanceId);
        if (invoker !== undefined) {
          const out = invoker(method, callArgs, slot);
          result.success(PocketSystemCapabilitiesHandler.toFlutterMap(out));
          return;
        }
        if (method === 'getSlotState') {
          result.success(
            PocketSystemCapabilitiesHandler.toFlutterMap({
              instanceId: slot.instanceId,
              surfaceHandle: slot.surfaceHandle,
              width: slot.width,
              height: slot.height,
              clipWidth: slot.clipWidth,
              clipHeight: slot.clipHeight,
              radius: slot.radius,
              interactive: slot.interactive,
            }),
          );
          return;
        }
        result.error('unsupported_method', `Method ${method} is not supported on ${slot.viewType}`, null);
        return;
      }
      case 'disposeSlot': {
        const instanceId = typeof args['instanceId'] === 'string' ? (args['instanceId'] as string) : '';
        const viewId = PocketOhosViewsCoordinator.numOr(args['platformViewId'], -1);
        this.slotsByInstanceId.delete(instanceId);
        this.slotsByPlatformId.delete(viewId);
        this.invokers.delete(instanceId);
        result.success(PocketSystemCapabilitiesHandler.toFlutterMap({ disposed: true }));
        return;
      }
      default:
        result.notImplemented();
    }
  }

  private static numOr(raw: Object | null | undefined, fallback: number): number {
    return typeof raw === 'number' && Number.isFinite(raw) ? raw : fallback;
  }
}

@Component
struct PocketOhosEmbeddedSurfaceComponent {
  @Prop params: Params;

  build() {
    Column() {
      this.renderBody();
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .borderRadius(this.currentRadius())
    .backgroundColor('#140630')
    .onClick((): void => {
      const pv = this.params.platformView as PocketOhosPlatformView;
      pv.emitTap();
    })
  }

  @Builder
  private renderBody() {
    Column() {
      Text(this.currentTitle())
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
      Text(this.currentSubtitle())
        .fontSize(11)
        .fontColor('#C5AEDF')
        .margin({ top: 4 })
    }
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .width('100%')
    .height('100%')
  }

  private currentRadius(): number {
    const pv = this.params.platformView as PocketOhosPlatformView;
    return pv.cornerRadius();
  }

  private currentTitle(): string {
    const pv = this.params.platformView as PocketOhosPlatformView;
    return pv.titleText();
  }

  private currentSubtitle(): string {
    const pv = this.params.platformView as PocketOhosPlatformView;
    return pv.subtitleText();
  }
}

@Builder
function buildPocketOhosEmbeddedSurface(params: Params) {
  PocketOhosEmbeddedSurfaceComponent({ params: params })
}

export class PocketOhosPlatformView extends PlatformView {
  private readonly viewId: number;
  private readonly viewKind: string;
  private instanceId: string;
  private creationProps: Record<string, Object | null>;

  constructor(viewId: number, viewKind: string, args: Record<string, Object | null>) {
    super();
    this.viewId = viewId;
    this.viewKind = viewKind;
    this.instanceId = typeof args['instanceId'] === 'string'
      ? (args['instanceId'] as string)
      : `ohos-slot-${viewId}`;
    this.creationProps = PocketSystemCapabilitiesHandler.extractArgsMap(args['props']);
    const coordinator = PocketOhosViewsCoordinator.shared;
    if (coordinator !== null) {
      const slot = coordinator.upsertSlotFromMap(viewId, args);
      this.instanceId = slot.instanceId;
      coordinator.registerInvoker(
        this.instanceId,
        (method: string, callArgs: Record<string, Object | null>, latestSlot: OhosSlotState): Record<string, Object | null> => {
          if (method === 'updateProps') {
            this.creationProps = { ...this.creationProps, ...callArgs };
            return { updated: true, instanceId: latestSlot.instanceId };
          }
          return {
            instanceId: latestSlot.instanceId,
            viewKind: this.viewKind,
            surfaceHandle: latestSlot.surfaceHandle,
            width: latestSlot.width,
            height: latestSlot.height,
            clipWidth: latestSlot.clipWidth,
            clipHeight: latestSlot.clipHeight,
            radius: latestSlot.radius,
          };
        },
      );
    }
  }

  cornerRadius(): number {
    const slot = PocketOhosViewsCoordinator.shared?.slotForPlatformId(this.viewId);
    return slot !== undefined ? slot.radius : 0;
  }

  titleText(): string {
    const slot = PocketOhosViewsCoordinator.shared?.slotForPlatformId(this.viewId);
    const props = slot !== undefined ? slot.props : this.creationProps;
    const raw = props['title'];
    return typeof raw === 'string' && raw.length > 0 ? raw : `OhosView (${this.viewKind})`;
  }

  subtitleText(): string {
    const slot = PocketOhosViewsCoordinator.shared?.slotForPlatformId(this.viewId);
    const props = slot !== undefined ? slot.props : this.creationProps;
    const raw = props['subtitle'];
    return typeof raw === 'string' && raw.length > 0 ? raw : 'Aligned to SURFACE_QUAD';
  }

  emitTap(): void {
    const slot = PocketOhosViewsCoordinator.shared?.slotForPlatformId(this.viewId);
    if (slot !== undefined && !slot.interactive) {
      return;
    }
    PocketOhosViewsCoordinator.shared?.emitViewEvent(this.instanceId, 'tap', {
      viewId: this.viewId,
      viewKind: this.viewKind,
      timestampMs: Date.now(),
    });
  }

  getView(): WrappedBuilder<[Params]> {
    return new WrappedBuilder(buildPocketOhosEmbeddedSurface);
  }

  dispose(): void {
    PocketOhosViewsCoordinator.shared?.unregisterInvoker(this.instanceId);
  }
}

export class PocketOhosPlatformViewFactory extends PlatformViewFactory {
  private readonly viewKind: string;

  constructor(viewKind: string, codec: MessageCodec<Object> = StandardMessageCodec.INSTANCE) {
    super(codec);
    this.viewKind = viewKind;
  }

  create(_context: common.Context, viewId: number, args: Object): PlatformView {
    const parsedArgs = PocketSystemCapabilitiesHandler.extractArgsMap(args);
    return new PocketOhosPlatformView(viewId, this.viewKind, parsedArgs);
  }
}
