// SPDX-License-Identifier: MPL-2.0
//
// Adding a Plex Media Server (NET-012, ADR-0131) the way Plex apps on TVs
// do: the form gets a code at once and shows it with plex.tv/link; the
// user enters it on a phone or computer where they are signed in, and no
// password is typed here. Then, only when there is a choice: who is
// watching (a Plex Home user, with their PIN when protected) and which
// server. A server found on the network (NET-010) is preselected. The
// core picks the connection that answers (local, then remote, then
// relay). Editing changes the name, or signs the source in again.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../sources/discovery.dart';
import 'jellyfin_source_form.dart' show jellyfinDeviceName;
import '../sources/plex_link.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import 'add_source_dialog.dart' show SourceErrorView;
import '../widgets/calm_error.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';
import '../theme/kinolune_theme.dart';

enum _Step { code, users, servers, connecting }

/// The add or edit form of a Plex source; pops the saved source.
class PlexSourceForm extends StatefulWidget {
  const PlexSourceForm({
    super.key,
    this.initial,
    this.discovered,
    this.onBack,
    this.pollInterval = const Duration(seconds: 2),
  });

  final ManagedSource? initial;

  /// A server found on the network (NET-010): preselected.
  final DiscoveredSource? discovered;
  final VoidCallback? onBack;

  /// How often the code is checked.
  final Duration pollInterval;

  @override
  State<PlexSourceForm> createState() => _PlexSourceFormState();
}

class _PlexSourceFormState extends State<PlexSourceForm> {
  final _name = TextEditingController();
  final _pin = TextEditingController();
  PlexLink? _link;
  PlexPin? _ticket;
  PlexSignInState? _state;
  Timer? _poll;
  bool _checking = false;
  bool _busy = false;
  bool _expired = false;
  bool _wrongPin = false;
  bool _relinking = false;
  _Step _step = _Step.code;
  String? _pinFor;
  String? _server;
  SourceException? _error;

  bool get _editing => widget.initial != null && !_relinking;

  /// Signed in again, but to a server that is not the one of the source.
  bool get _otherServer =>
      _relinking && _error?.code == SourceErrorCode.invalidSettings;

  @override
  void initState() {
    super.initState();
    if (widget.initial case final s?) _name.text = s.name;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final first = _link == null;
    _link = Services.read(context).plex;
    if (first && !_editing) unawaited(_start());
  }

  @override
  void dispose() {
    _stop();
    _name.dispose();
    _pin.dispose();
    super.dispose();
  }

  /// Ends the sign-in at the core (cancel, back, closing the dialog).
  void _stop() {
    _poll?.cancel();
    _poll = null;
    final t = _ticket;
    _ticket = null;
    if (t != null) _link?.cancel(t.handle);
  }

