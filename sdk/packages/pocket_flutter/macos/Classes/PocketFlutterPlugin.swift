import FlutterMacOS
import Foundation

/// Standard macOS Flutter plugin entry point registering Pocket's zero-copy
/// Metal external GPU texture host (`pocket_flutter/external_texture`).
public final class PocketFlutterPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    PocketExternalTexturePlugin.register(with: registrar)
  }
}
