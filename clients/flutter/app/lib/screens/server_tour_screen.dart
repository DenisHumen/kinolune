// SPDX-License-Identifier: MPL-2.0
//
// «Films on another computer?» (UI-058): from «nothing found» to the first
// film without a question. First where the films are, then three to five
// steps with one thought each (server_tour.dart), and at the end the app
// looks for what was set up and adds it. It listens from the first page on:
// what shows up earlier is offered at once, nobody has to read to the end.
//
// A command belongs to another computer. A phone sends itself the address of
// the page that has it, a TV shows a QR code and large words, a computer
// copies it. A server is set up by its own page (server_setup_screen.dart).

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/share_text.dart';
import '../profiles/profile_flows.dart' show ensureSourcesAllowed;
import '../services/app_services.dart';
import '../services/external_links.dart';
import '../sources/discovery.dart';
import '../sources/server_tour.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/closed_folder_help.dart' show TerminalCommand;
import '../widgets/copied.dart';
import '../widgets/device_art.dart' show PathState;
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/k_panel.dart';
import '../widgets/k_waiting.dart';
import '../widgets/qr_code.dart';
import '../widgets/stage_page.dart';
import '../widgets/thing_row.dart';
import '../widgets/tour_picture.dart';
import '../branding.dart';
import 'add_source_dialog.dart';
import 'server_setup_screen.dart' show FoundKinoluneServers;

/// Opens the tour. True when a server was set up in it and the person went
/// on to the library.
Future<bool> openServerTour(BuildContext context) async {
  // BUG-337: a restricted profile needs the parent PIN for this.
  if (!await ensureSourcesAllowed(context) || !context.mounted) return false;
  return await Navigator.of(context).push<bool>(
        MaterialPageRoute(builder: (_) => const ServerTourScreen()),
      ) ??
      false;
}

class ServerTourScreen extends StatefulWidget {
  const ServerTourScreen({super.key});

  @override
  State<ServerTourScreen> createState() => _ServerTourScreenState();
}

class _ServerTourScreenState extends State<ServerTourScreen> {
  TourWay? _way;

  /// Among [TourWay.steps]; their number means the last page, «Check».
  int _step = 0;

  StreamSubscription<List<DiscoveredSource>>? _sourcesSub;
  StreamSubscription<List<DiscoveredServer>>? _serversSub;
  List<DiscoveredSource> _sources = const [];
  List<DiscoveredServer> _servers = const [];

  /// A new number is a new search, also in [FoundKinoluneServers].
  int _search = 0;
  Timer? _patience;
  bool _quiet = false;

  /// [foundSourceId] of the one on its way in.
  String? _adding;

  /// What there was before: anything else came from here.
  late final Set<String> _before = {
    for (final s in Services.read(context).managedSources) s.id,
  };

