import UIAbility from '@ohos.app.ability.UIAbility';
import common from '@ohos.app.ability.common';
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodChannel,
  MethodResult,
  StandardMessageCodec,
} from '@ohos/flutter_ohos';
import { PocketSystemCapabilitiesHandler } from './PocketSystemCapabilitiesHandler';
import { PocketHybridRouterBridge } from './PocketHybridRouterBridge';
import { PocketExternalDisplayBridge } from './PocketExternalDisplayBridge';
import {
  PocketOhosPlatformViewFactory,
  PocketOhosViewsCoordinator,
} from './PocketOhosPlatformViewFactory';
import { PocketNativeBridgeDirectBridge } from './PocketNativeBridgeDirectBridge';

/**
 * HarmonyOS NEXT plugin entry for `pocket_native_bridge`:
 * - `dev.pocketjs.native_bridge/system`
 * - `dev.pocketjs.native_bridge/hybrid_router_methods` & `hybrid_router_events`
 * - `dev.pocketjs.native_bridge/external_display_methods` & `external_display_events`
 * - `dev.pocketjs.native_bridge/ohos_views` + `OhosView` `PlatformViewFactory` registrations
 * - Optional direct C/N-API transport (`libpocket_native_bridge_direct.so`)
 */
export default class PocketNativeBridgePlugin implements FlutterPlugin, AbilityAware {
  static readonly SYSTEM_CHANNEL_NAME: string = 'dev.pocketjs.native_bridge/system';
  static readonly OHOS_VIEW_TYPE: string = 'dev.pocketjs.native_bridge/ohos_view';
  static readonly TOUCHPAD_VIEW_TYPE: string = 'dev.pocketjs.native_bridge/touchpad_view';
  static readonly ROUTE_PICKER_VIEW_TYPE: string = 'dev.pocketjs.native_bridge/route_picker';

  private applicationContext: common.Context | null = null;
  private ability: UIAbility | null = null;
  private systemChannel: MethodChannel | null = null;

  private readonly systemHandler: PocketSystemCapabilitiesHandler;
  private readonly hybridRouterBridge: PocketHybridRouterBridge;
  private readonly externalDisplayBridge: PocketExternalDisplayBridge;
  private readonly ohosViewsCoordinator: PocketOhosViewsCoordinator;

  constructor() {
    this.systemHandler = new PocketSystemCapabilitiesHandler(
      (): common.Context | null => this.applicationContext,
      (): UIAbility | null => this.ability,
    );
    this.hybridRouterBridge = new PocketHybridRouterBridge(
      (): UIAbility | null => this.ability,
    );
    this.externalDisplayBridge = new PocketExternalDisplayBridge();
    this.ohosViewsCoordinator = new PocketOhosViewsCoordinator();
  }

  getUniqueClassName(): string {
    return 'PocketNativeBridgePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.applicationContext = binding.getApplicationContext();
    const messenger = binding.getBinaryMessenger();

    this.systemChannel = new MethodChannel(messenger, PocketNativeBridgePlugin.SYSTEM_CHANNEL_NAME);
    this.systemChannel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        this.systemHandler.handle(call, result);
      },
    });

    this.hybridRouterBridge.attach(messenger);
    this.externalDisplayBridge.attach(messenger);
    this.ohosViewsCoordinator.attach(messenger);

    const viewRegistry = binding.getPlatformViewRegistry();
    viewRegistry.registerViewFactory(
      PocketNativeBridgePlugin.OHOS_VIEW_TYPE,
      new PocketOhosPlatformViewFactory('ohos_view', StandardMessageCodec.INSTANCE),
    );
    viewRegistry.registerViewFactory(
      PocketNativeBridgePlugin.TOUCHPAD_VIEW_TYPE,
      new PocketOhosPlatformViewFactory('touchpad_view', StandardMessageCodec.INSTANCE),
    );
    viewRegistry.registerViewFactory(
      PocketNativeBridgePlugin.ROUTE_PICKER_VIEW_TYPE,
      new PocketOhosPlatformViewFactory('route_picker', StandardMessageCodec.INSTANCE),
    );

    PocketNativeBridgeDirectBridge.attach(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    PocketNativeBridgeDirectBridge.detach(this);
    this.ohosViewsCoordinator.detach();
    this.externalDisplayBridge.detach();
    this.hybridRouterBridge.detach();
    this.systemChannel?.setMethodCallHandler(null);
    this.systemChannel = null;
    this.applicationContext = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding.getAbility();
  }

  onDetachedFromAbility(): void {
    this.ability = null;
  }

  invokeSystemDirect(
    method: string,
    args: Record<string, Object | null>,
    reply: (payload: Record<string, Object | null>) => void,
    onUnsupported: () => void,
  ): void {
    this.systemHandler.invoke(method, args, reply, onUnsupported);
  }

  invokeDisplayDirect(
    method: string,
    args: Record<string, Object | null>,
  ): Promise<Record<string, Object | null>> {
    return this.externalDisplayBridge.invokeDirect(method, args);
  }

  invokeRouterDirect(
    method: string,
    args: Record<string, Object | null>,
  ): Record<string, Object | null> {
    return this.hybridRouterBridge.invokeDirect(method, args);
  }

  replayDirectInitialState(): void {
    this.externalDisplayBridge.replayDirectInitialState();
  }
}
