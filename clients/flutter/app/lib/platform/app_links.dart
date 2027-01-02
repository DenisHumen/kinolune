// SPDX-License-Identifier: MPL-2.0
//
// Deep links and launch arguments (UI-022, ADR-0117). One scheme on every
// platform, `kinolune://`:
// * `kinolune://item/<id>` — the page of a library item;
// * `kinolune://play/<id>` — resume a library item (Watch Next cards);
// * `kinolune://continue` — resume what was started last (UI-077, Siri and
//   Shortcuts);
// * `kinolune://handoff?key=<key>[&t=<ms>&at=<ms>]` — the title another
//   device of the user hands over (UI-082): its page, or the film where it
//   was at that time. The key is the same on every device;
// * `kinolune://channel/<login>` — a Twitch channel's page;
// * `kinolune://twitch/vod/<id>?t=<ms>` — a Twitch VOD at a position;
// * `kinolune://twitch/live/<login>` — a channel's live stream (BUG-028:
//   opens the player without a Twitch sign-in, as the VOD link does);
// * `kinolune://search?q=<text>` — Search with the query;
// * `kinolune://downloads` — «Downloads» (the menu of the app's icon,
//   UI-078; a notification, EXT-003);
// * `kinolune://library`, `…/films`, `…/shows`, `…/music` — the library or one
//   section of it (the menu of Kinolune OS Desktop, DSN-078);
// * `kinolune://remote/<device>` — the remote of a device that plays
//   (UI-050, a tap on the Dynamic Island);
// * `kinolune://oauth?code=…&state=…` — a cloud sign-in coming back
//   (NET-017), handed to the form waiting for it;
// * `kinolune://setup?server=<id>` — set up a new server found on the LAN
//   (SRV-023): opened only if the server is on this device's LAN.
// A media file path (or `file://` URI) among the arguments plays that file
// ("Open with Kinolune" in the file manager); several play one after another
// (UI-079, open_files.dart).
//
// Where links come from:
// * Android — intents of the activity (TvBridge, channel `app.kinolune/tv`,
//   android_tv.dart), on phones and TVs;
// * Linux and Windows — the command line: the first start passes it to
//   `main`, a second start hands it to the running window and quits (the
//   runner, channel `app.kinolune/links`);
// * macOS — `application(_:open:)` of the AppDelegate (Info.plist
//   `CFBundleURLTypes`; files of the Finder and the Dock icon via
//   `CFBundleDocumentTypes`, UI-079), the same channel;
// * iOS and iPadOS — the scene delegate (`CFBundleURLTypes`, files from
//   «Files» via `CFBundleDocumentTypes`, UI-038), the same channel.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../files/library_upload.dart' show openDownloadsScreen;
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../remote/remote_ui.dart' show openRemote;
import '../screens/home_feed.dart' show HomeFeed;
import '../screens/library_item_menu.dart' show playLibraryItem;
import '../screens/playback.dart' show playVideo;
import '../screens/routes.dart';
import '../screens/search_screen.dart';
import '../screens/server_setup_screen.dart' show openNewServer;
import '../screens/twitch/twitch_channel_screen.dart';
import '../screens/twitch/twitch_play.dart' show playTwitch;
import '../services/app_services.dart';
import '../shell/app_shell.dart';
import '../sources/cloud_link.dart' show CloudRedirects;
import '../sources/server_notice.dart'
    show serverAddressOfSetupLink, serverIdOfSetupLink;
import '../theme/kinolune_theme.dart';
import '../tv_mode/tv_mode.dart' show kTvModeArgument;
import '../twitch/twitch_models.dart';
import '../twitch/twitch_service.dart' show TwitchPlayTarget;
import 'open_files.dart';
import 'outside_start.dart';
import 'title_handoff.dart' show isHandoffKey, titleOfHandoffKey;

const kLinkScheme = 'kinolune'; // l10n-ignore
const _linksChannel = MethodChannel('app.kinolune/links');