  /// The main action of every page: the remote stays on it from step to step.
  final _main = FocusNode(debugLabel: 'tour-main');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _before;
    if (_sourcesSub == null) _listen();
  }

  void _listen() {
    unawaited(_sourcesSub?.cancel());
    unawaited(_serversSub?.cancel());
    final services = Services.read(context);
    if (!services.discovery.supported) return;
    _sourcesSub = services.discovery.watch().listen((list) {
      if (mounted) setState(() => _sources = list);
    }, onError: (Object _) {});
    _serversSub = services.discovery.watchServers().listen((list) {
      if (mounted) setState(() => _servers = list);
    }, onError: (Object _) {});
  }

  void _wait() {
    _patience?.cancel();
    _quiet = false;
    _patience = Timer(kSearchPatience, () {
      if (mounted) setState(() => _quiet = true);
    });
  }

  void _again() => setState(() {
    _search++;
    _listen();
    _wait();
  });

  void _goTo(int step) => setState(() {
    _step = step;
    if (step == _way!.steps(context.l10n).length) _wait();
  });

  void _back() {
    if (_step > 0) return _goTo(_step - 1);
    setState(() => _way = null);
  }

  @override
  void dispose() {
    _patience?.cancel();
    unawaited(_sourcesSub?.cancel());
    unawaited(_serversSub?.cancel());
    _main.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- found

  List<DiscoveredSource> _foundFor(TourWay way) => [
    for (final d in _sources)
      if (way.kinds.contains(d.type) &&
          sourceKindBadge(context.l10n, Services.read(context), d.type) == null)
        d,
  ];

  bool _isMine(DiscoveredSource d) {
    final hosts = {d.host, Uri.tryParse(d.url ?? '')?.host};
    return Services.read(context).managedSources.any(
      (m) => m.type == d.type && hosts.contains(Uri.tryParse(m.address)?.host),
    );
  }

  /// Servers of ours that are not connected yet, as [FoundKinoluneServers]
  /// shows them.
  List<DiscoveredServer> get _newServers {
    final services = Services.read(context);
    if (services.serverSetup == null || services.kinolune == null) {
      return const [];
    }
    return [
      for (final s in _servers)
        if (s.needsSetup ||
            !services.managedSources.any(
              (m) =>
                  m.type == SourceType.kinolune &&
                  (m.address.contains(s.address) ||
                      s.fingerprint != null && m.tlsPin == s.fingerprint),
            ))
          s,
    ];
  }

  ManagedSource? get _added =>
      Services.of(context).managedSources
          .where((s) => !_before.contains(s.id))
          .firstOrNull;

  Future<void> _add(DiscoveredSource d) async {
    if (_adding != null) return;
    setState(() => _adding = foundSourceId(d));
    try {
      await addDiscoveredSource(context, d);
    } finally {
      if (mounted) setState(() => _adding = null);
    }
  }

  // ---------------------------------------------------------------- pages

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final way = _way;
    final steps = way?.steps(l) ?? const <TourStep>[];
    return PopScope(
      canPop: way == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: way == null
          ? _ways(l)
          : _step < steps.length
          ? _stepPage(l, way, steps)
          : _check(l, way, steps.length),
    );
  }

  Widget _ways(AppLocalizations l) => StagePage(
    place: 'tour',
    name: l.tourEntry,
    art: const TourPath(box: false, state: PathState.idle),
    title: l.tourTitle,
    lead: l.tourLead,
    children: [
      for (final w in TourWay.values)
        ThingRow(
          key: ValueKey('tour-way-${w.name}'),
          picture: ThingPicture(
            icon: switch (w) {
              TourWay.windows => Icons.desktop_windows_outlined,
              TourWay.mac => Icons.laptop_mac_rounded,
              TourWay.nas => Icons.storage_rounded,
              TourWay.linux => Icons.terminal_rounded,
              TourWay.os => Icons.album_outlined,
              TourWay.server => Icons.dns_outlined,
            },
          ),
          title: w.title(l),
          detail: w.detail(l),
          trailing: const RowChevron(),
          onTap: () => setState(() {
            _way = w;
            _step = 0;
          }),
        ),
    ],
  );

  String _count(AppLocalizations l, int steps) =>
      l.onboardingStep(_step + 1, steps + 1);

  Widget _stepPage(AppLocalizations l, TourWay way, List<TourStep> steps) {
    final step = steps[_step];
    final at = _step;
    final last = at == steps.length - 1;
    return StagePage(
      place: 'tour',
      scrollKey: ValueKey('tour-${way.name}-$at'),
      name: way.title(l),
      step: _count(l, steps.length),
      stepKey: const ValueKey('tour-step'),
      art: TourPicture(step.picture),
      title: step.title,
      lead: step.text,
      main: FormAction(
        key: const ValueKey('tour-next'),
        focusNode: _main,
        autofocus: !KDensity.of(context).isPhone,
        icon: last ? Icons.search_rounded : Icons.arrow_forward_rounded,
        label: last ? l.tourCheck : l.onboardingNext,
        onPressed: () => _goTo(at + 1),
      ),
      children: [
        if (_early(way) case final name?)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ThingRow(
              key: const ValueKey('tour-found-early'),
              picture: const ThingPicture(icon: Icons.check_rounded),
              title: l.tourFoundEarly(name),
              detail: l.tourFoundEarlyHint,
              trailing: const RowChevron(),
              onTap: () => _goTo(steps.length),
            ),
          ),
        if (step.errand case final errand?) _Errand(errand),
        _help(l, way, [FormNote(step.help)], place: '$at'),
      ],
    );
  }

  /// The name of what can be added already.
  String? _early(TourWay way) =>
      _newServers.firstOrNull?.name ??
      _foundFor(way).where((d) => !_isMine(d)).firstOrNull?.name;

  Widget _help(
    AppLocalizations l,
    TourWay way,
    List<Widget> answers, {
    required String place,
    bool open = false,
  }) {
    final more = way.more(Localizations.localeOf(context).languageCode);
    return FormMore(
      rowKey: ValueKey('tour-help-${way.name}-$place'),
      title: l.tourHelp,
      open: open,
      children: [
        ...answers,
        // A TV opens no pages: the steps that need one have a QR code.
        if (!KDensity.of(context).isTv)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: KButton(
              key: const ValueKey('tour-more'),
              icon: Icons.open_in_new_rounded,
              label: l.tourMore,
              onPressed: () => unawaited(openExternalLink(more)),
            ),
          ),
      ],
    );
  }

  Widget _check(AppLocalizations l, TourWay way, int steps) {
    final added = _added;
    if (added != null) return _done(l, way, added);
    final found = _foundFor(way);
    final fresh = found.where((d) => !_isMine(d)).toList();
    final servers = _newServers;
    final any = fresh.isNotEmpty || servers.isNotEmpty;
    final quiet = _quiet || !Services.of(context).discovery.supported;
    // One thing to add: that is the white button. Several: each has its row.
    final one = servers.isEmpty && fresh.length == 1 ? fresh.single : null;
    return StagePage(
      place: 'tour',
      scrollKey: ValueKey('tour-${way.name}-check'),
      name: way.title(l),
      step: _count(l, steps),
      stepKey: const ValueKey('tour-step'),
      art: TourPath(
        box: way != TourWay.windows && way != TourWay.mac,
        state: any
            ? PathState.open
            : quiet
            ? PathState.idle
            : PathState.busy,
      ),
      title: any
          ? l.tourCheckFound
          : quiet
          ? l.tourCheckNone
          : l.onboardingFindSearching,
      lead: any || !quiet ? way.signIn(l) : l.tourCheckNoneText,
      main: one != null
          ? FormAction(
              key: const ValueKey('tour-add'),
              focusNode: _main,
              icon: Icons.add_rounded,
              label: l.tourAdd(one.name),
              busy: _adding != null,
              onPressed: () => unawaited(_add(one)),
            )
          : any
          ? null
          : FormAction(
              key: const ValueKey('tour-again'),
              focusNode: _main,
              icon: Icons.refresh_rounded,
              label: l.tourCheckAgain,
              onPressed: _again,
            ),
      other: KButton(
        key: const ValueKey('tour-address'),
        icon: Icons.link_rounded,
        label: l.onboardingFindAddress,
        tall: !KDensity.of(context).isPhone,
        expand: KDensity.of(context).isCompact(context),
        onPressed: () =>
            unawaited(showAddSourceDialog(context, type: way.byHand)),
      ),
      children: [
        FoundKinoluneServers(
          key: ValueKey('tour-servers-$_search'),
          main: true,
          onSetUp: () => Navigator.of(context).pop(true),
        ),
        for (final d in found)
          ThingRow(
            key: ValueKey('tour-found-${foundSourceId(d)}'),
            picture: ThingPicture(
              sign: SourceTypeIcon(d.type),
              busy: _adding == foundSourceId(d),
            ),
            title: d.name,
            detail: [
              sourceTypeLabel(l, d.type),
              d.host,
              if (_isMine(d)) l.onboardingFindAdded,
            ].join(' · '),
            enabled: _adding == null,
            trailing: const RowChevron(),
            onTap: () => unawaited(_add(d)),
          ),
        if (!any && !quiet)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 18),
            child: Center(child: KWaiting(key: ValueKey('tour-wait'))),
          ),
        if (way == TourWay.os) ...[
          // The system and its server have one owner (DIST-048), and the
          // films are added on the page of the system.
          FormNote(l.tourOsSignIn, icon: Icons.person_outline_rounded),
          FormNote(l.tourOsMedia, icon: Icons.movie_outlined),
        ],
        _help(
          l,
          way,
          [
            FormNote(l.tourHintNetwork, icon: Icons.wifi_rounded),
            FormNote(l.tourHintOn, icon: Icons.power_settings_new_rounded),
            if (way == TourWay.windows)
              FormNote(l.tourWindows2Help, icon: Icons.shield_outlined),
            if (defaultTargetPlatform == TargetPlatform.iOS ||
                defaultTargetPlatform == TargetPlatform.macOS)
              FormNote(
                l.findDevicesNetworkApple,
                icon: Icons.privacy_tip_outlined,
              ),
            if (way == TourWay.linux) FormNote(l.tourLinux4Help),
            // An image from before one sign-in still asks.
            if (way == TourWay.os)
              TerminalCommand(
                name: 'tour-os-code',
                words: l.tourOsCode,
                command: kOsSetupCodeCommand,
              ),
          ],
          place: 'check',
          open: quiet && !any,
        ),
      ],
    );
  }

  Widget _done(AppLocalizations l, TourWay way, ManagedSource added) =>
      StagePage(
        place: 'tour',
        scrollKey: const ValueKey('tour-done-page'),
        name: way.title(l),
        art: TourPath(
          box: way != TourWay.windows && way != TourWay.mac,
          state: PathState.open,
        ),
        title: l.tourDoneTitle,
        lead: l.tourDoneText,
        main: FormAction(
          key: const ValueKey('tour-done'),
          focusNode: _main,
          autofocus: !KDensity.of(context).isPhone,
          icon: Icons.check_rounded,
          label: l.commonDone,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        children: [
          ThingRow(
            picture: ThingPicture(sign: SourceTypeIcon(added.type)),
            title: added.name,
            detail: sourceTypeLabel(l, added.type),
            trailing: const Icon(Icons.check_rounded),
          ),
        ],
      );
}

