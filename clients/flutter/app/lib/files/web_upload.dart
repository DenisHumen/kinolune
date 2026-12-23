// SPDX-License-Identifier: MPL-2.0
//
// UI-039 (ADR-0117): «Загрузить с компьютера». While the screen is open the
// app serves one page in the home network: `http://<phone>:<port>/u/<code>`
// with a one-time code (in the QR code on the screen). A browser on a
// computer picks files there; each one streams into a temporary file here
// and goes into the same upload queue as files picked on the phone
// (UI-035), so it lands in «Личное». Nothing else is served: no listing, no
// reading, no other paths; a wrong code gets 404 and after
// [WebUploadServer.maxWrongCodes] of them the server stops by itself.

import 'dart:async';
import 'dart:io';
import 'dart:math';

/// One file the browser sent: a temporary copy and the name it had.
typedef WebUploadReceived = void Function(String path, String name);

/// The page server of «Загрузить с компьютера».
class WebUploadServer {
  WebUploadServer({
    required this.tempDir,
    required this.onFile,
    this.maxBytes = 64 * 1024 * 1024 * 1024,
    required this.pageTitle,
    required this.pageChoose,
    required this.pageHint,
    required this.pageSent,
    required this.pageFailed,
    Random? random,
  }) : code = _newCode(random ?? Random.secure());

  /// Where the received files are written until the upload queue takes them.
  final String tempDir;
  final WebUploadReceived onFile;

  /// The largest file taken (64 GiB by default: a whole film).
  final int maxBytes;

  /// Texts of the page, from the app's l10n (the app's language).
  final String pageTitle;
  final String pageChoose;
  final String pageHint;
  final String pageSent;
  final String pageFailed;

  /// The one-time code in the address.
  final String code;

  /// Wrong codes before the server stops (someone is guessing).
  static const maxWrongCodes = 20;

  HttpServer? _server;
  var _wrong = 0;
  final _stopped = Completer<void>();

  /// Completes when the server stopped (closed or too many wrong codes).
  Future<void> get stopped => _stopped.future;

  bool get running => _server != null;

  int? get port => _server?.port;

  /// The page's path.
  String get path => '/u/$code';

  static const _alphabet = 'abcdefghjkmnpqrstuvwxyz23456789';

  static String _newCode(Random r) =>
      List.generate(10, (_) => _alphabet[r.nextInt(_alphabet.length)]).join();

  /// Starts listening on [address] (every IPv4 interface by default).
  Future<void> start({Object? address, int port = 0}) async {
    if (_server != null) return;
    final server = await HttpServer.bind(
      address ?? InternetAddress.anyIPv4,
      port,
    );
    server.autoCompress = false;
    _server = server;
    server.listen(
      (request) => unawaited(_handle(request)),
      onDone: _finish,
      onError: (_) => _finish(),
    );
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    try {
      final segments = request.uri.pathSegments;
      final ok =
          segments.length >= 2 && segments[0] == 'u' && segments[1] == code;
      if (!ok) {
        _wrong++;
        await _drain(request);
        res.statusCode = HttpStatus.notFound;
        await res.close();
        if (_wrong >= maxWrongCodes) unawaited(stop());
        return;
      }
      if (request.method == 'GET' && segments.length == 2) {
        res.headers
          ..contentType = ContentType.html
          ..set('Cache-Control', 'no-store')
          ..set('X-Content-Type-Options', 'nosniff')
          ..set('Referrer-Policy', 'no-referrer')
          ..set(
            'Content-Security-Policy',
            "default-src 'none'; script-src 'unsafe-inline'; "
                "style-src 'unsafe-inline'; connect-src 'self'",
          );
        res.write(_page());
        await res.close();
        return;
      }
      if (request.method == 'POST' &&
          segments.length == 3 &&
          segments[2] == 'file') {
        await _receive(request);
        return;
      }
      await _drain(request);
      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _receive(HttpRequest request) async {
    final res = request.response;
    final name = safeUploadName(request.uri.queryParameters['name'] ?? '');
    final declared = request.contentLength;
    if (name == null) {
      await _drain(request);
      res.statusCode = HttpStatus.badRequest;
      await res.close();
      return;
    }
    if (declared > maxBytes) {
      await _drain(request);
      res.statusCode = HttpStatus.requestEntityTooLarge;
      await res.close();
      return;
    }
    Directory(tempDir).createSync(recursive: true);
    final file = File(
      '$tempDir/${DateTime.now().microsecondsSinceEpoch}-$name',
    );
    // Every chunk is written before the next one is read: a film that comes
    // faster than the disk takes it does not pile up in memory (BUG-224).
    final sink = await file.open(mode: FileMode.write);
    var written = 0;
    var tooLarge = false;
    try {
      await for (final chunk in request) {
        written += chunk.length;
        if (written > maxBytes) {
          tooLarge = true;
          break;
        }
        await sink.writeFrom(chunk);
      }
      await sink.close();
    } catch (_) {
      await sink.close();
      if (file.existsSync()) file.deleteSync();
      rethrow;
    }
    if (tooLarge || (declared >= 0 && written != declared)) {
      if (file.existsSync()) file.deleteSync();
      res.statusCode = tooLarge
          ? HttpStatus.requestEntityTooLarge
          : HttpStatus.badRequest;
      await res.close();
      return;
    }
    onFile(file.path, name);
    res.statusCode = HttpStatus.ok;
    await res.close();
  }

  static Future<void> _drain(HttpRequest request) async {
    try {
      await request.drain<void>();
    } catch (_) {}
  }

  /// Stops serving; the page stops working.
  Future<void> stop() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
    _finish();
  }

  void _finish() {
    _server = null;
    if (!_stopped.isCompleted) _stopped.complete();
  }

  String _page() {
    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');
    return _template
        .replaceAll('{{TITLE}}', esc(pageTitle))
        .replaceAll('{{CHOOSE}}', esc(pageChoose))
        .replaceAll('{{HINT}}', esc(pageHint))
        .replaceAll('{{SENT}}', esc(pageSent))
        .replaceAll('{{FAILED}}', esc(pageFailed));
  }
}

/// The file name a browser sent, reduced to a plain name: no folders, no
/// control characters, not hidden, at most 200 characters; null when
/// nothing usable is left.
String? safeUploadName(String raw) {
  var name = raw.replaceAll('\\', '/').split('/').last;
  name = name.replaceAll(RegExp(r'[\x00-\x1f\x7f:*?"<>|]'), '').trim();
  while (name.startsWith('.')) {
    name = name.substring(1);
  }
  if (name.length > 200) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 10 ? name.substring(dot) : '';
    name = name.substring(0, 200 - ext.length) + ext;
  }
  return name.isEmpty ? null : name;
}

