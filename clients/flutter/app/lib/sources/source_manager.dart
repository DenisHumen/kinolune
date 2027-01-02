// SPDX-License-Identifier: MPL-2.0
//
// The app's view of media sources (UI-005): what the Sources screen and the
// add/edit forms work with. Two implementations:
//
// * CoreSourceManager — the Rust source manager (`pa-sources`, NET-011)
//   through pa_core: local folders, SMB, WebDAV, Subsonic music servers
//   (NET-016), DLNA servers and M3U playlists (NET-018) with status, checks
//   and speed tests; passwords in the OS secret store.
// * LibrarySourceManager — the v0 fallback when the Rust core is not
//   available: local folders of the Dart library only, no status.

/// Kind of a source. Only [available] kinds can be added today; the rest
/// are shown as "coming soon" in the add flow.
enum SourceType {
  local,
  smb,
  webdav,

  /// A Nextcloud (NET-025): WebDAV underneath, added by signing in in the
  /// browser (`NextcloudLink`), not with a [SourceDraft].
  nextcloud,
  nfs,
  sftp,
  ftp,
  plex,
  jellyfin,
  emby,
  subsonic,
  dlna,
  playlist,

  /// The user's own Kinolune server (SRV-006): added by signing in
  /// (`KinoluneLink`), not with a [SourceDraft].
  kinolune,

  /// Cloud storages (NET-017): MEGA, Google Drive, OneDrive, Dropbox.
  mega,
  gdrive,
  onedrive,
  dropbox;

  /// Kinds the Rust source manager supports (NET-011; Jellyfin: NET-014;
  /// Emby: NET-015; SFTP and FTP: NET-006; NFS: NET-005; Subsonic and OpenSubsonic music
  /// servers such as Navidrome: NET-016; UPnP/DLNA servers and M3U
  /// playlists: NET-018; Plex: NET-012; clouds: NET-017).
  static const available = {
    local,
    smb,
    webdav,
    nextcloud,
    sftp,
    ftp,
    nfs,
    plex,
    jellyfin,
    emby,
    subsonic,
    dlna,
    playlist,
    kinolune,
    mega,
    gdrive,
    onedrive,
    dropbox,
  };

  /// `pa-sources` kind string (`local`, `smb`, `webdav`, `sftp`, `ftp`,
  /// `nfs`, `plex`, `jellyfin`, `emby`, `subsonic`, `dlna`, `playlist`, `mega`,
  /// `gdrive`, `onedrive`, `dropbox`). A Nextcloud is stored as `webdav`.
  String get coreKind => this == nextcloud ? webdav.name : name;

  static SourceType? fromCoreKind(String kind) => switch (kind) {
    'local' => local,
    'smb' => smb,
    'webdav' => webdav,
    'sftp' => sftp,
    'ftp' => ftp,
    'nfs' => nfs,
    'plex' => plex,
    'jellyfin' => jellyfin,
    'emby' => emby,
    'subsonic' => subsonic,
    'dlna' => dlna,
    'playlist' => playlist,
    'kinolune' => kinolune,
    'mega' => mega,
    'gdrive' => gdrive,
    'onedrive' => onedrive,
    'dropbox' => dropbox,
    _ => null,
  };

  /// A cloud storage (NET-017): added by signing in (`CloudLink`), not with
  /// a [SourceDraft].
  bool get cloud => const {mega, gdrive, onedrive, dropbox}.contains(this);

  /// Kinds the library scan can index: the core reads local folders, SMB
  /// and WebDAV through `pa-vfs` (LIB-018), a Jellyfin or Emby server's
  /// libraries as a file tree (NET-014, NET-015) and a Subsonic server's
  /// songs as music files (NET-016).
  bool get indexable => available.contains(this);

  /// A media server: added by signing in (`JellyfinLink`), not with a
  /// [SourceDraft].
  bool get mediaServer => this == jellyfin || this == emby;

  /// A Plex Media Server (NET-012): added by signing in with a code at
  /// plex.tv/link (`PlexLink`), not with a [SourceDraft].
  bool get plexServer => this == plex;

  /// A Nextcloud (NET-025): added by signing in in the browser
  /// (`NextcloudLink`), not with a [SourceDraft].
  bool get nextcloudServer => this == nextcloud;

  /// The own Kinolune server (SRV-006): added by signing in
  /// (`KinoluneLink`), not with a [SourceDraft].
  bool get ownServer => this == kinolune;

