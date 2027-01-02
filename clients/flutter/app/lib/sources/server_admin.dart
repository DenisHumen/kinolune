// SPDX-License-Identifier: MPL-2.0
//
// Setting up the user's own Kinolune server from the app (SRV-021): the
// app finds a server that has no owner yet on the network, creates the
// owner, picks folders on the server (only inside the folders the server
// allows) with a type each, and follows the scan live. "Settings → Server"
// manages the same things later. Tests fake [ServerSetupLink] and
// [ServerSession]; the app uses the core (core_server_admin.dart).
//
// The owner's session lives only in memory; the server is added as a
// source with its own sign-in (SRV-006), which keeps only a refresh token.
// The user's own server on the LAN is free: nothing here goes through our
// cloud.

import 'dart:async';

import '../twitch/twitch_archive.dart' show TwitchRecordRule;

/// What a library on the server holds, as the user picks it. Movies, shows
/// and anime are all `video` on the server (it recognizes each file,
/// ADR-0099); the type names the library.
enum ServerFolderKind {
  /// LIB-031, the default: anything, mixed, sent as `video`. The core
  /// decides the content kind of every file (LIB-025: titled video, music,
  /// audiobook, own footage) and the provider splits movies from shows, as
  /// for any `video` library. Sorting by name alone into the sections of
  /// the menu (`content::sections` in the core) is not wired into the
  /// catalog yet.
  auto('video'),
  movies('video'),
  shows('video'),
  anime('video'),
  music('music'),
  personal('personal');

  const ServerFolderKind(this.content);

  /// `content` of the server API.
  final String content;
}

/// Why a server call failed.
enum ServerErrorCode {
  network,

  /// The setup went out to the proven server, its answer did not come: the
  /// owner may exist.
  answerLost,
  untrusted,
  incompatible,
  unauthorized,
  forbidden,
  notFound,
  locked,
  conflict,
  invalid,
  other;

  static ServerErrorCode fromCore(String code) => switch (code) {
    'network' || 'address' => network,
    'answer_lost' => answerLost,
    'untrusted' => untrusted,
    'incompatible' => incompatible,
    'unauthorized' => unauthorized,
    'forbidden' => forbidden,
    'not_found' => notFound,
    'locked' => locked,
    'conflict' => conflict,
    'invalid' => invalid,
    _ => other,
  };
}

class ServerAdminException implements Exception {
  const ServerAdminException(this.code, [this.message = '']);

  final ServerErrorCode code;
  final String message;

  @override
  String toString() => 'ServerAdminException(${code.name}): $message';
}

/// What the server says about itself before anybody signs in.
class ServerProbe {
  const ServerProbe({
    required this.address,
    required this.version,
    required this.setupRequired,
    this.fingerprint,
  });

  /// `https://host:port`.
  final String address;
  final String version;

  /// `sha256:…` of its certificate; null over plain HTTP.
  final String? fingerprint;

  /// No owner yet.
  final bool setupRequired;
}

class ServerFolder {
  const ServerFolder({
    required this.name,
    required this.path,
    this.closed = false,
    this.openCommand,
    this.closedDisk = false,
  });

  final String name;

  /// Absolute path on the server.
  final String path;

  /// The server has no rights to read it (SRV-028).
  final bool closed;

  /// The command for a terminal of the server's computer that opens it.
  final String? openCommand;

  /// No command helps: its disk has to be mounted so that others may read
  /// it (FAT, a network folder).
  final bool closedDisk;
}

/// Where picking a folder of the server starts.
class ServerFolderRoots {
  const ServerFolderRoots(this.roots, {this.limited, this.installCommand});

  /// The home folder, disks and usual places, and `/`.
  final List<ServerFolder> roots;

  /// The server sees only the folders named when it was installed; null: an
  /// older server that does not say.
  final bool? limited;

  /// The command that installed the server, to be run again with `--media` or
  /// `--whole-computer` at its end; null: it was installed another way.
  final String? installCommand;
}

class ServerFolderListing {
  const ServerFolderListing({
    required this.path,
    required this.folders,
    this.parent,
    this.truncated = false,
  });

  final String path;

  /// Null at a root: nothing above it is shown.
  final String? parent;
  final List<ServerFolder> folders;
  final bool truncated;
}

