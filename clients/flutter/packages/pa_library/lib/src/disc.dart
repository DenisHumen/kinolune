// SPDX-License-Identifier: MPL-2.0

// Blu-ray and DVD folders and images (PLAY-017, ADR-0140). The core reads
// the disc — in place, an `.iso` is never unpacked — and tells what its
// main title plays: the files of each angle, the chapters, the languages
// of the audio and subtitle streams; the other titles longer than about
// two minutes are extras; a protected disc is not played.

import 'dart:convert';
import 'dart:typed_data';

import 'item_details.dart';
import 'models.dart';

/// An audio or subtitle stream of a disc title, in the order of the disc.
class DiscStream {
  const DiscStream({
    required this.subtitle,
    required this.id,
    required this.codec,
    required this.language,
  });

  /// A subtitle stream (PGS, VobSub); else audio.
  final bool subtitle;

  /// PID of a Blu-ray stream (`0x1100`), substream of a DVD one (`0x80`):
  /// what libmpv reports as the track's `src-id`.
  final int id;
  final String codec;

  /// ISO 639-2 (`eng`) or 639-1 (`en`); empty if the disc does not say.
  final String language;
}

/// A title of a disc: the main film or an extra.
class DiscTitle {
  const DiscTitle({
    required this.id,
    required this.durationMs,
    required this.angles,
    this.chaptersMs = const [],
    this.streams = const [],
    this.uhd = false,
    this.is3d = false,
  });

  /// Playlist (`00800`) or title set (`VTS_01`).
  final String id;
  final int durationMs;

  /// For each angle, the files to play back to back: local paths or
  /// loopback stream URLs. At least one angle.
  final List<List<String>> angles;
  final List<int> chaptersMs;
  final List<DiscStream> streams;
  final bool uhd;
  final bool is3d;

  /// One URI per angle for the player ([discUri]).
  List<String> get angleUris => [for (final a in angles) discUri(a)];
}

/// What a disc item plays.
class DiscPlayback {
  const DiscPlayback({
    required this.bluRay,
    this.protection,
    this.volumeId = '',
    this.main,
    this.extras = const [],
    this.menu = false,
  });

  /// Blu-ray; else DVD.
  final bool bluRay;

  /// `aacs`, `bdplus` or `css`: the disc is protected and is not played.
  final String? protection;
  final String volumeId;

  /// Null: no playable title.
  final DiscTitle? main;
  final List<DiscTitle> extras;

  /// The disc has a menu the app can show ([LibraryDiscMenu], PLAY-018).
  final bool menu;

  /// The extras as cards of «Дополнительно»: one per title, playing its
  /// first angle.
  List<MediaExtra> get extraCards => [
    for (final e in extras)
      if (e.angles.isNotEmpty && e.angles.first.isNotEmpty)
        MediaExtra(
          title: e.id,
          kind: MediaExtraKind.discTitle,
          filePath: e.angles.first.first,
          streamUri: discUri(e.angles.first),
          durationMs: e.durationMs,
        ),
  ];
}

/// One URI that plays [files] back to back: the file itself, or an mpv
/// EDL (`edl://%<bytes>%<file>;…`) like the player's `partsUri` (LIB-020).
String discUri(List<String> files) {
  if (files.length == 1) return files.single;
  return 'edl://${files.map((f) => '%${utf8.encode(f).length}%$f').join(';')}';
}

/// A library that reads Blu-ray and DVD folders and images.
abstract interface class LibraryDisc {
  /// What [item]'s file plays if it is on a disc (a disc folder's first
  /// clip, an image); null for any other file.
  Future<DiscPlayback?> discPlayback(LibraryItem item);
}

/// What a disc in a drive is.
enum DriveDiscKind {
  bluRay,
  dvd,
  audioCd,

  /// Ordinary video files; each is a title whose id is its path on the disc.
  files,
}

/// A disc in a drive of this computer or of the own server (PLAY-020). It is
/// not a title of the library: taken out, it is gone.
class DriveDisc {
  const DriveDisc({
    required this.id,
    required this.kind,
    this.name = '',
    this.protection,
    this.sourceId,
    this.playback,
  });

  /// The same every time the disc is put in, on every device.
  final String id;
  final DriveDiscKind kind;

  /// Name of the volume (`MY_MOVIE`); may be empty.
  final String name;

  /// `aacs`, `bdplus` or `css`: the disc is protected and is not played.
  final String? protection;

  /// The source of the server it is in; null: a drive of this computer.
  final String? sourceId;

  /// Null for an audio CD and a protected disc.
  final DiscPlayback? playback;