/// An absolute Windows path: `C:\…`, or a file of a network share
/// (`\\NAS\Movies\…`, also `\\?\…`; a server or a share alone is a folder).
final _windowsPath = RegExp(
  r'^(?:[a-zA-Z]:[\\/]|\\\\[^\\/]+[\\/][^\\/]+[\\/])',
);

/// Twitch logins: 1–25 letters, digits and underscores.
final _twitchLogin = RegExp(r'^[a-zA-Z0-9_]{1,25}$');

/// Audio files play in the music player, everything else in the video one.
const _audioExtensions = {
  'aac', 'aif', 'aiff', 'alac', 'ape', 'dff', 'dsf', 'flac', 'm4a', //
  'm4b', 'mka', 'mp3', 'oga', 'ogg', 'opus', 'wav', 'wma', 'wv',
};

const _librarySections = {
  'films': Section.movies,
  'shows': Section.shows,
  'music': Section.music,
};

/// A link or argument the app was opened with.
sealed class AppLink {
  const AppLink();

  /// Parses a `kinolune://` link; null for anything else.
  static AppLink? parse(String link) {
    final u = Uri.tryParse(link.trim());
    if (u == null || u.scheme != kLinkScheme) return null;
    final seg = u.pathSegments.where((s) => s.isNotEmpty).toList();
    switch (u.host) {
      case 'play' when seg.length == 1:
        return PlayLink(seg.first);
      case 'continue' when seg.isEmpty:
        return const ContinueLink();
      case 'handoff' when seg.isEmpty:
        final key = u.queryParameters['key'] ?? '';
        if (!isHandoffKey(key)) return null;
        final t = int.tryParse(u.queryParameters['t'] ?? '');
        final at = int.tryParse(u.queryParameters['at'] ?? '');
        final film = t != null && t >= 0 && at != null;
        return TitleHandoffLink(key, film: film ? (at: at, ms: t) : null);
      case 'item' when seg.length == 1:
        return ItemLink(seg.first);
      case 'channel' when seg.length == 1 && _twitchLogin.hasMatch(seg.first):
        return ChannelLink(seg.first.toLowerCase());
      case 'twitch' when seg.length == 2 && seg.first == 'vod':
        final t = int.tryParse(u.queryParameters['t'] ?? '');
        return TwitchVodLink(seg[1], startMs: t);
      case 'twitch'
          when seg.length == 2 &&
              seg.first == 'live' &&
              _twitchLogin.hasMatch(seg[1]):
        return TwitchLiveLink(seg[1].toLowerCase());
      // UI-078: Search itself, from the menu of the app's icon.
      case 'search' when seg.isEmpty && !u.hasQuery:
        return const SearchLink('');
      case 'search' when seg.isEmpty:
        final q = (u.queryParameters['q'] ?? '').trim();
        return q.isEmpty ? null : SearchLink(q);
      case 'downloads' when seg.isEmpty:
        return const DownloadsLink();
      // DSN-078: the menu of Kinolune OS Desktop.
      case 'library' when seg.length <= 1:
        final section = seg.isEmpty ? null : _librarySections[seg.first];
        return seg.isNotEmpty && section == null ? null : LibraryLink(section);
      case 'remote' when seg.length == 1:
        return RemoteLink(seg.first);
      // BUG-072: «Найдено ваше устройство» told while the app was closed.
      case 'family' when seg.length == 1 && seg.first == 'join':
        return const FamilyJoinLink();
      // NET-017: a cloud sign-in coming back to the app.
      case 'oauth':
        return OAuthLink(link.trim());
      // SRV-023: «Найден новый сервер» (the device-setup QR of the sync
      // family, `setup?v=1&c=…`, has no `server` and is not a link here).
      case 'setup':
        final id = serverIdOfSetupLink(link);
        return id == null
            ? null
            : NewServerLink(id, address: serverAddressOfSetupLink(link));
    }
    return null;
  }

