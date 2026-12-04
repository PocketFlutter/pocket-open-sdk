import 'package:pocket_bridge/pocket_bridge.dart';

part 'capabilities/schemas.dart';

/// Plugin identifier registered with [PocketPluginManager].
const String pocketNativeBridgePluginId = 'flutter.native_bridge';

/// Capability wire names exposed by [PocketNativeBridgePlugin].
abstract final class PocketNativeBridgeCapabilities {
  static const String systemCapabilities = 'native.system.capabilities';
  static const String systemDeviceInfo = 'native.system.deviceInfo';
  static const String systemOpenUrl = 'native.system.openUrl';
  static const String systemShare = 'native.system.share';
  static const String systemAlert = 'native.system.alert';

  static const String viewListTypes = 'native.view.listTypes';
  static const String viewInvoke = 'native.view.invoke';
  static const String viewEvents = 'native.view.events';

  static const String objectListTypes = 'native.object.listTypes';
  static const String objectCreate = 'native.object.create';
  static const String objectInvoke = 'native.object.invoke';
  static const String objectDispose = 'native.object.dispose';
  static const String objectEvents = 'native.object.events';

  static const String containerListTypes = 'native.container.listTypes';
  static const String containerCreate = 'native.container.create';
  static const String containerInvoke = 'native.container.invoke';
  static const String containerClose = 'native.container.close';
  static const String containerEvents = 'native.container.events';

  static const String displayStatus = 'native.display.status';
  static const String displaySelectTarget = 'native.display.selectTarget';
  static const String displayStart = 'native.display.start';
  static const String displayStop = 'native.display.stop';
  static const String displaySetControlState = 'native.display.setControlState';
  static const String displayEvents = 'native.display.events';

  static const String guestRegister = 'native.guest.register';
  static const String guestRespond = 'native.guest.respond';

  static const String routerPush = 'native.router.push';
  static const String routerPop = 'native.router.pop';
  static const String routerReplace = 'native.router.replace';
  static const String routerStack = 'native.router.stack';
  static const String routerSetCanPop = 'native.router.setCanPop';
  static const String routerEvents = 'native.router.events';

  static const Set<String> system = <String>{
    systemCapabilities,
    systemDeviceInfo,
    systemOpenUrl,
    systemShare,
    systemAlert,
  };

  static const Set<String> views = <String>{
    viewListTypes,
    viewInvoke,
    viewEvents,
  };

  static const Set<String> objects = <String>{
    objectListTypes,
    objectCreate,
    objectInvoke,
    objectDispose,
    objectEvents,
  };

  static const Set<String> containers = <String>{
    containerListTypes,
    containerCreate,
    containerInvoke,
    containerClose,
    containerEvents,
  };

  static const Set<String> display = <String>{
    displayStatus,
    displaySelectTarget,
    displayStart,
    displayStop,
    displaySetControlState,
    displayEvents,
  };

  static const Set<String> guest = <String>{
    guestRegister,
    guestRespond,
  };

  static const Set<String> router = <String>{
    routerPush,
    routerPop,
    routerReplace,
    routerStack,
    routerSetCanPop,
    routerEvents,
  };

  static const Set<String> all = <String>{
    ...system,
    ...views,
    ...objects,
    ...containers,
    ...display,
    ...guest,
    ...router,
  };
}