/// The address a computer in the home network opens: the first private
/// IPv4 of this device; null without one (no Wi-Fi).
Future<String?> webUploadHost() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    for (final i in interfaces) {
      for (final a in i.addresses) {
        final b = a.rawAddress;
        final private =
            b[0] == 10 ||
            (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
            (b[0] == 192 && b[1] == 168);
        if (private && !a.isLoopback) return a.address;
      }
    }
  } catch (_) {}
  return null;
}

// The page: no external files; each file is one POST of its bytes. Colours
// of the Onyx palette (BUG-224).
const _template = r'''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="dark">
<title>{{TITLE}}</title>
<style>
*{box-sizing:border-box}
body{font:16px/1.4 system-ui,sans-serif;background:#08080a;color:#f4f4f5;margin:0;min-height:100vh;padding:48px 20px;-webkit-font-smoothing:antialiased}
main{max-width:560px;margin:0 auto}
h1{font-size:28px;font-weight:600;letter-spacing:-.02em;margin:0 0 24px;overflow-wrap:anywhere}
#drop{display:flex;flex-direction:column;align-items:center;gap:12px;padding:56px 20px;background:#141416;border:1px solid #f4f4f51f;border-radius:20px;transition:background-color .15s,border-color .15s}
.over #drop{background:#1f1f21;border-color:#f4f4f5}
label{display:block;padding:12px 24px;border-radius:24px;background:#f4f4f5;color:#08080a;font-weight:600;cursor:pointer}
label:active{opacity:.8}
label:focus-within{outline:2px solid #f4f4f5;outline-offset:3px}
input{position:absolute;width:1px;height:1px;opacity:0}
#drop span{color:#96969c}
ul{list-style:none;margin:24px 0 0;padding:0}
li{display:grid;grid-template-columns:1fr auto;gap:8px 16px;padding:12px 0;border-bottom:1px solid #f4f4f51f}
li b{font-weight:400;overflow-wrap:anywhere}
li i{font-style:normal;color:#96969c;font-variant-numeric:tabular-nums}
li.err i{color:#e07a7a}
progress{grid-column:1/-1;width:100%;height:4px;appearance:none;-webkit-appearance:none;border:0;border-radius:2px;overflow:hidden;background:#f4f4f53d}
progress::-webkit-progress-bar{background:#f4f4f53d}
progress::-webkit-progress-value{background:#f4f4f5}
progress::-moz-progress-bar{background:#f4f4f5}
</style></head><body><main>
<h1>{{TITLE}}</h1>
<div id="drop"><label>{{CHOOSE}}<input id="f" type="file" multiple></label><span>{{HINT}}</span></div>
<ul id="list" aria-live="polite"></ul>
</main><script>
(function () {
  var list = document.getElementById('list'), input = document.getElementById('f');
  var queue = [], busy = false, depth = 0;
  function add(files) {
    Array.prototype.forEach.call(files, function (file) {
      var row = document.createElement('li'), name = document.createElement('b');
      var state = document.createElement('i'), bar = document.createElement('progress');
      name.textContent = file.name;
      bar.max = 1;
      bar.value = 0;
      row.append(name, state, bar);
      list.appendChild(row);
      queue.push({ file: file, row: row, state: state, bar: bar });
    });
    next();
  }
  function next() {
    if (busy || !queue.length) return;
    busy = true;
    var job = queue.shift(), x = new XMLHttpRequest();
    function done(ok) {
      job.state.textContent = ok ? '{{SENT}}' : '{{FAILED}}';
      job.row.className = ok ? 'ok' : 'err';
      job.bar.remove();
      busy = false;
      next();
    }
    x.upload.onprogress = function (e) {
      if (!e.lengthComputable || !e.total) return;
      job.bar.value = e.loaded / e.total;
      job.state.textContent = Math.floor(100 * e.loaded / e.total) + ' %';
    };
    x.onload = function () { done(x.status === 200); };
    x.onerror = x.onabort = function () { done(false); };
    x.open('POST', location.pathname.replace(/\/$/, '') + '/file?name=' +
      encodeURIComponent(job.file.name));
    x.send(job.file);
  }
  input.addEventListener('change', function () { add(input.files); input.value = ''; });
  addEventListener('dragenter', function (e) { e.preventDefault(); depth++; document.body.className = 'over'; });
  addEventListener('dragover', function (e) { e.preventDefault(); });
  addEventListener('dragleave', function () { if (--depth <= 0) { depth = 0; document.body.className = ''; } });
  addEventListener('drop', function (e) {
    e.preventDefault();
    depth = 0;
    document.body.className = '';
    add(e.dataTransfer.files);
  });
  addEventListener('beforeunload', function (e) { if (busy) e.preventDefault(); });
})();
</script></body></html>''';
