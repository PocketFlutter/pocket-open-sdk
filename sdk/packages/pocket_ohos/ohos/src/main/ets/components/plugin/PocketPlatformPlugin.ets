import UIAbility from '@ohos.app.ability.UIAbility';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import common from '@ohos.app.ability.common';
import bundleManager from '@ohos.bundle.bundleManager';
import display from '@ohos.display';
import pasteboard from '@ohos.pasteboard';
import systemDateTime from '@ohos.systemDateTime';
import vibrator from '@ohos.vibrator';
import window from '@ohos.window';
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
  NewWantListener,
} from '@ohos/flutter_ohos';
import { PocketSurfaceBridgeHandler } from './PocketSurfaceBridgeHandler';

interface RecentUriRecord {
  value: string;
  atMillis: number;
}

/**
 * HarmonyOS NEXT native implementation for `com.pocketnexus.host/platform` and
 * `com.pocketnexus.host/surfaces`.
 */
export default class PocketPlatformPlugin implements FlutterPlugin, AbilityAware, MethodCallHandler, NewWantListener {
  private static readonly CHANNEL_NAME: string = 'com.pocketnexus.host/platform';
  private static readonly SURFACES_CHANNEL_NAME: string = 'com.pocketnexus.host/surfaces';
  private static readonly ENABLED_METADATA_KEY: string = 'dev.pocketjs.platform.DEEP_LINKS_ENABLED';
  private static readonly SCHEMES_METADATA_KEY: string = 'dev.pocketjs.platform.DEEP_LINK_SCHEMES';
  private static readonly ALT_ENABLED_KEY: string = 'PocketDeepLinksEnabled';
  private static readonly ALT_SCHEMES_KEY: string = 'PocketDeepLinkSchemes';
  private static readonly FORBIDDEN_SCHEMES: Array<string> = [
    'http',
    'https',
    'file',
    'data',
    'javascript',
    'content',
    'intent',
  ];

  private static shared: PocketPlatformPlugin | null = null;
  private static preconfigurationUris: Array<string> = [];

  private applicationContext: common.Context | null = null;
  private ability: UIAbility | null = null;
  private abilityBinding: AbilityPluginBinding | null = null;
  private mainWindow: window.Window | null = null;
  private avoidAreaListenerAttached: boolean = false;
  private wantListenerAttached: boolean = false;

  private channel: MethodChannel | null = null;
  private surfacesChannel: MethodChannel | null = null;
  private surfaceHandler: PocketSurfaceBridgeHandler | null = null;

  private linksEnabled: boolean = false;
  private configuredScheme: string | null = null;
  private initialLink: string | null = null;
  private latestLink: string | null = null;
  private preconfigurationCaptureOpen: boolean = true;
  private readonly recentUris: Array<RecentUriRecord> = [];
  private readonly deepLinkDedupeWindowMillis: number = 250;
  private readonly maxRecentUris: number = 32;

  static handleIncomingUri(uri: string): void {
    const trimmed = uri.trim();
    if (trimmed.length === 0) {
      return;
    }
    if (PocketPlatformPlugin.shared !== null) {
      PocketPlatformPlugin.shared.receiveUri(trimmed);
      return;
    }
    const scheme = PocketPlatformPlugin.extractValidatedScheme(trimmed);
    if (scheme === null || !PocketPlatformPlugin.staticOptInAllows(scheme)) {
      return;
    }
    if (PocketPlatformPlugin.preconfigurationUris.length >= 2) {
      PocketPlatformPlugin.preconfigurationUris.shift();
    }
    PocketPlatformPlugin.preconfigurationUris.push(trimmed);
  }