  /// One command-line argument: a `kinolune://` link, a `file://` URI or an
  /// absolute path of a file; null for options and anything else.
  static AppLink? fromArgument(String arg) {
    final a = arg.trim();
    if (a.isEmpty || a.startsWith('-')) return null;
    if (a.startsWith('$kLinkScheme:')) return parse(a);
    String? path;
    if (a.startsWith('file:')) {
      try {
        path = Uri.parse(a).toFilePath();
      } on UnsupportedError {
        return null;
      } on FormatException {
        return null;
      }
    } else if (a.startsWith('/') || _windowsPath.hasMatch(a)) {
      path = a;
    }
    if (path == null) return null;
    final file = FileLink(path);
    // A folder or a program, not a media file.
    return file.name.contains('.') ? file : null;
  }

  /// Every link among [args], in order. Files given together are one link:
  /// they play one after another (UI-079).
  static List<AppLink> fromArguments(Iterable<String> args) {
    final links = [for (final a in args) ?fromArgument(a)];
    final files = links.whereType<FileLink>().toList();
    if (files.length < 2) return links;
    final together = FileLink(
      files.first.path,
      others: [for (final f in files.skip(1)) f.path],
    );
    return [
      for (final l in links)
        if (l is! FileLink) l else if (identical(l, files.first)) together,
    ];
  }

  /// The link resuming library item [id].
  static String play(String id) =>
      Uri(scheme: kLinkScheme, host: 'play', pathSegments: [id]).toString();

  /// The link to the page of library item [id].
  static String item(String id) =>
      Uri(scheme: kLinkScheme, host: 'item', pathSegments: [id]).toString();

  /// The link to Twitch channel [login].
  static String channel(String login) => Uri(
    scheme: kLinkScheme,
    host: 'channel',
    pathSegments: [login],
  ).toString();

  /// The link to Search with [query].
  static String search(String query) => Uri(
    scheme: kLinkScheme,
    host: 'search',
    queryParameters: {'q': query},
  ).toString();

  /// The link to the live stream of Twitch channel [login].
  static String twitchLive(String login) => Uri(
    scheme: kLinkScheme,
    host: 'twitch',
    pathSegments: ['live', login],
  ).toString();

  /// The link resuming Twitch VOD [videoId] at [startMs].
  static String twitchVod(String videoId, int startMs) => Uri(
    scheme: kLinkScheme,
    host: 'twitch',
    pathSegments: ['vod', videoId],
    queryParameters: {'t': '$startMs'},
  ).toString();
}

class PlayLink extends AppLink {
  const PlayLink(this.id);
  final String id;
}

/// What was started last (UI-077): which one is known only here, behind the
/// locks.
class ContinueLink extends AppLink {
  const ContinueLink();
}

/// What another device of the user hands over (UI-082): the title [key]
/// names, and for a film its position `ms` as it was `at` that time (ms since
/// 1970); without [film] its page.
class TitleHandoffLink extends AppLink {
  const TitleHandoffLink(this.key, {this.film});
  final String key;
  final ({int ms, int at})? film;
}

class ItemLink extends AppLink {
  const ItemLink(this.id);
  final String id;
}

/// Everything of the Streams section: BUG-401 closes all of them together
/// while the section is hidden, so a new kind of stream link extends this.
sealed class StreamsLink extends AppLink {
  const StreamsLink();
}

class ChannelLink extends StreamsLink {
  const ChannelLink(this.login);
  final String login;
}

class TwitchVodLink extends StreamsLink {
  const TwitchVodLink(this.videoId, {this.startMs});
  final String videoId;
  final int? startMs;
}

class TwitchLiveLink extends StreamsLink {
  const TwitchLiveLink(this.login);
  final String login;
}

/// The remote of [deviceId] (UI-050).
class RemoteLink extends AppLink {
  const RemoteLink(this.deviceId);
  final String deviceId;
}

/// «Downloads» (UI-078, EXT-003).
class DownloadsLink extends AppLink {
  const DownloadsLink();
}

/// The library, or one [section] of it (DSN-078).
class LibraryLink extends AppLink {
  const LibraryLink(this.section);
  final Section? section;
}

/// Home, where the card joins this device with the others (BUG-072).
class FamilyJoinLink extends AppLink {
  const FamilyJoinLink();
}

class SearchLink extends AppLink {
  const SearchLink(this.query);
  final String query;
}