  /// A Subsonic music server (NET-016): added with the source form like
  /// WebDAV (address, user name, password — or an OpenSubsonic API key
  /// without a user name); its songs go to the music section.
  bool get musicServer => this == subsonic;

  /// A source without a login (NET-018): a UPnP/DLNA server (open to the
  /// home network) or an M3U playlist. The form has no user name,
  /// password or sync of the password.
  bool get openSource => this == dlna || this == playlist;

  /// A folder of files the app may write into: it can carry the journals of
  /// sync through a shared folder (SYNC-007).
  bool get folderSyncable =>
      const {local, smb, webdav, nextcloud, sftp, ftp}.contains(this);
}

/// Whether a source syncs to the paired devices (SYNC-010,
/// `pa_sources::SourceSync`). Network sources only.
enum SourceSyncMode {
  /// Stays on this device.
  off,

  /// Settings sync; each device keeps its own password.
  settings,

  /// Settings and the password, sealed end-to-end with the family key.
  password;

  /// Core value (`off`, `settings`, `password`).
  String get coreName => name;

  static SourceSyncMode fromCore(String v) => switch (v) {
    'settings' => settings,
    'password' => password,
    _ => off,
  };
}

/// SMB protocol and security options (`pa_sources::SourceOptions`).
class SmbSettings {
  const SmbSettings({
    this.domain,
    this.version = 'any',
    this.encryption = 'auto',
    this.signingRequired = false,
  });

  final String? domain;

  /// `any`, `smb2` or `smb3`.
  final String version;

  /// `auto`, `required` or `off`.
  final String encryption;
  final bool signingRequired;

  static const versions = ['any', 'smb2', 'smb3']; // l10n-ignore
  static const encryptions = ['auto', 'required', 'off']; // l10n-ignore
}

/// Device-local status of a source.
class SourceStatusInfo {
  const SourceStatusInfo({
    this.online,
    this.checkedAt,
    this.lastScanStartedAt,
    this.lastScanFinishedAt,
    this.lastError,
    this.lastErrorAt,
    this.speedBytesPerSec,
    this.latencyMs,
    this.speedMeasuredAt,
  });

  /// Result of the last check; null if never checked.
  final bool? online;
  final DateTime? checkedAt;
  final DateTime? lastScanStartedAt;
  final DateTime? lastScanFinishedAt;

  /// Last connection or scan error as the core wrote it (secrets masked).
  final String? lastError;
  final DateTime? lastErrorAt;
  final int? speedBytesPerSec;
  final int? latencyMs;
  final DateTime? speedMeasuredAt;

  bool get scanning => lastScanStartedAt != null && lastScanFinishedAt == null;

  /// The last error, if nothing has succeeded since: a successful check or
  /// a scan started after it hides it.
  String? get currentError {
    final at = lastErrorAt;
    if (lastError == null || at == null) return null;
    final okCheck = online == true ? checkedAt : null;
    for (final later in [okCheck, lastScanStartedAt]) {
      if (later != null && later.isAfter(at)) return null;
    }
    return lastError;
  }
}

/// A stored source.
class ManagedSource {
  const ManagedSource({
    required this.id,
    required this.type,
    required this.name,
    required this.address,
    this.username,
    this.hasPassword = false,
    this.smb = const SmbSettings(),
    this.tlsPin,
    this.sshHostKey,
    this.altAddresses = const [],
    this.scanIntoLibrary = true,
    this.autoScan = true,
    this.enabled = true,
    this.sync = SourceSyncMode.off,
    this.status = const SourceStatusInfo(),
    this.lanName,
  });

  /// Same id as the library's `MediaSource.id`.
  final String id;
  final SourceType type;
  final String name;

  /// Folder path (local) or URI without credentials.
  final String address;
  final String? username;
  final bool hasPassword;
  final SmbSettings smb;

  /// WebDAV and FTPS certificate pin, `sha256:<64 hex>`.
  final String? tlsPin;

  /// SFTP host key (`ssh-ed25519 SHA256:…`), stored by the core on the
  /// first connect (NET-006).
  final String? sshHostKey;

  /// Jellyfin: other addresses of the server, tried when [address] cannot
  /// be reached.
  final List<String> altAddresses;
  final bool scanIntoLibrary;
  final bool autoScan;
  final bool enabled;

  /// Sync to the paired devices (SYNC-010).
  final SourceSyncMode sync;
  final SourceStatusInfo status;

