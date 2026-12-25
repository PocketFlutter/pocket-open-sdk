import UIAbility from '@ohos.app.ability.UIAbility';
import common from '@ohos.app.ability.common';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import dataPreferences from '@ohos.data.preferences';
import notificationManager from '@ohos.notificationManager';
import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

/**
 * HarmonyOS NEXT native OS permission adapter for `dev.pocketjs/pocket_permissions`.
 *
 * Uses `abilityAccessCtrl`, `bundleManager`, and `notificationManager` to resolve
 * real OS permission status, prompt users via `requestPermissionsFromUser`,
 * distinguish `denied` vs `permanentlyDenied` (`dialogShownResults`), and open
 * system app settings without ever spoofing `granted` on failure.
 */
export default class PocketPermissionsPlugin implements FlutterPlugin, AbilityAware, MethodCallHandler {
  private static readonly CHANNEL_NAME: string = 'dev.pocketjs/pocket_permissions';
  private static readonly PREFS_NAME: string = 'dev.pocketjs.permissions';
  private static readonly PERMANENT_PREFIX: string = 'permanently_denied:';

  private applicationContext: common.Context | null = null;
  private ability: UIAbility | null = null;
  private channel: MethodChannel | null = null;

  getUniqueClassName(): string {
    return 'PocketPermissionsPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.applicationContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), PocketPermissionsPlugin.CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.applicationContext = null;
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.ability = binding.getAbility();
  }