/// The answer of a cloud's browser sign-in (`kinolune://oauth?code=…`,
/// NET-017): handed to the sign-in form waiting for it.
class OAuthLink extends AppLink {
  const OAuthLink(this.link);
  final String link;
}

/// `kinolune://setup?server=<id>`: set up the new server [id] (SRV-023).
/// The app finds the server on its LAN before anything. With [address]
/// (the QR code of the server's own web page, SRV-026) a server that is set
/// up already is added, too.
class NewServerLink extends AppLink {
  const NewServerLink(this.id, {this.address});
  final String id;
  final String? address;
}

/// A media file to play, with [others] opened together with it.
class FileLink extends AppLink {
  const FileLink(this.path, {this.others = const []});
  final String path;
  final List<String> others;

  List<String> get paths => [path, ...others];

  String get name => path.split(RegExp(r'[\\/]')).last;

  bool get audio => _audioExtensions.contains(
    name.contains('.') ? name.split('.').last.toLowerCase() : '',
  );
}

/// BUG-061: links wait here until a shell can open them. A link of the
/// cold start or one that comes during the first-run setup, the profile
/// picker or a profile switch (no shell, or a shell going away) is kept and
/// opened by the next shell, in order; nothing is dropped.
class AppLinkQueue extends ChangeNotifier {
  AppLinkQueue();

  /// The queue of the process: the platform sources ([LaunchLinks], the
  /// Android intents) add to it, the shell on screen takes from it.
  static final instance = AppLinkQueue();

  final _pending = <AppLink>[];
  Future<bool> Function(AppLink link)? _taker;
  bool _draining = false;

  /// Links not opened yet.
  List<AppLink> get pending => List.unmodifiable(_pending);

  void add(AppLink link) {
    // BUG-267: a cloud sign-in needs no page of a shell and comes back just
    // when App Lock has closed: it neither waits nor holds other links.
    if (link is OAuthLink) {
      CloudRedirects.deliver(link.link);
      return;
    }
    _pending.add(link);
    notifyListeners();
    unawaited(_drain());
  }

  /// [take] opens one link; false: it cannot now (its shell went away), and
  /// the link waits for the next taker. One taker at a time — the shell on
  /// screen.
  void attach(Future<bool> Function(AppLink link) take) {
    _taker = take;
    unawaited(_drain());
  }

  void detach(Future<bool> Function(AppLink link) take) {
    if (_taker == take) _taker = null;
  }

  /// Lets a test start over.
  @visibleForTesting
  void reset() {
    _pending.clear();
    _taker = null;
    _draining = false;
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_pending.isNotEmpty) {
        final take = _taker;
        if (take == null) return;
        final link = _pending.first;
        var taken = true;
        try {
          taken = await take(link);
        } catch (e) {
          debugPrint('Link not opened: $e');
        }
        if (taken) {
          _pending.remove(link);
          notifyListeners();
        } else if (_taker == take) {
          // The same taker said no: wait for the next one.
          return;
        }
      }
    } finally {
      _draining = false;
    }
  }
}

/// Takes [link] for [shell] (the [AppLinkQueue]'s taker): false when the
/// shell went away before its frame or lies under the App Lock pad
/// (BUG-267), else true at once — the page or the player opens on its own,
/// so the next link does not wait for it to close.
Future<bool> takeAppLink(AppShellState shell, AppLink link) async {
  // A link of the cold start comes before the shell's first frame is done.
  await WidgetsBinding.instance.endOfFrame;
  if (!shell.mounted) return false;
  if (Services.read(shell.context).profileControl.locked) return false;
  unawaited(
    _openInShell(shell, link).catchError((Object e) {
      debugPrint('Link failed: $e');
    }),
  );
  return true;
}

/// Opens [link] in [shell]: a page or the player over Home, Search with the
/// query, a channel over the current section.
Future<void> openAppLink(AppShellState shell, AppLink link) async {
  // A link of the cold start comes before the shell's first frame is done.
  await WidgetsBinding.instance.endOfFrame;
  if (!shell.mounted) return;
  await _openInShell(shell, link);
}