  /// The stable name of a server found on the network (BUG-004): the
  /// mDNS host, the computer name or a DLNA UDN. [address] keeps the IP;
  /// the core finds the server by this name when the IP changes.
  final String? lanName;
}

/// The address of [s] for people: a server found on the network shows
/// its name (`smb://nas.local/media`) rather than the IP it is saved by
/// (BUG-004).
String sourceDisplayAddress(ManagedSource s) {
  final name = s.lanName;
  if (name == null ||
      name.isEmpty ||
      !const {
        SourceType.smb,
        SourceType.webdav,
        SourceType.nextcloud,
        SourceType.sftp,
        SourceType.ftp,
        SourceType.nfs,
      }.contains(s.type)) {
    return s.address;
  }
  final uri = Uri.tryParse(s.address);
  if (uri == null || uri.host.isEmpty) return s.address;
  try {
    return uri.replace(host: name).toString();
  } on FormatException {
    return s.address;
  }
}

/// Settings of a new or edited source, as the form produced them.
class SourceDraft {
  const SourceDraft({
    required this.type,
    required this.name,
    required this.address,
    this.username,
    this.password,
    this.smb = const SmbSettings(),
    this.tlsPin,
    this.sshHostKey,
    this.sshPrivateKey,
    this.altAddresses = const [],
    this.scanIntoLibrary = true,
    this.autoScan = true,
    this.sync = SourceSyncMode.off,
    this.lanName,
  });

  final SourceType type;
  final String name;
  final String address;
  final String? username;

  /// On create: the password (null or empty: none). On update: null keeps
  /// the stored one, an empty string removes it.
  final String? password;
  final SmbSettings smb;
  final String? tlsPin;

  /// SFTP: the pinned host key; empty lets the next connect learn it.
  final String? sshHostKey;

  /// SFTP: a private key to log in with; [password] is then its
  /// passphrase. Goes to the secret store only.
  final String? sshPrivateKey;

  /// Jellyfin: other addresses of the server.
  final List<String> altAddresses;
  final bool scanIntoLibrary;
  final bool autoScan;
  final SourceSyncMode sync;

  /// The stable name of a server picked in «В этой сети» (BUG-004); null
  /// on update keeps the stored one.
  final String? lanName;

  SourceDraft withSync(SourceSyncMode sync) => SourceDraft(
    type: type,
    name: name,
    address: address,
    username: username,
    password: password,
    smb: smb,
    tlsPin: tlsPin,
    sshHostKey: sshHostKey,
    sshPrivateKey: sshPrivateKey,
    altAddresses: altAddresses,
    scanIntoLibrary: scanIntoLibrary,
    autoScan: autoScan,
    sync: sync,
    lanName: lanName,
  );

  @override
  String toString() =>
      'SourceDraft(${type.name}, $name, $address, user: $username, '
      'password: ${password == null ? 'null' : '***'}, '
      'key: ${sshPrivateKey == null ? 'null' : '***'})';
}

/// The draft that saves [m] as it is, with [password] (null: keep).
SourceDraft draftOf(
  ManagedSource m, {
  String? password,
  String? address,
  String? name,
  String? tlsPin,
  String? sshHostKey,
}) => SourceDraft(
  type: m.type,
  name: name ?? m.name,
  address: address ?? m.address,
  username: m.username,
  password: password,
  smb: m.smb,
  tlsPin: tlsPin ?? m.tlsPin,
  sshHostKey: sshHostKey ?? m.sshHostKey,
  altAddresses: m.altAddresses,
  scanIntoLibrary: m.scanIntoLibrary,
  autoScan: m.autoScan,
  sync: m.sync,
  lanName: m.lanName,
);

/// Result of a speed test.
class SpeedResult {
  const SpeedResult({
    required this.latencyMs,
    required this.bytesRead,
    required this.elapsedMs,
    this.bytesPerSec,
    this.file,
  });

  final int latencyMs;
  final int bytesRead;
  final int elapsedMs;

  /// Null when no file was found to read (only the latency was measured).
  final int? bytesPerSec;
  final String? file;
}

/// What went wrong, independent of the language. The Sources screen turns it
/// into a readable sentence (`sourceErrorText`).
///
/// The Rust core has no stable error codes yet (CORE-009): the bridge gives
/// `SourcesError.code` (`not_found`, `invalid`, `secrets`, `unreachable`,
/// `other`) and the message holds the `pa-vfs` error kind as text
/// ("source 3: authentication failed: …"). [classifySourceError] maps both;
/// it moves to the CORE-009 codes once they exist.
enum SourceErrorCode {
  /// The source was removed meanwhile.
  sourceMissing,

