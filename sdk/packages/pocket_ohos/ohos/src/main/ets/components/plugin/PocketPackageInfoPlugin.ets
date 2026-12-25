import common from '@ohos.app.ability.common';
import bundleManager from '@ohos.bundle.bundleManager';
import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';

/**
 * HarmonyOS NEXT native bundle metadata adapter for `dev.pocketjs/pocket_package_info`.
 */
export default class PocketPackageInfoPlugin implements FlutterPlugin, MethodCallHandler {
  private static readonly CHANNEL_NAME: string = 'dev.pocketjs/pocket_package_info';

  private applicationContext: common.Context | null = null;
  private channel: MethodChannel | null = null;

  getUniqueClassName(): string {
    return 'PocketPackageInfoPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.applicationContext = binding.getApplicationContext();
    this.channel = new MethodChannel(binding.getBinaryMessenger(), PocketPackageInfoPlugin.CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
    this.applicationContext = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'getAll') {
      result.notImplemented();
      return;
    }
    this.readBundleMetadata().then(
      (payload: Map<string, Object>): void => {
        result.success(payload);
      },
      (err: Object): void => {
        result.error('capability_unavailable', `Failed to read OHOS bundle metadata: ${err}`, null);
      },
    );
  }

  private async readBundleMetadata(): Promise<Map<string, Object>> {
    const flags =
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION |
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_SIGNATURE_INFO;
    const bundleInfo = await bundleManager.getBundleInfoForSelf(flags);
    let appName = bundleInfo.name;
    const ctx = this.applicationContext;
    if (ctx !== null && bundleInfo.appInfo.labelId > 0) {
      try {
        const resolvedLabel = await ctx.resourceManager.getStringValue(bundleInfo.appInfo.labelId);
        if (typeof resolvedLabel === 'string' && resolvedLabel.trim().length > 0) {
          appName = resolvedLabel.trim();
        }
      } catch (_) {
        if (typeof bundleInfo.appInfo.label === 'string' && bundleInfo.appInfo.label.trim().length > 0) {
          appName = bundleInfo.appInfo.label.trim();
        }
      }
    }
    const out = new Map<string, Object>();
    out.set('appName', appName);
    out.set('packageName', bundleInfo.name);
    out.set('version', bundleInfo.versionName);
    out.set('buildNumber', `${bundleInfo.versionCode}`);
    out.set('buildSignature', bundleInfo.signatureInfo?.fingerprint ?? '');
    return out;
  }
}