/// What belongs to the other computer: the command, or the image of the
/// system.
class _Errand extends StatelessWidget {
  const _Errand(this.errand);

  final TourErrand errand;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final language = Localizations.localeOf(context).languageCode;
    final command = errand == TourErrand.command;
    final url = command ? tourServerUrl : tourOsUrl(language);
    final address = addressToType(url);
    return Padding(
      // A row of its own follows the folds of the command.
      padding: EdgeInsets.only(bottom: command ? 0 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (d.isTv)
            _ForTv(url: url, address: address, command: command)
          else if (!d.isDesktop)
            _ForPhone(url: url, address: address)
          else if (command) ...[
            const _CommandPlate(),
            const SizedBox(height: 10),
            FormNote(l.tourElsewhere(address), gap: 0),
          ] else
            KButton(
              key: const ValueKey('tour-download-os'),
              icon: Icons.download_rounded,
              label: l.tourDownloadOs,
              expand: true,
              onPressed: () => unawaited(openExternalLink(url)),
            ),
          if (command) ...[
            const SizedBox(height: 8),
            if (!d.isTv && !d.isDesktop)
              FormMore(
                rowKey: const ValueKey('tour-show-command'),
                title: l.tourShowCommand,
                children: const [_CommandPlate()],
              ),
            FormMore(
              rowKey: const ValueKey('tour-no-docker'),
              title: l.tourNoDocker,
              children: [
                TerminalCommand(
                  name: 'tour-command-service',
                  words: l.tourNoDockerText,
                  command: kServerInstallServiceCommand,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// The command with its button.
class _CommandPlate extends StatelessWidget {
  const _CommandPlate();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return KPanel(
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            kServerInstallCommand,
            key: const ValueKey('tour-command'),
            textDirection: TextDirection.ltr,
            style: (d.isTv ? theme.titleMedium : theme.bodyMedium)?.copyWith(
              fontFamily: 'monospace',
              height: 1.45,
            ),
          ),
          if (!d.isTv) ...[
            const SizedBox(height: 12),
            Copied(
              text: kServerInstallCommand,
              said: l.serverFolderCommandCopied,
              builder: (context, copy, copied) => KButton(
                key: const ValueKey('tour-copy'),
                expand: true,
                icon: copied ? Icons.check_rounded : Icons.copy_rounded,
                label: copied
                    ? l.serverFolderCommandCopied
                    : l.serverFolderCommandCopy,
                onPressed: copy,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A phone sends itself the address, not the command: the page has it ready
/// to copy.
class _ForPhone extends StatelessWidget {
  const _ForPhone({required this.url, required this.address});

  final Uri url;
  final String address;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return KPanel(
      borderRadius: BorderRadius.circular(d.panelRadius),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.tourOpenThere, style: theme.bodyMedium),
          const SizedBox(height: 4),
          Text(
            address,
            key: const ValueKey('tour-page-address'),
            textDirection: TextDirection.ltr,
            style: theme.titleMedium,
          ),
          const SizedBox(height: 12),
          Copied(
            text: '$url',
            said: l.tourLinkCopied,
            builder: (context, copy, copied) => KButton(
              key: const ValueKey('tour-send'),
              expand: true,
              icon: copied ? Icons.check_rounded : Icons.send_rounded,
              label: copied ? l.tourLinkCopied : l.tourSend,
              onPressed: () async {
                if (!await shareText('$url')) copy();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Nothing is copied from a TV: the camera of a phone takes the page along.
class _ForTv extends StatelessWidget {
  const _ForTv({
    required this.url,
    required this.address,
    required this.command,
  });

  final Uri url;
  final String address;
  final bool command;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            QrCodeView(data: '$url', size: 132),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.tourScan, style: theme.bodyLarge),
                  const SizedBox(height: 6),
                  Text(
                    address,
                    key: const ValueKey('tour-page-address'),
                    textDirection: TextDirection.ltr,
                    style: theme.titleLarge,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (command) ...[const SizedBox(height: 14), const _CommandPlate()],
      ],
    );
  }
}