class ServerLibrary {
  const ServerLibrary({
    required this.id,
    required this.name,
    required this.content,
    this.path,
    this.editable = true,
    this.files = 0,
    this.lastScanMs,
    this.lastError,
    this.closedFolders = 0,
    this.closedFolder,
    this.openCommand,
    this.closedDisk = false,
  });

  final int id;
  final String name;
  final String? path;

  /// `video`, `music`, `personal` or `other`.
  final String content;

  /// Created from an app (not the server's config file).
  final bool editable;
  final int files;
  final int? lastScanMs;
  final String? lastError;

  /// Folders in it that the server has no rights to read (SRV-028): what is
  /// in them is missing.
  final int closedFolders;

  /// The first of them, or a folder on the way to the library.
  final String? closedFolder;

  /// The command for a terminal of the server's computer that opens it.
  final String? openCommand;

  /// No command helps: its disk has to be mounted so that others may read
  /// it (FAT, a network folder).
  final bool closedDisk;
}

class ServerStatus {
  const ServerStatus({
    required this.libraries,
    this.scanRunning = false,
    this.scanningLibrary,
    this.filesFound = 0,
    this.queuedScans = 0,
    this.mayChangeFiles = false,
  });

  final List<ServerLibrary> libraries;
  final bool scanRunning;
  final int? scanningLibrary;
  final int filesFound;
  final int queuedScans;

  /// The server could not give up the right to change files (SRV-028).
  final bool mayChangeFiles;
}

enum ServerEventKind {
  connected,
  scan,
  updated,
  lagged,
  disconnected,

  /// The server saw a new, not yet set up server on the LAN (SRV-023):
  /// [ServerEvent.serverId], [ServerEvent.serverName].
  serverFound,
  other,
}

/// A live event of the server.
class ServerEvent {
  const ServerEvent(
    this.kind, {
    this.libraryId,
    this.step = '',
    this.filesFound = 0,
    this.processed = 0,
    this.total,
    this.progress = 0,
    this.error,
    this.serverId,
    this.serverName,
  });

  final ServerEventKind kind;

  /// [ServerEventKind.serverFound]: TXT `id` and name of the new server.
  final String? serverId;
  final String? serverName;
  final int? libraryId;

  /// `connecting`, `listing`, `probing`, `recognizing`, `finishing`,
  /// `done`; new steps may come.
  final String step;
  final int filesFound;
  final int processed;
  final int? total;

  /// 0..1, an estimate.
  final double progress;
  final String? error;
}

/// One AniDB run of the server (SRV-024).
class ServerAnidbRun {
  const ServerAnidbRun({
    this.files = 0,
    this.asked = 0,
    this.confirmed = 0,
    this.corrected = 0,
    this.unknown = 0,
    this.pausedUntil,
    this.error,
    this.finishedAt,
  });

  /// Files that qualified (an ed2k hash, anime or unmatched).
  final int files;
  final int asked;
  final int confirmed;

  /// Files AniDB moved to another work.
  final int corrected;
  final int unknown;

  /// AniDB asked the server to wait until then.
  final DateTime? pausedUntil;

  /// Why the run stopped early, as the server says it.
  final String? error;
  final DateTime? finishedAt;
}

/// The AniDB account of the server (SRV-024, UI-064). The password never
/// comes back from the server.
class ServerAnidb {
  const ServerAnidb({
    this.enabled = false,
    this.username,
    this.lastRun,
    this.unseenNotices = 0,
  });

  /// An account is set: the server matches anime by file hash.
  final bool enabled;
  final String? username;
  final ServerAnidbRun? lastRun;

  /// Files AniDB moved to another work that nobody has looked at yet.
  final int unseenNotices;
}

/// The code of the server's Twitch sign-in (SRV-016).
class ServerTwitchLogin {
  const ServerTwitchLogin({
    required this.userCode,
    required this.verificationUri,
    required this.expiresAt,
  });

  final String userCode;

  /// The activation page, the code included.
  final String verificationUri;
  final DateTime expiresAt;
}

/// Twitch on the server (SRV-016): it records broadcasts by itself.
class ServerTwitch {
  const ServerTwitch({
    this.available = true,
    this.unavailableReason,
    this.signedIn = false,
    this.login,
    this.pending,
    this.loginError,
    this.recordingAllowed = false,
    this.recordingBlocked,
  });

  final bool available;

