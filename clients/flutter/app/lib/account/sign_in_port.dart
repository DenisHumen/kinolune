// SPDX-License-Identifier: MPL-2.0
//
// SUB-052: a computer has no sign-in window of the system, so the page opens
// in the browser of the person and the answer comes back to a port of this
// computer (RFC 8252 §7.3). Nobody copies a code. Whoever else sits on that
// port gets a ticket and not the secret that goes with it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';

/// Opens a port for one sign-in; null when this computer gives none.
typedef OpenSignInPort = Future<SignInPort?> Function({String? language});

/// For this device; null where the system has a window of its own, or the
/// browser may be on another device.
OpenSignInPort? signInPortHere() =>
    !kIsWeb && (Platform.isWindows || Platform.isLinux)
    ? SignInPort.open
    : null;

class SignInPort {
  SignInPort._(this._server, this._l10n) {
    _server.listen(_answer, onError: (_) {});
  }

  static Future<SignInPort?> open({String? language}) async {
    try {
      return SignInPort._(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        _words(language),
      );
    } on SocketException catch (e) {
      debugPrint('Sign-in port: $e');
      return null;
    }
  }

  static AppLocalizations _words(String? language) {
    final locale = Locale(language ?? 'en');
    return lookupAppLocalizations(
      AppLocalizations.delegate.isSupported(locale)
          ? locale
          : const Locale('en'),
    );
  }

  final HttpServer _server;
  final AppLocalizations _l10n;
  final _link = Completer<Uri>();

  int get port => _server.port;

  /// The address the browser came with, `?ticket=…` or `?error=…`.
  Future<Uri> get link => _link.future;

  /// The page that is being written still gets there.
  Future<void> close() => _server.close();

  Future<void> _answer(HttpRequest request) async {
    final link = request.uri;
    final res = request.response;
    final query = link.queryParameters;
    final ours =
        request.method == 'GET' &&
        link.path == '/' &&
        request.headers.host == InternetAddress.loopbackIPv4.address &&
        (query.containsKey('ticket') || query.containsKey('error'));
    try {
      if (ours) {
        res.headers
          ..contentType = ContentType.html
          ..set('cache-control', 'no-store')
          ..set('referrer-policy', 'no-referrer')
          ..set(
            'content-security-policy',
            "default-src 'none'; style-src 'unsafe-inline'",
          );
        res.write(_page(query.containsKey('ticket')));
      } else {
        res.statusCode = HttpStatus.notFound;
      }
      await res.close();
    } on IOException catch (_) {
      // The browser left: what it brought counts.
    }
    if (ours && !_link.isCompleted) _link.complete(link);
  }

  String _page(bool signedIn) {
    String text(String s) => const HtmlEscape().convert(s);
    final title = signedIn ? _l10n.accountPortDone : _l10n.accountPortNotDone;
    return '<!doctype html><html lang="${_l10n.localeName}">' // l10n-ignore
        '<meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width">'
        '<title>${text(title)}</title>'
        '<style>body{margin:0;min-height:100vh;display:grid;'
        'place-content:center;text-align:center;background:#0b0c10;'
        'color:#f2f3f5;font:17px/1.5 system-ui,sans-serif;padding:24px}'
        'h1{font-size:28px;margin:0 0 8px}p{margin:0;color:#a6abb5}</style>'
        '<h1>${text(title)}</h1><p>${text(_l10n.accountPortBack)}</p></html>';
  }
}