  getUniqueClassName(): string {
    return 'PocketPlatformPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.applicationContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), PocketPlatformPlugin.CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);

    const surfaceHandler = new PocketSurfaceBridgeHandler((): common.Context | null => {
      return this.ability !== null ? this.ability.context : this.applicationContext;
    });
    const surfacesChannel = new MethodChannel(
      binding.getBinaryMessenger(),
      PocketPlatformPlugin.SURFACES_CHANNEL_NAME,
    );
    surfaceHandler.attach(surfacesChannel, (uri: string): void => {
      this.receiveUri(uri);
    });
    surfacesChannel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult): void => {
        surfaceHandler.handleMethodCall(call, result);
      },
    });
    this.surfaceHandler = surfaceHandler;
    this.surfacesChannel = surfacesChannel;

    PocketPlatformPlugin.shared = this;
    const queued = PocketPlatformPlugin.preconfigurationUris.splice(0, PocketPlatformPlugin.preconfigurationUris.length);
    for (const item of queued) {
      this.receiveUri(item);
    }
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.disableDeepLinks();
    this.detachWindowObserver();
    this.surfaceHandler?.detach();
    this.surfaceHandler = null;
    this.surfacesChannel?.setMethodCallHandler(null);
    this.surfacesChannel = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.applicationContext = null;
    if (PocketPlatformPlugin.shared === this) {
      PocketPlatformPlugin.shared = null;
    }
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.abilityBinding = binding;
    this.ability = binding.getAbility();
    if (this.linksEnabled) {
      this.attachWantListener();
    }
    this.resolveMainWindow();
  }

  onDetachedFromAbility(): void {
    if (this.wantListenerAttached && this.abilityBinding !== null) {
      this.abilityBinding.removeOnNewWantListener(this);
      this.wantListenerAttached = false;
    }
    this.detachWindowObserver();
    this.abilityBinding = null;
    this.ability = null;
  }

  onNewWant(want: Want, _launchParams: AbilityConstant.LaunchParam): void {
    if (typeof want.uri === 'string' && want.uri.length > 0) {
      this.receiveUri(want.uri);
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'configureDeepLinks':
        this.configureDeepLinks(call, result);
        return;
      case 'getInitialLink': {
        const reply = new Map<string, Object | null>();
        reply.set('uri', this.initialLink);
        result.success(reply);
        return;
      }
      case 'getLatestLink': {
        const reply = new Map<string, Object | null>();
        reply.set('uri', this.latestLink);
        result.success(reply);
        return;
      }
      case 'disableDeepLinks': {
        this.disableDeepLinks();
        const reply = new Map<string, Object>();
        reply.set('disabled', true);
        result.success(reply);
        return;
      }
      case 'setSystemUiStyle':
        this.applySystemUiStyle(call, result);
        return;
      case 'resetSystemUiStyle':
        this.resetSystemUiStyle(result);
        return;
      case 'getSafeAreaInsets':
        this.getSafeAreaInsets(result);
        return;
      case 'performHaptic':
        this.performHaptic(call, result);
        return;
      case 'getClipboardText':
        this.getClipboardText(result);
        return;
      case 'setClipboardText':
        this.setClipboardText(call, result);
        return;
      case 'hasClipboardText':
        this.hasClipboardText(result);
        return;
      case 'openUrl':
        this.openUrl(call, result);
        return;
      case 'share':
        this.shareContent(call, result);
        return;
      case 'navigateBack':
        this.navigateBack(result);
        return;
      case 'exitApp':
        this.exitApp(result);
        return;
      default:
        result.notImplemented();
    }
  }

  private async resolveMainWindow(): Promise<window.Window | null> {
    if (this.mainWindow !== null) {
      return this.mainWindow;
    }
    const ctx = this.ability !== null ? this.ability.context : this.applicationContext;
    if (ctx === null) {
      return null;
    }
    try {
      const win = await window.getLastWindow(ctx);
      this.mainWindow = win;
      if (!this.avoidAreaListenerAttached) {
        this.avoidAreaListenerAttached = true;
        win.on('avoidAreaChange', (): void => {
          this.emitSafeAreaChanged(win);
        });
      }
      return win;
    } catch (_) {
      return null;
    }
  }

  private detachWindowObserver(): void {
    if (this.mainWindow !== null && this.avoidAreaListenerAttached) {
      try {
        this.mainWindow.off('avoidAreaChange');
      } catch (_) {
        // Ignore teardown races.
      }
    }
    this.avoidAreaListenerAttached = false;
    this.mainWindow = null;
  }

  private async applySystemUiStyle(call: MethodCall, result: MethodResult): Promise<void> {
    const win = await this.resolveMainWindow();
    if (win === null) {
      const unavailable = new Map<string, Object>();
      unavailable.set('applied', false);
      result.success(unavailable);
      return;
    }
    try {
      const props: window.SystemBarProperties = {};
      const statusColor: Object | null = call.argument('statusBarColor');
      if (typeof statusColor === 'number') {
        props.statusBarColor = PocketPlatformPlugin.argbToHex(statusColor);
      }
      const navColor: Object | null = call.argument('systemNavigationBarColor');
      if (typeof navColor === 'number') {
        props.navigationBarColor = PocketPlatformPlugin.argbToHex(navColor);
      }
      const statusIconBrightness: Object | null = call.argument('statusBarIconBrightness');
      const statusBrightness: Object | null = call.argument('statusBarBrightness');
      if (statusIconBrightness === 'light' || statusIconBrightness === 'dark') {
        props.isStatusBarLightIcon = statusIconBrightness === 'light';
      } else if (statusBrightness === 'light' || statusBrightness === 'dark') {
        props.isStatusBarLightIcon = statusBrightness === 'dark';
      }
      const navIconBrightness: Object | null = call.argument('systemNavigationBarIconBrightness');
      if (navIconBrightness === 'light' || navIconBrightness === 'dark') {
        props.isNavigationBarLightIcon = navIconBrightness === 'light';
      }
      await win.setWindowSystemBarProperties(props);
      const reply = new Map<string, Object>();
      reply.set('applied', true);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('applied', false);
      result.success(reply);
    }
  }

  private async resetSystemUiStyle(result: MethodResult): Promise<void> {
    const win = await this.resolveMainWindow();
    if (win !== null) {
      try {
        await win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          navigationBarColor: '#00000000',
        });
      } catch (_) {
        // Ignore window restore errors.
      }
    }
    const reply = new Map<string, Object>();
    reply.set('applied', false);
    reply.set('reset', true);
    result.success(reply);
  }

  private async getSafeAreaInsets(result: MethodResult): Promise<void> {
    const win = await this.resolveMainWindow();
    if (win === null) {
      result.success(PocketPlatformPlugin.zeroSafeAreaMap());
      return;
    }
    result.success(this.computeSafeAreaMap(win));
  }

  private emitSafeAreaChanged(win: window.Window): void {
    if (this.channel === null) {
      return;
    }
    this.channel.invokeMethod('onSafeAreaInsetsChanged', this.computeSafeAreaMap(win));
  }

  private computeSafeAreaMap(win: window.Window): Map<string, Object> {
    let density: number = 1.0;
    try {
      const disp = display.getDefaultDisplaySync();
      if (disp.densityPixels > 0) {
        density = disp.densityPixels;
      }
    } catch (_) {
      density = 1.0;
    }
    let topPx: number = 0;
    let bottomPx: number = 0;
    let leftPx: number = 0;
    let rightPx: number = 0;
    let keyboardBottomPx: number = 0;
    try {
      const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      topPx = Math.max(topPx, sys.topRect.height);
      bottomPx = Math.max(bottomPx, sys.bottomRect.height);
      leftPx = Math.max(leftPx, sys.leftRect.width);
      rightPx = Math.max(rightPx, sys.rightRect.width);
    } catch (_) {}
    try {
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      topPx = Math.max(topPx, cutout.topRect.height);
      bottomPx = Math.max(bottomPx, cutout.bottomRect.height);
      leftPx = Math.max(leftPx, cutout.leftRect.width);
      rightPx = Math.max(rightPx, cutout.rightRect.width);
    } catch (_) {}
    try {
      const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      bottomPx = Math.max(bottomPx, nav.bottomRect.height);
    } catch (_) {}
    try {
      const kb = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
      keyboardBottomPx = kb.bottomRect.height;
    } catch (_) {}

    const out = new Map<string, Object>();
    out.set('top', topPx / density);
    out.set('bottom', bottomPx / density);
    out.set('left', leftPx / density);
    out.set('right', rightPx / density);
    out.set('keyboardBottom', keyboardBottomPx / density);
    out.set('densityPixels', density);
    return out;
  }

  private static zeroSafeAreaMap(): Map<string, Object> {
    const out = new Map<string, Object>();
    out.set('top', 0);
    out.set('bottom', 0);
    out.set('left', 0);
    out.set('right', 0);
    out.set('keyboardBottom', 0);
    out.set('densityPixels', 1.0);
    return out;
  }

  private async performHaptic(call: MethodCall, result: MethodResult): Promise<void> {
    const rawType: Object | null = call.argument('type') ?? call.argument('kind');
    const hapticType = typeof rawType === 'string' ? rawType : 'selection';
    let durationMs = 15;
    let presetId: string | null = 'haptic.clock.timer';
    switch (hapticType) {
      case 'selection':
        presetId = 'haptic.clock.timer';
        durationMs = 12;
        break;
      case 'light':
        presetId = 'haptic.effect.soft';
        durationMs = 18;
        break;
      case 'medium':
        presetId = 'haptic.effect.sharp';
        durationMs = 28;
        break;
      case 'heavy':
        presetId = 'haptic.effect.hard';
        durationMs = 42;
        break;
      case 'vibrate':
        presetId = null;
        durationMs = 60;
        break;
      default:
        result.error('invalid_argument', `Unsupported haptic type: ${hapticType}`, null);
        return;
    }
    let performed = false;
    if (presetId !== null) {
      try {
        await vibrator.startVibration(
          { type: 'preset', effectId: presetId, count: 1 },
          { id: 0, usage: 'touch' },
        );
        performed = true;
      } catch (_) {
        performed = false;
      }
    }
    if (!performed) {
      try {
        await vibrator.startVibration(
          { type: 'time', duration: durationMs },
          { id: 0, usage: 'touch' },
        );
        performed = true;
      } catch (_) {
        performed = false;
      }
    }
    const reply = new Map<string, Object>();
    reply.set('performed', performed);
    reply.set('type', hapticType);
    result.success(reply);
  }

  private async getClipboardText(result: MethodResult): Promise<void> {
    try {
      const sysBoard = pasteboard.getSystemPasteboard();
      const has = await sysBoard.hasData();
      if (!has) {
        const empty = new Map<string, Object | null>();
        empty.set('text', null);
        result.success(empty);
        return;
      }
      const data = await sysBoard.getData();
      const text = data.getPrimaryText() ?? null;
      const reply = new Map<string, Object | null>();
      reply.set('text', text);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object | null>();
      reply.set('text', null);
      result.success(reply);
    }
  }

  private async setClipboardText(call: MethodCall, result: MethodResult): Promise<void> {
    const textVal: Object | null = call.argument('text');
    if (typeof textVal !== 'string') {
      result.error('invalid_params', 'text must be a string', null);
      return;
    }
    try {
      const sysBoard = pasteboard.getSystemPasteboard();
      const pasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, textVal);
      await sysBoard.setData(pasteData);
      const reply = new Map<string, Object>();
      reply.set('ok', true);
      result.success(reply);
    } catch (err) {
      result.error('clipboard_error', `Failed to write clipboard: ${err}`, null);
    }
  }

  private async hasClipboardText(result: MethodResult): Promise<void> {
    try {
      const sysBoard = pasteboard.getSystemPasteboard();
      const has = await sysBoard.hasData();
      const reply = new Map<string, Object>();
      reply.set('hasText', has);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('hasText', false);
      result.success(reply);
    }
  }

  private async openUrl(call: MethodCall, result: MethodResult): Promise<void> {
    const rawUrl: Object | null = call.argument('url');
    const abilityCtx = this.ability !== null ? this.ability.context : null;
    if (typeof rawUrl !== 'string' || rawUrl.trim().length === 0 || abilityCtx === null) {
      const reply = new Map<string, Object>();
      reply.set('opened', false);
      reply.set('available', abilityCtx !== null);
      result.success(reply);
      return;
    }
    const cleanUrl = rawUrl.trim();
    try {
      await abilityCtx.startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: cleanUrl,
      });
      const reply = new Map<string, Object>();
      reply.set('opened', true);
      reply.set('available', true);
      reply.set('url', cleanUrl);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('opened', false);
      reply.set('available', true);
      reply.set('url', cleanUrl);
      result.success(reply);
    }
  }

  private async shareContent(call: MethodCall, result: MethodResult): Promise<void> {
    const abilityCtx = this.ability !== null ? this.ability.context : null;
    const rawTitle: Object | null = call.argument('title');
    const rawText: Object | null = call.argument('text');
    const rawUrl: Object | null = call.argument('url');
    const title = typeof rawTitle === 'string' ? rawTitle.trim() : '';
    const parts: Array<string> = [];
    if (typeof rawText === 'string' && rawText.trim().length > 0) {
      parts.push(rawText.trim());
    }
    if (typeof rawUrl === 'string' && rawUrl.trim().length > 0) {
      parts.push(rawUrl.trim());
    }
    const body = parts.length > 0 ? parts.join('\n') : title;
    if (body.length === 0 || abilityCtx === null) {
      const reply = new Map<string, Object>();
      reply.set('shared', false);
      reply.set('available', abilityCtx !== null);
      result.success(reply);
      return;
    }
    try {
      await abilityCtx.startAbility({
        action: 'ohos.want.action.sendData',
        type: 'text/plain',
        parameters: {
          'ability.picker.text': body,
          'ability.picker.title': title.length > 0 ? title : 'Share',
        },
      });
      const reply = new Map<string, Object>();
      reply.set('shared', true);
      reply.set('available', true);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('shared', false);
      reply.set('available', true);
      result.success(reply);
    }
  }

  private async navigateBack(result: MethodResult): Promise<void> {
    const abilityCtx = this.ability !== null ? this.ability.context : null;
    if (abilityCtx === null) {
      const reply = new Map<string, Object>();
      reply.set('handled', false);
      result.success(reply);
      return;
    }
    try {
      await abilityCtx.moveAbilityToBackground();
      const reply = new Map<string, Object>();
      reply.set('handled', true);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('handled', false);
      result.success(reply);
    }
  }

  private async exitApp(result: MethodResult): Promise<void> {
    const abilityCtx = this.ability !== null ? this.ability.context : null;
    if (abilityCtx === null) {
      const reply = new Map<string, Object>();
      reply.set('exited', false);
      result.success(reply);
      return;
    }
    try {
      await abilityCtx.terminateSelf();
      const reply = new Map<string, Object>();
      reply.set('exited', true);
      result.success(reply);
    } catch (_) {
      const reply = new Map<string, Object>();
      reply.set('exited', false);
      result.success(reply);
    }
  }

  private configureDeepLinks(call: MethodCall, result: MethodResult): void {
    const enabledVal: Object | null = call.argument('enabled');
    const rawScheme: Object | null = call.argument('scheme');
    const enabled = enabledVal === true;
    const scheme = typeof rawScheme === 'string' ? PocketPlatformPlugin.validatedScheme(rawScheme) : null;
    if (!enabled || scheme === null) {
      result.error(
        'platform_invalid_argument',
        'deep links require enabled=true and a custom URL scheme',
        null,
      );
      return;
    }
    if (!PocketPlatformPlugin.staticOptInAllows(scheme)) {
      const details = new Map<string, Object>();
      details.set('scheme', scheme);
      result.error(
        'platform_deep_links_not_enabled',
        'DEEP_LINKS_ENABLED and DEEP_LINK_SCHEMES do not allow this scheme',
        details,
      );
      return;
    }
    if (this.configuredScheme !== scheme) {
      this.initialLink = null;
      this.latestLink = null;
      this.recentUris.splice(0, this.recentUris.length);
    }
    this.linksEnabled = true;
    this.configuredScheme = scheme;
    this.attachWantListener();

    const reply = new Map<string, Object>();
    reply.set('enabled', true);
    reply.set('scheme', scheme);
    result.success(reply);

    const launchUri = this.ability?.launchWant?.uri;
    if (typeof launchUri === 'string' && launchUri.length > 0) {
      this.receiveUri(launchUri);
    }
  }

  private disableDeepLinks(): void {
    if (this.wantListenerAttached && this.abilityBinding !== null) {
      this.abilityBinding.removeOnNewWantListener(this);
      this.wantListenerAttached = false;
    }
    this.preconfigurationCaptureOpen = false;
    this.linksEnabled = false;
    this.configuredScheme = null;
    this.initialLink = null;
    this.latestLink = null;
    this.recentUris.splice(0, this.recentUris.length);
  }

  private attachWantListener(): void {
    if (!this.linksEnabled || this.wantListenerAttached || this.abilityBinding === null) {
      return;
    }
    this.abilityBinding.addOnNewWantListener(this);
    this.wantListenerAttached = true;
  }

  private receiveUri(rawUri: string): void {
    const incomingScheme = PocketPlatformPlugin.extractValidatedScheme(rawUri);
    if (incomingScheme === null || !PocketPlatformPlugin.staticOptInAllows(incomingScheme)) {
      return;
    }
    if (!this.linksEnabled) {
      if (
        !this.preconfigurationCaptureOpen ||
        (this.configuredScheme !== null && this.configuredScheme !== incomingScheme)
      ) {
        return;
      }
      this.configuredScheme = incomingScheme;
    } else if (this.configuredScheme !== incomingScheme) {
      return;
    }
    const value = rawUri.trim();
    if (value.length === 0) {
      return;
    }
    const now = PocketPlatformPlugin.monotonicMillis();
    const isDuplicate = this.recentUris.some((entry: RecentUriRecord): boolean => {
      return entry.value === value && now >= entry.atMillis && now - entry.atMillis < this.deepLinkDedupeWindowMillis;
    });
    if (isDuplicate) {
      return;
    }
    this.recentUris.push({ value, atMillis: now });
    while (this.recentUris.length > this.maxRecentUris) {
      this.recentUris.shift();
    }
    if (this.initialLink === null) {
      this.initialLink = value;
    }
    this.latestLink = value;
    if (this.linksEnabled && this.channel !== null) {
      const event = new Map<string, Object>();
      event.set('uri', value);
      this.channel.invokeMethod('onDeepLink', event);
    }
  }

  private static monotonicMillis(): number {
    try {
      return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP, false);
    } catch (_) {
      return Date.now();
    }
  }

  private static staticOptInAllows(scheme: string): boolean {
    try {
      const flags =
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_HAP_MODULE |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_METADATA;
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(flags);
      let enabled = false;
      const allowedSchemes: Array<string> = [];
      for (const hap of bundleInfo.hapModulesInfo) {
        for (const meta of hap.metadata) {
          if (
            (meta.name === PocketPlatformPlugin.ENABLED_METADATA_KEY ||
              meta.name === PocketPlatformPlugin.ALT_ENABLED_KEY) &&
            meta.value.toLowerCase() === 'true'
          ) {
            enabled = true;
          }
          if (
            meta.name === PocketPlatformPlugin.SCHEMES_METADATA_KEY ||
            meta.name === PocketPlatformPlugin.ALT_SCHEMES_KEY
          ) {
            const parts = meta.value.split(',');
            for (const part of parts) {
              const valid = PocketPlatformPlugin.validatedScheme(part.trim());
              if (valid !== null) {
                allowedSchemes.push(valid);
              }
            }
          }
        }
      }
      return enabled && allowedSchemes.includes(scheme);
    } catch (_) {
      return false;
    }
  }

  private static extractValidatedScheme(uri: string): string | null {
    const colon = uri.indexOf(':');
    if (colon <= 0) {
      return null;
    }
    return PocketPlatformPlugin.validatedScheme(uri.slice(0, colon));
  }

  private static validatedScheme(raw: string): string | null {
    if (
      raw.length < 1 ||
      raw.length > 32 ||
      raw !== raw.toLowerCase() ||
      PocketPlatformPlugin.FORBIDDEN_SCHEMES.includes(raw)
    ) {
      return null;
    }
    if (!/^[a-z][a-z0-9+.-]*$/.test(raw)) {
      return null;
    }
    return raw;
  }

  private static argbToHex(argb: number): string {
    const unsigned = argb >>> 0;
    const hex = unsigned.toString(16).padStart(8, '0');
    return `#${hex}`;
  }
}