  /// `not_in_this_build`, `no_client_id` or `disabled`.
  final String? unavailableReason;
  final bool signedIn;

  /// Twitch login of the server's account.
  final String? login;

  /// A sign-in that waits for its code.
  final ServerTwitchLogin? pending;

  /// The last sign-in failed.
  final String? loginError;
  final bool recordingAllowed;

  /// Why not, an error code.
  final String? recordingBlocked;
}

/// A channel the server records.
class ServerTwitchRule {
  const ServerTwitchRule({required this.rule, this.login, this.displayName});

  final TwitchRecordRule rule;

  /// Null for a channel the server knows only by its id.
  final String? login;
  final String? displayName;

  String get userId => rule.userId;
  String get name => switch (displayName) {
    final n? when n.isNotEmpty => n,
    _ => login ?? rule.userId,
  };
}

/// What the updates of the server's system are doing (DIST-035).
enum ServerOsState {
  upToDate,
  available,

  /// On the disk; a restart does not install it yet.
  downloaded,

  /// The next restart starts it.
  staged,

  /// The next restart goes back to the previous version.
  rollbackQueued,
  unknown;

  static ServerOsState parse(String s) => switch (s) {
    'up-to-date' => upToDate,
    'available' => available,
    'downloaded' => downloaded,
    'staged' => staged,
    'rollback-queued' => rollbackQueued,
    _ => unknown,
  };
}

/// What to do with the server's system. [install] and [rollback] restart
/// the machine.
enum ServerOsAction { check, download, install, installLater, cancel, rollback }

/// Updates of the operating system of a server on Kinolune OS (DIST-035).
class ServerOsUpdate {
  const ServerOsUpdate({
    required this.state,
    this.version,
    this.availableVersion,
    this.previousVersion,
    this.operation,
    this.error,
    this.errorCode,
    this.errorVersion,
    this.installLater = false,
    this.lastCheck,
    this.channel = 'stable',
    this.auto = 'off',
    this.window = '',
    this.watching = 0,
    this.disksBusy = false,
    this.notes = const {},
    this.downloadSize,
  });

  final ServerOsState state;
  final String? version;
  final String? availableVersion;

  /// What «go back» returns to; null when there is nothing.
  final String? previousVersion;

  /// The versions as a person reads them (BUG-428). An image is called
  /// `0.1.0-alpha.1+45.20261230.1700`: the version and, after the plus, the
  /// build. The build is shown only for another build of the running version,
  /// where the version alone would say «0.1.0 instead of 0.1.0».
  String? get versionName => version?.split('+').first;
  String? get availableName => _name(availableVersion);
  String? get previousName => _name(previousVersion);
  String? get errorName => _name(errorVersion);

  String? _name(String? v) {
    final plus = v?.indexOf('+') ?? -1;
    if (v == null || plus < 0) return v;
    final release = v.substring(0, plus);
    return release == versionName
        ? '$release (${v.substring(plus + 1)})'
        : release;
  }

  /// `check`, `download`, `apply`, `rollback` or `switch` while it runs.
  final String? operation;

  /// Why the last operation failed, as the system says it.
  final String? error;

  /// The agent's code when the failure is told in the person's language
  /// (`version-replaced`, `version-withdrawn`), and the version it is about.
  final String? errorCode;
  final String? errorVersion;

  /// It will be installed in the next maintenance window.
  final bool installLater;
  final DateTime? lastCheck;

  /// `stable` or `beta`.
  final String channel;

  /// What happens by itself: `off`, `download` or `install`.
  final String auto;

  /// The maintenance window, `HH:MM-HH:MM` by the server's clock.
  final String window;

  /// Devices playing something of this server now.
  final int watching;

  /// Data is being copied between the disks of the server: a restart may make
  /// it begin again.
  final bool disksBusy;

  /// Release notes of [availableVersion] by language (`ru`, `en`, `uk`),
  /// from the channel manifest (DIST-036); empty when there are none.
  final Map<String, String> notes;

  /// Download size of [availableVersion] in bytes; null when unknown.
  final int? downloadSize;
}

/// A film in the trash of the server, with its subtitles and pictures
/// (SRV-030).
class ServerTrashed {
  const ServerTrashed({
    required this.library,
    required this.ids,
    required this.path,
    required this.expiresAt,
    this.isFolder = false,
  });

  final int library;

