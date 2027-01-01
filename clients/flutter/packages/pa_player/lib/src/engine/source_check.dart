// SPDX-License-Identifier: MPL-2.0
import 'dart:async';
import 'dart:io';

import 'playback_error.dart';

/// What a source says when it is asked for the first byte of a file.
enum SourceAnswer {
  /// Nothing, or that it cannot reach the file's server.
  away,

  /// It answers, but does not give this file (gone, no access).
  refuses,

  /// The file is there.
  gives,
}

/// Asks the source of the network file at [uri] for one byte (BUG-417). mpv
/// says «Failed to recognize file format» also when the server went away
/// after the first lines of its answer: only the source knows better.
/// [end]: the last byte instead. Of a song that broke off the beginning may
/// still be in memory here; its end never came (BUG-803).
Future<SourceAnswer> askSource(
  String uri, {
  Duration timeout = const Duration(seconds: 8),
  bool end = false,
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    return await _ask(client, Uri.parse(uri), end).timeout(timeout);
  } on Object {
    return SourceAnswer.away;
  } finally {
    client.close(force: true);
  }
}

Future<SourceAnswer> _ask(HttpClient client, Uri uri, bool end) async {
  final request = await client.getUrl(uri);
  request.headers.set(HttpHeaders.rangeHeader, end ? 'bytes=-1' : 'bytes=0-0');
  final response = await request.close();
  final status = response.statusCode;
  if (status >= 500) return SourceAnswer.away;
  // An empty file has no first byte: it is there all the same.
  if (status == HttpStatus.requestedRangeNotSatisfiable) {
    return SourceAnswer.gives;
  }
  if (status >= 400) return SourceAnswer.refuses;
  if (response.contentLength == 0) return SourceAnswer.gives;
  await for (final part in response) {
    if (part.isNotEmpty) return SourceAnswer.gives;
  }
  return SourceAnswer.away;
}

/// Whether [error] of the file at [uri] may be the fault of its source, so
/// that the source is worth asking.
bool worthAsking(PlaybackError error, String? uri) {
  if (error.code != PlaybackErrorCode.unsupportedFormat &&
      error.code != PlaybackErrorCode.openFailed) {
    return false;
  }
  final u = uri == null ? null : Uri.tryParse(uri);
  return u != null &&
      (u.isScheme('http') || u.isScheme('https')) &&
      // The server is there and says no to the name (BUG-316).
      !serverHidesName(uri!);
}

/// [error] with the reason the source gave.
PlaybackError explained(PlaybackError error, SourceAnswer answer) =>
    switch (answer) {
      SourceAnswer.away => PlaybackError(
        PlaybackErrorCode.sourceAway,
        error.detail,
      ),
      SourceAnswer.refuses => PlaybackError(
        PlaybackErrorCode.openFailed,
        error.detail,
      ),
      SourceAnswer.gives => error,
    };
