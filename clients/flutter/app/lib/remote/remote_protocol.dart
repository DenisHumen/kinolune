// SPDX-License-Identifier: MPL-2.0
//
// What a remote and the device it controls say to each other (UI-050,
// docs/api/sync-protocol.md §7.8): the JSON inside a `remote` frame. The
// core seals it with the family key and drops late commands
// (`pa_sync::remote`). Unknown fields and commands are ignored, so versions
// can differ.

import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A step of the volume buttons.
const remoteVolumeStep = 5.0;

/// What the player of a device does.
@immutable
class RemoteState {
  const RemoteState({
    required this.profile,
    required this.title,
    this.subtitle,
    this.posterUrl,
    required this.positionMs,
    this.durationMs = 0,
    required this.playing,
    this.rate = 1,
    this.volume = 100,
    this.pad = true,
    this.next = false,
  });

  /// The profile that watches: other profiles of the family do not show it.
  final String profile;

  /// The movie, or the show of an episode.
  final String title;

  /// «С1 · Э2  Name» of an episode.
  final String? subtitle;

  /// `https` only: a path of that device's disk says nothing here.
  final String? posterUrl;

  final int positionMs;

  /// 0 if unknown.
  final int durationMs;
  final bool playing;
  final double rate;

  /// 0..100.
  final double volume;

  /// Arrows, OK and Home work there (an Apple TV app cannot move its focus
  /// on a command).
  final bool pad;

  /// [RemoteButton.next] works: there is a next episode (EXT-002).
  final bool next;

  RemoteState copyWith({int? positionMs, bool? playing, double? volume}) =>
      RemoteState(
        profile: profile,
        title: title,
        subtitle: subtitle,
        posterUrl: posterUrl,
        positionMs: positionMs ?? this.positionMs,
        durationMs: durationMs,
        playing: playing ?? this.playing,
        rate: rate,
        volume: volume ?? this.volume,
        pad: pad,
        next: next,
      );

  /// The same, watched by [profile].
  RemoteState of(String profile) => RemoteState(
    profile: profile,
    title: title,
    subtitle: subtitle,
    posterUrl: posterUrl,
    positionMs: positionMs,
    durationMs: durationMs,
    playing: playing,
    rate: rate,
    volume: volume,
    pad: pad,
    next: next,
  );

  String encode() => jsonEncode({
    'v': 1,
    'profile': profile,
    'title': title,
    'subtitle': ?subtitle,
    'poster': ?posterUrl,
    'pos': positionMs,
    'dur': durationMs,
    'playing': playing,
    'rate': rate,
    'volume': volume.round(),
    if (!pad) 'pad': false,
    if (next) 'next': true,
  });

  /// Null for anything that is not a state.
  static RemoteState? decode(String raw) {
    final Object? j;
    try {
      j = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (j is! Map) return null;
    final title = j['title'], profile = j['profile'], pos = j['pos'];
    if (title is! String || profile is! String || pos is! num) return null;
    final poster = j['poster'], subtitle = j['subtitle'];
    num number(String key, num otherwise) =>
        j is Map && j[key] is num ? j[key] as num : otherwise;
    return RemoteState(
      profile: profile,
      title: title,
      subtitle: subtitle is String ? subtitle : null,
      posterUrl: poster is String && poster.startsWith('https://')
          ? poster
          : null,
      positionMs: pos.toInt(),
      durationMs: number('dur', 0).toInt(),
      playing: j['playing'] == true,
      rate: number('rate', 1).toDouble().clamp(.1, 10),
      volume: number('volume', 100).toDouble().clamp(0, 100),
      pad: j['pad'] != false,
      next: j['next'] == true,
    );
  }
}

/// What a button of the remote does.
enum RemoteButton {
  play,
  pause,
  up,
  down,
  left,
  right,
  ok,
  back,

  /// OK and Back held, as one message: a release lost on the way would
  /// leave the key down (BUG-257). A version that does not know them does
  /// nothing.
  okHold,
  backHold,
  home,
  volumeUp,
  volumeDown,

  /// To [RemoteCommand.ms] of the title.
  seek,

  /// By [RemoteCommand.ms], back when negative.
  skip,

  /// The next episode ([RemoteState.next]).
  next,

  /// Play here what [RemoteCommand.from] plays, from its place (EXT-002).
  take,
}

@immutable
class RemoteCommand {
  const RemoteCommand(
    this.button, {
    this.ms = 0,
    this.from,
    this.profile,
    this.id,
  });

  final RemoteButton button;
  final int ms;

  /// The device whose title [RemoteButton.take] moves.
  final String? from;

  /// The profile of the remote: a device does what its own profile says.
  final String? profile;

  /// The same key sent again has the same [id] and is done once.
  final String? id;

  RemoteCommand by(String profile, {String? id}) =>
      RemoteCommand(button, ms: ms, from: from, profile: profile, id: id);

  String encode() => jsonEncode({
    'v': 1,
    'profile': ?profile,
    'id': ?id,
    'do': button.name,
    if (button == RemoteButton.seek || button == RemoteButton.skip) 'ms': ms,
    'from': ?from,
  });

  /// Null for a command this version does not know.
  static RemoteCommand? decode(String raw) {
    final Object? j;
    try {
      j = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (j is! Map) return null;
    final button = RemoteButton.values
        .where((b) => b.name == (j as Map)['do'])
        .firstOrNull;
    if (button == null) return null;
    final ms = j['ms'];
    final needsMs = button == RemoteButton.seek || button == RemoteButton.skip;
    if (needsMs && ms is! num) return null;
    final profile = j['profile'], id = j['id'], from = j['from'];
    if (button == RemoteButton.take && from is! String) return null;
    return RemoteCommand(
      button,
      ms: ms is num ? ms.toInt() : 0,
      from: from is String ? from : null,
      profile: profile is String ? profile : null,
      id: id is String ? id : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is RemoteCommand &&
      other.button == button &&
      other.ms == ms &&
      other.from == from;

  @override
  int get hashCode => Object.hash(button, ms, from);

  @override
  String toString() => 'RemoteCommand(${button.name}, $ms)';
}
