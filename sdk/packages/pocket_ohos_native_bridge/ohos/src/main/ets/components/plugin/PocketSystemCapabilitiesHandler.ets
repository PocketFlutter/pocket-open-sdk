import UIAbility from '@ohos.app.ability.UIAbility';
import common from '@ohos.app.ability.common';
import deviceInfo from '@ohos.deviceInfo';
import promptAction from '@ohos.promptAction';
import window from '@ohos.window';
import { MethodCall, MethodResult } from '@ohos/flutter_ohos';

/**
 * HarmonyOS NEXT handler for `dev.pocketjs.native_bridge/system`:
 * `deviceInfo`, `openUrl`, `share`, and `alert`.
 */
export class PocketSystemCapabilitiesHandler {
  private readonly contextProvider: () => common.Context | null;
  private readonly abilityProvider: () => UIAbility | null;

  constructor(
    contextProvider: () => common.Context | null,
    abilityProvider: () => UIAbility | null,
  ) {
    this.contextProvider = contextProvider;
    this.abilityProvider = abilityProvider;
  }

  handle(call: MethodCall, result: MethodResult): void {
    const args = PocketSystemCapabilitiesHandler.extractArgsMap(call.args);
    this.invoke(call.method, args, (payload: Record<string, Object | null>): void => {
      result.success(PocketSystemCapabilitiesHandler.toFlutterMap(payload));
    }, (): void => {
      result.notImplemented();
    });
  }

  invoke(
    method: string,
    args: Record<string, Object | null>,
    reply: (payload: Record<string, Object | null>) => void,
    onUnsupported?: () => void,
  ): void {
    switch (method) {
      case 'deviceInfo': {
        const model = deviceInfo.productModel ?? 'HarmonyOS Device';
        const brand = deviceInfo.manufacture ?? deviceInfo.brand ?? 'HarmonyOS';
        const osFullName = deviceInfo.osFullName ?? 'HarmonyOS NEXT';
        const sdkApi = deviceInfo.sdkApiVersion ?? 12;
        const devType = deviceInfo.deviceType ?? 'phone';
        const lowerModel = model.toLowerCase();
        const isEmulator = lowerModel.includes('emulator') || lowerModel.includes('simulator');
        reply({
          available: true,
          platform: 'ohos',
          manufacturer: brand,
          model: model,
          systemName: 'HarmonyOS',
          systemVersion: osFullName,
          sdkInt: sdkApi,
          sdkApiVersion: sdkApi,
          deviceType: devType,
          isPhysicalDevice: !isEmulator,
        });
        return;
      }
      case 'openUrl': {
        this.openUrl(args, reply);
        return;
      }
      case 'share': {
        this.shareContent(args, reply);
        return;
      }
      case 'alert': {
        this.presentAlert(args, reply);
        return;
      }
      default:
        if (onUnsupported !== undefined) {
          onUnsupported();
        }
    }
  }

  private async openUrl(
    args: Record<string, Object | null>,
    reply: (payload: Record<string, Object | null>) => void,
  ): Promise<void> {
    const rawUrl = typeof args['url'] === 'string' ? (args['url'] as string).trim() : '';
    const ability = this.abilityProvider();
    const abilityCtx = ability !== null ? ability.context : null;
    if (rawUrl.length === 0 || abilityCtx === null) {
      reply({
        opened: false,
        available: abilityCtx !== null || this.contextProvider() !== null,
        url: rawUrl,
      });
      return;
    }
    try {
      await abilityCtx.startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: rawUrl,
      });
      reply({ opened: true, available: true, url: rawUrl });
    } catch (_) {
      reply({ opened: false, available: true, url: rawUrl });
    }
  }

  private async shareContent(
    args: Record<string, Object | null>,
    reply: (payload: Record<string, Object | null>) => void,
  ): Promise<void> {
    const title = typeof args['title'] === 'string' ? (args['title'] as string).trim() : '';
    const text = typeof args['text'] === 'string' ? (args['text'] as string).trim() : '';
    const url = typeof args['url'] === 'string' ? (args['url'] as string).trim() : '';
    const parts: Array<string> = [text, url].filter((s: string) => s.length > 0);
    const effectiveBody = parts.length > 0 ? parts.join('\n') : title;
    const ability = this.abilityProvider();
    const abilityCtx = ability !== null ? ability.context : null;
    if (effectiveBody.length === 0 || abilityCtx === null) {
      reply({
        shared: false,
        available: abilityCtx !== null || this.contextProvider() !== null,
      });
      return;
    }
    try {
      await abilityCtx.startAbility({
        action: 'ohos.want.action.sendData',
        type: 'text/plain',
        parameters: {
          'ability.picker.text': effectiveBody,
          'ability.picker.title': title.length > 0 ? title : 'Share',
        },
      });
      reply({ shared: true, available: true });
    } catch (_) {
      reply({ shared: false, available: true });
    }
  }

  private async presentAlert(
    args: Record<string, Object | null>,
    reply: (payload: Record<string, Object | null>) => void,
  ): Promise<void> {
    const ability = this.abilityProvider();
    const ctx = ability !== null ? ability.context : this.contextProvider();
    if (ctx === null) {
      reply({ dismissed: true, available: false, selectedIndex: -1 });
      return;
    }
    const title = typeof args['title'] === 'string' && (args['title'] as string).length > 0
      ? (args['title'] as string)
      : 'Alert';
    const message = typeof args['message'] === 'string' ? (args['message'] as string) : '';
    const rawActions = args['actions'];
    const labels: Array<string> = [];
    if (Array.isArray(rawActions)) {
      for (const item of rawActions) {
        if (typeof item === 'string' && item.trim().length > 0) {
          labels.push(item.trim());
        }
      }
    }
    if (labels.length === 0) {
      labels.push('OK');
    }
    const buttons: Array<promptAction.Button> = labels.slice(0, 3).map((label: string): promptAction.Button => {
      return { text: label, color: '#0A59F7' };
    });

    try {
      const win = await window.getLastWindow(ctx);
      const dialogResp = await win.getUIContext().getPromptAction().showDialog({
        title: title,
        message: message,
        buttons: buttons,
      });
      const idx = typeof dialogResp.index === 'number' ? dialogResp.index : 0;
      const selectedLabel = idx >= 0 && idx < buttons.length ? buttons[idx].text : buttons[0].text;
      reply({
        dismissed: false,
        available: true,
        selectedIndex: idx,
        selectedLabel: selectedLabel,
      });
    } catch (_) {
      reply({
        dismissed: true,
        available: true,
        selectedIndex: -1,
      });
    }
  }

  static extractArgsMap(raw: Object | null | undefined): Record<string, Object | null> {
    const out: Record<string, Object | null> = {};
    if (raw === null || raw === undefined) {
      return out;
    }
    if (raw instanceof Map) {
      raw.forEach((value: Object | null, key: Object): void => {
        if (typeof key === 'string') {
          out[key] = value;
        }
      });
      return out;
    }
    if (typeof raw === 'object') {
      const entries = Object.entries(raw as Record<string, Object | null>);
      for (const pair of entries) {
        out[pair[0]] = pair[1];
      }
    }
    return out;
  }

  static toFlutterMap(record: Record<string, Object | null>): Map<string, Object | null> {
    const map = new Map<string, Object | null>();
    const entries = Object.entries(record);
    for (const pair of entries) {
      map.set(pair[0], pair[1]);
    }
    return map;
  }
}