  /// The core refused the settings (bad address, option).
  invalidSettings,

  /// The OS keychain is locked or unavailable.
  secretStore,

  /// The OS keychain is locked (CORE-007).
  secretStoreLocked,

  /// The OS keychain did not answer in time (CORE-007).
  secretStoreTimeout,
  authFailed,
  permissionDenied,

  /// Host down, connection refused, share offline.
  unreachable,
  timedOut,

  /// The SFTP server shows another host key than the stored one (NET-006).
  hostKeyChanged,

  /// The server shows another certificate than the one it was added with: it
  /// was set up anew, or it is another server.
  certificateChanged,

  /// The server made its certificate itself, as most NAS do; nobody said yet
  /// that it is the right one (BUG-475).
  certificateUnknown,

  /// `https://` was asked for, and the server speaks plain HTTP (BUG-475).
  notEncrypted,

  /// The own server knows the account, but the sign-in of this device has
  /// ended (BUG-425).
  signedOut,

  /// The own server is of a version that cannot let the devices of a person in
  /// by itself (before API 1.20, BUG-717).
  serverOld,

  /// An RSA host or user key while RSA keys are off in the settings.
  rsaDisabled,

  /// The folder inside the share does not exist.
  pathNotFound,

  /// SMB: the server has no shared folder with this name (UI-028). Not a
  /// moved folder or a disconnected drive: another share must be picked.
  shareNotFound,

  /// SMB: the login worked, but the server does not show its shared
  /// folders (UI-031): the share name has to be typed.
  shareListRefused,
  notADirectory,
  invalidPath,

  /// The folder is a source already, or lies in one (BUG-217).
  alreadyAdded,

  /// A folder of the library lies in this one (BUG-234).
  holdsAdded,

  /// Our relay, the only way left to the own server, is used up for now
  /// (BUG-349).
  relayLimitReached,
  relayFull,

  /// The backend is missing on this device (e.g. libsmb2 not installed).
  unsupported,

  /// The scan cannot read this kind of source yet.
  notIndexable,
  other,
}

/// Error of a source operation.
class SourceException implements Exception {
  const SourceException(this.code, [this.detail = '']);

  /// Classifies an error of the Rust bridge (`SourcesError`).
  factory SourceException.fromCore(String code, String message) =>
      SourceException(classifySourceError(code, message), message);

  final SourceErrorCode code;

  /// Technical message (secrets masked), shown under "Details".
  final String detail;

  /// BUG-732: says nothing about a sign-in that is waited for: the next poll
  /// may get through.
  bool get passes =>
      code == SourceErrorCode.unreachable || code == SourceErrorCode.timedOut;

  @override
  String toString() => 'SourceException(${code.name}: $detail)';
}

/// Maps a bridge error code and message to a [SourceErrorCode].
SourceErrorCode classifySourceError(String code, String message) =>
    switch (code) {
      'not_found' => SourceErrorCode.sourceMissing,
      'invalid' => SourceErrorCode.invalidSettings,
      'secrets' => classifySecretStoreMessage(message),
      _ => classifySourceMessage(message),
    };

/// A `secrets` error by the `pa-secrets` error it carries
/// (`SecretError` as text): locked, timed out, or anything else.
SourceErrorCode classifySecretStoreMessage(String message) {
  final text = message.toLowerCase();
  const timeout = 'did not answer'; // l10n-ignore
  const locked = 'is locked'; // l10n-ignore
  if (text.contains(timeout)) return SourceErrorCode.secretStoreTimeout;
  if (text.contains(locked)) return SourceErrorCode.secretStoreLocked;
  return SourceErrorCode.secretStore;
}

/// `pa-vfs` error kinds as `VfsError` prints them (`<kind>: <message>`), and
/// the scan's own fatal messages (pa-catalog).
const _kindTexts = <(String, SourceErrorCode)>[
  ('authentication failed', SourceErrorCode.authFailed), // l10n-ignore
  ('permission denied', SourceErrorCode.permissionDenied), // l10n-ignore
  ('source unavailable', SourceErrorCode.unreachable), // l10n-ignore
  ('timed out', SourceErrorCode.timedOut), // l10n-ignore
  ('not a directory', SourceErrorCode.notADirectory), // l10n-ignore
  ('invalid path', SourceErrorCode.invalidPath), // l10n-ignore
  ('unsupported', SourceErrorCode.unsupported), // l10n-ignore
  ('no local path', SourceErrorCode.notIndexable), // l10n-ignore
  ('folder not found', SourceErrorCode.pathNotFound), // l10n-ignore
  ('not found', SourceErrorCode.pathNotFound), // l10n-ignore
];

