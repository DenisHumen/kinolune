// SPDX-License-Identifier: MPL-2.0
//
// Nothing to register: the package only carries the frameworks
// (Mpv.framework and FFmpeg) that the app embeds (BUG-094).
import Flutter
import UIKit

public class MediaKitLibsIosVideoPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {}
}