  onDetachedFromAbility(): void {
    this.ability = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'checkPermissionStatus': {
        const rawKey: Object | null = call.argument('permission');
        const key = typeof rawKey === 'string' ? rawKey : '';
        this.checkSinglePermission(key).then((status: string): void => {
          const reply = new Map<string, Object>();
          reply.set('permission', key);
          reply.set('status', status);
          result.success(reply);
        });
        return;
      }
      case 'requestPermissions': {
        const rawList: Object | null = call.argument('permissions');
        const keys: Array<string> = [];
        if (Array.isArray(rawList)) {
          for (const item of rawList) {
            if (typeof item === 'string' && item.length > 0) {
              keys.push(item);
            }
          }
        }
        this.requestPermissionList(keys).then((statuses: Map<string, string>): void => {
          const reply = new Map<string, Object>();
          reply.set('statuses', statuses);
          result.success(reply);
        });
        return;
      }
      case 'openAppSettings': {
        this.openSystemAppSettings().then((opened: boolean): void => {
          const reply = new Map<string, Object>();
          reply.set('opened', opened);
          result.success(reply);
        });
        return;
      }
      default:
        result.notImplemented();
    }
  }

  private async checkSinglePermission(key: string): Promise<string> {
    if (key === 'notification') {
      return this.checkNotificationStatus();
    }
    const ohosPerms = PocketPermissionsPlugin.mapPolicyKeyToOhosPermissions(key);
    if (ohosPerms.length === 0) {
      return 'denied';
    }
    const bundleInfo = this.getSelfBundleInfo();
    if (bundleInfo === null) {
      return 'denied';
    }
    const declaredSet = PocketPermissionsPlugin.extractDeclaredPermissions(bundleInfo);
    for (const perm of ohosPerms) {
      if (!declaredSet.has(perm)) {
        return 'permanentlyDenied';
      }
    }

    const tokenId = bundleInfo.appInfo.accessTokenId;
    const atManager = abilityAccessCtrl.createAtManager();
    let allGranted = true;
    for (const perm of ohosPerms) {
      try {
        const grantStatus = await atManager.checkAccessToken(tokenId, perm);
        if (grantStatus !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          allGranted = false;
        }
      } catch (_) {
        return 'denied';
      }
    }
    if (allGranted) {
      await this.setPermanentDenialFlag(key, false);
      return 'granted';
    }
    const permanentlyDenied = await this.getPermanentDenialFlag(key);
    return permanentlyDenied ? 'permanentlyDenied' : 'denied';
  }

  private async requestPermissionList(keys: Array<string>): Promise<Map<string, string>> {
    const out = new Map<string, string>();
    for (const key of keys) {
      const status = await this.requestSinglePermission(key);
      out.set(key, status);
    }
    return out;
  }

  private async requestSinglePermission(key: string): Promise<string> {
    if (key === 'notification') {
      return this.requestNotificationPermission();
    }
    const ohosPerms = PocketPermissionsPlugin.mapPolicyKeyToOhosPermissions(key);
    if (ohosPerms.length === 0) {
      return 'denied';
    }
    const bundleInfo = this.getSelfBundleInfo();
    if (bundleInfo === null) {
      return 'denied';
    }
    const declaredSet = PocketPermissionsPlugin.extractDeclaredPermissions(bundleInfo);
    for (const perm of ohosPerms) {
      if (!declaredSet.has(perm)) {
        return 'permanentlyDenied';
      }
    }

    const currentStatus = await this.checkSinglePermission(key);
    if (currentStatus === 'granted') {
      return 'granted';
    }

    const abilityCtx = this.ability !== null ? this.ability.context : null;
    if (abilityCtx === null) {
      return currentStatus;
    }

    try {
      const atManager = abilityAccessCtrl.createAtManager();
      const reqResult = await atManager.requestPermissionsFromUser(abilityCtx, ohosPerms);
      const authResults = reqResult.authResults ?? [];
      const dialogShown = reqResult.dialogShownResults ?? [];
      if (authResults.length === 0) {
        return 'denied';
      }
      const allGranted = authResults.every((code: number) => code === 0);
      if (allGranted) {
        await this.setPermanentDenialFlag(key, false);
        return 'granted';
      }
      let permanent = false;
      for (let i = 0; i < authResults.length; i++) {
        if (authResults[i] === 2) {
          permanent = true;
          break;
        }
        if (authResults[i] !== 0 && i < dialogShown.length && dialogShown[i] === false) {
          permanent = true;
          break;
        }
      }
      if (permanent) {
        await this.setPermanentDenialFlag(key, true);
        return 'permanentlyDenied';
      }
      return 'denied';
    } catch (_) {
      return 'denied';
    }
  }

  private async checkNotificationStatus(): Promise<string> {
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (enabled) {
        await this.setPermanentDenialFlag('notification', false);
        return 'granted';
      }
      const permanent = await this.getPermanentDenialFlag('notification');
      return permanent ? 'permanentlyDenied' : 'denied';
    } catch (_) {
      return 'denied';
    }
  }

  private async requestNotificationPermission(): Promise<string> {
    try {
      const alreadyEnabled = await notificationManager.isNotificationEnabled();
      if (alreadyEnabled) {
        await this.setPermanentDenialFlag('notification', false);
        return 'granted';
      }
      const abilityCtx = this.ability !== null ? this.ability.context : null;
      if (abilityCtx === null) {
        return 'denied';
      }
      await notificationManager.requestEnableNotification(abilityCtx);
      await this.setPermanentDenialFlag('notification', false);
      return 'granted';
    } catch (err) {
      const code = (err as { code?: number })?.code;
      if (code === 1600004) {
        await this.setPermanentDenialFlag('notification', true);
        return 'permanentlyDenied';
      }
      return 'denied';
    }
  }

  private async openSystemAppSettings(): Promise<boolean> {
    const abilityCtx = this.ability !== null ? this.ability.context : null;
    const bundleInfo = this.getSelfBundleInfo();
    if (abilityCtx === null || bundleInfo === null) {
      return false;
    }
    try {
      await abilityCtx.startAbility({
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: 'application_info_entry',
        parameters: {
          pushParams: bundleInfo.name,
        },
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  private getSelfBundleInfo(): bundleManager.BundleInfo | null {
    try {
      const flags =
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION |
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_REQUESTED_PERMISSION;
      return bundleManager.getBundleInfoForSelfSync(flags);
    } catch (_) {
      return null;
    }
  }

  private static extractDeclaredPermissions(bundleInfo: bundleManager.BundleInfo): Set<string> {
    const out = new Set<string>();
    const details = bundleInfo.reqPermissionDetails ?? [];
    for (const item of details) {
      if (typeof item.name === 'string' && item.name.length > 0) {
        out.add(item.name);
      }
    }
    return out;
  }

  private static mapPolicyKeyToOhosPermissions(key: string): Array<Permissions> {
    switch (key) {
      case 'camera':
        return ['ohos.permission.CAMERA'];
      case 'photos':
        return ['ohos.permission.READ_IMAGEVIDEO'];
      case 'photosAddOnly':
        return ['ohos.permission.WRITE_IMAGEVIDEO'];
      case 'bluetooth':
      case 'bluetoothScan':
      case 'bluetoothConnect':
        return ['ohos.permission.ACCESS_BLUETOOTH'];
      case 'location':
      case 'locationWhenInUse':
        return ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'];
      case 'microphone':
        return ['ohos.permission.MICROPHONE'];
      case 'sensors':
        return ['ohos.permission.ACCELEROMETER'];
      default:
        return [];
    }
  }

  private async getPermanentDenialFlag(key: string): Promise<boolean> {
    const ctx = this.ability !== null ? this.ability.context : this.applicationContext;
    if (ctx === null) {
      return false;
    }
    try {
      const prefs = await dataPreferences.getPreferences(ctx, PocketPermissionsPlugin.PREFS_NAME);
      const val = await prefs.get(`${PocketPermissionsPlugin.PERMANENT_PREFIX}${key}`, false);
      return val === true;
    } catch (_) {
      return false;
    }
  }

  private async setPermanentDenialFlag(key: string, permanent: boolean): Promise<void> {
    const ctx = this.ability !== null ? this.ability.context : this.applicationContext;
    if (ctx === null) {
      return;
    }
    try {
      const prefs = await dataPreferences.getPreferences(ctx, PocketPermissionsPlugin.PREFS_NAME);
      const storageKey = `${PocketPermissionsPlugin.PERMANENT_PREFIX}${key}`;
      if (permanent) {
        await prefs.put(storageKey, true);
      } else {
        await prefs.delete(storageKey);
      }
      await prefs.flush();
    } catch (_) {
      // Best-effort preference persistence.
    }
  }
}