Future<void> _openInShell(AppShellState shell, AppLink link) async {
  final start = OutsideStart();
  final services = Services.read(shell.context);
  // Twitch hidden (Settings, a restricted profile): no channel, stream or
  // recording opens from outside either (BUG-401).
  if (link is StreamsLink && !services.twitchVisible) {
    showOpenProblem(shell, shell.context.l10n.twitchLinkHidden);
    return;
  }
  final lock = services.profileControl;
  NavigatorState? homeNav() {
    if (!shell.mounted) return null;
    if (shell.section != Section.home) shell.select(Section.home);
    final nav = shell.navigatorOf(Section.home);
    nav?.popUntil((r) => r.isFirst);
    return nav;
  }

  Future<bool> clear() async =>
      shell.mounted && await start.clear(shell.context);

  /// [item] plays from its saved position in place of what plays now.
  Future<void> play(LibraryItem item) => start.asking(() async {
    // App Lock may have closed while the title was looked up.
    await unlocked(lock);
    if (!shell.mounted) return;
    // The link found its title: the older ones give way.
    if (!start.takeToAsk(shell.context)) return;
    if (await playsHere(services, item)) return playOn(services);
    final ctx = homeNav()?.context;
    if (ctx == null || !ctx.mounted) return;
    await playLibraryItem(
      ctx,
      item,
      wanted: () => start.wanted && !lock.locked,
      clear: clear,
    );
  });

  /// The page of [item], not under the player.
  Future<void> openPage(LibraryItem item) async {
    final showId = item.showId;
    final show = item.kind == ItemKind.episode && showId != null
        ? await services.library.item(showId)
        : null;
    await unlocked(lock);
    if (!shell.mounted) return;
    // The page of what plays is the film itself.
    if (playingTitle(services) == item.id) {
      start.take();
      return;
    }
    if (!await start.uncover(shell.context)) return;
    final ctx = homeNav()?.context;
    if (ctx == null || !ctx.mounted) return;
    // A track has no page of its own (EXT-003: its download is ready).
    if (item.kind == ItemKind.track) {
      openDownloadsScreen(ctx);
    } else {
      openItem(ctx, item, show: show);
    }
  }

  switch (link) {
    case OAuthLink(link: final redirect):
      CloudRedirects.deliver(redirect);
    case NewServerLink(:final id, :final address):
      final nav = homeNav();
      final ctx = nav?.context;
      if (ctx == null || !ctx.mounted) return;
      await openNewServer(ctx, id, address: address);
    case RemoteLink(:final deviceId):
      start.take();
      // BUG-262: the phone slept or has just started the app, and the device
      // says only every few seconds what it plays.
      bool inFront() => ModalRoute.of(shell.context)?.isCurrent ?? true;
      final wasInFront = inFront();
      final player = await services.remote.playing(deviceId);
      // Nothing plays there any more: the app is just open.
      if (player == null || !start.wanted || !shell.mounted) return;
      // The user opened a film or a dialog meanwhile: nothing covers it.
      if (wasInFront && !inFront()) return;
      await openRemote(shell.context, services.remote, deviceId);
    // UI-078: these open in the shell, and the player or a dialog covers it.
    case DownloadsLink():
      if (!await start.uncover(shell.context)) return;
      final ctx = homeNav()?.context;
      if (ctx != null && ctx.mounted) openDownloadsScreen(ctx);
    case LibraryLink(:final section):
      if (!await start.uncover(shell.context) || !shell.mounted) return;
      if (section == null) {
        shell.openLibrary();
      } else {
        shell.openSection(section);
        // Its first page, not a film that was left open in it.
        shell.navigatorOf(shell.section)?.popUntil((r) => r.isFirst);
      }
    case FamilyJoinLink():
      if (await start.uncover(shell.context)) homeNav();
    case SearchLink(query: ''):
      if (!await start.uncover(shell.context) || !shell.mounted) return;
      shell.openSearch();
    case ContinueLink():
      // What was started last plays already.
      if (playingTitle(services) != null) {
        start.take();
        playOn(services);
        return;
      }
      final row = await HomeFeed(
        services.library,
        hidden: services.continueHidden,
      ).continueRow().first;
      // A Twitch record is not in the library. Nothing started: Home.
      final item = row.map((e) => e.item).nonNulls.firstOrNull;
      item == null ? homeNav() : await play(item);
    case TitleHandoffLink(:final key, :final film):
      final item = await titleOfHandoffKey(services.library, key);
      if (!shell.mounted) return;
      if (item == null) {
        ScaffoldMessenger.maybeOf(shell.context)?.showSnackBar(
          SnackBar(
            key: const ValueKey('handoff-not-here'),
            content: Text(shell.context.l10n.handoffNotHere),
          ),
        );
      } else if (film == null || item.kind == ItemKind.show) {
        await openPage(item);
      } else {
        await start.asking(
          () => _playHandedOver(
            services,
            item,
            film,
            take: () async {
              await unlocked(lock);
              return shell.mounted && start.takeToAsk(shell.context);
            },
            home: () => homeNav()?.context,
            wanted: () => start.wanted && !lock.locked,
            clear: clear,
          ),
        );
      }
    case SearchLink(:final query):
      if (!await start.uncover(shell.context) || !shell.mounted) return;
      shell.select(Section.search);
      final nav = shell.navigatorOf(Section.search);
      nav?.popUntil((r) => r.isFirst);
      final closed = nav?.push(
        MaterialPageRoute<void>(
          builder: (_) => SearchScreen(initialQuery: query),
        ),
      );
      // BUG-670: the page under it never had the focus: the remote goes back
      // to the menu, not to nowhere.
      closed?.then((_) {
        if (!shell.mounted || !KDensity.of(shell.context).isTv) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final now = FocusManager.instance.primaryFocus;
          if (now != null && now is! FocusScopeNode) return;
          if (!shell.mounted || shell.section != Section.search) return;
          shell.menuFocus[Section.search]?.requestFocus();
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      }).ignore();
    case ChannelLink(:final login):
      if (!await start.uncover(shell.context)) return;
      final nav = homeNav();
      if (nav == null) return;
      final favorite = services.twitch.favorites
          .where((f) => f.login == login)
          .firstOrNull;
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => TwitchChannelScreen(
              channel: TwitchChannel(
                login: login,
                displayName: favorite?.displayName ?? login,
                userId: favorite?.userId,
                avatarUrl: favorite?.avatarUrl,
              ),
            ),
          ),
        ),
      );
    case TwitchVodLink(:final videoId, :final startMs):
      final nav = homeNav();
      if (nav == null) return;
      await playTwitch(
        nav.context,
        TwitchPlayTarget.vod(
          videoId,
          startAt: startMs == null ? null : Duration(milliseconds: startMs),
        ),
        clear: clear,
      );
    case TwitchLiveLink(:final login):
      final mini = shell.twitchMini;
      if (mini.session?.target.login == login) {
        // It plays here already: at most the window grows.
        if (!mini.minimized) {
          start.take();
        } else if (await start.uncover(shell.context)) {
          mini.restore();
        }
        return;
      }
      final nav = homeNav();
      if (nav == null) return;
      await playTwitch(nav.context, TwitchPlayTarget.live(login), clear: clear);
    case FileLink():
      await openFiles(shell, link, start, home: () => homeNav()?.context);
    case PlayLink(:final id) || ItemLink(:final id):
      final item = await services.library.item(id);
      if (item == null) {
        debugPrint('Link to an unknown item');
        return;
      }
      await (link is PlayLink ? play(item) : openPage(item));
  }
}