/// The connection broke, and the message names no kind (BUG-453): an FTP
/// server that stopped in the middle of an answer.
const _brokenTexts = <String>[
  'connection closed', // l10n-ignore
  'connection reset', // l10n-ignore
  'connection refused', // l10n-ignore
  'broken pipe', // l10n-ignore
];

const _specificTexts = <(String, SourceErrorCode)>[
  // Our relay's own codes in "source unavailable: …" (BUG-349).
  ('relay_limit_reached', SourceErrorCode.relayLimitReached), // l10n-ignore
  ('relay_full', SourceErrorCode.relayFull), // l10n-ignore
  ('host key changed', SourceErrorCode.hostKeyChanged), // l10n-ignore
  // BUG-717: `pa_remote`, of a server before API 1.20.
  ('too old to let this device in', SourceErrorCode.serverOld), // l10n-ignore
  // BUG-425: what the own server says when a sign-in is over; a wrong
  // password has other words.
  ('session revoked', SourceErrorCode.signedOut), // l10n-ignore
  ('session ended', SourceErrorCode.signedOut), // l10n-ignore
  ('unknown refresh token', SourceErrorCode.signedOut), // l10n-ignore
  ('refresh token expired', SourceErrorCode.signedOut), // l10n-ignore
  (
    'not signed in to the kinolune server', // l10n-ignore
    SourceErrorCode.signedOut,
  ),
  // SRV-029: the pinned certificate is not the one the server shows. Before
  // the kind: away from home the same message ends with "server_off".
  ('untrusted certificate', SourceErrorCode.certificateChanged), // l10n-ignore
  (
    'applicationverificationfailure', // l10n-ignore
    SourceErrorCode.certificateChanged,
  ),
  // `pa_vfs_webdav::UntrustedCertificate`, and rustls behind FTPS (BUG-475).
  (
    'untrusted tls certificate', // l10n-ignore
    SourceErrorCode.certificateUnknown,
  ),
  (
    'invalid peer certificate', // l10n-ignore
    SourceErrorCode.certificateUnknown,
  ),
  // rustls: the answer to its greeting was not TLS.
  ('invalidcontenttype', SourceErrorCode.notEncrypted), // l10n-ignore
  ('rsa keys are turned off', SourceErrorCode.rsaDisabled), // l10n-ignore
  // `pa_vfs_smb::SHARE_NOT_FOUND` (UI-028): a "not found" of the share.
  ('share not found', SourceErrorCode.shareNotFound), // l10n-ignore
  // `pa_vfs_smb::SHARE_LIST_REFUSED` (UI-031): logged in, no share list.
  ('share list refused', SourceErrorCode.shareListRefused), // l10n-ignore
];

/// Classifies a stored `last_error` or an error message by the `pa-vfs`
/// kind it names. The earliest kind in the text wins, so a path that
/// happens to contain "not found" does not override the kind before it.
SourceErrorCode classifySourceMessage(String message) {
  final text = message.toLowerCase();
  // SFTP (NET-006): more specific than the kind they come with
  // (`authentication failed`, `unsupported`).
  for (final (marker, code) in _specificTexts) {
    if (text.contains(marker)) return code;
  }
  SourceErrorCode? best;
  var bestAt = text.length + 1;
  for (final (kind, code) in _kindTexts) {
    final at = text.indexOf(kind);
    if (at >= 0 && at < bestAt) {
      best = code;
      bestAt = at;
    }
  }
  if (best != null) return best;
  return _brokenTexts.any(text.contains)
      ? SourceErrorCode.unreachable
      : SourceErrorCode.other;
}

/// An entry of a live folder listing ([SourceManager.listFolder]).
class SourceFolderEntry {
  const SourceFolderEntry({
    required this.name,
    required this.relPath,
    required this.isFolder,
    this.sizeBytes = 0,
    this.modified,
  });

  final String name;

  /// Relative to the source root, `/`-separated, no leading slash.
  final String relPath;
  final bool isFolder;

  /// Files: size in bytes; folders: 0.
  final int sizeBytes;
  final DateTime? modified;

  @override
  String toString() => isFolder ? '$relPath/' : relPath;
}

