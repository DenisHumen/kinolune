// SPDX-License-Identifier: MPL-2.0
//
// The ways of the tour «Films on another computer?» (UI-058): where the films
// are decides everything else, so nobody is asked «Docker or a service?».
// One thought a step; every step has an answer to «Didn't work?». The screen
// that shows them is server_tour_screen.dart.

import '../branding.dart';
import '../endpoints.dart';
import '../l10n/l10n.dart';
import 'source_manager.dart';

/// Where the films are.
enum TourWay {
  windows,
  mac,
  nas,
  linux,
  os,
  server;

  /// The kinds of the network that answer this way. Our own server is looked
  /// for in all of them; where a person sets one up, a shared folder of the
  /// same computer would be a wrong answer.
  Set<SourceType> get kinds => switch (this) {
    windows || mac => const {SourceType.smb},
    nas => const {
      SourceType.smb,
      SourceType.webdav,
      SourceType.nfs,
      SourceType.sftp,
      SourceType.ftp,
      SourceType.dlna,
    },
    linux || os => const {},
    server => const {SourceType.plex, SourceType.jellyfin, SourceType.emby},
  };

  /// The form of «Enter the address»; null: all kinds.
  SourceType? get byHand => switch (this) {
    windows || mac || nas => SourceType.smb,
    linux || os => SourceType.kinolune,
    server => null,
  };

  String title(AppLocalizations l) => switch (this) {
    windows => l.tourWayWindows,
    mac => l.tourWayMac,
    nas => l.tourWayNas,
    linux => l.tourWayLinux,
    os => l.tourWayOs,
    server => l.tourWayServer,
  };

  String detail(AppLocalizations l) => switch (this) {
    windows || mac => l.tourWayShareHint,
    nas => l.tourWayNasHint,
    linux => l.tourWayLinuxHint,
    os => l.tourWayOsHint,
    server => l.tourWayServerHint,
  };

  /// What to do with what was found, on the last page.
  String signIn(AppLocalizations l) => switch (this) {
    windows => l.tourCheckWindows,
    mac => l.tourCheckMac,
    nas => l.tourCheckNas,
    linux || os => l.tourCheckOwn,
    server => l.tourCheckServer,
  };

  /// More about it in the language of the app.
  Uri more(String language) => switch (this) {
    linux => tourServerUrl(language),
    os => tourOsUrl(language),
    _ => userGuideUrl(language, '02-sources'),
  };

  /// The steps before the last one, which looks for what was set up.
  List<TourStep> steps(AppLocalizations l) => switch (this) {
    windows => [
      TourStep(
        l.tourWindows1Title,
        l.tourWindows1Text,
        l.tourWindows1Help,
        TourWindow(l.tourWindows1Picture),
      ),
      TourStep(
        l.tourWindows2Title,
        l.tourWindows2Text,
        l.tourWindows2Help,
        TourWindow(l.tourWindows2Picture),
      ),
      TourStep(
        l.tourAwakeTitle,
        l.tourAwakeText,
        l.tourAwakeHelp,
        const TourDevices(),
      ),
    ],
    mac => [
      TourStep(
        l.tourMac1Title,
        l.tourMac1Text,
        l.tourMac1Help,
        TourWindow(l.tourMac1Picture),
      ),
      TourStep(
        l.tourMac2Title,
        l.tourMac2Text,
        l.tourMac2Help,
        TourWindow(l.tourMac2Picture),
      ),
      TourStep(
        l.tourAwakeTitle,
        l.tourAwakeText,
        l.tourAwakeHelp,
        const TourDevices(),
      ),
    ],
    nas => [
      TourStep(
        l.tourNas1Title,
        l.tourNas1Text,
        l.tourNas1Help,
        const TourDevices(box: true),
      ),
      TourStep(
        l.tourNas2Title,
        l.tourNas2Text,
        l.tourNas2Help,
        TourWindow(l.tourNas2Picture),
      ),
    ],
    linux => [
      TourStep(
        l.tourLinux1Title,
        l.tourLinux1Text,
        l.tourLinux1Help,
        const TourTerminal(r'$'),
      ),
      TourStep(
        l.tourLinux2Title,
        l.tourLinux2Text,
        l.tourLinux2Help,
        const TourTerminal(r'$ curl -fsSL …'),
        errand: TourErrand.command,
      ),
      TourStep(
        l.tourLinux3Title,
        l.tourLinux3Text,
        l.tourLinux3Help,
        TourTerminal(l.tourLinux3Picture),
      ),
      TourStep(
        l.tourLinux4Title,
        l.tourLinux4Text,
        l.tourLinux4Help,
        TourTerminal(l.tourLinux4Picture),
      ),
    ],
    os => [
      TourStep(
        l.tourOs1Title,
        l.tourOs1Text,
        l.tourOs1Help,
        const TourDevices(box: true, alone: true),
      ),
      TourStep(
        l.tourOs2Title,
        l.tourOs2Text,
        l.tourOs2Help,
        TourWindow(l.tourOs2Picture),
        errand: TourErrand.image,
      ),
      TourStep(
        l.tourOs3Title,
        l.tourOs3Text,
        l.tourOs3Help,
        TourWindow(l.tourOs3Picture),
      ),
      TourStep(
        l.tourOs4Title,
        l.tourOs4Text,
        l.tourOs4Help,
        TourWindow(l.tourOs4Picture),
      ),
    ],
    server => [
      TourStep(
        l.tourServer1Title,
        l.tourServer1Text,
        l.tourServer1Help,
        const TourDevices(box: true, alone: true),
      ),
      TourStep(
        l.tourServer2Title,
        l.tourServer2Text,
        l.tourServer2Help,
        const TourDevices(box: true),
      ),
    ],
  };
}

/// What has to be carried to the other computer on a step.
enum TourErrand { command, image }

class TourStep {
  const TourStep(this.title, this.text, this.help, this.picture, {this.errand});

  final String title;
  final String text;

  /// «Didn't work?».
  final String help;
  final TourSight picture;
  final TourErrand? errand;
}

/// What a person sees there when the step is right.
sealed class TourSight {
  const TourSight();
}

/// Lines of a window or a menu; the last one is the one to press.
class TourWindow extends TourSight {
  const TourWindow(this.lines);
  final String lines;
}

/// Lines of a terminal; the last one is the one to look at.
class TourTerminal extends TourSight {
  const TourTerminal(this.lines);
  final String lines;
}

/// The computer with the films and this device.
class TourDevices extends TourSight {
  const TourDevices({this.box = false, this.alone = false});

  /// A NAS or a server instead of a computer.
  final bool box;

  /// Not linked with this device yet.
  final bool alone;
}

/// The one command that sets the server up, the same as in the guide
/// (docs/user/*/13-server.md, test/server_tour_links_test.dart). It installs
/// Docker when there is none.
const kServerInstallCommand =
    'curl -fsSL ${KinoluneEndpoints.plannedSite}/install.sh | sh -s -- --docker';

/// The same server as a service of the system.
const kServerInstallServiceCommand =
    'curl -fsSL ${KinoluneEndpoints.plannedSite}/install.sh | sh -s -- --service';

/// Shows the setup code of a server in Kinolune OS, which prints it nowhere:
/// its data folder is in distro/rootfs/…/alpha-media.service.
const kOsSetupCodeCommand = 'sudo cat /var/lib/alpha-media/setup-code.txt';

/// [url] as a person types it.
String addressToType(Uri url) =>
    '${url.host}${url.path.replaceFirst(RegExp(r'/$'), '')}';