/// UI-082: the film [item] goes on where another device had it, unless a
/// newer position is known here. [take]: its turn, once it may open.
Future<void> _playHandedOver(
  AppServices services,
  LibraryItem item,
  ({int ms, int at}) film, {
  required Future<bool> Function() take,
  required BuildContext? Function() home,
  required bool Function() wanted,
  required Future<bool> Function() clear,
}) async {
  final own = await services.library.progress(item.id);
  if (!await take()) return;
  // The clock of the other device may be ahead.
  var at = math.min(film.at, DateTime.now().millisecondsSinceEpoch);
  // This file may be a shorter cut.
  final length = item.durationMs ?? 0;
  var ms = length > 0 && film.ms >= length ? 0 : film.ms;
  final ownAt = own?.updatedAt.millisecondsSinceEpoch ?? 0;
  final newerHere = ownAt > at;
  final handoff = services.handoff;
  final engine = handoff.engine;
  if (engine != null && handoff.playingItemId == item.id) {
    // It is open here already.
    if (!newerHere) await engine.seek(Duration(milliseconds: ms));
    await engine.play();
    return;
  }
  if (newerHere) {
    ms = resumePositionMs(own);
    at = ownAt;
  }
  final ctx = home();
  if (ctx == null || !ctx.mounted) return;
  await playVideo(
    ctx,
    item,
    startPositionMs: ms,
    positionAtMs: at,
    wanted: wanted,
    clear: clear,
  );
}