/// Server and logon for picking a folder on an SMB server (UI-028).
class SmbLogin {
  const SmbLogin({
    required this.server,
    this.username,
    this.password,
    this.sourceId,
    this.smb = const SmbSettings(),
  });

  /// `host` or `host:port`.
  final String server;

  /// Null with [sourceId]: the source's user. Empty: guest.
  final String? username;

  /// Null with [sourceId]: the stored password.
  final String? password;

  /// A stored source whose password is used (fixing a broken source).
  final String? sourceId;
  final SmbSettings smb;

  bool get guest => (username ?? '').trim().isEmpty && sourceId == null;

  @override
  String toString() =>
      'SmbLogin($server, user: $username, '
      'password: ${password == null ? 'null' : '***'}, source: $sourceId)';
}

/// A shared folder of an SMB server.
class SmbShareInfo {
  const SmbShareInfo(this.name, [this.comment = '']);

  final String name;
  final String comment;
}

/// A folder inside a share: what an SMB source points to.
class SmbPlace {
  const SmbPlace(this.share, [this.folder = '']);

  final String share;

  /// `/`-separated, empty for the share itself.
  final String folder;

  @override
  bool operator ==(Object other) =>
      other is SmbPlace && other.share == share && other.folder == folder;

  @override
  int get hashCode => Object.hash(share, folder);

  @override
  String toString() => folder.isEmpty ? share : '$share/$folder';
}

/// The source list and its operations. Implementations: CoreSourceManager
/// (Rust core) and LibrarySourceManager (v0 fallback).
abstract class SourceManager {
  /// True on the v0 fallback: local folders only, no status or speed test.
  bool get reduced;

  /// Kinds that can be added.
  Set<SourceType> get creatableTypes;

  bool get canEdit;
  bool get canSpeedTest;

  /// Whether network sources can sync to the paired devices (SYNC-010).
  bool get canSync => false;

  /// Why passwords are kept in an encrypted file instead of the OS
  /// keychain (shown as a warning), or null.
  String? get secretWarning => null;

  /// Whether SFTP sources accept RSA keys (NET-006, Settings → "RSA keys").
  /// Only the core's manager has SFTP; the others ignore it.
  void setSshRsaAllowed(bool allowed) {}

  Future<List<ManagedSource>> list();
  Future<ManagedSource> create(SourceDraft draft);
  Future<ManagedSource> update(String id, SourceDraft draft);

  /// Throws what would keep the source from opening after [update] with the
  /// same [draft]; nothing is saved. A manager that cannot tell says nothing.
  Future<void> tryUpdate(String id, SourceDraft draft) async {}

  /// Forgets the source's settings and password. The app removes its
  /// library items separately (`Library.removeSource`).
  Future<void> delete(String id);

  /// Checks that the source can be reached; the result is in the status.
  Future<SourceStatusInfo> check(String id);
  Future<SpeedResult> speedTest(String id, {int maxSeconds = 10});

  /// Folders and files of folder [dir] (relative, `''` = root) of source
  /// [id], read from the source now (UI-006 file browser), in no particular
  /// order. Throws [SourceException] with [SourceErrorCode.unsupported]
  /// where the manager cannot list (the file browser then shows what the
  /// library knows).
  Future<List<SourceFolderEntry>> listFolder(String id, String dir) async =>
      throw const SourceException(SourceErrorCode.unsupported);

  /// Whether SMB servers can be browsed (UI-028: the step-by-step add flow
  /// and "Choose folder"); without it the plain SMB form is shown.
  bool get canBrowseSmb => false;

  /// Shared folders of the server, without printers and administrative
  /// shares. Also checks the logon: wrong user or password throws
  /// [SourceErrorCode.authFailed].
  Future<List<SmbShareInfo>> smbShares(SmbLogin login) async =>
      throw const SourceException(SourceErrorCode.unsupported);

  /// Folders and files of [folder] (`''` = the share itself) in [share].
  Future<List<SourceFolderEntry>> smbListFolder(
    SmbLogin login,
    String share,
    String folder,
  ) async => throw const SourceException(SourceErrorCode.unsupported);

  /// Where a typed path really is on the server ([share] and [folder] as
  /// the user typed them, possibly a path as on the server's disk):
  /// verified places, most specific first; empty if nothing fits.
  Future<List<SmbPlace>> smbFind(
    SmbLogin login,
    String share,
    String folder,
  ) async => throw const SourceException(SourceErrorCode.unsupported);
}