  /// Ids in the trash: the film first, then what went with it.
  final List<String> ids;

  /// Where it was, inside the library.
  final String path;
  final bool isFolder;

  /// When it leaves for good.
  final DateTime expiresAt;

  String get name => path.substring(path.lastIndexOf('/') + 1);

  /// The folder it was in; empty at the top of the library.
  String get folder =>
      path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';

  /// Days it can still be brought back, at least one.
  int daysLeft(DateTime now) {
    final left = expiresAt.difference(now);
    return left.inHours < 24 ? 1 : (left.inMinutes / (24 * 60)).ceil();
  }
}

/// How a server was installed (UI-086).
enum ServerMachineKind {
  kinoluneOs,
  container,
  service;

  static ServerMachineKind parse(String s) => switch (s) {
    'kinolune_os' => kinoluneOs,
    'container' => container,
    _ => service,
  };
}

/// A disk of the server with libraries on it, bytes.
class ServerDisk {
  const ServerDisk({
    required this.path,
    required this.total,
    required this.available,
  });

  final String path;
  final int total;
  final int available;

  /// 0..1.
  double get freeShare => total <= 0 ? 1 : (available / total).clamp(0, 1);
}

/// The computer under the server; what it does not know is null.
class ServerMachine {
  const ServerMachine({
    this.name = '',
    required this.version,
    required this.kind,
    this.system,
    this.memoryTotal,
    this.memoryAvailable,
    this.watching = 0,
    this.disks = const [],
  });

  final String name;
  final String version;
  final ServerMachineKind kind;
  final String? system;
  final int? memoryTotal;
  final int? memoryAvailable;

  /// Devices that watch or listen now.
  final int watching;

  /// The fullest first.
  final List<ServerDisk> disks;
}

/// What the last night brought to the server (SRV-035).
enum ServerNightResult {
  /// No night yet, or something this app does not know.
  waiting,
  current,
  updated,
  failed,
  busy,
  unverified,
  unreachable,
}

/// The server updates itself at night; only where its timer is set up.
class ServerNightUpdate {
  const ServerNightUpdate({
    required this.enabled,
    this.result = ServerNightResult.waiting,
    this.version = '',
    this.at,
  });

  final bool enabled;
  final ServerNightResult result;

  /// The version it was about; empty when there was none.
  final String version;
  final DateTime? at;
}

/// The owner's session on one server.
abstract class ServerSession {
  /// `https://host:port`.
  String get address;

  /// The owner's name.
  String get user;

  /// The server's id, also in the family of devices (SYNC-023).
  Future<String> serverId();

  /// A one-time code that lets this device's family sync through the
  /// server (SYNC-023).
  Future<String> syncInvite();

  Future<ServerFolderRoots> roots();
  Future<ServerFolderListing> folders(String path);
  Future<ServerStatus> status();
  Future<ServerLibrary> addLibrary({
    required String name,
    required String path,
    required ServerFolderKind kind,
  });
  Future<void> removeLibrary(int id);

  /// Scans library [id] again; null: every library.
  Future<void> rescan([int? id]);

  /// The trash of the server (SRV-030), what was deleted last first; null
  /// for a server that does not delete yet.
  Future<List<ServerTrashed>?> trash();

  /// Brings [item] back to where it was; [ServerErrorCode.conflict] when
  /// there is such a file again.
  Future<void> restoreTrashed(ServerTrashed item);

  /// Deletes [item] for good.
  Future<void> purgeTrashed(ServerTrashed item);

  /// The computer under the server (UI-086); null for an older server.
  Future<ServerMachine?> machine();

  /// The nightly update of the server (SRV-035); null where it is not set
  /// up, and for an older server.
  Future<ServerNightUpdate?> nightUpdate();

  /// Turns it on or off; the state after.
  Future<ServerNightUpdate?> setNightUpdate({required bool enabled});

  /// Renames the server for everyone; an empty name goes back to the one
  /// given when it was installed. The name now.
  Future<String> renameServer(String name);

  /// Updates of the server's system (DIST-035); null for a server that
  /// does not run on Kinolune OS.
  Future<ServerOsUpdate?> osUpdate();

  /// Starts [action]; the state right after.
  Future<ServerOsUpdate> osUpdateDo(ServerOsAction action);

