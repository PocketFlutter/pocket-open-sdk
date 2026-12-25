import {
  AbilityAware,
  AbilityPluginBinding,
  FlutterPlugin,
  FlutterPluginBinding,
} from '@ohos/flutter_ohos';
import PocketArchivePlugin from './PocketArchivePlugin';
import PocketPackageInfoPlugin from './PocketPackageInfoPlugin';
import PocketPermissionsPlugin from './PocketPermissionsPlugin';
import PocketPlatformPlugin from './PocketPlatformPlugin';

/**
 * Aggregated HarmonyOS NEXT optional host plugin (`pocket_ohos`).
 *
 * Registers P0/P1 native adapters (`pocket_archive`, `pocket_platform`,
 * `pocket_permissions`, `pocket_package_info`) and bundles
 * `libs/arm64-v8a/libpocket_flutter.so` in one opt-in HAR module.
 */
export default class PocketOhosPlugin implements FlutterPlugin, AbilityAware {
  private readonly archivePlugin: PocketArchivePlugin = new PocketArchivePlugin();
  private readonly platformPlugin: PocketPlatformPlugin = new PocketPlatformPlugin();
  private readonly permissionsPlugin: PocketPermissionsPlugin = new PocketPermissionsPlugin();
  private readonly packageInfoPlugin: PocketPackageInfoPlugin = new PocketPackageInfoPlugin();

  getUniqueClassName(): string {
    return 'PocketOhosPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.archivePlugin.onAttachedToEngine(binding);
    this.platformPlugin.onAttachedToEngine(binding);
    this.permissionsPlugin.onAttachedToEngine(binding);
    this.packageInfoPlugin.onAttachedToEngine(binding);
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    this.packageInfoPlugin.onDetachedFromEngine(binding);
    this.permissionsPlugin.onDetachedFromEngine(binding);
    this.platformPlugin.onDetachedFromEngine(binding);
    this.archivePlugin.onDetachedFromEngine(binding);
  }

  onAttachedToAbility(binding: AbilityPluginBinding): void {
    this.platformPlugin.onAttachedToAbility(binding);
    this.permissionsPlugin.onAttachedToAbility(binding);
  }

  onDetachedFromAbility(): void {
    this.permissionsPlugin.onDetachedFromAbility();
    this.platformPlugin.onDetachedFromAbility();
  }
}