  void _fail(Object e) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = e is SourceException
          ? e
          : SourceException(SourceErrorCode.other, '$e');
    });
  }

  Future<void> _start() async {
    final link = _link;
    if (link == null) {
      _fail(const SourceException(SourceErrorCode.unsupported));
      return;
    }
    _stop();
    setState(() {
      _busy = true;
      _expired = false;
      _error = null;
      _state = null;
      _step = _Step.code;
    });
    try {
      final ticket = await link.start(
        deviceName: jellyfinDeviceName(),
        // Its own server is preselected for a source that signs in again.
        hint: widget.initial?.address ?? widget.discovered?.url,
      );
      if (!mounted) {
        link.cancel(ticket.handle);
        return;
      }
      setState(() {
        _ticket = ticket;
        _busy = false;
      });
      _poll = Timer.periodic(widget.pollInterval, (_) => _check(link));
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _check(PlexLink link) async {
    final t = _ticket;
    if (t == null || _checking) return;
    _checking = true;
    try {
      final s = await link.poll(t.handle);
      if (!mounted || !s.linked) return;
      _poll?.cancel();
      _poll = null;
      _show(s);
    } on SourceException catch (e) {
      // Left in the meantime, or the code can still be entered.
      if (!mounted || _ticket != t || e.passes) return;
      if (e.code == SourceErrorCode.pathNotFound) {
        // The code expired before it was entered.
        _poll?.cancel();
        _poll = null;
        _ticket = null;
        setState(() => _expired = true);
      } else {
        _stop();
        _fail(e);
      }
    } catch (e) {
      if (_ticket != t) return;
      _stop();
      _fail(e);
    } finally {
      _checking = false;
    }
  }

  /// Signs the source in again under its id (BUG-732).
  void _relink() {
    setState(() => _relinking = true);
    unawaited(_start());
  }

  /// The next step after the sign-in or a user switch; a single server is
  /// added without asking.
  void _show(PlexSignInState s, {bool userChosen = false}) {
    final suggested =
        s.servers.where((r) => r.suggested).firstOrNull ??
        s.servers.firstOrNull;
    setState(() {
      _state = s;
      _busy = false;
      _error = null;
      _server = suggested?.id;
      _step = s.users.isNotEmpty && !userChosen ? _Step.users : _Step.servers;
    });
    if (_step == _Step.servers && s.servers.length == 1) {
      unawaited(_finish());
    }
  }

  Future<void> _pickUser(PlexUser u) async {
    final t = _ticket;
    final link = _link;
    if (t == null || link == null) return;
    // A protected user (other than the owner, who is signed in already)
    // first asks for the PIN.
    if (u.protected && !u.admin && _pinFor != u.uuid) {
      setState(() {
        _pinFor = u.uuid;
        _wrongPin = false;
        _pin.clear();
      });
      return;
    }
    setState(() {
      _busy = true;
      _wrongPin = false;
      _error = null;
    });
    try {
      final pin = _pinFor == u.uuid ? _pin.text.trim() : null;
      final s = await link.switchUser(t.handle, u.uuid, pin: pin);
      if (!mounted) return;
      _pinFor = null;
      _show(s, userChosen: true);
    } on SourceException catch (e) {
      if (!mounted) return;
      if (e.code == SourceErrorCode.authFailed ||
          e.code == SourceErrorCode.permissionDenied) {
        setState(() {
          _busy = false;
          _wrongPin = true;
        });
      } else {
        _fail(e);
      }
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _finish() async {
    final t = _ticket;
    final link = _link;
    final server = _server;
    if (t == null || link == null || server == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _step = _Step.connecting;
    });
    try {
      final added = await link.finish(
        t.handle,
        server,
        sourceId: _relinking ? widget.initial?.id : null,
      );
      _ticket = null;
      if (!mounted) return;
      final services = Services.read(context);
      final saved = await services.addedMediaServer(added.source);
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      _fail(e);
      setState(() => _step = _Step.servers);
    }
  }

  Future<void> _save() async {
    final s = widget.initial!;
    final services = Services.read(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final name = _name.text.trim();
      final saved = await services.updateSource(
        s.id,
        SourceDraft(
          type: SourceType.plex,
          name: name.isEmpty ? s.name : name,
          address: s.address,
          username: s.username,
          scanIntoLibrary: s.scanIntoLibrary,
          autoScan: s.autoScan,
        ),
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      _fail(e);
    }
  }

  List<Widget> _codeStep(BuildContext context) {
    final l = context.l10n;
    final ticket = _ticket;
    if (_expired) {
      return [
        FormNote(
          l.sourcesPlexCodeExpired,
          key: const ValueKey('plex-expired'),
          icon: Icons.timer_off_outlined,
        ),
      ];
    }
    if (ticket == null) {
      return [if (_error == null) WaitingLine(l.sourcesPlexStarting)];
    }
    return [
      WaitingCode(
        codeKey: const ValueKey('plex-code'),
        code: ticket.code,
        how: l.sourcesPlexLinkHow(_linkLabel(ticket.linkUrl)),
        waiting: l.sourcesPlexWaiting,
      ),
    ];
  }

  Future<void> _openLink(String url) async {
    if (Uri.tryParse(url) case final link?) await openExternalLink(link);
  }

  /// `plex.tv/link` without the scheme: shorter to read off a TV.
  static String _linkLabel(String url) =>
      url.replaceFirst(RegExp('^https?://'), '');

  List<Widget> _usersStep(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final users = _state?.users ?? const <PlexUser>[];
    return [
      for (final (i, u) in users.indexed) ...[
        FormOutset(
          child: ThingRow(
            key: ValueKey('plex-user-${u.uuid}'),
            autofocus: d.isTv && i == 0,
            enabled: !_busy,
            picture: const ThingPicture(icon: Icons.person_outline_rounded),
            title: u.name,
            detail: u.admin
                ? l.sourcesPlexOwner
                : u.restricted
                ? l.sourcesPlexManaged
                : null,
            trailing: u.protected && !u.admin
                ? const Icon(Icons.lock_outline_rounded)
                : const RowChevron(),
            onTap: () => _pickUser(u),
          ),
        ),
        if (_pinFor == u.uuid)
          Padding(
            padding: const EdgeInsets.fromLTRB(58, 4, 0, 0),
            child: KField(
              fieldKey: const ValueKey('plex-pin'),
              label: l.sourcesPlexUserPin(u.name),
              controller: _pin,
              autofocus: true,
              secret: true,
              keyboardType: TextInputType.number,
              maxLength: 4,
              enabled: !_busy,
              error: _wrongPin ? l.sourcesPlexWrongPin : null,
              onSubmitted: (_) => _pickUser(u),
            ),
          ),
      ],
      const SizedBox(height: 10),
    ];
  }

  List<Widget> _serversStep(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final servers = _state?.servers ?? const <PlexServer>[];
    if (servers.isEmpty) {
      return [
        FormNote(
          l.sourcesPlexNoServers,
          key: const ValueKey('plex-no-servers'),
          icon: Icons.info_outline_rounded,
        ),
      ];
    }
    return [
      for (final s in servers)
        FormOutset(
          child: ThingRow(
            key: ValueKey('plex-server-${s.id}'),
            autofocus: d.isTv && s.id == _server,
            enabled: !_busy,
            selected: s.id == _server,
            picture: ThingPicture(icon: Icons.dns_outlined, waiting: !s.online),
            title: s.name,
            detail: [
              if (!s.owned) l.sourcesPlexServerShared,
              if (!s.online) l.sourcesPlexServerOffline,
              if (s.version.isNotEmpty) s.version,
            ].join(' · '),
            trailing: RowTick(on: s.id == _server),
            onTap: () => setState(() {
              _server = s.id;
              _error = null;
            }),
          ),
        ),
      const SizedBox(height: 10),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final Widget? action = _editing
        ? FormAction(
            key: const ValueKey('plex-save'),
            icon: Icons.check_rounded,
            busy: _busy,
            onPressed: _save,
            label: l.commonSave,
          )
        : switch (_step) {
            // BUG-732: the same sign-in would be refused again.
            _Step.servers when _otherServer => FormAction(
              key: const ValueKey('plex-new-code'),
              icon: Icons.refresh_rounded,
              busy: _busy,
              onPressed: _start,
              label: l.sourcesPlexNewCode,
            ),
            _Step.code when _expired || (_error != null && _ticket == null) =>
              FormAction(
                key: const ValueKey('plex-new-code'),
                icon: Icons.refresh_rounded,
                busy: _busy,
                onPressed: _start,
                label: l.sourcesPlexNewCode,
              ),
            // The page that asks for the code opens on this device too.
            _Step.code when _ticket != null && !KDensity.of(context).isTv =>
              FormAction(
                key: const ValueKey('plex-open'),
                icon: Icons.open_in_new_rounded,
                onPressed: () => _openLink(_ticket!.linkUrl),
                label: l.sourcesPlexOpen(_linkLabel(_ticket!.linkUrl)),
              ),
            _Step.users when _pinFor != null => FormAction(
              key: const ValueKey('plex-pin-continue'),
              icon: Icons.arrow_forward_rounded,
              busy: _busy,
              onPressed: () {
                final u = _state?.users
                    .where((u) => u.uuid == _pinFor)
                    .firstOrNull;
                if (u != null) _pickUser(u);
              },
              label: l.sourcesPlexContinue,
            ),
            _Step.servers when (_state?.servers.isNotEmpty ?? false) =>
              FormAction(
                key: const ValueKey('plex-add'),
                icon: _relinking ? Icons.login_rounded : Icons.add_rounded,
                busy: _busy,
                onPressed: _server == null ? null : _finish,
                label: _relinking ? l.nextcloudRelink : l.sourcesPlexAdd,
              ),
            _ => null,
          };
    return FormWindow(
      title: _editing
          ? l.sourcesEditTitle
          : switch (_step) {
              _Step.users => l.sourcesPlexWhoIsWatching,
              _Step.servers when _state?.servers.isNotEmpty ?? false =>
                l.sourcesPlexChooseServer,
              _ => sourceTypeLabel(l, SourceType.plex),
            },
      place: _step,
      // From the PIN to the people, from the servers to them; a new code only
      // after the way out.
      onBack: !_editing && _step == _Step.users && _pinFor != null
          ? () => setState(() {
              _pinFor = null;
              _wrongPin = false;
            })
          : !_editing &&
                _step == _Step.servers &&
                (_state?.users.isNotEmpty ?? false)
          ? () => setState(() {
              _error = null;
              _step = _Step.users;
            })
          : widget.onBack == null
          ? null
          : () {
              _stop();
              widget.onBack!();
            },
      locked: _step == _Step.connecting || _busy && _step != _Step.code,
      cancelKey: const ValueKey('plex-cancel'),
      onCancel: () {
        _stop();
        Navigator.pop(context);
      },
      main: action,
      children: [
        if (_editing) ...[
          KField(
            fieldKey: const ValueKey('plex-name'),
            label: l.addSourceDisplayName,
            controller: _name,
            onSubmitted: (_) => _busy ? null : _save(),
          ),
          if (_link != null) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('plex-relink'),
                onPressed: _busy ? null : _relink,
                icon: Icons.login_rounded,
                label: l.nextcloudRelink,
              ),
            ),
            const SizedBox(height: 10),
          ],
        ] else
          ...switch (_step) {
            _Step.code => _codeStep(context),
            _Step.users => _usersStep(context),
            _Step.servers => _serversStep(context),
            _Step.connecting => [WaitingLine(l.sourcesPlexConnecting)],
          },
        if (_error case final e?)
          FormTrouble(
            child: _otherServer
                ? CalmErrorText(
                    l.sourcesRelinkOtherServer,
                    textKey: const ValueKey('plex-other-server'),
                    style: Theme.of(context).textTheme.bodyMedium,
                  )
                : SourceErrorView(code: e.code, detail: e.detail),
          ),
        if (!_editing && _step == _Step.code)
          FormNote(l.sourcesPlexNote, icon: Icons.lock_outline_rounded),
      ],
    );
  }
}