  /// The film of the disc; null: nothing to watch.
  DiscTitle? get film => protection == null ? playback?.main : null;

  /// The videos of a disc with ordinary files, in order; else none.
  List<DiscTitle> get files => kind == DriveDiscKind.files
      ? [?playback?.main, ...?playback?.extras]
      : const [];

  /// The id of the place on [title]: a film has one for the whole disc,
  /// ordinary files have one each.
  String placeOf(DiscTitle title) =>
      kind == DriveDiscKind.files ? '$id/${title.id}' : id;
}

/// A library that knows the discs in the drives (PLAY-020).
abstract interface class LibraryDriveDiscs {
  /// The discs in the drives of this computer: now, and after every change.
  /// Followed while it is listened to.
  Stream<List<DriveDisc>> driveDiscs();

  /// The source of an own server whose discs may have changed: ask
  /// [serverDiscs].
  Stream<String> get serverDiscChanges;

  /// The discs in the drives of the server [sourceId].
  Future<List<DriveDisc>> serverDiscs(String sourceId);

  /// Whether [disc] would come through a relay now: a film of a disc is far
  /// too much for one.
  Future<bool> discThroughRelay(DriveDisc disc);

  /// Where the active profile was on the disc [id] (`itemId` is the id of
  /// the disc); null: never seen.
  Future<Progress?> discProgress(String id);

  /// Records it.
  Future<void> saveDiscProgress(Progress progress);
}

/// A library that can show the menus of Blu-ray discs (PLAY-018).
abstract interface class LibraryDiscMenu {
  /// The menu of the disc of [item]; null: it has none to show. The
  /// languages are ISO 639-2 (`ukr`), empty when not known.
  Future<DiscMenuSession?> discMenu(
    LibraryItem item, {
    String audio = '',
    String subtitle = '',
    String menu = '',
  });
}

/// The menu of a disc while it is open: the core runs its program, the app
/// plays the clips it asks for and draws the buttons over them.
abstract interface class DiscMenuSession {
  /// Starts the disc: the clip of its menu, or [DiscMenuDo.finished].
  Future<DiscMenuStep> start();

  /// The menu called from a title that plays at [positionMs].
  Future<DiscMenuStep> topMenu(int positionMs);

  /// The clip or the chosen title ended.
  Future<DiscMenuStep> ended();

  /// Time goes on: [clockMs] on a clock that never goes back, [positionMs]
  /// of the clip.
  Future<DiscMenuStep> tick({required int clockMs, required int positionMs});
  Future<DiscMenuStep> press(DiscMenuKey key);

  /// The pointer at a point of [DiscMenuPicture]; [click]: pressed.
  Future<DiscMenuStep> point(int x, int y, {required bool click});

  /// The pixels of [DiscMenuPiece.image]: RGBA, not premultiplied.
  Future<Uint8List?> image(int image);
  void close();
}

enum DiscMenuKey { up, down, left, right, enter }

enum DiscMenuDo {
  stay,

  /// Play a clip of the menu.
  play,

  /// Move inside that clip.
  seek,

  /// The viewer chose what to watch.
  title,

  /// No more menu.
  finished,
}

/// What the player does next.
class DiscMenuStep {
  const DiscMenuStep(
    this.what, {
    this.title,
    this.startMs = 0,
    this.holdSeconds = 0,
    this.buttons = false,
    this.again = false,
    this.film = false,
    this.audio,
    this.subtitle,
    this.angle = 0,
    this.picture,
  });

  final DiscMenuDo what;

  /// What to play ([DiscMenuDo.play], [DiscMenuDo.title]).
  final DiscTitle? title;
  final int startMs;

  /// After the clip its last picture stays this long; negative: until the
  /// viewer chooses.
  final int holdSeconds;

  /// The clip has buttons; without them a key goes past it.
  final bool buttons;

  /// The clip that has just ended, from its start.
  final bool again;

  /// The film of the disc, not an extra.
  final bool film;

  /// Streams chosen in the menu, as in [DiscStream.id]; subtitle 0: none.
  final int? audio;
  final int? subtitle;
  final int angle;

  /// The buttons, if they changed.
  final DiscMenuPicture? picture;
}

/// The buttons over the clip, in the pixels of the menu.
class DiscMenuPicture {
  const DiscMenuPicture({
    required this.width,
    required this.height,
    required this.pieces,
  });

  final int width;
  final int height;
  final List<DiscMenuPiece> pieces;
}

class DiscMenuPiece {
  const DiscMenuPiece({
    required this.image,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  /// For [DiscMenuSession.image]; one picture keeps its number.
  final int image;
  final int x;
  final int y;
  final int width;
  final int height;
}
