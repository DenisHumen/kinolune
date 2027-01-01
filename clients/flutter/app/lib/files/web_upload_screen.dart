// SPDX-License-Identifier: MPL-2.0
//
// UI-039: «Загрузить с компьютера». The screen keeps a [WebUploadServer]
// running while it is open and shows its address as a QR code and as text;
// every file a browser sends goes into the library's upload queue (the
// same queue as files picked here, UI-035) and is listed below. Leaving
// the screen stops the server: the page stops working.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaWaiting;
import 'package:pa_library/pa_library.dart' show PersonalLibrary;
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/qr_code.dart';
import '../widgets/thing_row.dart';
import '../widgets/waiting.dart';
import '../widgets/work_page.dart';
import 'file_list.dart' show fileIcon;
import 'files_controller.dart' show UploadRequest;
import 'personal_files.dart' show uploadToLibrary;
import 'web_upload.dart';

/// Opens «Загрузить с компьютера» for [library].
Future<void> openWebUpload(BuildContext context, PersonalLibrary library) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebUploadScreen(library: library),
      ),
    );

/// Hands the received files on; [uploadToLibrary] by default (tests: a
/// list).
typedef WebUploadSink = Future<void> Function(
  BuildContext context,
  PersonalLibrary library,
  List<UploadRequest> files,
);

class WebUploadScreen extends StatefulWidget {
  const WebUploadScreen({
    super.key,
    required this.library,
    this.sink,
    this.host,
    this.tempDir,
  });

  final PersonalLibrary library;
  final WebUploadSink? sink;

  /// This device's address in the home network; found when null.
  final Future<String?> Function()? host;

  /// Where received files wait; the app's temporary folder when null.
  final Future<String> Function()? tempDir;

  @override
  State<WebUploadScreen> createState() => _WebUploadScreenState();
}

class _WebUploadScreenState extends State<WebUploadScreen> {
  WebUploadServer? _server;
  String? _url;
  bool _noNetwork = false;

  /// Too many wrong codes closed the page.
  bool _shut = false;
  final _received = <String>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    final l = context.l10n;
    if (_noNetwork) setState(() => _noNetwork = false);
    final host = await (widget.host ?? webUploadHost)();
    if (!mounted) return;
    if (host == null) {
      setState(() => _noNetwork = true);
      return;
    }
    final dir =
        await (widget.tempDir ??
            () async => '${(await getTemporaryDirectory()).path}/web-upload')();
    if (!mounted) return;
    final server = WebUploadServer(
      tempDir: dir,
      onFile: _onFile,
      pageTitle: l.webUploadPageTitle(l.placeName(widget.library.name)),
      pageChoose: l.webUploadPageChoose,
      pageHint: l.webUploadPageHint,
      pageSent: l.webUploadPageSent,
      pageFailed: l.webUploadPageFailed,
    );
    try {
      await server.start();
    } catch (e) {
      debugPrint('Web upload: $e');
      if (mounted) setState(() => _noNetwork = true);
      return;
    }
    if (!mounted) {
      unawaited(server.stop());
      return;
    }
    // Too many wrong codes: the server stopped; the screen says so.
    unawaited(
      server.stopped.then((_) {
        if (mounted && identical(_server, server)) {
          setState(() {
            _url = null;
            _shut = true;
          });
        }
      }),
    );
    setState(() {
      _server = server;
      _url = 'http://$host:${server.port}${server.path}';
    });
  }

  void _onFile(String path, String name) {
    if (!mounted) return;
    setState(() => _received.insert(0, name));
    final sink = widget.sink ?? uploadToLibrary;
    unawaited(
      sink(context, widget.library, [
        UploadRequest(path, fileName: name, ownedCopy: true),
      ]),
    );
  }

  @override
  void dispose() {
    unawaited(_server?.stop());
    super.dispose();
  }

  Future<void> _again() async {
    setState(() => _shut = false);
    await _start();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final url = _url;
    Widget again() => KButton(
      key: const ValueKey('web-upload-again'),
      autofocus: d.isTv,
      icon: Icons.refresh_rounded,
      label: l.filesRetry,
      onPressed: _again,
    );
    return WorkPage(
      key: const ValueKey('web-upload'),
      title: l.webUploadTitle,
      measure: 700,
      slivers: [
        SliverList.list(
          children: [
            if (_noNetwork)
              WorkFailed(
                key: const ValueKey('web-upload-no-network'),
                icon: Icons.wifi_off_rounded,
                text: l.webUploadNoNetwork,
                action: again(),
              )
            else if (_shut)
              WorkFailed(
                key: const ValueKey('web-upload-stopped'),
                icon: Icons.link_off_rounded,
                text: l.webUploadStopped,
                action: again(),
              )
            else ...[
              Text(
                l.webUploadSteps,
                style: theme.bodyLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              if (url == null)
                const WaitingQr(size: 200)
              else
                Center(child: QrCodeView(data: url, size: 200)),
              const SizedBox(height: 16),
              Center(
                child: url == null
                    ? PaWaiting(
                        child: WaitingLine(
                          width: 220,
                          style: theme.titleMedium,
                        ),
                      )
                    : SelectableText(
                        url,
                        key: const ValueKey('web-upload-url'),
                        textAlign: TextAlign.center,
                        style: theme.titleMedium,
                      ),
              ),
              const SizedBox(height: 8),
              Text(
                l.webUploadPrivacy,
                style: rowDetailStyle(context),
                textAlign: TextAlign.center,
              ),
            ],
            if (_received.isNotEmpty) ...[
              RowsHeading(l.webUploadReceived, count: '${_received.length}'),
              for (final name in _received)
                ThingRow(
                  key: ValueKey('web-upload-file-$name'),
                  picture: ThingPicture(icon: fileIcon(name)),
                  title: name,
                  trailing: const RowTick(on: true),
                ),
            ],
          ],
        ),
      ],
    );
  }
}