  /// Changes what is given.
  Future<ServerOsUpdate> setOsUpdate({
    String? channel,
    String? auto,
    String? window,
  });

  /// The AniDB account of the server (SRV-024); null for a server that
  /// does not know AniDB yet.
  Future<ServerAnidb?> anidb();

  /// Sets the AniDB account; the server keeps the password and starts
  /// matching at once. Only over HTTPS.
  Future<ServerAnidb> setAnidb({
    required String username,
    required String password,
  });

  /// Removes the AniDB account of the server.
  Future<void> removeAnidb();

  /// Twitch on the server (SRV-016); null for a server that does not know
  /// it yet.
  Future<ServerTwitch?> twitch();

  /// Starts the server's Twitch sign-in; [twitch] tells when it is done.
  Future<ServerTwitchLogin> startTwitchLogin();

  /// Signs the server out of Twitch; its channels stay.
  Future<void> twitchSignOut();

  /// The channels the server records.
  Future<List<ServerTwitchRule>> twitchRules();

  /// Records the channel [login] on the server, or changes how; without
  /// [rule] with the server's defaults.
  Future<ServerTwitchRule> setTwitchRule(
    String login, {
    TwitchRecordRule? rule,
  });

  /// Stops recording the channel with the Twitch id [userId].
  Future<void> removeTwitchRule(String userId);

  /// Live events while listened to.
  Stream<ServerEvent> events();

  Future<void> signOut();
}

/// Who must update so the app and a server work together (PKG-001).
enum ServerCompatAdvice {
  compatible,

  /// A newer app speaks this server's API.
  updateApp,

  /// The server is too old for this app (or, from the server's own check,
  /// for the newest app).
  updateServer,

  /// The server is newer than every published app (development build).
  aheadOfApps,
  unknown;

  static ServerCompatAdvice fromCore(String? code) => switch (code) {
    'compatible' => compatible,
    'update_app' => updateApp,
    'update_server' => updateServer,
    'ahead_of_apps' => aheadOfApps,
    _ => unknown,
  };
}

/// The app's and the server's view of their compatibility, by the signed
/// `releases.json` (PKG-001, ADR-0212).
class ServerCompat {
  const ServerCompat({
    required this.serverMajor,
    this.app = ServerCompatAdvice.compatible,
    this.appVersion,
    this.server,
    this.serverAppVersion,
  });

  /// API major of the server.
  final int serverMajor;

  /// This app and the server: compatible, update the app (to
  /// [appVersion] when a release is known) or update the server.
  final ServerCompatAdvice app;
  final String? appVersion;

  /// The server's own check against the newest app of its channel; null
  /// when it has not checked.
  final ServerCompatAdvice? server;

  /// The app release the server's advice is about.
  final String? serverAppVersion;

  /// Nothing to tell the user.
  bool get fine =>
      app == ServerCompatAdvice.compatible &&
      server != ServerCompatAdvice.updateServer;
}

/// Talks to servers before a session exists.
abstract class ServerSetupLink {
  /// Who must update so this app and the server at [address] work
  /// together; reads the channel's signed `releases.json` only when they
  /// do not. Works for a server too far for [probe].
  Future<ServerCompat> compat(String address, {String? fingerprint});

  /// Who the server at [address] is; with [fingerprint] (mDNS TXT `fp`)
  /// its certificate must be that one.
  Future<ServerProbe> probe(String address, {String? fingerprint});

  /// Creates the owner of a server that is not set up and signs in.
  Future<ServerSession> setup({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
    String? setupCode,
  });

  /// Signs in as the owner of a server that is set up.
  Future<ServerSession> signIn({
    required String address,
    String? fingerprint,
    required String name,
    required String password,
  });

  /// [signIn] at the server of source [sourceId], over the way the source
  /// itself uses now: also away from home (BUG-904).
  Future<ServerSession> signInToSource({
    required String sourceId,
    required String name,
    required String password,
  });
}

/// Owner sessions opened in this run of the app, by server address: the
/// setup hands its session to "Settings → Server" without a second
/// sign-in. Never stored.
class ServerSessions {
  final _byAddress = <String, ServerSession>{};

  ServerSession? of(String address) => _byAddress[address];

  void keep(ServerSession session) => _byAddress[session.address] = session;

  Future<void> forget(String address) async {
    final s = _byAddress.remove(address);
    if (s != null) await s.signOut();
  }
}
