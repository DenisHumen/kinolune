// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary, Int64List, Uint64List;
import 'package:pa_core/pa_core.dart';
import 'package:pa_core/pa_core.dart' as bridge show subdlHasProjectKey;
import 'package:path/path.dart' as p;

import 'achievements.dart';
import 'ai_fallback.dart';
import 'airing.dart';
import 'anime_db.dart';
import 'audiobooks.dart';
import 'auto_recognition.dart';
import 'content_kinds.dart';
import 'disc.dart';
import 'episode_order.dart';
import 'for_you.dart';
import 'franchise.dart';
import 'hash_dataset.dart';
import 'item_details.dart';
import 'library.dart';
import 'library_labels.dart';
import 'library_lists.dart';
import 'library_profiles.dart';
import 'library_query.dart';
import 'library_repair.dart';
import 'lyrics.dart';
import 'models.dart';
import 'music.dart';
import 'music_tags.dart';
import 'online_subtitles.dart';
import 'open_library.dart';
import 'people.dart';
import 'play_parts.dart';
import 'remote_access.dart';
import 'playback_session.dart';
import 'search_groups.dart';
import 'skip_segments.dart';
import 'smb.dart' show SmbUrl;
import 'subtitles.dart';
import 'title_translation.dart';
import 'trailers.dart';
import 'trickplay.dart';
import 'twitch_sources.dart';
import 'untitled_episode.dart';

