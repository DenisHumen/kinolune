// SPDX-License-Identifier: MPL-2.0
//
// BUG-065: WebKitGTK decodes video through the system's GStreamer. A fresh
// Ubuntu or Fedora has no H.264 decoder there (it is in
// gstreamer1.0-libav / gstreamer1.0-plugins-bad, or openh264 on Fedora),
// and the Twitch clip embed then shows «This video is either unavailable
// or not supported in this browser (Error #4000)». The app looks for an
// H.264 decoder plugin once (a directory listing, no process started) and
// the clip page asks the web view itself (`canPlayType`); either one saying
// «none» shows a clear message with the package to install and «Открыть на
// Twitch» instead of Twitch's error.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// GStreamer plugin files that bring an H.264 decoder WebKitGTK can use:
/// FFmpeg (`avdec_h264`), OpenH264, VA-API (new `va` and old `vaapi`),
/// NVIDIA (`nvcodec`), V4L2 stateless codecs and Fluendo.
/// `libgstvideo4linux2` is left out: plugins-good ships it everywhere, but
/// a PC has no V4L2 decoder device behind it.
const gstreamerH264Plugins = {
  'libgstlibav.so',
  'libgstopenh264.so',
  'libgstva.so',
  'libgstvaapi.so',
  'libgstnvcodec.so',
  'libgstv4l2codecs.so',
  'libgstfluh264dec.so',
};

/// Whether [fileNames] (of the GStreamer plugin directories) contain an
/// H.264 decoder plugin.
bool gstreamerHasH264(Iterable<String> fileNames) =>
    fileNames.any(gstreamerH264Plugins.contains);

/// The plugin directories GStreamer reads: the environment's paths, then
/// the usual system ones of Debian/Ubuntu (multiarch), Fedora/openSUSE and
/// Arch.
List<String> gstreamerPluginDirs(Map<String, String> env) => [
  for (final key in const [
    'GST_PLUGIN_PATH_1_0',
    'GST_PLUGIN_PATH',
    'GST_PLUGIN_SYSTEM_PATH_1_0',
    'GST_PLUGIN_SYSTEM_PATH',
  ])
    ...?env[key]?.split(':').where((d) => d.isNotEmpty),
  '/usr/lib/x86_64-linux-gnu/gstreamer-1.0',
  '/usr/lib/aarch64-linux-gnu/gstreamer-1.0',
  '/usr/lib64/gstreamer-1.0',
  '/usr/lib/gstreamer-1.0',
  '/usr/local/lib/gstreamer-1.0',
];

/// Tests set the answer of [webKitH264Available] (null: really look).
@visibleForTesting
bool? debugWebKitH264Available;

Future<bool?>? _cached;

/// Whether this Linux has an H.264 decoder for WebKitGTK: true, false, or
/// null when it cannot tell (not Linux, a Flatpak with its own runtime, no
/// GStreamer directory found). Looked up once per run.
Future<bool?> webKitH264Available() {
  final debug = debugWebKitH264Available;
  if (debug != null) return Future.value(debug);
  return _cached ??= _lookUp();
}

/// Starts the lookup early (app start on Linux), so the first clip does
/// not wait for it.
void warmUpWebKitCodecs() {
  if (!kIsWeb && Platform.isLinux) webKitH264Available().ignore();
}

Future<bool?> _lookUp() async {
  if (kIsWeb || !Platform.isLinux) return null;
  final env = Platform.environment;
  // A Flatpak brings its own GStreamer (runtime + codec extension).
  if (env.containsKey('FLATPAK_ID') || File('/.flatpak-info').existsSync()) {
    return null;
  }
  try {
    var seen = false;
    for (final path in gstreamerPluginDirs(env)) {
      final dir = Directory(path);
      if (!dir.existsSync()) continue;
      seen = true;
      final names = dir
          .listSync(followLinks: false)
          .map((e) => e.uri.pathSegments.lastWhere((s) => s.isNotEmpty));
      if (gstreamerHasH264(names)) return true;
    }
    return seen ? false : null;
  } catch (e) {
    debugPrint('GStreamer codec lookup: $e');
    return null;
  }
}

/// The command that installs an H.264 decoder for GStreamer on the
/// distribution of [osRelease] (the text of `/etc/os-release`); null when
/// it is not a known one.
String? gstreamerInstallCommand(String osRelease) {
  final ids = <String>{};
  for (final line in const LineSplitter().convert(osRelease)) {
    final m = RegExp(r'^(ID|ID_LIKE)=(.*)$').firstMatch(line.trim());
    if (m == null) continue;
    ids.addAll(
      m.group(2)!.replaceAll('"', '').replaceAll("'", '').split(' '),
    );
  }
  if (ids.contains('debian') || ids.contains('ubuntu')) {
    return 'sudo apt install gstreamer1.0-libav gstreamer1.0-plugins-bad';
  }
  if (ids.contains('fedora') || ids.contains('rhel')) {
    return 'sudo dnf install gstreamer1-plugin-libav gstreamer1-plugin-openh264';
  }
  if (ids.any((id) => id.startsWith('opensuse') || id == 'suse')) {
    return 'sudo zypper install gstreamer-plugins-libav';
  }
  if (ids.contains('arch')) {
    return 'sudo pacman -S gst-libav gst-plugins-bad';
  }
  return null;
}

/// [gstreamerInstallCommand] of this system; null off Linux or unknown.
String? systemGstreamerInstallCommand() {
  if (kIsWeb || !Platform.isLinux) return null;
  try {
    return gstreamerInstallCommand(File('/etc/os-release').readAsStringSync());
  } on FileSystemException {
    return null;
  }
}
