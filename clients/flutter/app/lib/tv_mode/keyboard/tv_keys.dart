// SPDX-License-Identifier: MPL-2.0
//
// The keys of the keyboard of the TV mode (DSN-070, docs/design/tv-mode.md
// 10.6, 12.5): three rows of letters, the digits, a row of what is done with
// them. Only what stands where; nothing here draws.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// What a field asks for.
enum TvKeysKind {
  text,

  /// A name to sign in with, an e-mail: Latin letters first.
  latin,

  /// The address of a server.
  address,
  password,

  /// A code, a port: a pad of digits.
  digits,
}

enum TvAlphabet {
  ru('РУС'), // l10n-ignore
  uk('УКР'), // l10n-ignore
  en('EN'); // l10n-ignore

  const TvAlphabet(this.sign);

  /// What the key of the language says.
  final String sign;
}

enum TvKeyDoes { type, shift, symbols, language, space, show, erase, done }

enum TvShift { off, once, lock }

@immutable
class TvKey {
  const TvKey.type(this.text, {this.width = 1}) : does = TvKeyDoes.type;
  const TvKey(this.does, {this.width = 1}) : text = '';

  final TvKeyDoes does;
  final String text;

  /// How many letters wide.
  final double width;
}

// l10n-ignore-start
const _letters = {
  TvAlphabet.ru: ['йцукенгшщзхъ', 'фывапролджэё', "ячсмитьбю-'."],
  TvAlphabet.uk: ['йцукенгшщзхї', 'фівапролджєґ', "ячсмитьбю-'."],
  TvAlphabet.en: ['qwertyuiop-_', "asdfghjkl:'&", 'zxcvbnm,.!?@'],
};
const _symbols = ['!?@#№\$%^&*+=', '()[]{}<>«»„“', '.,:;/\\|~`\'"_'];
// l10n-ignore-end

/// The letters of a row.
const tvKeysInRow = 12;

/// The rows of a keyboard for [kind].
List<List<TvKey>> tvKeyRows(
  TvKeysKind kind,
  TvAlphabet alphabet, {
  bool symbols = false,
}) {
  if (kind == TvKeysKind.digits) {
    return const [
      [TvKey.type('1'), TvKey.type('2'), TvKey.type('3')],
      [TvKey.type('4'), TvKey.type('5'), TvKey.type('6')],
      [TvKey.type('7'), TvKey.type('8'), TvKey.type('9')],
      [TvKey(TvKeyDoes.erase), TvKey.type('0'), TvKey(TvKeyDoes.done)],
    ];
  }
  return [
    for (final row in symbols ? _symbols : _letters[alphabet]!)
      [for (final c in row.split('')) TvKey.type(c)],
    [
      const TvKey(TvKeyDoes.shift),
      for (final c in '1234567890'.split('')) TvKey.type(c),
      const TvKey(TvKeyDoes.symbols),
    ],
    if (kind == TvKeysKind.address)
      const [
        TvKey.type('http://', width: 2),
        TvKey.type('.'),
        TvKey.type(':'),
        TvKey.type('/'),
        TvKey.type('192.168.', width: 2),
        TvKey(TvKeyDoes.language, width: 1),
        TvKey(TvKeyDoes.erase, width: 2),
        TvKey(TvKeyDoes.done, width: 2),
      ]
    else
      [
        const TvKey(TvKeyDoes.language, width: 2),
        TvKey(TvKeyDoes.space, width: kind == TvKeysKind.password ? 4 : 6),
        if (kind == TvKeysKind.password) const TvKey(TvKeyDoes.show, width: 2),
        const TvKey(TvKeyDoes.erase, width: 2),
        const TvKey(TvKeyDoes.done, width: 2),
      ],
  ];
}

/// Where each key stands and how large it is, points; the block is [size].
@immutable
class TvKeysPlan {
  TvKeysPlan(this.rows, {required double room, required bool low})
    : key = math.min(60, (room - (tvKeysInRow - 1) * gap) / tvKeysInRow),
      height = low ? 30 : 36;

  final List<List<TvKey>> rows;
  final double key, height;

  static const gap = 4.0;

  double widthOf(TvKey k) => k.width * key + (k.width - 1) * gap;

  double get width => rows
      .map((r) => r.fold(-gap, (w, k) => w + widthOf(k) + gap))
      .reduce(math.max);

  double get tall => rows.length * (height + gap) - gap;

  double left(int row, int at) =>
      rows[row].take(at).fold(0, (x, k) => x + widthOf(k) + gap);

  double centre(int row, int at) => left(row, at) + widthOf(rows[row][at]) / 2;

  /// The key of [row] that is nearest to [x].
  int nearest(int row, double x) {
    var best = 0;
    for (var i = 1; i < rows[row].length; i++) {
      if ((centre(row, i) - x).abs() < (centre(row, best) - x).abs()) best = i;
    }
    return best;
  }
}