/// [Library] on the Rust core (UI-024): `pa_core`'s [CoreLibrary] over the
/// `pa-library` schema v1 — `pa-scanner` with music tags, the
/// `pa-recognition` parser, FTS5 search, progress with "Continue watching"
/// and Up Next. Screens see the same [Library] interface as with the Dart
/// v0 implementation ([SqliteLibrary]).
///
/// After every scan the core fetches provider metadata (META-013): TMDB
/// titles, overviews, posters, backdrops and episode data, AniList and
/// Shikimori for anime; a poster from TMDB wins over a local image next to
/// the files, as in v0. The TMDB key and the metadata language are kept in
/// memory: the app sets them on start.
///
/// With [musicMetadata] on, every scan is followed by a background run of
/// MusicBrainz and the Cover Art Archive (META-021, one request per second):
/// album covers, genres and artist data appear in the music views as it
/// goes ([LibraryMusicMetadata]).
///
/// Network sources (SMB, WebDAV) are read by the core through `pa-vfs`
/// (LIB-018): nothing is mounted and the app never holds their passwords.
/// Their files play through the core's loopback HTTP proxy
/// ([LibraryItem.streamUri]).
class RustLibrary
    implements
        Library,
        LibraryAchievements,
        LibraryAiFallback,
        LibraryLists,
        LibraryLabels,
        LibrarySubtitles,
        LibraryOnlineSubtitles,
        LibraryDetails,
        LibraryTitleFrames,
        LibraryOriginalLanguage,
        LibraryMusic,
        LibraryParts,
        LibraryDisc,
        LibraryDiscMenu,
        LibraryDriveDiscs,
        LibraryRemoteAccess,
        LibraryEpisodes,
        LibraryTrickplay,
        LibraryPreviewFrames,
        LibraryAnimeDb,
        LibraryHashDataset,
        LibraryTitleTranslation,
        LibraryProfiles,
        LibraryRepairs,
        LibrarySkipSegments,
        LibraryMusicMetadata,
        LibraryPeople,
        LibraryAutoRecognition,
        LibraryContentKinds,
        LibraryTrailers,
        LibraryAudiobooks,
        LibraryLyrics,
        LibraryAiring,
        LibraryLocalPictures,
        LibraryForYou,
        LibraryFranchises,
        LibraryTwitchSources {
  final CoreLibrary _core;
  final String? _tempDir;
  final String _metadataCacheDir;
  final _changes = StreamController<void>.broadcast();

  /// Plays and audio playlists changed (MUS-004): only the music views
  /// reload.
  final _musicChanges = StreamController<void>.broadcast();

  /// A place in a book was saved (MUS-018): only the audiobooks reload.
  final _bookChanges = StreamController<void>.broadcast();
  Future<void> _scanQueue = Future.value();
  bool _closed = false;

  /// Runs MusicBrainz after scans (META-021). Off unless the app turns it
  /// on ([openAppLibrary]): tests must not reach the network.
  bool musicMetadata = false;

  /// Asks TMDB, AniList and Shikimori when the next episodes air (UI-057).
  /// Off unless the app turns it on ([openAppLibrary]): tests must not
  /// reach the network; off, the stored values are read. On, the shows
  /// that are due (once a day each) are asked a minute after the start and
  /// then every [airingRefreshEvery].
  bool get airingRefresh => _airingRefresh;
  set airingRefresh(bool on) {
    _airingRefresh = on;
    _airingTimer?.cancel();
    _airingTimer = null;
    if (!on || _closed) return;
    _airingTimer = Timer(const Duration(minutes: 1), () {
      unawaited(_refreshAiringQuietly());
      _airingTimer = Timer.periodic(
        airingRefreshEvery,
        (_) => unawaited(_refreshAiringQuietly()),
      );
    });
  }

  bool _airingRefresh = false;
  Timer? _airingTimer;

  /// BUG-076: asks the core every hour to check the database for damage;
  /// the core checks at most once a day and repairs a damaged file in
  /// place. [openAppLibrary] turns it on.
  ///
  /// UI-076: the first time soon after the opening, which reads the whole
  /// file only when it was not closed in order.
  bool get integrityChecks => _integrityTimer != null;
  set integrityChecks(bool on) {
    _integrityTimer?.cancel();
    _integrityTimer = null;
    if (!on || _closed) return;
    _integrityTimer = Timer(integrityCheckAfterOpen, () {
      unawaited(_checkIntegrity(force: false));
      _integrityTimer = Timer.periodic(integrityCheckEvery, (_) {
        unawaited(_checkIntegrity(force: false));
      });
    });
  }

  Timer? _integrityTimer;

  /// How often the core is asked for its daily integrity check.
  static const integrityCheckEvery = Duration(hours: 1);

  /// From the opening to the first one: Home is there and its services too.
  /// Tests make it shorter.
  static Duration integrityCheckAfterOpen = const Duration(seconds: 10);

  /// The shortest time between two forced checks: a damage the repair
  /// cannot fix must not turn every refresh of a view into a check.
  static const _healPause = Duration(minutes: 10);
  DateTime? _lastHeal;
  Future<bool>? _healing;

  /// A call failed on a damaged page (`database_corrupt`, BUG-076): the
  /// core checks the database now and repairs it in place. True when it
  /// was repaired (the call may be tried again). One check at a time, at
  /// most one in [_healPause].
  Future<bool> _heal() {
    final running = _healing;
    if (running != null) return running;
    final last = _lastHeal;
    if (last != null && DateTime.now().difference(last) < _healPause) {
      return Future.value(false);
    }
    _lastHeal = DateTime.now();
    return _healing = _checkIntegrity(force: true).whenComplete(() {
      _healing = null;
    });
  }

  Future<bool> _checkIntegrity({required bool force}) async {
    if (_closed) return false;
    try {
      final repair = await _core.checkIntegrity(force: force);
      if (repair == null || _closed) return false;
      _repairs.add(null);
      // The repair keeps what was readable; a scan recomputes the files,
      // matches and content kinds it lost.
      _images.clear();
      _notify();
      unawaited(scan().drain<void>());
      return true;
    } catch (_) {
      // The core logged it; the next start repairs the file on open.
      return false;
    }
  }

  final _achievementsDue = StreamController<void>.broadcast();

  @override
  Stream<void> get achievementsDue => _achievementsDue.stream;

  static Achievement _achievement(CoreAchievement a) => Achievement(
    id: a.id,
    title: a.title,
    text: a.text,
    icon: a.icon,
    level:
        AchievementLevel.values.asNameMap()[a.level] ?? AchievementLevel.common,
    have: a.have,
    need: a.need,
    hidden: a.hidden,
    ladder: a.ladder,
    unlockedAt: switch (a.unlockedAtMs) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
      null => null,
    },
  );

  @override
  Future<List<Achievement>> achievements(String language) async => [
    for (final a in await _core.achievements(language: language))
      _achievement(a),
  ];

  @override
  Future<List<Achievement>> itemAchievements(
    String itemId,
    String language,
  ) async => [
    for (final a in await _core.itemAchievements(
      itemId: itemId,
      language: language,
    ))
      _achievement(a),
  ];

  @override
  Future<List<Achievement>> checkAchievements(String language) async => [
    for (final a in await _core.checkAchievements(language: language))
      _achievement(a),
  ];

  @override
  void updateTimeZone(Duration offset) {
    if (!_closed) _core.setUtcOffset(minutes: offset.inMinutes);
  }

  final _repairs = StreamController<void>.broadcast();

  @override
  Stream<void> get repairs => _repairs.stream;

  @override
  LibraryRepaired? takeRepair() {
    if (_closed) return null;
    final r = _core.takeRepair();
    if (r == null) return null;
    return LibraryRepaired(
      restoredFrom: switch (r.restoredFromMs) {
        final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
        null => null,
      },
      userDataLost: r.userDataLost,
    );
  }

  static bool _isCorrupt(Object e) =>
      e is LibraryError && e.code == 'database_corrupt';

  /// How often the background refresh looks for shows that are due.
  static const airingRefreshEvery = Duration(hours: 6);

  Future<void> _refreshAiringQuietly() async {
    try {
      await refreshAiringDue();
    } catch (e) {
      // Offline or a provider down: the next round tries again.
    }
  }

  /// A refresh of the airing states changed something (UI-057).
  final _airingChanges = StreamController<void>.broadcast();

  /// The running background music metadata run, if any.
  Future<void>? _musicRun;

  /// A scan ended during the run: run once more afterwards.
  bool _musicAgain = false;
  String? _tmdbKey;
  String? _tvdbKey;
  String? _tvdbPin;
  String? _fanartKey;
  String? _anidbUser;
  String? _anidbPassword;

  /// META-020: off unless the user turned a model on and agreed to send
  /// file names; tests never ask a model.
  AiFallbackSettings _aiFallback = AiFallbackSettings.off;
  String _language = defaultMetadataLanguage;

  /// Metadata language until [setMetadataLanguage] says otherwise.
  static const defaultMetadataLanguage = 'ru-RU';

  /// Addresses of the sources (by id), for the display path of network files.
  final Map<int, String> _sourceUris = {};

  /// Local roots of the `file://` sources (by id), to find the source of a
  /// local file (sidecar subtitles, PLAY-007).
  final Map<int, String> _localRoots = {};

  /// Base URL of the core's stream proxy (`http://127.0.0.1:<port>/<token>`);
  /// null if it could not start (network files are then not playable).
  String? _streamBase;

  /// Why network sources cannot be reached (the secret store failed to
  /// open), or null.
  Object? get networkSourcesError => _networkError;
  Object? _networkError;

  /// Local images, each folder read once, in the background (again after
  /// scans and watcher changes).
  final _images = LocalImageIndex();

  RustLibrary._(this._core, this._tempDir, this._metadataCacheDir);

  /// The core library, for services on the same database (device sync,
  /// UI-019).
  CoreLibrary get core => _core;

  /// Refreshes the views after something outside this adapter changed the
  /// database (progress from another device, UI-019).
  void notifyExternalChange() => _notify();

  /// Items were marked watched past [saveProgress] (BUG-731).
  void notifyMarkedWatched() {
    if (!_closed) _achievementsDue.add(null);
    _notify();
  }

  /// The views' reload signal: a scan, a metadata run, a decision, a
  /// change from another device. The review inbox listens to it (BUG-012).
  Stream<void> get dataChanges => _changes.stream;

  static Future<void>? _init;

  /// Loads the native core once. [externalLibrary] is for tests that run
  /// outside an app bundle (`dart test`).
  static Future<void> ensureInitialized({ExternalLibrary? externalLibrary}) =>
      _init ??= RustLib.init(externalLibrary: externalLibrary);

  /// Opens (or creates) the v1 database at [dbPath] (`:memory:` for a
  /// temporary one).
  ///
  /// If [legacyV0Path] is a `pa_library` v0 database, it is imported (only
  /// what is new: the import is idempotent). With [renameLegacyV0] the v0
  /// file is renamed to `*.v0.bak` (or a free `*.v0.bak.N`) after a
  /// successful import (docs/dev/db.md); nothing is deleted. The app opens
  /// the library with [openAppLibrary].
  ///
  /// Provider responses are cached in [metadataCacheDir] (default: a
  /// `provider-cache` folder next to the database).
  ///
  /// With [secretsDir] (the app data folder, as for `CoreSources.open`) the
  /// core reaches SMB and WebDAV sources at once ([connectSources]); without
  /// it only local folders are scanned until [connectSources] is called.
  static Future<RustLibrary> open(
    String dbPath, {
    String? legacyV0Path,
    bool renameLegacyV0 = true,
    String? secretsDir,
    String? metadataCacheDir,
    ExternalLibrary? externalLibrary,
  }) async {
    await ensureInitialized(externalLibrary: externalLibrary);
    String? tempDir;
    var path = dbPath;
    if (dbPath == ':memory:') {
      tempDir = Directory.systemTemp.createTempSync('kinolune_core_').path;
      path = p.join(tempDir, 'library.db');
    } else {
      Directory(p.dirname(dbPath)).createSync(recursive: true);
    }
    final core = await CoreLibrary.open(path: path);
    final cacheDir =
        metadataCacheDir ?? p.join(p.dirname(path), 'provider-cache');
    final lib = RustLibrary._(core, tempDir, cacheDir);
    try {
      await core.shareReady(dir: cacheDir);
    } catch (e) {
      // SYNC-027: without it the files are read and described here.
      developer.log('ready library not shared: $e', name: 'pa_library');
    }
    if (secretsDir != null) await lib.connectSources(secretsDir);
    try {
      lib._streamBase = await core.streamBaseUrl();
    } catch (e) {
      lib._networkError ??= e;
    }
    if (legacyV0Path != null) {
      await lib.importLegacyV0(legacyV0Path, rename: renameLegacyV0);
    }
    await lib.sources();
    return lib;
  }

  /// Lets the core reach SMB and WebDAV sources with the passwords of its
  /// secret store: the one the app opened (`openPlatformSecrets`, CORE-015),
  /// else the default store with its fallback file in [dataDir]. Call it
  /// after opening the platform store. A failure is kept in
  /// [networkSourcesError]; local folders keep working.
  Future<void> connectSources(String dataDir) async {
    try {
      await _core.connectSources(dataDir: dataDir);
      _networkError = null;
    } catch (e) {
      _networkError = e;
    }
  }

  /// Imports a v0 database if [path] is one. Returns the report, or null if
  /// there is nothing to import.
  Future<CoreImportReport?> importLegacyV0(
    String path, {
    bool rename = true,
  }) async {
    if (!File(path).existsSync()) return null;
    if (!await isLegacyV0Library(path: path)) return null;
    final report = await _core.importV0(path: path);
    if (rename) {
      // Never over an older backup: a free `.v0.bak[.N]` name. A failed
      // rename leaves the file in place; the next start imports it again
      // (idempotent) and retries.
      final backup = freeLegacyV0BackupPath(path);
      try {
        for (final suffix in ['', '-wal', '-shm']) {
          final f = File('$path$suffix');
          if (f.existsSync()) f.renameSync('$backup$suffix');
        }
      } on FileSystemException {
        // Keep going on the imported data.
      }
    }
    _notify();
    return report;
  }

  // -------------------------------------------------------------------------
  // settings

  @override
  Future<void> setTmdbApiKey(String? key) async {
    final k = key?.trim();
    final old = _tmdbKey;
    _tmdbKey = (k == null || k.isEmpty) ? null : k;
    // Another key: ask again for what the old one did not find.
    if (old != null && old != _tmdbKey) await _core.resetMetadata(all: false);
    // LIB-024: what the new key can find is fetched without a rescan.
    if (old != _tmdbKey && _watchSub != null) _queueFinish();
  }

  @override
  Future<String?> tmdbApiKey() async => _tmdbKey;

  /// The user's own TheTVDB key (with its subscriber PIN, if it needs one)
  /// and personal Fanart.tv key from Settings (META-012); null or empty:
  /// none. TheTVDB is asked only with a key; Fanart.tv uses the app's
  /// project key without a personal one.
  Future<void> setExtraProviderKeys({
    String? tvdb,
    String? tvdbPin,
    String? fanart,
  }) async {
    String? clean(String? k) {
      final t = k?.trim();
      return (t == null || t.isEmpty) ? null : t;
    }

    final old = (_tvdbKey, _tvdbPin, _fanartKey);
    _tvdbKey = clean(tvdb);
    _tvdbPin = clean(tvdbPin);
    _fanartKey = clean(fanart);
    if (old == (_tvdbKey, _tvdbPin, _fanartKey)) return;
    // A new TheTVDB key may name what nothing found before.
    if (_tvdbKey != null && (old.$1, old.$2) != (_tvdbKey, _tvdbPin)) {
      await _core.resetMetadata(all: false);
    }
    if (_watchSub != null) _queueFinish();
  }

  @override
  AiFallbackSettings get aiFallback => _aiFallback;

  /// The opt-in LLM fallback from Settings (META-020). Turning it on (or
  /// changing the model) asks again for the works nothing recognised.
  @override
  Future<void> setAiFallback(AiFallbackSettings settings) async {
    final old = _aiFallback;
    _aiFallback = settings;
    if (old == settings || !settings.active) return;
    await _core.resetMetadata(all: false);
    if (_watchSub != null) _queueFinish();
  }

  /// The user's AniDB account from Settings (META-011); null or empty:
  /// none. With it, a desktop recognises files by their ed2k hash through
  /// AniDB in the metadata run, and the hash wins over the name. The core
  /// asks AniDB only on desktops.
  Future<void> setAnidbAccount({String? user, String? password}) async {
    final u = user?.trim();
    final old = (_anidbUser, _anidbPassword);
    _anidbUser = (u == null || u.isEmpty) ? null : u;
    _anidbPassword = (password == null || password.isEmpty) ? null : password;
    if (old == (_anidbUser, _anidbPassword)) return;
    if (_anidbUser != null && _anidbPassword != null && _watchSub != null) {
      _queueFinish();
    }
  }

  @override
  Future<int> hashDatasetLength() => _core.hashDatasetLen();

  @override
  Future<({int records, int matched})> importHashDataset(
    Uint8List bytes,
  ) async {
    final r = await _core.importHashDataset(bytes: bytes);
    if (r.matched > 0) _notify();
    return (records: r.records, matched: r.matched);
  }

  @override
  Future<void> clearHashDataset() => _core.clearHashDataset();

  @override
  Future<HashVotes> exportHashVotes() async {
    final e = await _core.exportHashVotes();
    return HashVotes(
      text: e.text,
      files: e.files,
      votes: e.votes,
      open: e.open,
    );
  }

  /// Notices the user has not seen yet (META-011): a file whose name said
  /// one work and whose AniDB hash another; the hash won.
  Future<List<CoreMatchNotice>> matchNotices() => _core.matchNotices();

  /// Marks notices as seen; an empty list marks all of them.
  Future<void> markMatchNoticesSeen(List<int> ids) async {
    await _core.markMatchNoticesSeen(ids: Int64List.fromList(ids));
    _changes.add(null);
  }

  @override
  Future<void> setMetadataLanguage(String? language) async {
    final l = (language == null || language.trim().isEmpty)
        ? defaultMetadataLanguage
        : language.trim();
    // No reset: the core fetches again every work whose stored metadata is in
    // another language (`work_metadata.language`), on the next metadata run.
    final changed = l != _language;
    _language = l;
    // LIB-024: that run starts on its own while the library is watched.
    if (changed && _watchSub != null) _queueFinish();
  }

  /// The language of the next metadata run.
  String get metadataLanguage => _language;

  // -------------------------------------------------------------------------
  // sources

  MediaSource _source(CoreSource s) => MediaSource(
    id: '${s.id}',
    kind: switch (s.kind) {
      'smb' => SourceKind.smb,
      'webdav' => SourceKind.webdav,
      _ => SourceKind.localFolder,
    },
    name: s.name,
    path: s.localRoot ?? s.uri,
    username: s.username,
  );

  @override
  Future<List<MediaSource>> sources() async {
    final all = await _core.sources();
    _sourceUris
      ..clear()
      ..addEntries(all.map((s) => MapEntry(s.id.toInt(), s.uri)));
    _localRoots
      ..clear()
      ..addEntries([
        for (final s in all)
          if (s.localRoot != null) MapEntry(s.id.toInt(), s.localRoot!),
      ]);
    return all.map(_source).toList();
  }

  @override
  Future<MediaSource> addSource(MediaSource s) async {
    final String location;
    if (s.kind == SourceKind.smb) {
      SmbUrl.parse(s.path); // validates
      location = s.path;
    } else {
      location = p.normalize(p.absolute(s.path));
    }
    final added = await _core.addSource(
      id: int.tryParse(s.id),
      kind: s.kind == SourceKind.smb ? 'smb' : 'local',
      name: s.name,
      location: location,
      username: s.username,
    );
    _notify();
    return _source(added);
  }

  @override
  Future<void> removeSource(String id) async {
    final n = int.tryParse(id);
    if (n == null) return;
    await _core.removeSource(id: n);
    _sourceUris.remove(n);
    _localRoots.remove(n);
    _notify();
  }

  // -------------------------------------------------------------------------
  // scanning

  @override
  Stream<ScanProgress> scan({String? sourceId}) {
    final c = StreamController<ScanProgress>();
    // LIB-024: a catch-up run (the anime stage can take minutes) makes way
    // for a scan the user asked for; the scan fetches the metadata itself.
    if (_finishRunning) {
      _finishYield = true;
      unawaited(_core.cancelScan());
    }
    final prev = _scanQueue;
    final done = Completer<void>();
    _scanQueue = done.future;
    () async {
      await prev;
      try {
        await _runScan(c, sourceId);
      } catch (e) {
        c.add(ScanProgress(phase: ScanPhase.done, error: '$e', errors: ['$e']));
      } finally {
        done.complete();
        _images.clear();
        _notify();
        if (!_closed) _achievementsDue.add(null);
        await c.close();
      }
    }();
    return c.stream;
  }

  Future<void> _runScan(
    StreamController<ScanProgress> c,
    String? sourceId,
  ) async {
    final errors = <String>[];
    void emit(ScanProgress e) {
      if (e.error != null) errors.add(e.error!);
      if (!c.isClosed) c.add(e);
    }

    final id = sourceId == null ? null : int.tryParse(sourceId);
    if (sourceId != null && id == null) {
      final msg = 'Unknown source $sourceId';
      emit(
        ScanProgress(
          phase: ScanPhase.done,
          error: msg,
          errors: List.unmodifiable([...errors, msg]),
        ),
      );
      return;
    }

    var lastNotify = DateTime.now();
    ScanProgress? finished;
    await sources(); // addresses of sources added through CoreSources
    await for (final u in _core.scan(sourceId: id)) {
      final phase = switch (u.phase) {
        CoreScanPhase.connecting => ScanPhase.connecting,
        CoreScanPhase.scanning => ScanPhase.scanning,
        CoreScanPhase.analyzing => ScanPhase.metadata,
        CoreScanPhase.done => ScanPhase.done,
      };
      final progress = ScanProgress(
        phase: phase,
        step: _scanStep(u.step),
        sourceId: u.sourceId?.toString(),
        filesFound: u.filesFound,
        processed: u.processed,
        total: u.total,
        currentPath: u.currentPath,
        error: u.error,
        errors: List.unmodifiable([...errors, ?u.error]),
      );
      if (phase == ScanPhase.done) {
        // Held back until the metadata run is over.
        finished = progress;
        continue;
      }
      emit(progress);
      final now = DateTime.now();
      if (now.difference(lastNotify) > const Duration(seconds: 1)) {
        lastNotify = now;
        _images.clear();
        _notify();
      }
    }
    _notify();
    // The core always ends a scan with a done update; a stream that
    // stopped without one is a failed scan, never "up to date, 0 files"
    // (owner's SMB share, 2026-11-21).
    final end =
        finished ??
        const ScanProgress(
          phase: ScanPhase.done,
          error: 'the scan stopped unexpectedly (internal error)',
        );
    await _fetchMetadata(emit, errors, end.filesFound);
    // LIB-023: the later episodes of series folders are probed once titles
    // and posters are in.
    await _probeDeferred(emit, errors, end.filesFound);
    _probesStuckAt = null;
    await _refreshStatus();
    emit(
      ScanProgress(
        phase: ScanPhase.done,
        filesFound: end.filesFound,
        processed: end.processed,
        total: end.total,
        error: end.error,
        errors: List.unmodifiable([...errors, ?end.error]),
      ),
    );
    startMusicMetadata();
  }

  static ScanStep _scanStep(CoreScanStep step) => switch (step) {
    CoreScanStep.connecting => ScanStep.connecting,
    CoreScanStep.listing => ScanStep.listing,
    CoreScanStep.musicTags => ScanStep.musicTags,
    CoreScanStep.folders => ScanStep.folders,
    CoreScanStep.probing => ScanStep.probing,
    CoreScanStep.fingerprinting => ScanStep.fingerprinting,
    CoreScanStep.recognizing => ScanStep.recognizing,
    CoreScanStep.finishing => ScanStep.finishing,
    CoreScanStep.done => ScanStep.done,
  };

  /// Starts the MusicBrainz / Cover Art Archive run in the background
  /// (META-021) when [musicMetadata] is on. One run at a time; a call during
  /// a run makes it run once more afterwards. The music views refresh as
  /// albums and artists are matched.
  void startMusicMetadata() {
    if (_closed || !musicMetadata) return;
    if (_musicRun != null) {
      _musicAgain = true;
      return;
    }
    _musicRun = _runMusicMetadata().whenComplete(() {
      _musicRun = null;
      if (_musicAgain && !_closed) {
        _musicAgain = false;
        startMusicMetadata();
      }
    });
  }

  Future<void> _runMusicMetadata() async {
    var lastNotify = DateTime.now();
    var shown = 0;
    try {
      await for (final u in _core.fetchMusicMetadata(
        cacheDir: _metadataCacheDir,
      )) {
        if (_closed) break;
        final now = DateTime.now();
        final changed = u.processed != shown;
        if (u.done ||
            (changed &&
                now.difference(lastNotify) > const Duration(seconds: 5))) {
          lastNotify = now;
          shown = u.processed;
          _notifyMusic();
        }
      }
    } catch (_) {
      // Best effort: the next scan tries again.
    }
  }

  /// Makes the next music metadata run ask MusicBrainz again for every
  /// album and artist, and starts it.
  Future<void> resetMusicMetadata() async {
    await _core.resetMusicMetadata();
    _notifyMusic();
    startMusicMetadata();
  }

  @override
  Stream<List<MusicArtistInfo>> musicArtistInfos() => _watch(
    () async => [
      for (final a in await _core.musicArtistInfos())
        MusicArtistInfo(
          name: a.name,
          mbid: a.mbid,
          sortName: a.sortName,
          kind: a.kind,
          country: a.country,
          disambiguation: a.disambiguation,
          beginDate: a.beginDate,
          endDate: a.endDate,
          genres: a.genres,
        ),
    ],
    also: _musicChanges.stream,
  );

  /// Durations and streams of the files the scan left for later.
  Future<void> _probeDeferred(
    void Function(ScanProgress) emit,
    List<String> errors,
    int filesFound,
  ) async {
    await for (final u in _core.probeDeferred()) {
      emit(
        ScanProgress(
          phase: ScanPhase.metadata,
          step: ScanStep.probing,
          sourceId: u.sourceId?.toString(),
          filesFound: filesFound,
          processed: u.processed,
          total: u.total,
          error: u.error,
          errors: List.unmodifiable([...errors, ?u.error]),
        ),
      );
    }
  }

  /// The provider settings of metadata calls (key, language, caches).
  CoreMetadataSettings metadataSettings({bool retryFailed = false}) =>
      CoreMetadataSettings(
        tmdbApiKey: _tmdbKey,
        tvdbApiKey: _tvdbKey,
        tvdbPin: _tvdbPin,
        fanartApiKey: _fanartKey,
        language: _language,
        cacheDir: _metadataCacheDir,
        animeDbBundled: _animeDbBundledPath,
        animeDataUpdates: _animeDataUpdates,
        titleTranslation: titleTranslation,
        titleModelsDownload: titleTranslation && mayDownloadTitleModels(),
        retryFailed: retryFailed,
        animeFrameSearch: _animeFrameSearch,
        anidbUsername: _anidbUser,
        anidbPassword: _anidbPassword,
        aiMode: _aiFallback.mode.coreName,
        aiEndpoint: _aiFallback.endpoint.trim(),
        aiModel: _aiFallback.model.trim(),
        aiApiKey: _aiFallback.apiKey?.trim(),
        aiShareNames: _aiFallback.shareNames,
      );

  /// Fetches the metadata of works waiting for it soon, after the scans
  /// queued before (META-016: a result the user chose in the review
  /// inbox). The item streams update when it is written.
  void fetchPendingMetadata() => _queueFinish();

  /// Provider metadata for new and stale works (ScanPhase.metadata).
  Future<void> _fetchMetadata(
    void Function(ScanProgress) emit,
    List<String> errors,
    int filesFound, {
    bool retryFailed = false,
  }) async {
    var lastNotify = DateTime.now();
    final settings = metadataSettings(retryFailed: retryFailed);
    await for (final u in _core.fetchMetadata(settings: settings)) {
      final error = u.error == null ? null : 'Metadata: ${u.error}';
      // A stage reports its own counts; the last update the whole run.
      final stage = !u.done && u.stageTotal > 0;
      emit(
        ScanProgress(
          phase: ScanPhase.metadata,
          step: u.stage == CoreMetadataStage.anime
              ? ScanStep.anime
              : ScanStep.titles,
          filesFound: filesFound,
          processed: stage ? u.stageDone : u.processed,
          total: stage ? u.stageTotal : u.total,
          error: error,
          errors: List.unmodifiable([...errors, ?error]),
          waiting: [
            for (final w in u.waiting)
              ProviderWait(
                provider: w.provider,
                seconds: w.seconds,
                providerAsked: w.providerAsked,
              ),
          ],
        ),
      );
      final now = DateTime.now();
      if (u.done || now.difference(lastNotify) > const Duration(seconds: 1)) {
        lastNotify = now;
        _notify();
      }
    }
  }

  // -------------------------------------------------------------------------
  // items

  String _filePath(CoreItem i) =>
      _displayPath(i.localPath, i.sourceId, i.relPath);

  /// Local path, else the source address and [relPath] (network files).
  String _displayPath(String? local, int sourceId, String relPath) {
    if (local != null) return local;
    final uri = _sourceUris[sourceId];
    if (uri == null) return relPath;
    final root = uri.endsWith('/') ? uri.substring(0, uri.length - 1) : uri;
    return relPath.isEmpty ? root : '$root/$relPath';
  }

  /// Stream URL of a file on a network source; null for local files.
  String? _streamUri(CoreItem i) =>
      _fileStreamUri(i.localPath, i.sourceId, i.relPath);

  String? _fileStreamUri(String? local, int sourceId, String relPath) {
    final base = _streamBase;
    // NET-018: a local `.strm` file plays the link it holds, which only
    // the core's stream proxy opens.
    if ((local != null && !isStrmFile(relPath)) || base == null) return null;
    return streamUrl(base, sourceId, relPath);
  }

  /// A `.strm` link file (Kodi, Jellyfin): one link to the video.
  static bool isStrmFile(String path) => path.toLowerCase().endsWith('.strm');

  /// Proxy URL of the local poster of a network item, if the core has one.
  String? _localPosterUri(CoreItem i) {
    final base = _streamBase;
    final rel = i.localPoster;
    if (base == null || rel == null || rel.isEmpty) return null;
    return streamUrl(base, i.sourceId.toInt(), rel);
  }

  /// Whether [localPoster] is the picture inside a song (`01.flac/!cover`),
  /// which only the core can take out.
  static bool isCoverInside(String? localPoster) =>
      localPoster?.endsWith('/!cover') ?? false;

  /// URL of [relPath] of source [sourceId] on the core's stream proxy at
  /// [base]: every path segment percent-encoded.
  static String streamUrl(String base, int sourceId, String relPath) {
    final segments = relPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .map(Uri.encodeComponent);
    return [base, '$sourceId', ...segments].join('/');
  }

  @override
  Stream<String> get picturesFound => _images.found;

  LibraryItem _item(CoreItem i) {
    final path = _filePath(i);
    final network = i.localPath == null;
    final kind = switch (i.kind) {
      CoreItemKind.movie => ItemKind.movie,
      CoreItemKind.series => ItemKind.show,
      CoreItemKind.episode => ItemKind.episode,
      CoreItemKind.track => ItemKind.track,
    };
    // Provider art first (as v0: TMDB poster, else the local image).
    // Network sources: the poster or cover the core found next to the
    // files (LIB-007 groups), through the stream proxy (LIB-019).
    // A cover inside a song (BUG-766) is no file anywhere: always so.
    final poster =
        i.posterUrl ??
        (network || isCoverInside(i.localPoster) ? _localPosterUri(i) : null);
    final beside = poster != null || network
        ? null
        : switch (kind) {
            // Generic names (`poster.jpg`) only for a movie in its own folder.
            ItemKind.movie => _BesidePicture(
              _images,
              path,
              video: true,
              generic: i.relPath.contains('/'),
            ),
            ItemKind.show => _BesidePicture(
              _images,
              p.join(path, 'x.mkv'),
              video: true,
              generic: i.relPath.isNotEmpty,
            ),
            ItemKind.episode => null,
            ItemKind.track => _BesidePicture(_images, path),
          };
    final title = i.title.isNotEmpty
        ? i.title
        : (kind == ItemKind.episode
              ? UntitledEpisode.title(i.episode)
              : p.basename(path));
    return _CoreItemView(
      id: i.id,
      kind: kind,
      title: title,
      originalTitle: i.originalTitle,
      year: i.year,
      overview: i.overview,
      posterUrl: poster,
      beside: beside,
      backdropUrl: i.backdropUrl,
      showId: i.showId,
      season: i.season,
      episode: i.episode,
      artist: i.artist,
      album: i.album,
      trackNumber: i.trackNumber,
      filePath: path,
      streamUri: kind == ItemKind.show ? null : _streamUri(i),
      durationMs: i.durationMs,
      matchConfidence: i.matchConfidence,
      tmdbId: i.tmdbId,
      addedAt: i.addedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(i.addedAtMs!),
      versionCount: i.versionCount,
      unplayable: Unplayable.fromCode(i.unplayable),
    );
  }

  Progress _progress(CoreProgress pr) => Progress(
    itemId: pr.itemId,
    positionMs: pr.positionMs,
    durationMs: pr.durationMs,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(pr.updatedAtMs),
    watched: pr.watched,
  );

  void _notify() {
    if (!_closed && _changes.hasListener) _changes.add(null);
  }

  /// Emits [query] now and after every change. One query of a view runs at
  /// a time: changes during it coalesce into one more run (BUG-115). Every
  /// call waits for the core's single database connection, so a query per
  /// change would put a burst of changes (a sync with another device) in
  /// front of the page the user opens.
  Stream<T> _watch<T>(Future<T> Function() query, {Stream<void>? also}) =>
      Stream.multi((c) {
        var busy = false;
        var dirty = false;
        Future<void> emit() async {
          if (busy) {
            dirty = true;
            return;
          }
          busy = true;
          do {
            dirty = false;
            if (_closed || c.isClosed) break;
            try {
              T v;
              try {
                v = await query();
              } catch (e) {
                // BUG-076: a damaged page is repaired, not reported again
                // and again on every refresh.
                if (!_isCorrupt(e) || !await _heal()) rethrow;
                v = await query();
              }
              if (!c.isClosed) c.add(v);
            } catch (e, st) {
              if (!_closed && !c.isClosed) c.addError(e, st);
            }
          } while (dirty);
          busy = false;
        }

        emit();
        final sub = _changes.stream.listen((_) => emit());
        final other = also?.listen((_) => emit());
        c.onCancel = () async {
          dirty = false;
          await sub.cancel();
          await other?.cancel();
        };
      });

  Future<List<LibraryItem>> _items(Future<List<CoreItem>> f) async =>
      (await f).map(_item).toList();

  @override
  Stream<List<LibraryItem>> movies() => _watch(() => _items(_core.movies()));

  @override
  Stream<List<LibraryItem>> shows() => _watch(() => _items(_core.shows()));

  @override
  Stream<List<LibraryItem>> episodes(String showId) =>
      _watch(() => _items(_core.episodes(showId: showId)));

  @override
  Stream<List<LibraryItem>> tracks() => _watch(() => _items(_core.tracks()));

  @override
  Stream<List<LibraryItem>> recentlyAdded({
    ItemKind kind = ItemKind.movie,
    int limit = 20,
  }) => _watch(
    () => _items(
      _core.recentlyAdded(
        kind: switch (kind) {
          ItemKind.movie => CoreItemKind.movie,
          ItemKind.show => CoreItemKind.series,
          ItemKind.episode => CoreItemKind.episode,
          ItemKind.track => CoreItemKind.track,
        },
        limit: limit,
      ),
    ),
  );

  @override
  Stream<List<(LibraryItem, Progress)>> continueWatching() => _watch(() async {
    final rows = await _core.continueWatching(limit: 50);
    return [for (final r in rows) (_item(r.item), _progress(r.progress))];
  });

  // -------------------------------------------------------------------------
  // episode orders (UI-010)

  static CoreEpisodeOrder _coreOrder(EpisodeOrder o) => switch (o) {
    EpisodeOrder.tmdb => CoreEpisodeOrder.tmdb,
    EpisodeOrder.absolute => CoreEpisodeOrder.absolute,
    EpisodeOrder.anidb => CoreEpisodeOrder.anidb,
  };

  static EpisodeOrder _order(CoreEpisodeOrder o) => switch (o) {
    CoreEpisodeOrder.tmdb => EpisodeOrder.tmdb,
    CoreEpisodeOrder.absolute => EpisodeOrder.absolute,
    CoreEpisodeOrder.anidb => EpisodeOrder.anidb,
  };

  @override
  Stream<ShowEpisodes> showEpisodes(String showId, {EpisodeOrder? order}) =>
      _watch(() async {
        final s = await _core.showEpisodes(
          showId: showId,
          order: order == null ? null : _coreOrder(order),
        );
        return ShowEpisodes(
          order: _order(s.order),
          available: [for (final o in s.available) _order(o)],
          episodes: [
            for (final e in s.episodes)
              ShowEpisode(
                item: _item(e.item),
                tmdbSeason: e.tmdbSeason,
                tmdbEpisode: e.tmdbEpisode,
                progress: switch (e.progress) {
                  final CoreProgress p => _progress(p),
                  null => null,
                },
              ),
          ],
          // UI-056: summed by the core in one query.
          runtime: ShowRuntime(
            show: _runtimeTotal(s.runtime.show_),
            seasons: {
              for (final r in s.runtime.seasons)
                r.season: _runtimeTotal(r.total),
            },
          ),
        );
      });

  static RuntimeTotal _runtimeTotal(CoreRuntimeTotal t) => RuntimeTotal(
    episodes: t.episodes,
    watched: t.watched,
    totalMs: t.totalMs,
    remainingMs: t.remainingMs,
    estimated: t.estimated,
    remainingEstimated: t.remainingEstimated,
  );

  @override
  Future<void> setEpisodeOrder(String showId, EpisodeOrder order) async {
    await _core.setEpisodeOrder(showId: showId, order: _coreOrder(order));
    _notify();
  }

  @override
  Future<LibraryItem?> item(String id) async {
    final i = await _core.item(id: id);
    return i == null ? null : _item(i);
  }

  @override
  Future<LibraryItem?> nextEpisode(String itemId) async {
    final current = await item(itemId);
    final showId = current?.showId;
    if (current == null || current.kind != ItemKind.episode || showId == null) {
      return null;
    }
    return nextEpisodeIn(await _items(_core.episodes(showId: showId)), current);
  }

  @override
  Future<Progress?> progress(String itemId) async {
    final pr = await _core.progress(itemId: itemId);
    return pr == null ? null : _progress(pr);
  }

  @override
  Future<List<LibraryItem>> search(String query, {int limit = 100}) async {
    if (query.trim().isEmpty) return const [];
    return _items(_core.search(query: query, limit: limit.clamp(1, 500)));
  }

  @override
  Future<List<SearchGroup>> searchGrouped(
    String query, {
    int perGroup = searchPerGroupDefault,
  }) async {
    if (query.trim().isEmpty) return const [];
    final groups = await _core.searchGrouped(
      query: query,
      perGroup: perGroup.clamp(1, 500),
    );
    return [
      for (final g in groups)
        SearchGroup(_kindOf(g.kind), g.items.map(_item).toList()),
    ];
  }

  @override
  Future<List<LibraryPerson>> people(String text, {int limit = 20}) async {
    if (text.trim().isEmpty) return const [];
    final found = await _core.people(text: text, limit: limit.clamp(1, 500));
    return [
      for (final p in found)
        LibraryPerson(
          name: p.name,
          photoUrl: p.profileUrl,
          titles: p.titles,
          acts: p.acts,
        ),
    ];
  }

  @override
  Future<void> saveProgress(Progress pr) async {
    await _core.saveProgress(
      itemId: pr.itemId,
      positionMs: pr.positionMs,
      durationMs: pr.durationMs,
      updatedAtMs: pr.updatedAt.millisecondsSinceEpoch,
      watched: pr.watched,
    );
    if (pr.watched || pr.positionMs >= pr.durationMs * .9) {
      _achievementsDue.add(null);
    }
    // A mark set by hand is the whole length; a player stops short of it.
    _notifyProgress(marked: pr.watched && pr.positionMs >= pr.durationMs);
  }

  /// SYNC-014: the player saves every second; the views read again at once
  /// for the first save and then at most every [progressNotifyGap].
  static const progressNotifyGap = Duration(seconds: 2);

  /// BUG-459: a show is marked episode by episode, and the person waits for
  /// the badge: marks within this time are shown together.
  static const markNotifyGap = Duration(milliseconds: 100);
  Timer? _progressGap;
  bool _progressWaiting = false;
  bool _markWaiting = false;

  void _notifyProgress({bool marked = false}) {
    if (_progressGap != null) {
      _progressWaiting = true;
      if (marked && !_markWaiting) {
        _markWaiting = true;
        _progressGap!.cancel();
        _waitProgress(markNotifyGap);
      }
      return;
    }
    _notify();
    _waitProgress(progressNotifyGap);
  }

  void _waitProgress(Duration gap) {
    _progressGap = Timer(gap, () {
      _progressGap = null;
      _markWaiting = false;
      if (_progressWaiting) {
        _progressWaiting = false;
        _notifyProgress();
      }
    });
  }

  @override
  Future<void> fixMatch(
    String itemId, {
    int? tmdbId,
    String? title,
    int? year,
  }) async {
    if (await _core.item(id: itemId) == null) {
      throw ArgumentError.value(itemId, 'itemId', 'no such item');
    }
    await _core.fixMatch(
      itemId: itemId,
      title: title,
      year: year,
      tmdbId: tmdbId,
    );
    _notify();
  }

  // -------------------------------------------------------------------------
  // library queries (LIB-009)

  static CoreItemKind _workKind(ItemKind kind) => switch (kind) {
    ItemKind.movie => CoreItemKind.movie,
    ItemKind.show => CoreItemKind.series,
    _ => throw ArgumentError.value(
      kind,
      'kind',
      'queries list movies or shows',
    ),
  };

  static ItemKind _kindOf(CoreItemKind kind) => switch (kind) {
    CoreItemKind.movie => ItemKind.movie,
    CoreItemKind.series => ItemKind.show,
    CoreItemKind.episode => ItemKind.episode,
    CoreItemKind.track => ItemKind.track,
  };

  static CoreLibrarySort _coreSort(LibrarySort s) => CoreLibrarySort(
    field: CoreSortField.values[s.field.index],
    descending: s.descending,
  );

  static LibrarySort _sort(CoreLibrarySort s) => LibrarySort(
    field: SortField.values[s.field.index],
    descending: s.descending,
  );

  static CoreLibraryFilter _coreFilter(LibraryFilter f) => CoreLibraryFilter(
    genres: f.genres,
    yearMin: f.yearMin,
    yearMax: f.yearMax,
    watched: [for (final w in f.watched) CoreWatchState.values[w.index]],
    resolutions: [
      for (final r in f.resolutions) CoreResolution.values[r.index],
    ],
    hdr: [for (final h in f.hdr) CoreHdrFilter.values[h.index]],
    audioFormats: f.audioFormats,
    audioLanguages: f.audioLanguages,
    sources: Int64List.fromList([
      for (final id in f.sources) ?int.tryParse(id),
    ]),
    categories: Int64List.fromList([
      for (final id in f.categories) ?int.tryParse(id),
    ]),
    tags: f.tags,
    ratings: Uint8List.fromList([
      for (final r in f.ratings)
        if (r >= 0 && r <= 5) r,
    ]),
    people: f.people,
    favorites: f.favorites,
  );

  static LibraryFilter _filter(CoreLibraryFilter f) => LibraryFilter(
    genres: f.genres,
    yearMin: f.yearMin,
    yearMax: f.yearMax,
    watched: {for (final w in f.watched) WatchState.values[w.index]},
    resolutions: {
      for (final r in f.resolutions) VideoResolution.values[r.index],
    },
    hdr: {for (final h in f.hdr) HdrFilter.values[h.index]},
    audioFormats: f.audioFormats,
    audioLanguages: f.audioLanguages,
    sources: [for (final id in f.sources) '$id'],
    categories: [for (final id in f.categories) '$id'],
    tags: f.tags,
    ratings: {...f.ratings},
    people: f.people,
    favorites: f.favorites,
  );

  static CoreLibraryQuery _coreQuery(LibraryQuery q) => CoreLibraryQuery(
    kind: _workKind(q.kind),
    filter: _coreFilter(q.filter),
    sort: _coreSort(q.sort),
    watchedLast: q.watchedLast,
  );

  static LibraryQuery _query(CoreLibraryQuery q) => LibraryQuery(
    _kindOf(q.kind),
    filter: _filter(q.filter),
    sort: _sort(q.sort),
    watchedLast: q.watchedLast,
  );

  LibraryPage _page(CoreItemPage p) => LibraryPage(
    items: p.items.map(_item).toList(),
    total: p.total,
    offset: p.offset,
  );

  SmartShelf _shelf(CoreSmartShelf s) => SmartShelf(
    id: '${s.id}',
    name: s.name,
    query: _query(s.query),
    pinnedHome: s.pinnedHome,
    position: s.position,
  );

  /// One page of [query]: [limit] items from [offset], and the total.
  Future<LibraryPage> query(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) async => _page(
    await _core.query(
      query: _coreQuery(query),
      offset: offset.clamp(0, 0xffffffff),
      limit: limit.clamp(0, 0xffffffff),
    ),
  );

  /// [query] now and after every library change.
  Stream<LibraryPage> watchQuery(
    LibraryQuery query, {
    int offset = 0,
    int limit = 100,
  }) => _watch(() => this.query(query, offset: offset, limit: limit));

  /// Alphabet index of [query] in title order (descending if the query
  /// sorts by title descending).
  Future<List<AlphabetEntry>> alphabetIndex(LibraryQuery query) async => [
    for (final e in await _core.alphabetIndex(query: _coreQuery(query)))
      AlphabetEntry(letter: e.letter, offset: e.offset, count: e.count),
  ];

  /// What movies or shows are sorted by in [field], by item id: milliseconds
  /// of a date or a length, a year, stars. Items without it are left out.
  Future<Map<String, int>> sortValues(ItemKind kind, SortField field) async => {
    for (final v in await _core.sortValues(
      kind: _workKind(kind),
      field: _coreSort(LibrarySort(field: field)).field,
    ))
      v.itemId: v.value.toInt(),
  };

  /// Filter values present among movies or shows, for filter chips.
  Future<LibraryFacets> facets(ItemKind kind) async {
    final f = await _core.facets(kind: _workKind(kind));
    List<FacetCount<String>> text(List<CoreTextFacet> v) => [
      for (final x in v) FacetCount(x.value, x.count),
    ];
    return LibraryFacets(
      genres: text(f.genres),
      yearMin: f.yearMin,
      yearMax: f.yearMax,
      decades: f.decades,
      resolutions: [
        for (final r in f.resolutions)
          FacetCount(VideoResolution.values[r.value.index], r.count),
      ],
      hdr: [
        for (final h in f.hdr)
          FacetCount(HdrFilter.values[h.value.index], h.count),
      ],
      audioFormats: text(f.audioFormats),
      audioLanguages: text(f.audioLanguages),
      sources: [
        for (final s in f.sources) FacetCount('${s.sourceId}', s.count),
      ],
      categories: [
        for (final c in f.categories) FacetCount('${c.categoryId}', c.count),
      ],
      tags: text(f.tags),
      ratings: [for (final r in f.ratings) FacetCount(r.stars, r.count)],
    );
  }

  /// Entries of folder [dir] (relative to the source root, `''` = root) of
  /// a source: subfolders and media files, sorted by [sort] (title = name),
  /// folders first if [foldersFirst].
  Future<List<FolderEntry>> browse(
    String sourceId, {
    String dir = '',
    LibrarySort sort = const LibrarySort(),
    bool foldersFirst = true,
  }) async {
    final id = int.tryParse(sourceId);
    if (id == null) return const [];
    return [
      for (final e in await _core.browse(
        sourceId: id,
        dir: dir,
        sort: _coreSort(sort),
        foldersFirst: foldersFirst,
      ))
        FolderEntry(
          name: e.name,
          relPath: e.relPath,
          isFolder: e.isFolder,
          itemId: e.itemId,
          sizeBytes: e.sizeBytes,
          fileCount: e.fileCount,
          addedAt: DateTime.fromMillisecondsSinceEpoch(e.addedAtMs),
          durationMs: e.durationMs,
        ),
    ];
  }

  /// Stream URL of [relPath] of a network source for the player (UI-006:
  /// files the file browser opens without a library item); null before
  /// the stream proxy runs or for a bad [sourceId]. Contains a per-process
  /// secret: do not show or log it.
  String? fileStreamUri(String sourceId, String relPath) {
    final id = int.tryParse(sourceId);
    return id == null ? null : _fileStreamUri(null, id, relPath);
  }

  /// Saved preferences of [view] (`movies`, `shows`, `folder:<source>`…),
  /// or its defaults: by title, folders first, no filter.
  Future<ViewPrefs> viewPrefs(String view) async {
    final p = await _core.viewPrefs(view: view);
    final filter = p.filter;
    return ViewPrefs(
      p.view,
      sort: _sort(p.sort),
      foldersFirst: p.foldersFirst,
      filter: filter == null ? null : _filter(filter),
    );
  }

  /// Saves the preferences of [prefs.view]; each view keeps its own.
  Future<void> setViewPrefs(ViewPrefs prefs) async {
    final filter = prefs.filter;
    await _core.setViewPrefs(
      prefs: CoreViewPrefs(
        view: prefs.view,
        sort: _coreSort(prefs.sort),
        foldersFirst: prefs.foldersFirst,
        filter: filter == null ? null : _coreFilter(filter),
      ),
    );
  }

  /// Smart shelves by position; [pinnedOnly]: those pinned to Home.
  Future<List<SmartShelf>> shelves({bool pinnedOnly = false}) async => [
    for (final s in await _core.shelves(pinnedOnly: pinnedOnly)) _shelf(s),
  ];

  /// Saves [query] as a new shelf at the end of the list.
  Future<SmartShelf> createShelf(
    String name,
    LibraryQuery query, {
    bool pinnedHome = false,
  }) async {
    final s = await _core.createShelf(
      name: name,
      query: _coreQuery(query),
      pinnedHome: pinnedHome,
    );
    _notify();
    return _shelf(s);
  }

  Future<void> updateShelf(
    String id,
    String name,
    LibraryQuery query, {
    bool pinnedHome = false,
  }) async {
    await _core.updateShelf(
      id: _shelfId(id),
      name: name,
      query: _coreQuery(query),
      pinnedHome: pinnedHome,
    );
    _notify();
  }

  Future<void> deleteShelf(String id) async {
    final n = int.tryParse(id);
    if (n == null) return;
    await _core.deleteShelf(id: n);
    _notify();
  }

  /// Puts the shelves in the order of [ids]; unlisted ones follow.
  Future<void> reorderShelves(List<String> ids) async {
    await _core.reorderShelves(
      ids: Int64List.fromList([for (final id in ids) ?int.tryParse(id)]),
    );
    _notify();
  }

  /// One page of a shelf's query.
  Future<LibraryPage> shelfItems(
    String id, {
    int offset = 0,
    int limit = 100,
  }) async => _page(
    await _core.shelfItems(
      id: _shelfId(id),
      offset: offset.clamp(0, 0xffffffff),
      limit: limit.clamp(0, 0xffffffff),
    ),
  );

  /// Genres of a movie or show.
  Future<List<String>> genres(String itemId) => _core.genres(itemId: itemId);

  // -------------------------------------------------------------------------
  // details (UI-009)

  /// What to hand to an image widget or the player for a file of a source:
  /// the local path as a `file://` URI ([fileUri]) or its stream URL.
  String? _fileUri(CoreFileRef f, {bool fileUri = false}) {
    final local = f.localPath;
    if (local != null) return fileUri ? Uri.file(local).toString() : local;
    final base = _streamBase;
    return base == null ? null : streamUrl(base, f.sourceId, f.relPath);
  }

  /// A file of a source as an extra the player can open; null for a
  /// network file while the stream proxy is not running.
  MediaExtra? _extra(CoreExtra e) =>
      e.file.localPath == null && _streamBase == null
      ? null
      : MediaExtra(
          title: e.title,
          kind: MediaExtraKind.parse(e.extraType),
          filePath: _displayPath(
            e.file.localPath,
            e.file.sourceId,
            e.file.relPath,
          ),
          streamUri: _fileStreamUri(
            e.file.localPath,
            e.file.sourceId,
            e.file.relPath,
          ),
          sizeBytes: e.sizeBytes,
          durationMs: e.durationMs,
        );

  // trailers (UI-036)

  @override
  Future<Trailer?> trailer(
    String itemId, {
    required String uiLanguage,
    required bool internet,
    String? serverUrl,
    String? language,
  }) async {
    final t = await _core.trailer(
      itemId: itemId,
      request: CoreTrailerRequest(
        uiLanguage: uiLanguage,
        language: language,
        internet: internet,
        serverUrl: serverUrl,
        tmdbApiKey: _tmdbKey,
        cacheDir: _metadataCacheDir,
      ),
    );
    if (t == null) return null;
    final source = TrailerSource.values
        .where((s) => s.name == t.source)
        .firstOrNull;
    if (source == null) return null;
    final extra = t.extra == null ? null : _extra(t.extra!);
    if (source == TrailerSource.file && extra == null) return null;
    return Trailer(
      source: source,
      extra: extra,
      url: t.url,
      videoKey: t.videoKey,
      name: t.name,
      language: t.language,
      videoType: t.videoType,
    );
  }

  @override
  Future<List<String>> trailerLanguages(
    String itemId, {
    required String uiLanguage,
  }) => _core.trailerLanguages(
    itemId: itemId,
    request: CoreTrailerRequest(
      uiLanguage: uiLanguage,
      internet: true,
      tmdbApiKey: _tmdbKey,
      cacheDir: _metadataCacheDir,
    ),
  );

  @override
  Future<void> refuseTrailer(Trailer trailer) async {
    final key = trailer.videoKey;
    if (!trailer.source.online || key == null) return;
    await _core.refuseTrailer(source: trailer.source.name, videoKey: key);
  }

  @override
  Future<int> prepareTrailers({required String uiLanguage, int limit = 40}) =>
      _core.prepareTrailers(
        uiLanguage: uiLanguage,
        tmdbApiKey: _tmdbKey,
        cacheDir: _metadataCacheDir,
        limit: limit,
      );

  @override
  Future<String?> originalLanguage(String itemId) =>
      _core.originalLanguage(itemId: itemId);

  @override
  Future<ItemDetails> details(String itemId) async {
    final d = await _core.details(itemId: itemId);
    final logo = d.localLogo;
    final t = d.tech;
    return ItemDetails(
      genres: d.genres,
      runtimeMs: d.runtimeMs,
      logoUrl: logo != null ? _fileUri(logo, fileUri: true) : d.logoUrl,
      clearartUrl: d.clearartUrl,
      seasonArt: [
        for (final s in d.seasonArt)
          SeasonArt(
            season: s.season.toInt(),
            posterUrl: s.posterUrl,
            backdropUrl: s.backdropUrl,
          ),
      ],
      ratings: [
        for (final r in d.ratings)
          ExternalRating(source: r.provider, value: r.value, votes: r.votes),
      ],
      externalIds: [
        for (final x in d.externalIds)
          ExternalId(provider: x.provider, kind: x.kind, id: x.id),
      ],
      credits: [
        for (final c in d.credits)
          CreditPerson(
            name: c.name,
            crew: c.crew,
            character: c.character,
            job: c.job,
            personRef: c.personRef,
            photoUrl: c.profileUrl,
          ),
      ],
      recognizedByFrames: d.recognizedByFrames,
      fieldSources: [
        for (final s in d.fieldSources)
          FieldSource(
            field: s.field,
            provider: s.provider,
            url: s.url,
            credit: s.credit,
            agreed: s.agreed,
          ),
      ],
      extras: [for (final e in d.extras) ?_extra(e)],
      tech: t == null
          ? null
          : TechInfo(
              container: t.container,
              sizeBytes: t.sizeBytes,
              durationMs: t.durationMs,
              videoCodec: t.videoCodec,
              videoProfile: t.videoProfile,
              width: t.width,
              height: t.height,
              bitDepth: t.bitDepth,
              frameRate: t.frameRate,
              hdr: [for (final h in t.hdr) ?TechInfo.parseHdr(h)],
              audioFormats: t.audioFormats,
              audioLanguages: t.audioLangs,
              subtitleLanguages: t.subLangs,
              filePath: switch (t.file) {
                final f? => _displayPath(f.localPath, f.sourceId, f.relPath),
                null => null,
              },
            ),
    );
  }

  static int _shelfId(String id) =>
      int.tryParse(id) ??
      (throw ArgumentError.value(id, 'id', 'no such shelf'));

  // -------------------------------------------------------------------------
  // categories, tags, ratings (LIB-022)

  static MediaCategory _category(CoreCategory c) =>
      MediaCategory(id: '${c.id}', name: c.name, itemCount: c.itemCount);

  @override
  Future<List<MediaCategory>> categories() async => [
    for (final c in await _core.categories()) _category(c),
  ];

  @override
  Future<MediaCategory> createCategory(String name) async {
    final c = await _core.createCategory(name: name);
    _notify();
    return _category(c);
  }

  @override
  Future<void> renameCategory(String id, String name) async {
    await _core.renameCategory(id: _listId(id, 'category'), name: name);
    _notify();
  }

  @override
  Future<void> deleteCategory(String id) async {
    await _core.deleteCategory(id: _listId(id, 'category'));
    _notify();
  }

  @override
  Future<List<LibraryItem>> categoryItems(String id) =>
      _items(_core.categoryItems(id: _listId(id, 'category')));

  @override
  Future<List<MediaCategory>> itemCategories(String itemId) async => [
    for (final c in await _core.itemCategories(itemId: itemId)) _category(c),
  ];

  @override
  Future<bool> setInCategory(String id, String itemId, bool on) async {
    final changed = await _core.setInCategory(
      id: _listId(id, 'category'),
      itemId: itemId,
      on_: on,
    );
    if (changed) _notify();
    return changed;
  }

  @override
  Future<List<MediaTag>> tags() async => [
    for (final t in await _core.tags()) MediaTag(t.name, t.itemCount),
  ];

  @override
  Future<List<MediaTag>> suggestTags(String prefix, {int limit = 10}) async => [
    for (final t in await _core.suggestTags(
      prefix: prefix,
      limit: limit.clamp(0, 0xffffffff),
    ))
      MediaTag(t.name, t.itemCount),
  ];

  @override
  Future<List<String>> itemTags(String itemId) =>
      _core.itemTags(itemId: itemId);

  @override
  Future<bool> setItemTags(String itemId, List<String> tags) async {
    final changed = await _core.setItemTags(itemId: itemId, tags: tags);
    if (changed) _notify();
    return changed;
  }

  @override
  Future<List<LibraryItem>> tagItems(String tag) =>
      _items(_core.tagItems(tag: tag));

  @override
  Future<int?> itemRating(String itemId) => _core.itemRating(itemId: itemId);

  @override
  Future<void> setItemRating(String itemId, int? stars) async {
    if (stars != null && (stars < 1 || stars > 5)) {
      throw ArgumentError.value(stars, 'stars', 'must be 1–5');
    }
    if (await _core.setItemRating(itemId: itemId, stars: stars)) _notify();
  }

  // versions, favorites, collections, playlists (LIB-010)

  static int _listId(String id, String what) =>
      int.tryParse(id) ??
      (throw ArgumentError.value(id, 'id', 'no such $what'));

  MediaVersion _version(CoreVersion v) => MediaVersion(
    id: '${v.fileId}',
    label: v.label,
    resolution: v.resolution,
    hdr: v.hdr,
    edition: v.edition,
    filePath: _displayPath(v.localPath, v.sourceId, v.relPath),
    streamUri: _fileStreamUri(v.localPath, v.sourceId, v.relPath),
    sizeBytes: v.sizeBytes,
    durationMs: v.durationMs,
    isDefault: v.isDefault,
    unplayable: Unplayable.fromCode(v.unplayable),
    ways: [
      for (final w in v.ways)
        MediaWay(
          id: '${w.fileId}',
          sourceName: w.sourceName,
          sourceId: '${w.sourceId}',
          filePath: _displayPath(w.localPath, w.sourceId, w.relPath),
          streamUri: _fileStreamUri(w.localPath, w.sourceId, w.relPath),
        ),
    ],
  );

  static MediaCollection _collection(CoreCollection c) => MediaCollection(
    id: '${c.id}',
    name: c.name,
    external: c.isExternal,
    itemCount: c.itemCount,
  );

  static VideoPlaylist _playlist(CorePlaylist p) => VideoPlaylist(
    id: '${p.id}',
    name: p.name,
    itemCount: p.itemCount,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(p.updatedAtMs),
    server: p.server,
  );

  @override
  Future<List<MediaVersion>> versions(String itemId) async => [
    for (final v in await _core.versions(itemId: itemId)) _version(v),
  ];

  @override
  Future<void> setDefaultVersion(String itemId, String? versionId) async {
    await _core.setDefaultVersion(
      itemId: itemId,
      fileId: versionId == null ? null : _listId(versionId, 'version'),
    );
    _notify();
  }

  @override
  Stream<List<LibraryItem>> favorites({bool pinnedOnly = false}) =>
      _watch(() => _items(_core.favorites(pinnedOnly: pinnedOnly)));

  @override
  Future<bool> isFavorite(String itemId) => _core.isFavorite(itemId: itemId);

  @override
  Future<void> setFavorite(String itemId, bool favorite) async {
    await _core.setFavorite(itemId: itemId, favorite: favorite);
    _notify();
  }

  @override
  Future<void> setFavoritePinned(String itemId, bool pinned) async {
    await _core.setFavoritePinned(itemId: itemId, pinned: pinned);
    _notify();
  }

  @override
  Future<List<MediaCollection>> collections() async => [
    for (final c in await _core.collections()) _collection(c),
  ];

  @override
  Future<List<MediaCollection>> itemCollections(String itemId) async => [
    for (final c in await _core.itemCollections(itemId: itemId)) _collection(c),
  ];

  @override
  Future<List<LibraryItem>> collectionItems(String id) =>
      _items(_core.collectionItems(id: _listId(id, 'collection')));

  @override
  Future<MediaCollection> createCollection(String name) async {
    final c = await _core.createCollection(name: name);
    _notify();
    return _collection(c);
  }

  @override
  Future<void> renameCollection(String id, String name) async {
    await _core.renameCollection(id: _listId(id, 'collection'), name: name);
    _notify();
  }

  @override
  Future<void> deleteCollection(String id) async {
    await _core.deleteCollection(id: _listId(id, 'collection'));
    _notify();
  }

  @override
  Future<bool> addToCollection(String id, String itemId) async {
    final added = await _core.addToCollection(
      id: _listId(id, 'collection'),
      itemId: itemId,
    );
    _notify();
    return added;
  }

  @override
  Future<bool> removeFromCollection(String id, String itemId) async {
    final removed = await _core.removeFromCollection(
      id: _listId(id, 'collection'),
      itemId: itemId,
    );
    _notify();
    return removed;
  }

  @override
  Stream<void> get playlistChanges => dataChanges;

  @override
  Future<List<VideoPlaylist>> playlists() async => [
    for (final p in await _core.playlists()) _playlist(p),
  ];

  @override
  Future<VideoPlaylist> createPlaylist(String name) async {
    final p = await _core.createPlaylist(name: name);
    _notify();
    return _playlist(p);
  }

  @override
  Future<void> renamePlaylist(String id, String name) async {
    await _core.renamePlaylist(id: _listId(id, 'playlist'), name: name);
    _notify();
  }

  @override
  Future<void> deletePlaylist(String id) async {
    await _core.deletePlaylist(id: _listId(id, 'playlist'));
    _notify();
  }

  @override
  Future<void> restorePlaylist(String id) async {
    await _core.restorePlaylist(id: _listId(id, 'playlist'));
    _notify();
  }

  @override
  Future<List<LibraryItem>> playlistItems(String id) =>
      _items(_core.playlistItems(id: _listId(id, 'playlist')));

  @override
  Future<int> addToPlaylist(String id, String itemId) async {
    final n = await _core.addToPlaylist(
      id: _listId(id, 'playlist'),
      itemId: itemId,
    );
    _notify();
    return n;
  }

  @override
  Future<int> removeFromPlaylist(String id, String itemId) async {
    final n = await _core.removeFromPlaylist(
      id: _listId(id, 'playlist'),
      itemId: itemId,
    );
    _notify();
    return n;
  }

  @override
  Future<void> reorderPlaylist(String id, List<String> itemIds) async {
    await _core.reorderPlaylist(id: _listId(id, 'playlist'), itemIds: itemIds);
    _notify();
  }

  // -------------------------------------------------------------------------
  // music views, plays, audio playlists (MUS-004)

  MusicTrack _musicTrack(CoreMusicTrack t) => MusicTrack(
    item: _item(t.item),
    albumId: t.albumId == null ? null : '${t.albumId}',
    albumArtists: t.albumArtists,
    albumYear: t.albumYear,
    compilation: t.compilation,
    artists: t.artists,
    composers: t.composers,
    genres: t.genres,
    discNumber: t.discNumber,
    discTotal: t.discTotal,
    codec: t.codec,
    lossless: t.lossless,
    sampleRateHz: t.sampleRateHz,
    bitDepth: t.bitDepth,
    channels: t.channels,
    bitrateKbps: t.bitrateKbps,
    local: t.local,
    playCount: t.playCount,
    lastPlayedAt: t.lastPlayedAtMs == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(t.lastPlayedAtMs!),
    coverUrl: t.coverUrl,
    albumGenres: t.albumGenres,
    originalYear: t.originalYear,
    albumType: t.albumType,
    label: t.label,
    audiobook: t.audiobook,
  );

  // -------------------------------------------------------------------------
  // content kinds: «Мои видео», «Это не то» (LIB-025)

  @override
  Stream<void> get contentKindChanges => Stream.multi((c) {
    final a = _changes.stream.listen(c.add);
    final b = _musicChanges.stream.listen(c.add);
    c.onCancel = () async {
      await a.cancel();
      await b.cancel();
    };
  });

  @override
  Future<List<OwnVideo>> ownVideos() async => [
    for (final v in await _core.ownVideos())
      OwnVideo(
        fileId: v.fileId,
        sourceId: v.sourceId,
        relPath: v.relPath,
        localPath: v.localPath,
        title: v.title,
        sizeBytes: v.sizeBytes,
        durationMs: v.durationMs,
        takenAt: DateTime.fromMillisecondsSinceEpoch(v.takenAtMs),
      ),
  ];

  @override
  Future<List<String>> ownVideoPlayUris(OwnVideo video) async {
    final base = _streamBase;
    return [
      for (final part in await _playableParts(video.sourceId, video.relPath))
        part.localPath ?? streamUrl(base!, video.sourceId, part.relPath),
    ];
  }

  @override
  Future<Uint8List?> titleFrame(String itemId) =>
      _core.titleFrame(itemId: itemId);

  @override
  Future<Uint8List?> ownVideoFrame(OwnVideo video) =>
      _core.ownVideoFrame(fileId: video.fileId);

  @override
  Future<Map<String, FolderContent>> folderKinds(
    int sourceId,
    String dir,
  ) async => {
    for (final k in await _core.folderKinds(sourceId: sourceId, dir: dir))
      if (ContentKind.parse(k.kind) case final kind?)
        k.path: FolderContent(
          path: k.path,
          kind: kind,
          overridden: k.overridden,
        ),
  };

  @override
  Future<ContentKind?> notThis(int sourceId, String path) async {
    final kind = ContentKind.parse(
      await _core.notThis(sourceId: sourceId, path: path),
    );
    // Items appear or leave the library, tracks change sections.
    _notify();
    _notifyMusic();
    return kind;
  }

  static MusicPlaylist _musicPlaylist(CorePlaylist p) => MusicPlaylist(
    id: '${p.id}',
    name: p.name,
    trackCount: p.itemCount,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(p.updatedAtMs),
    server: p.server,
  );

  void _notifyMusic() {
    if (!_closed && _musicChanges.hasListener) _musicChanges.add(null);
  }

  // -------------------------------------------------------------------------
  // audiobooks (MUS-018)

  static BookProgress _bookProgress(CoreBookProgress p) => BookProgress(
    positionMs: p.positionMs,
    durationMs: p.durationMs,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(p.updatedAtMs),
    finished: p.finished,
  );

  Audiobook _audiobook(CoreAudiobook b) {
    final parts = [for (final i in b.parts) _item(i)];
    return Audiobook(
      key: b.key,
      title: b.title,
      author: b.author,
      narrator: b.narrator,
      series: b.series,
      seriesNumber: b.seriesNumber,
      year: b.year,
      sourceId: b.sourceId,
      relPath: b.relPath,
      coverUri:
          parts.map((p) => p.posterUrl).nonNulls.firstOrNull ?? b.coverUrl,
      description: b.description,
      needsReview: b.needsReview,
      durationMs: b.durationMs,
      addedAt: b.addedAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(b.addedAtMs!),
      parts: parts,
      chapters: [
        for (final c in b.chapters)
          BookChapter(
            title: c.title,
            part: c.partIndex,
            startMs: c.startMs,
            bookStartMs: c.bookStartMs,
            durationMs: c.durationMs,
          ),
      ],
      progress: b.progress == null ? null : _bookProgress(b.progress!),
    );
  }

  @override
  Stream<List<Audiobook>> audiobooks() => _watch(
    () async => [for (final b in await _core.audiobooks()) _audiobook(b)],
    also: Stream.multi((c) {
      final a = _musicChanges.stream.listen(c.add);
      final b = _bookChanges.stream.listen(c.add);
      c.onCancel = () async {
        await a.cancel();
        await b.cancel();
      };
    }),
  );

  @override
  Future<BookProgress?> bookProgress(String key) async {
    final p = await _core.bookProgress(key: key);
    return p == null ? null : _bookProgress(p);
  }

  @override
  Future<void> saveBookProgress(
    String key, {
    required int positionMs,
    required int durationMs,
    bool finished = false,
  }) async {
    await _core.saveBookProgress(
      key: key,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      finished: finished,
    );
    if (!_closed && _bookChanges.hasListener) _bookChanges.add(null);
  }

  @override
  Stream<List<MusicTrack>> musicTracks() => _watch(
    () async => [for (final t in await _core.musicTracks()) _musicTrack(t)],
    also: _musicChanges.stream,
  );

  @override
  Future<void> recordTrackPlay(String trackId) async {
    await _core.recordTrackPlay(itemId: trackId);
    _notifyMusic();
  }

  @override
  bool get hasMusicPlaylists => true;

  @override
  Stream<List<MusicPlaylist>> musicPlaylists() => _watch(
    () async => [
      for (final p in await _core.musicPlaylists()) _musicPlaylist(p),
    ],
    also: _musicChanges.stream,
  );

  @override
  Future<MusicPlaylist> createMusicPlaylist(String name) async {
    final p = await _core.createMusicPlaylist(name: name);
    _notifyMusic();
    return _musicPlaylist(p);
  }

  @override
  Future<void> renameMusicPlaylist(String id, String name) async {
    await _core.renameMusicPlaylist(id: _listId(id, 'playlist'), name: name);
    _notifyMusic();
  }

  @override
  Future<void> deleteMusicPlaylist(String id) async {
    await _core.deleteMusicPlaylist(id: _listId(id, 'playlist'));
    _notifyMusic();
  }

  @override
  Future<void> restoreMusicPlaylist(String id) async {
    await _core.restorePlaylist(id: _listId(id, 'playlist'));
    _notifyMusic();
  }

  @override
  Future<List<LibraryItem>> musicPlaylistItems(String id) =>
      _items(_core.musicPlaylistItems(id: _listId(id, 'playlist')));

  @override
  Future<bool> addToMusicPlaylist(String id, String trackId) async {
    final added = await _core.addToMusicPlaylist(
      id: _listId(id, 'playlist'),
      itemId: trackId,
    );
    _notifyMusic();
    return added;
  }

  @override
  Future<bool> removeFromMusicPlaylist(String id, String trackId) async {
    final removed = await _core.removeFromMusicPlaylist(
      id: _listId(id, 'playlist'),
      itemId: trackId,
    );
    _notifyMusic();
    return removed;
  }

  @override
  Future<int> addAllToMusicPlaylist(String id, List<String> trackIds) async {
    final added = await _core.addAllToMusicPlaylist(
      id: _listId(id, 'playlist'),
      itemIds: trackIds,
    );
    _notifyMusic();
    return added;
  }

  @override
  Future<void> reorderMusicPlaylist(String id, List<String> trackIds) async {
    await _core.reorderMusicPlaylist(
      id: _listId(id, 'playlist'),
      itemIds: trackIds,
    );
    _notifyMusic();
  }

  // -------------------------------------------------------------------------
  // sidecar subtitles (PLAY-007)

  @override
  Future<List<SidecarSubtitle>> sidecarSubtitles(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null) return const [];
    final (sourceId, relPath) = file;
    // LIB-021: a movie of several parts plays as one timeline
    // ([playParts]); the subtitles of each part are joined across them.
    final parts = await _playableParts(sourceId, relPath);
    if (parts.length < 2) return _sidecars(sourceId, relPath);
    return joinPartSubtitles([
      for (final part in parts) await _sidecars(sourceId, part.relPath),
    ]);
  }

  Future<List<SidecarSubtitle>> _sidecars(int sourceId, String relPath) async {
    final subs = await _core.sidecarSubtitles(
      sourceId: sourceId,
      relPath: relPath,
    );
    // Downloaded from the internet into the cache (PLAY-008): the source
    // could not be written.
    final cached = await _core.cachedSubtitles(
      sourceId: sourceId,
      relPath: relPath,
      cacheDir: _onlineSubtitlesDir,
    );
    return [
      for (final s in [...subs, ...cached]) ?_sidecarOf(s),
    ];
  }

  SidecarSubtitle? _sidecarOf(CoreSidecarSubtitle s) {
    final base = _streamBase;
    if (s.localPath == null && base == null) return null;
    return SidecarSubtitle(
      uri: s.localPath ?? streamUrl(base!, s.sourceId, s.relPath),
      name: s.relPath.split(RegExp(r'[/\\]')).last,
      language: s.lang,
      forced: s.forced,
      hearingImpaired: s.hearingImpaired,
      isDefault: s.isDefault,
    );
  }

  // -------------------------------------------------------------------------
  // lyrics stored with music files (MUS-006)

  @override
  Future<TrackLyricsFiles?> trackLyrics(String playbackUri) async {
    final file = fileOf(playbackUri);
    if (file == null) return null;
    final (sourceId, relPath) = file;
    final l = await _core.trackLyrics(sourceId: sourceId, relPath: relPath);
    return TrackLyricsFiles(
      synced: [
        for (final s in l.synced) (Duration(milliseconds: s.timeMs), s.text),
      ],
      plain: l.plain,
      lrc: l.lrc,
    );
  }

  // -------------------------------------------------------------------------
  // subtitles from the internet (PLAY-008)

  /// Where downloads for files of read-only sources go.
  String get _onlineSubtitlesDir =>
      p.join(p.dirname(_metadataCacheDir), 'subtitles');

  static CoreOpenSubtitlesAccount _account(OpenSubtitlesAccount a) =>
      CoreOpenSubtitlesAccount(
        username: a.username?.trim().isEmpty ?? true
            ? null
            : a.username!.trim(),
        password: a.password?.isEmpty ?? true ? null : a.password,
        apiKey: a.apiKey?.trim().isEmpty ?? true ? null : a.apiKey!.trim(),
        subdlApiKey: a.subdlApiKey?.trim().isEmpty ?? true
            ? null
            : a.subdlApiKey!.trim(),
      );

  static OnlineSubtitleQuota? _quota(CoreSubtitleQuota? q) => q == null
      ? null
      : OnlineSubtitleQuota(
          remaining: q.remaining?.toInt(),
          allowed: q.allowed,
          resetsAt: q.resetTimeUtc == null
              ? null
              : DateTime.tryParse(q.resetTimeUtc!),
          loggedIn: q.loggedIn,
        );

  @override
  bool get openSubtitlesHasProjectKey => opensubtitlesHasProjectKey();

  @override
  bool get subdlHasProjectKey => bridge.subdlHasProjectKey();

  @override
  Future<OnlineSubtitleSearch> searchOnlineSubtitles(
    LibraryItem item,
    List<String> languages,
    OpenSubtitlesAccount account,
  ) async {
    final file = fileOf(item.playbackUri);
    if (file == null) return const OnlineSubtitleSearch();
    final (sourceId, relPath) = file;
    final r = await _core.subtitleSearch(
      sourceId: sourceId,
      relPath: relPath,
      languages: languages,
      account: _account(account),
    );
    return OnlineSubtitleSearch(
      offers: [
        for (final o in r.offers)
          OnlineSubtitleOffer(
            provider: o.provider,
            downloadUrl: o.downloadUrl,
            fileId: o.fileId.toInt(),
            subtitleId: o.subtitleId,
            release: o.release,
            language: o.language,
            providerLanguage: o.providerLanguage,
            downloads: o.downloadCount.toInt(),
            hashMatch: o.hashMatch,
            hearingImpaired: o.hearingImpaired,
            forced: o.forced,
            machineTranslated: o.machineTranslated,
            trusted: o.trusted,
            fps: o.fps,
            uploader: o.uploader,
          ),
      ],
      quota: _quota(r.quota),
      error: OnlineSubtitleError.parse(r.error),
    );
  }

  @override
  Future<OnlineSubtitleDownload> downloadOnlineSubtitle(
    LibraryItem item,
    OnlineSubtitleOffer offer,
    OpenSubtitlesAccount account,
  ) async {
    final file = fileOf(item.playbackUri);
    if (file == null) {
      return const OnlineSubtitleDownload(error: OnlineSubtitleError.other);
    }
    final (sourceId, relPath) = file;
    final r = await _core.subtitleDownload(
      sourceId: sourceId,
      relPath: relPath,
      offer: CoreSubtitleOffer(
        provider: offer.provider,
        downloadUrl: offer.downloadUrl,
        fileId: offer.fileId,
        subtitleId: offer.subtitleId,
        language: offer.language,
        providerLanguage: offer.providerLanguage,
        release: offer.release,
        downloadCount: offer.downloads,
        hashMatch: offer.hashMatch,
        hearingImpaired: offer.hearingImpaired,
        forced: offer.forced,
        machineTranslated: offer.machineTranslated,
        trusted: offer.trusted,
        fps: offer.fps,
        uploader: offer.uploader,
      ),
      account: _account(account),
      cacheDir: _onlineSubtitlesDir,
    );
    final sub = r.subtitle == null ? null : _sidecarOf(r.subtitle!);
    if (r.nextToVideo) _notify();
    return OnlineSubtitleDownload(
      subtitle: sub,
      nextToVideo: r.nextToVideo,
      quota: _quota(r.quota),
      error: sub == null
          ? OnlineSubtitleError.parse(r.error) ?? OnlineSubtitleError.other
          : null,
    );
  }

  @override
  Future<OpenSubtitlesStatus> openSubtitlesStatus(
    OpenSubtitlesAccount account,
  ) async {
    final r = await opensubtitlesAccountStatus(account: _account(account));
    return OpenSubtitlesStatus(
      quota: _quota(r.quota),
      level: r.level,
      error: OnlineSubtitleError.parse(r.error),
    );
  }

  // -------------------------------------------------------------------------
  // anime database (META-030)

  String? _animeDbBundledPath;

  /// Off in tests unless they turn it on: no GitHub requests from tests
  /// ([openAppLibrary] follows the user's setting).
  bool _animeDataUpdates = false;

  /// META-031: off until the app sets it (on by default since META-042,
  /// after its one-time notice); tests never send frames.
  bool _animeFrameSearch = false;

  // title translation (META-041)

  /// Off until the app sets it: tests download nothing.
  @override
  bool titleTranslation = false;

  @override
  bool Function() mayDownloadTitleModels = () => true;

  @override
  Future<TitleModels> titleModels() async {
    final m = await _core.titleModels();
    return TitleModels(bytes: m.bytes, downloadBytes: m.downloadBytes);
  }

  @override
  Future<void> deleteTitleModels() => _core.deleteTitleModels();

  @override
  String? get animeDbBundledPath => _animeDbBundledPath;

  @override
  set animeDbBundledPath(String? path) => _animeDbBundledPath = path;

  @override
  bool get animeDataUpdates => _animeDataUpdates;

  @override
  set animeDataUpdates(bool value) => _animeDataUpdates = value;

  @override
  bool get animeFrameSearch => _animeFrameSearch;

  @override
  set animeFrameSearch(bool value) => _animeFrameSearch = value;

  @override
  Future<int> framesToSend() => _core.framesToSend();

  @override
  Future<AnimeDbStatus?> animeDbStatus() async {
    final info = await animeDbInfo(
      metadataCacheDir: _metadataCacheDir,
      bundled: _animeDbBundledPath,
    );
    if (info == null) return null;
    final checked = info.checkedAt;
    return AnimeDbStatus(
      origin: info.origin == CoreAnimeDbOrigin.downloaded
          ? AnimeDbOrigin.downloaded
          : AnimeDbOrigin.bundled,
      tag: info.tag,
      lastUpdate: info.lastUpdate,
      entries: info.entries,
      checkedAt: checked == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(checked.toInt() * 1000),
    );
  }

  @override
  Future<AnimeDbRefresh> refreshAnimeDb({bool force = false}) async {
    final r = await animeDbRefresh(
      metadataCacheDir: _metadataCacheDir,
      bundled: _animeDbBundledPath,
      force: force,
    );
    return switch (r) {
      CoreAnimeDbRefresh.skipped => AnimeDbRefresh.skipped,
      CoreAnimeDbRefresh.upToDate => AnimeDbRefresh.upToDate,
      CoreAnimeDbRefresh.updated => AnimeDbRefresh.updated,
    };
  }

  // seek previews (PLAY-009)

  /// Size limit of the generated previews (in `trickplay` next to the
  /// provider cache): about 30 two-hour films.
  static const trickplayCacheBytes = 256 * 1024 * 1024;

  CoreTrickplay? _trickplay;
  bool _trickplayGenerate = true;

  @override
  bool get trickplayGenerate => _trickplayGenerate;

  @override
  set trickplayGenerate(bool value) {
    _trickplayGenerate = value;
    _trickplay?.setGenerate(generate: value);
  }

  Future<CoreTrickplay> _trickplayService() async =>
      _trickplay ??= await CoreTrickplay.open(
        library_: _core,
        cacheDir: p.join(p.dirname(_metadataCacheDir), 'trickplay'),
        maxBytes: BigInt.from(trickplayCacheBytes),
        generate: _trickplayGenerate,
      );

  @override
  Future<TrickplayPreviews?> trickplay(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null || _closed) return null;
    final (sourceId, relPath) = file;
    final service = await _trickplayService();
    final duration = item.durationMs;
    final session = await service.prepare(
      sourceId: sourceId,
      relPath: relPath,
      durationMs: duration == null || duration <= 0
          ? null
          : BigInt.from(duration),
    );
    return _CoreTrickplayPreviews(session);
  }

  /// The latest glance asked for ([previewFrames]); older waiting ones
  /// are dropped.
  int _peekTicket = 0;

  /// Done when the lookup in flight is: one at a time, so glances along a
  /// poster wall never fill the core's thread pool.
  Future<void> _peekTail = Future<void>.value();

  @override
  Future<List<TrickplayPreview>> previewFrames(
    LibraryItem item,
    List<int> positionsMs, {
    Duration timeout = const Duration(seconds: 3),
  }) {
    final file = fileOf(item.playbackUri);
    if (file == null || _closed || positionsMs.isEmpty) {
      return Future.value(const []);
    }
    final ticket = ++_peekTicket;
    final previous = _peekTail;
    final done = Completer<void>();
    _peekTail = done.future;
    Future<List<TrickplayPreview>> run() async {
      try {
        await previous;
        if (ticket != _peekTicket || _closed) {
          throw TimeoutException('a newer preview was asked for');
        }
        final (sourceId, relPath) = file;
        final service = await _trickplayService();
        final duration = item.durationMs;
        final frames = await service.peekFrames(
          sourceId: sourceId,
          relPath: relPath,
          durationMs: duration == null || duration <= 0
              ? null
              : BigInt.from(duration),
          positionsMs: Uint64List.fromList([
            for (final p in positionsMs) p < 0 ? 0 : p,
          ]),
        );
        return [
          for (final f in frames)
            TrickplayPreview(
              jpeg: f.jpeg,
              imageId: f.imageId.toInt(),
              positionMs: f.positionMs.toInt(),
              cropX: f.cropX,
              cropY: f.cropY,
              cropWidth: f.cropWidth,
              cropHeight: f.cropHeight,
            ),
        ];
      } finally {
        done.complete();
      }
    }

    // The lookup goes on after a timeout and keeps the next one waiting.
    return run().timeout(timeout);
  }

  // -------------------------------------------------------------------------
  // skip intro and credits (PLAY-011)

  CoreSkip? _skip;

  Future<CoreSkip> _skipService() async =>
      _skip ??= await CoreSkip.open(library_: _core);

  @override
  Future<List<MediaSkipSegment>> skipSegments(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null || _closed) return const [];
    final (sourceId, relPath) = file;
    final service = await _skipService();
    final segments = await service.segments(
      sourceId: sourceId,
      relPath: relPath,
    );
    return [
      for (final s in segments)
        MediaSkipSegment(
          kind: switch (s.kind) {
            CoreSkipKind.intro => MediaSkipKind.intro,
            CoreSkipKind.recap => MediaSkipKind.recap,
            CoreSkipKind.credits => MediaSkipKind.credits,
            CoreSkipKind.preview => MediaSkipKind.preview,
          },
          startMs: s.startMs.toInt(),
          endMs: s.endMs.toInt(),
          origin: s.origin,
          provider: s.provider,
          providerFile: s.providerFile,
          anime: s.anime,
        ),
    ];
  }

  @override
  Future<void> analyzeSkipSegments(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null || _closed) return;
    final (sourceId, relPath) = file;
    final service = await _skipService();
    await service.analyze(sourceId: sourceId, relPath: relPath);
  }

  // -------------------------------------------------------------------------
  // parts of a split movie (LIB-020)

  @override
  Future<List<String>> playParts(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null) return const [];
    final (sourceId, relPath) = file;
    final base = _streamBase;
    return [
      for (final part in await _playableParts(sourceId, relPath))
        part.localPath ?? streamUrl(base!, sourceId, part.relPath),
    ];
  }

  @override
  Future<List<TwitchPlaySource>> twitchSources(
    String key, {
    Map<String, TwitchSourceReach> reach = const {},
    DateTime? now,
  }) async {
    final found = await _core.twitchSources(
      itemId: key,
      reach: [
        for (final MapEntry(key: id, value: r) in reach.entries)
          if (int.tryParse(id) case final sourceId?)
            CoreSourceReach(
              sourceId: sourceId,
              reach: switch (r) {
                TwitchSourceReach.lan => CoreTwitchReach.lan,
                TwitchSourceReach.remote => CoreTwitchReach.remote,
              },
            ),
      ],
      nowMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
    final base = _streamBase;
    return [
      for (final s in found)
        TwitchPlaySource(
          route: switch (s.route) {
            CoreTwitchRoute.device => TwitchSourceRoute.device,
            CoreTwitchRoute.lan => TwitchSourceRoute.lan,
            CoreTwitchRoute.remote => TwitchSourceRoute.remote,
            CoreTwitchRoute.online => TwitchSourceRoute.online,
          },
          playKey: s.playKey,
          offsetMs: s.offsetMs,
          uri:
              s.localPath ??
              (s.sourceId != null && s.relPath != null && base != null
                  ? streamUrl(base, s.sourceId!, s.relPath!)
                  : null),
          sourceId: s.sourceId?.toString(),
          onServer: s.onServer,
        ),
    ];
  }

  @override
  Future<Progress?> twitchResume(String key) async {
    final pr = await _core.twitchResume(itemId: key);
    return pr == null ? null : _progress(pr);
  }

  @override
  Future<RelayPlay?> relayPlay(LibraryItem item) async {
    final base = _streamBase;
    final file = base == null ? null : parseStreamUrl(base, item.playbackUri);
    if (file == null) return null;
    final (sourceId, relPath) = file;
    final p = await _core.kinoluneRelayPlay(
      sourceId: sourceId,
      relPath: relPath,
    );
    if (!p.relayed) return null;
    return RelayPlay(
      relayed: true,
      maxBitrateKbps: p.maxBitrateKbps,
      uri: switch (p.path) {
        final path? => streamUrl(base!, sourceId, path),
        null => null,
      },
    );
  }

  @override
  Future<LiveQuality?> liveQuality(LibraryItem item) async {
    final base = _streamBase;
    final file = base == null ? null : parseStreamUrl(base, item.playbackUri);
    if (file == null) return null;
    final (sourceId, relPath) = file;
    final size = await _core.kinoluneFileSize(
      sourceId: sourceId,
      relPath: relPath,
    );
    if (size == null) return null;
    final ms = item.durationMs ?? 0;
    return _RustLiveQuality(
      _core,
      base!,
      sourceId,
      relPath,
      ms <= 0 ? null : (size.toInt() * 8) ~/ ms,
    );
  }

  @override
  Future<void> networkChanged() => _core.kinoluneNetworkChanged();

  @override
  Future<DiscPlayback?> discPlayback(LibraryItem item) async {
    final file = fileOf(item.playbackUri);
    if (file == null) return null;
    final (sourceId, relPath) = file;
    final p = await _core.discPlayback(sourceId: sourceId, relPath: relPath);
    return p == null ? null : _discPlayback(sourceId, p);
  }

  final _serverDiscChanges = StreamController<String>.broadcast();

  @override
  Stream<String> get serverDiscChanges => _serverDiscChanges.stream;

  @override
  Stream<List<DriveDisc>> driveDiscs() =>
      _core.driveDiscs().map((discs) => [for (final d in discs) _driveDisc(d)]);

  @override
  Future<List<DriveDisc>> serverDiscs(String sourceId) async => [
    for (final d in await _core.serverDiscs(sourceId: int.parse(sourceId)))
      _driveDisc(d, sourceId: sourceId),
  ];

  DriveDisc _driveDisc(CoreDriveDisc d, {String? sourceId}) => DriveDisc(
    id: d.id,
    name: d.name,
    kind: switch (d.kind) {
      'bluray' => DriveDiscKind.bluRay,
      'dvd' => DriveDiscKind.dvd,
      'files' => DriveDiscKind.files,
      _ => DriveDiscKind.audioCd,
    },
    protection: d.protection,
    sourceId: sourceId,
    playback: switch (d.playback) {
      final p? => _discPlayback(d.sourceId, p),
      null => null,
    },
  );

  @override
  Future<bool> discThroughRelay(DriveDisc disc) async {
    final source = int.tryParse(disc.sourceId ?? '');
    if (source == null) return false;
    return (await _core.kinoluneRelayPlay(
      sourceId: source,
      relPath: '.kinolune-disc/${disc.id}',
    )).relayed;
  }

  @override
  Future<Progress?> discProgress(String id) async {
    final p = await _core.discPosition(id: id);
    return p == null
        ? null
        : Progress(
            itemId: id,
            positionMs: p.positionMs,
            durationMs: p.durationMs,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(p.updatedAtMs),
            watched: p.watched,
          );
  }

  @override
  Future<void> saveDiscProgress(Progress progress) => _core.saveDiscPosition(
    id: progress.itemId,
    positionMs: progress.positionMs,
    durationMs: progress.durationMs,
    updatedAtMs: progress.updatedAt.millisecondsSinceEpoch,
  );

  DiscPlayback _discPlayback(int sourceId, CoreDiscPlayback p) {
    DiscTitle title(CoreDiscTitle t) => _discTitle(sourceId, t);
    return DiscPlayback(
      bluRay: p.kind == 'bluray',
      protection: p.protection,
      volumeId: p.volumeId,
      main: p.main == null ? null : title(p.main!),
      extras: [for (final e in p.extras) title(e)],
      menu: p.menu,
    );
  }

  DiscTitle _discTitle(int sourceId, CoreDiscTitle t) {
    final base = _streamBase;
    return DiscTitle(
      id: t.id,
      durationMs: t.durationMs,
      angles: [
        for (final a in t.angles)
          [
            for (final f in a)
              if (f.localPath != null || base != null)
                f.localPath ?? streamUrl(base!, sourceId, f.relPath),
          ],
      ],
      chaptersMs: [for (final c in t.chaptersMs) c.toInt()],
      streams: [
        for (final s in t.streams)
          DiscStream(
            subtitle: s.kind == 'subtitle',
            id: s.id,
            codec: s.codec,
            language: s.language,
          ),
      ],
      uhd: t.uhd,
      is3d: t.is3D,
    );
  }

  @override
  Future<DiscMenuSession?> discMenu(
    LibraryItem item, {
    String audio = '',
    String subtitle = '',
    String menu = '',
  }) async {
    final file = fileOf(item.playbackUri);
    if (file == null) return null;
    final (sourceId, relPath) = file;
    final open = await _core.discMenu(
      sourceId: sourceId,
      relPath: relPath,
      audio: audio,
      subtitle: subtitle,
      menu: menu,
    );
    return open == null
        ? null
        : _RustDiscMenu(open, (t) => _discTitle(sourceId, t));
  }

  /// The parts of a file the player can open: local ones, and network ones
  /// while the stream proxy runs. [playParts] and [sidecarSubtitles] use
  /// the same list, so the subtitles of part N go with video part N.
  Future<List<CorePlayPart>> _playableParts(
    int sourceId,
    String relPath,
  ) async {
    final parts = await _core.playParts(sourceId: sourceId, relPath: relPath);
    final base = _streamBase;
    return [
      for (final part in parts)
        if (part.localPath != null || base != null) part,
    ];
  }

  /// The source and the path in it of a file the player is given: a stream
  /// URL of this library's proxy, or a local path under a `file://`
  /// source; null for anything else.
  (int, String)? fileOf(String playbackUri) {
    final base = _streamBase;
    if (base != null && playbackUri.startsWith('$base/')) {
      return parseStreamUrl(base, playbackUri);
    }
    String path = playbackUri;
    if (path.startsWith('file://')) path = Uri.parse(path).toFilePath();
    if (!p.isAbsolute(path)) return null;
    (int, String)? best;
    var bestLength = -1;
    for (final e in _localRoots.entries) {
      final root = p.normalize(e.value);
      if (root.length > bestLength && p.isWithin(root, path)) {
        best = (e.key, p.relative(path, from: root).replaceAll(r'\', '/'));
        bestLength = root.length;
      }
    }
    return best;
  }

  /// Inverse of [streamUrl]: the source id and the decoded path of a stream
  /// URL under [base]; null if it is not one.
  static (int, String)? parseStreamUrl(String base, String url) {
    if (!url.startsWith('$base/')) return null;
    final segments = url.substring(base.length + 1).split('/');
    final id = int.tryParse(segments.first);
    if (id == null || segments.length < 2) return null;
    try {
      return (id, segments.skip(1).map(Uri.decodeComponent).join('/'));
    } on ArgumentError {
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // change watcher (LIB-005)

  StreamSubscription<CoreWatchEvent>? _watchSub;

  /// Rescans done by the watcher, for diagnostics and tests.
  Stream<CoreWatchEvent> get watchEvents => _watchEvents.stream;
  final _watchEvents = StreamController<CoreWatchEvent>.broadcast();

  /// How often a watched library looks for unfinished recognition
  /// (LIB-024). Only the database is read unless something is left.
  static const finishInterval = Duration(minutes: 5);

  Timer? _finishTimer;
  bool _finishRunning = false;
  bool _finishAgain = false;
  bool _finishRetryFailed = false;
  bool _finishFromTimer = false;

  /// A scan asked for by the user waits: the catch-up run stops.
  bool _finishYield = false;

  /// Deferred probes left after a pass that read none of them (FFmpeg
  /// missing, files the share refuses): not tried again by the timer until
  /// a scan or a check.
  int? _probesStuckAt;

  RecognitionStatus _status = const RecognitionStatus();
  final _statusChanges = StreamController<RecognitionStatus>.broadcast();

  @override
  RecognitionStatus get recognitionStatus => _status;

  @override
  Stream<RecognitionStatus> get recognitionStatusChanges =>
      _statusChanges.stream;

  void _setStatus(RecognitionStatus s) {
    _status = s;
    if (!_closed && _statusChanges.hasListener) _statusChanges.add(s);
  }

  /// The counts of what recognition owes, from the database.
  Future<CorePendingWork?> _pendingWork() async {
    if (_closed) return null;
    try {
      return await _core.pendingWork(language: _language, tmdbApiKey: _tmdbKey);
    } catch (_) {
      return null;
    }
  }

  Future<CorePendingWork?> _refreshStatus({bool? running}) async {
    final p = await _pendingWork();
    if (_closed) return p;
    _setStatus(
      p == null
          ? _status.copyWith(running: running)
          : _status.copyWith(
              running: running,
              unrecognizedFiles: p.unrecognizedFiles.toInt(),
              worksWaiting: p.worksWaiting.toInt(),
              animePending: p.animePending.toInt(),
              worksFailed: p.worksFailed.toInt(),
              deferredProbes: p.deferredProbes.toInt(),
              unfinishedScans: p.unfinishedScans.length,
            ),
    );
    return p;
  }

  /// Starts the core watcher: local auto-scan folders through OS change
  /// notifications with incremental rescans, network sources (read by the
  /// core through `pa-vfs`) on a [networkInterval] timer. Unfinished
  /// recognition (LIB-024) is finished right away — metadata needs no
  /// share — after every automatic check and every [finishInterval].
  @override
  Future<void> startWatching({
    Duration networkInterval = const Duration(minutes: 15),
    bool scanOnStart = true,
  }) async {
    if (_closed) return;
    await stopWatching();
    await sources();
    if (_closed) return;
    _watchSub = _core
        .startWatcher(
          settings: CoreWatchSettings(
            networkIntervalSecs: networkInterval.inSeconds,
            debounceMs: 1000,
            scanOnStart: scanOnStart,
          ),
        )
        .listen(_onWatchEvent, onError: (Object _) {});
    _finishTimer = Timer.periodic(
      finishInterval,
      (_) => _queueFinish(fromTimer: true),
    );
    _queueFinish();
  }

  void _onWatchEvent(CoreWatchEvent e) {
    if (_closed) return;
    // PLAY-020: nothing was scanned.
    if (e.discs) return _serverDiscChanges.add('${e.sourceId}');
    _watchEvents.add(e);
    _setStatus(
      _status.copyWith(
        lastCheck: DateTime.now(),
        lastCheckError: () => e.error,
      ),
    );
    if (e.mayHaveChanged) {
      _images.clear();
      _notify();
      // A new scan may have left new later episodes to probe.
      _probesStuckAt = null;
    }
    _queueFinish();
  }

  @override
  Future<void> checkNow({
    Duration minAge = const Duration(minutes: 2),
    bool networkBack = false,
  }) async {
    if (_closed || _watchSub == null) return;
    _probesStuckAt = null;
    await _core.checkNow(minAgeSecs: minAge.inSeconds);
    _queueFinish(retryFailed: networkBack);
  }

  /// Finishes what recognition owes (LIB-024): metadata for works waiting
  /// for it, then the deferred probes; after the scans queued before it,
  /// one run at a time (a request during a run makes it go once more).
  /// From the timer it also asks the watcher to scan sources with
  /// unrecognised files or a killed scan.
  void _queueFinish({bool retryFailed = false, bool fromTimer = false}) {
    if (_closed) return;
    _finishRetryFailed |= retryFailed;
    _finishFromTimer |= fromTimer;
    if (_finishRunning) {
      _finishAgain = true;
      return;
    }
    _finishRunning = true;
    final prev = _scanQueue;
    final done = Completer<void>();
    _scanQueue = done.future;
    () async {
      await prev;
      try {
        do {
          _finishAgain = false;
          final retry = _finishRetryFailed;
          final timer = _finishFromTimer;
          _finishRetryFailed = false;
          _finishFromTimer = false;
          if (_closed) break;
          await _finishOnce(retryFailed: retry, fromTimer: timer);
        } while (_finishAgain && !_closed && !_finishYield);
      } catch (_) {
        // Retried by the next check or tick.
      } finally {
        _finishRunning = false;
        _finishYield = false;
        done.complete();
        if (!_closed) {
          _images.clear();
          _notify();
          _setStatus(_status.copyWith(progress: () => null));
          await _refreshStatus(running: false);
        }
      }
    }();
  }

  DateTime _lastProgress = DateTime.fromMillisecondsSinceEpoch(0);

  /// Progress of a catch-up run in [recognitionStatus], at most twice a
  /// second.
  void _showProgress(ScanProgress p) {
    final now = DateTime.now();
    if (now.difference(_lastProgress) < const Duration(milliseconds: 500)) {
      return;
    }
    _lastProgress = now;
    _setStatus(_status.copyWith(running: true, progress: () => p));
  }

  Future<void> _finishOnce({
    required bool retryFailed,
    required bool fromTimer,
  }) async {
    var p = await _refreshStatus();
    if (p == null || _closed) return;
    final metadata =
        p.worksWaiting > BigInt.zero ||
        (retryFailed && p.worksFailed > BigInt.zero);
    if (metadata) {
      _setStatus(_status.copyWith(running: true));
      try {
        await _fetchMetadata(_showProgress, [], 0, retryFailed: retryFailed);
      } catch (_) {
        // The works stay pending: the next tick tries again.
      }
      p = await _refreshStatus();
      if (p == null || _closed || _finishYield) return;
    }
    final probes = p.deferredProbes.toInt();
    if (probes > 0 && probes != _probesStuckAt) {
      _setStatus(_status.copyWith(running: true));
      try {
        await _probeDeferred(_showProgress, [], 0);
      } catch (_) {
        // Left for the next scan or check.
      }
      p = await _refreshStatus();
      if (p == null || _closed) return;
      final left = p.deferredProbes.toInt();
      _probesStuckAt = left == probes ? left : null;
    }
    // A killed scan or unrecognised videos: only a scan of their source
    // finishes them (fingerprints and moves first). The timer asks the
    // watcher; events never do, so a failing scan cannot loop.
    if (fromTimer &&
        (p.unrecognizedFiles > BigInt.zero || p.unfinishedScans.isNotEmpty)) {
      await _core.checkNow(minAgeSecs: finishInterval.inSeconds);
    }
  }

  @override
  Future<void> stopWatching() async {
    _finishTimer?.cancel();
    _finishTimer = null;
    final sub = _watchSub;
    _watchSub = null;
    if (sub == null) return;
    await _core.stopWatcher();
    await sub.cancel();
  }

  // -- profiles (LIB-012) ----------------------------------------------------

  static LibraryProfile _profile(CoreProfile p) => LibraryProfile(
    id: p.id,
    syncId: p.syncId,
    name: p.name,
    avatar: p.avatar,
    isKid: p.isKid,
    hasPin: p.hasPin,
    maxAge: p.maxAge,
    ratingCountry: p.ratingCountry,
    hideUnrated: p.hideUnrated,
    hideArtwork: p.hideArtwork,
    restrictFolders: p.restrictFolders,
    isRestricted: p.isRestricted,
  );

  static CoreProfileSettings _settings(ProfileSettings s) =>
      CoreProfileSettings(
        name: s.name,
        avatar: s.avatar,
        isKid: s.isKid,
        maxAge: s.maxAge,
        ratingCountry: s.ratingCountry,
        hideUnrated: s.hideUnrated,
        hideArtwork: s.hideArtwork,
        restrictFolders: s.restrictFolders,
      );

  /// Every view depends on the active profile and its filters.
  void _profileChanged() {
    _notify();
    _notifyMusic();
  }

  @override
  Future<List<LibraryProfile>> profiles() async => [
    for (final p in await _core.profiles()) _profile(p),
  ];

  @override
  Future<LibraryProfile> activeProfile() async =>
      _profile(await _core.activeProfile());

  /// The parent token of the core (LIB-012): from a right parent PIN, in
  /// memory only; the core ends it after a few idle minutes and on a
  /// profile switch.
  String? _parentToken;

  /// The current parent token, for management calls outside the library
  /// that share its guard (TWI-019 record rules, ADR-0097); null without a
  /// right parent PIN.
  String? get parentToken => _parentToken;

  /// Runs a management call; the core's "denied" becomes
  /// [ProfileAccessDenied] (and the token, if any, is stale).
  Future<T> _managed<T>(Future<T> Function(String? token) call) async {
    try {
      return await call(_parentToken);
    } on LibraryError catch (e) {
      if (e.message.startsWith('denied')) {
        _parentToken = null;
        throw ProfileAccessDenied(e.message);
      }
      rethrow;
    }
  }

  static PinAttempts _attempts(CorePinAttempts a) => PinAttempts(
    failures: a.failures,
    lockedUntil: switch (a.lockedUntilMs) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms),
      null => null,
    },
  );

  PinResult _verdict(CorePinVerdict v) {
    if (v.parentToken case final token?) _parentToken = token;
    return PinResult(
      ok: v.ok,
      locked: v.locked,
      attempts: _attempts(v.attempts),
    );
  }

  @override
  Future<LibraryProfile?> switchProfile(int id, {String? pin}) async {
    final p = await _core.switchProfile(
      id: id,
      pin: pin,
      parentToken: _parentToken,
    );
    if (p == null) return null;
    _parentToken = null;
    _profileChanged();
    return _profile(p);
  }

  @override
  Future<PinResult> verifyParentPin(String pin) async =>
      _verdict(await _core.verifyParentPin(pin: pin));

  @override
  Future<PinResult> verifyProfilePin(
    int id,
    String pin, {
    bool orParent = false,
  }) async => _verdict(
    await _core.verifyProfilePin(id: id, pin: pin, orParent: orParent),
  );

  @override
  Future<PinAttempts> pinAttempts() async =>
      _attempts(await _core.pinAttempts());

  @override
  Future<void> endParentSession() async {
    _parentToken = null;
    await _core.endParentSession();
  }

  @override
  Future<LibraryProfile> createProfile(ProfileSettings settings) async =>
      _profile(
        await _managed(
          (t) => _core.createProfile(
            settings: _settings(settings),
            parentToken: t,
          ),
        ),
      );

  @override
  Future<LibraryProfile> updateProfile(int id, ProfileSettings settings) async {
    final p = await _managed(
      (t) => _core.updateProfile(
        id: id,
        settings: _settings(settings),
        parentToken: t,
      ),
    );
    _profileChanged();
    return _profile(p);
  }

  @override
  Future<void> deleteProfile(int id) async {
    await _managed((t) => _core.deleteProfile(id: id, parentToken: t));
    _profileChanged();
  }

  @override
  Future<void> setProfilePin(int id, String? pin) =>
      _managed((t) => _core.setProfilePin(id: id, pin: pin, parentToken: t));

  @override
  Future<List<ProfileFolder>> profileFolders(int id) async => [
    for (final f in await _core.profileFolders(id: id))
      ProfileFolder(sourceId: '${f.sourceId}', relPath: f.relPath),
  ];

  @override
  Future<void> setProfileFolders(int id, List<ProfileFolder> folders) async {
    await _managed(
      (t) => _core.setProfileFolders(
        id: id,
        folders: [
          for (final f in folders)
            if (int.tryParse(f.sourceId) case final source?)
              CoreFolderAccess(sourceId: source, relPath: f.relPath),
        ],
        parentToken: t,
      ),
    );
    _profileChanged();
  }

  @override
  Future<List<ContentRating>> contentRatings(String itemId) async => [
    for (final c in await _core.certifications(itemId: itemId))
      ContentRating(
        provider: c.provider,
        country: c.country,
        certification: c.certification,
        minAge: c.minAge,
      ),
  ];

  @override
  Future<void> setUserRating(String itemId, int? minAge) async {
    await _managed(
      (t) => _core.setUserCertification(
        itemId: itemId,
        minAge: minAge,
        parentToken: t,
      ),
    );
    _profileChanged();
  }

  // -------------------------------------------------------------------
  // UI-057: when the next episode airs

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  static ShowAiring _airing(CoreShowAiring a) {
    final date = a.nextAirDate;
    DateTime? day;
    if (date != null) {
      final parts = date.split('-').map(int.tryParse).toList();
      if (parts.length == 3 && !parts.contains(null)) {
        day = DateTime(parts[0]!, parts[1]!, parts[2]!);
      }
    }
    final ep = a.nextEpisode;
    final at = a.nextAirAtMs;
    return ShowAiring(
      showId: a.showId,
      status: switch (a.status) {
        CoreAiringStatus.airing => AiringStatus.airing,
        CoreAiringStatus.hiatus => AiringStatus.hiatus,
        CoreAiringStatus.ended => AiringStatus.ended,
      },
      next: ep == null
          ? null
          : NextAiring(
              season: a.nextSeason,
              episode: ep,
              date: day,
              at: at == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
            ),
      source: a.source,
      checkedAt: DateTime.fromMillisecondsSinceEpoch(a.checkedAtMs),
      offline: a.offline,
    );
  }

  @override
  Future<FranchiseNext?> franchiseNext(String itemId) async {
    final n = await _core.franchiseNext(itemId: itemId);
    return n == null
        ? null
        : FranchiseNext(title: _item(n.title), play: _item(n.play));
  }

  // --- «Для вас сейчас» (DSN-018) ------------------------------------------

  static int _msOf(DateTime? at) =>
      at?.millisecondsSinceEpoch ?? DateTime.now().millisecondsSinceEpoch;

  /// The clock on the wall at [at]: its offset, not that of today.
  static CoreMoment _momentOf(DateTime? at, [String language = '']) {
    final local = (at ?? DateTime.now()).toLocal();
    return CoreMoment(
      atMs: local.millisecondsSinceEpoch,
      utcOffsetMin: local.timeZoneOffset.inMinutes,
      language: language,
    );
  }

  @override
  Future<void> setRecommendations({required bool enabled}) =>
      _core.setRecommendations(enabled: enabled);

  @override
  Future<int?> watchBegin(String itemId, Duration position, {DateTime? at}) =>
      _core.watchBegin(
        itemId: itemId,
        positionMs: position.inMilliseconds,
        moment: _momentOf(at),
      );

  @override
  Future<bool> watchReport(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) => _core.watchReport(
    id: id,
    positionMs: position.inMilliseconds,
    durationMs: duration.inMilliseconds,
    atMs: _msOf(at),
  );

  @override
  Future<void> watchEnd(
    int id,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) => _core.watchEnd(
    id: id,
    positionMs: position.inMilliseconds,
    durationMs: duration.inMilliseconds,
    atMs: _msOf(at),
  );

  @override
  Future<bool> watchRecover(
    String itemId,
    Duration position,
    Duration duration, {
    DateTime? at,
  }) => _core.watchRecover(
    itemId: itemId,
    positionMs: position.inMilliseconds,
    durationMs: duration.inMilliseconds,
    atMs: _msOf(at),
  );

  @override
  Future<ForYouRow> forYou({
    required String language,
    int limit = 12,
    DateTime? at,
  }) async {
    final row = await _core.forYou(
      moment: _momentOf(at, language),
      limit: limit,
    );
    return ForYouRow(
      reason: forYouReasonOf(row.reason),
      items: [
        for (final i in row.items)
          ForYouItem(_item(i.item), forYouReasonOf(i.reason)),
      ],
    );
  }

  @override
  Future<void> forYouShown(List<String> itemIds, {DateTime? at}) =>
      _core.forYouShown(itemIds: itemIds, moment: _momentOf(at));

  @override
  Future<bool> notInterested(String itemId, {bool similar = false}) =>
      _core.notInterested(itemId: itemId, similar: similar, atMs: _msOf(null));

  @override
  Future<bool> interestedAgain(String itemId) =>
      _core.interestedAgain(itemId: itemId);

  @override
  Future<int> interestedAgainAll({String? parentToken}) =>
      _managed((t) => _core.interestedAgainAll(parentToken: parentToken ?? t));

  @override
  Future<RecommendationsState> recommendationsState() async {
    final s = await _core.recommendationsState(nowMs: _msOf(null));
    final since = s.sinceMs;
    return RecommendationsState(
      viewings: s.viewings,
      since: since == null ? null : DateTime.fromMillisecondsSinceEpoch(since),
      hidden: s.hidden,
    );
  }

  @override
  Future<void> clearRecommendations({String? parentToken}) => _managed(
    (t) => _core.clearRecommendations(
      atMs: _msOf(null),
      parentToken: parentToken ?? t,
    ),
  );

  @override
  Future<ShowAiring?> showAiring(String showId) async {
    final a = await _core.showAiring(showId: showId, nowMs: _nowMs());
    return a == null ? null : _airing(a);
  }

  @override
  Future<ShowAiring?> refreshAiring(String showId) async {
    if (!airingRefresh) return showAiring(showId);
    final before = await showAiring(showId);
    final a = await _core.refreshAiring(
      showId: showId,
      settings: metadataSettings(),
      nowMs: _nowMs(),
    );
    final after = a == null ? null : _airing(a);
    if (after != before && !_airingChanges.isClosed) _airingChanges.add(null);
    return after;
  }

  @override
  Future<List<ShowAiring>> airingAll() async => [
    for (final a in await _core.airingAll(nowMs: _nowMs())) _airing(a),
  ];

  @override
  Future<int> refreshAiringDue() async {
    if (!airingRefresh || _closed) return 0;
    final n = await _core.refreshAiringDue(
      settings: metadataSettings(),
      nowMs: _nowMs(),
    );
    if (n > 0 && !_airingChanges.isClosed) _airingChanges.add(null);
    return n;
  }

  @override
  Stream<void> get airingChanges => _airingChanges.stream;

  /// LIB-030: writes the database's log into its file, before the app
  /// quits or goes to the background (phones may end it there). True if
  /// the whole log was written; a failure is only logged by the core.
  Future<bool> checkpoint() async {
    if (_closed) return false;
    try {
      return await _core.checkpoint();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    await stopWatching();
    // A catch-up run (LIB-024) can take minutes (AniList's pace): stop it,
    // what it wrote stays and the next start finishes the rest.
    if (_finishRunning) await _core.cancelScan();
    await _scanQueue;
    await _core.cancelMusicMetadata();
    await _musicRun;
    _closed = true;
    _progressGap?.cancel();
    await _watchEvents.close();
    await _serverDiscChanges.close();
    await _statusChanges.close();
    await _changes.close();
    await _musicChanges.close();
    await _bookChanges.close();
    _airingTimer?.cancel();
    _integrityTimer?.cancel();
    await _repairs.close();
    await _achievementsDue.close();
    _images.close();
    await _airingChanges.close();
    _trickplay?.dispose();
    _skip?.dispose();
    _core.dispose();
    final tmp = _tempDir;
    if (tmp != null) {
      try {
        Directory(tmp).deleteSync(recursive: true);
      } on FileSystemException {
        // Best effort: the OS cleans its temp folder.
      }
    }
  }
}

/// [TrickplayPreviews] over a core session.
class _CoreTrickplayPreviews implements TrickplayPreviews {
  _CoreTrickplayPreviews(this._session);

  final CoreTrickplaySession _session;

  @override
  Future<TrickplayPreview?> frameAt(int positionMs) async {
    if (_session.isDisposed) return null;
    final f = await _session.frameAt(
      positionMs: BigInt.from(positionMs < 0 ? 0 : positionMs),
    );
    if (f == null) return null;
    return TrickplayPreview(
      jpeg: f.jpeg,
      imageId: f.imageId.toInt(),
      positionMs: f.positionMs.toInt(),
      cropX: f.cropX,
      cropY: f.cropY,
      cropWidth: f.cropWidth,
      cropHeight: f.cropHeight,
    );
  }

  @override
  void dispose() {
    if (!_session.isDisposed) _session.dispose();
  }
}

/// The picture next to the file or in the folder of an item.
class _BesidePicture {
  const _BesidePicture(
    this._index,
    this._path, {
    this.video = false,
    this.generic = true,
  });

  final LocalImageIndex _index;
  final String _path;
  final bool video;
  final bool generic;

  String get folder => p.dirname(_path);
  String? get known => _index.find(_path, video: video, allowGeneric: generic);
  Future<String?> find() =>
      _index.findSoon(_path, video: video, allowGeneric: generic);
}

/// An item of the core whose local picture is looked up when it is asked
/// for (UI-076). A list of the library holds every film, and the picture of
/// each is a folder to read: 5000 films in folders of their own took half a
/// second before Home, for the few posters on the screen.
class _CoreItemView extends LibraryItem {
  const _CoreItemView({
    required super.id,
    required super.kind,
    required super.title,
    required super.filePath,
    required _BesidePicture? beside,
    super.streamUri,
    super.originalTitle,
    super.year,
    super.overview,
    super.posterUrl,
    super.backdropUrl,
    super.showId,
    super.season,
    super.episode,
    super.artist,
    super.album,
    super.trackNumber,
    super.durationMs,
    super.matchConfidence,
    super.tmdbId,
    super.addedAt,
    super.versionCount,
    super.unplayable,
  }) : _beside = beside;

  final _BesidePicture? _beside;

  @override
  String? get posterUrl => storedPosterUrl ?? _beside?.known;

  @override
  String? get posterFolder => _beside?.folder;

  @override
  Future<String?> findPoster() async =>
      storedPosterUrl ?? await _beside?.find();

  /// Another version of the film, with the same picture.
  @override
  LibraryItem withFile(
    String filePath, {
    String? streamUri,
    int? durationMs,
    Unplayable? unplayable,
    int? versionCount,
  }) => _with(
    filePath: filePath,
    streamUri: streamUri,
    season: season,
    episode: episode,
    durationMs: durationMs ?? this.durationMs,
    unplayable: unplayable,
    versionCount: versionCount ?? this.versionCount,
  );

  @override
  LibraryItem renumbered(int? season, int? episode) => _with(
    filePath: filePath,
    streamUri: streamUri,
    season: season,
    episode: episode,
    durationMs: durationMs,
    unplayable: unplayable,
    versionCount: versionCount,
  );

  LibraryItem _with({
    required String filePath,
    required String? streamUri,
    required int? season,
    required int? episode,
    required int? durationMs,
    required Unplayable? unplayable,
    required int versionCount,
  }) => _CoreItemView(
    beside: _beside,
    id: id,
    kind: kind,
    title: title,
    filePath: filePath,
    streamUri: streamUri,
    originalTitle: originalTitle,
    year: year,
    overview: overview,
    posterUrl: storedPosterUrl,
    backdropUrl: backdropUrl,
    showId: showId,
    season: season,
    episode: episode,
    artist: artist,
    album: album,
    trackNumber: trackNumber,
    durationMs: durationMs,
    matchConfidence: matchConfidence,
    tmdbId: tmdbId,
    addedAt: addedAt,
    versionCount: versionCount,
    unplayable: unplayable,
  );
}

class _RustLiveQuality implements LiveQuality {
  const _RustLiveQuality(
    this._core,
    this._base,
    this._sourceId,
    this._relPath,
    this.fileKbps,
  );

  final CoreLibrary _core;
  final String _base;
  final int _sourceId;
  final String _relPath;

  @override
  final int? fileKbps;

  @override
  Future<ServerWay> way() async {
    final w = await _core.kinoluneAway(sourceId: _sourceId);
    return ServerWay(away: w.away, kbps: w.linkKbps, known: w.known);
  }

  @override
  Future<String?> playlist(int kbps, {int? audio, int? subtitle}) async {
    final path = await _core.kinoluneLivePath(
      relPath: _relPath,
      kbps: kbps,
      audio: audio,
      subtitle: subtitle,
    );
    return path == null ? null : RustLibrary.streamUrl(_base, _sourceId, path);
  }
}

/// PLAY-018: the menu of a disc in the core.
class _RustDiscMenu implements DiscMenuSession {
  _RustDiscMenu(this._menu, this._title);

  final CoreDiscMenu _menu;
  final DiscTitle Function(CoreDiscTitle t) _title;

  DiscMenuStep _step(CoreMenuStep s) => DiscMenuStep(
    DiscMenuDo.values.asNameMap()[s.kind] ?? DiscMenuDo.finished,
    title: s.title == null ? null : _title(s.title!),
    startMs: s.startMs,
    holdSeconds: s.holdSeconds,
    buttons: s.menu,
    again: s.again,
    film: s.film,
    audio: s.audio,
    subtitle: s.subtitle,
    angle: s.angle,
    picture: switch (s.picture) {
      null => null,
      final p => DiscMenuPicture(
        width: p.width,
        height: p.height,
        pieces: [
          for (final i in p.pieces)
            DiscMenuPiece(
              image: i.image,
              x: i.x,
              y: i.y,
              width: i.width,
              height: i.height,
            ),
        ],
      ),
    },
  );

  @override
  Future<DiscMenuStep> start() async => _step(await _menu.start());

  @override
  Future<DiscMenuStep> topMenu(int positionMs) async =>
      _step(await _menu.topMenu(positionMs: positionMs));

  @override
  Future<DiscMenuStep> ended() async => _step(await _menu.ended());

  @override
  Future<DiscMenuStep> tick({
    required int clockMs,
    required int positionMs,
  }) async => _step(await _menu.tick(clockMs: clockMs, positionMs: positionMs));

  @override
  Future<DiscMenuStep> press(DiscMenuKey key) async =>
      _step(await _menu.press(key: key.name));

  @override
  Future<DiscMenuStep> point(int x, int y, {required bool click}) async =>
      _step(await _menu.point(x: x, y: y, click: click));

  @override
  Future<Uint8List?> image(int image) => _menu.image(image: image);

  @override
  void close() => _menu.dispose();
}