/// Links of the desktop: the arguments of the first start ([initial], set by
/// `main`) once per process, then those the runner hands over from a second
/// start or a URL open (channel `app.kinolune/links`: `take` returns what
/// came before Dart listened, `open` brings new ones).
class LaunchLinks {
  LaunchLinks({
    required this.onLink,
    this.onTvMode,
    this.channel = _linksChannel,
  });

  /// Arguments of the first start (`main(args)`).
  static List<String> initial = const [];
  static bool _initialTaken = false;

  /// Lets a test start over.
  @visibleForTesting
  static void reset({List<String> initial = const []}) {
    LaunchLinks.initial = initial;
    _initialTaken = false;
    _current = null;
  }

  final Future<void> Function(AppLink link) onLink;

  /// A second start with `--tv` (DSN-063). The first one is read by
  /// `TvMode.load`.
  final VoidCallback? onTvMode;
  final MethodChannel channel;
  bool _disposed = false;

  /// Whose handler the channel has now. On a profile switch the new shell
  /// starts before the old one is disposed (BUG-271).
  static LaunchLinks? _current;

  Future<void> start() async {
    _current = this;
    channel.setMethodCallHandler(_onCall);
    if (!_initialTaken) {
      _initialTaken = true;
      _deliver(initial);
    }
    try {
      final pending = await channel.invokeListMethod<String>('take');
      if (pending != null && !_disposed) _again(pending);
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('Launch links unavailable: $e');
    }
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method == 'open' && call.arguments is List && !_disposed) {
      _again([
        for (final a in call.arguments as List)
          if (a is String) a,
      ]);
      return true;
    }
    throw MissingPluginException();
  }

  void _again(List<String> args) {
    if (args.contains(kTvModeArgument)) onTvMode?.call();
    _deliver(args);
  }

  void _deliver(List<String> args) {
    for (final link in AppLink.fromArguments(args)) {
      unawaited(onLink(link));
    }
  }

  void dispose() {
    _disposed = true;
    if (!identical(_current, this)) return;
    _current = null;
    channel.setMethodCallHandler(null);
  }
}

/// Takes links while [child], the first setup, is on screen and there is no
/// shell: they wait in [AppLinkQueue], and the setup can say so (BUG-733).
class SetupLinks extends StatefulWidget {
  const SetupLinks({super.key, required this.child});

  final Widget child;

  @override
  State<SetupLinks> createState() => _SetupLinksState();
}

class _SetupLinksState extends State<SetupLinks> {
  LaunchLinks? _links;

  @override
  void initState() {
    super.initState();
    if (!launchLinksPlatform) return;
    _links = LaunchLinks(
      onLink: (link) async => AppLinkQueue.instance.add(link),
      onTvMode: () {
        if (mounted) Services.read(context).tvMode.enter();
      },
    );
    _links!.start().ignore();
  }

  @override
  void dispose() {
    _links?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Whether this platform gets its links through [LaunchLinks].
bool get launchLinksPlatform =>
    !kIsWeb &&
    (Platform.isLinux ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isIOS);
