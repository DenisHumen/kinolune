// SPDX-License-Identifier: MPL-2.0
//
// First run in three steps (UI-042, was UI-004's five):
// 1. hello and the interface language; a TV and a computer show the QR
//    code «Перенести настройки с телефона» (UI-046): a phone of the family
//    scans it and the device gets everything in one go. A phone has it
//    behind a button;
// 2. what Kinolune found on the network itself — NAS and shared folders,
//    Plex, Jellyfin, Emby, DLNA (NET-009/010/018) — as «Нашли: …» with a
//    one-tap «Добавить», plus «Папка на этом устройстве» and «Ввести
//    адрес» (the add flow of UI-005); no question about the content type
//    (ADR-0099); an added source is scanned at once and the home screen
//    fills while it runs. Nothing there yet: «Фильмы на другом
//    компьютере?» shows how to connect it (UI-058, server_tour_screen);
// 3. done — the scan, and pairing with another device (UI-019) if wanted.
// DSN-054: one glass moon is the lamp of all three. It stands beside the
// hello, looks round while the network is searched and has the first films
// come out from behind it at the end; between the steps it flies there.
// "Skip" ends it on any step. Shown on the first start while there are no
// sources; the library (empty home and grids, Sources) and Settings →
// About open it again.

import '../account/account_controller.dart';
import '../account/account_entry.dart';
import '../account/start_sign_in.dart';
import '../shell/app_shell.dart' show AppShellState, Section;
import '../widgets/back_icon.dart';
import '../widgets/local_pictures.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMoonRing, PaMotion;

import '../branding.dart';
import '../integration/library.dart';
import '../integration/player.dart' show ScrollFade;
import '../l10n/l10n.dart';
import '../platform/app_links.dart' show AppLinkQueue, FileLink;
import '../profiles/profile_flows.dart' show ensureSourcesAllowed;
import '../services/app_services.dart';
import '../sources/discovery.dart';
import '../sources/source_manager.dart';
import '../sources/source_text.dart';
import '../sync/cloud_sync_controller.dart';
import '../sync/device_sync.dart' show AccountStep;
import '../sync/family_join.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/artwork.dart';
import '../widgets/focusable.dart';
import '../widgets/glass_pill.dart';
import '../widgets/k_overlays.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/moon.dart';
import '../widgets/scan_status.dart';
import '../widgets/k_panel.dart';
import '../widgets/settings_tiles.dart';
import '../widgets/thing_row.dart' show RowButton;
import 'add_source_dialog.dart';
import 'detail_sections.dart' show heroTitleStyle;
import 'devices_screen.dart';
import 'new_device_screen.dart';
import 'server_setup_screen.dart' show FoundKinoluneServers;
import 'server_tour_screen.dart';

/// Steps of the setup, in order.
enum OnboardingStep { welcome, sources, done }

/// Opens the setup again (Settings, the library). It closes itself when
/// done or skipped; «Смотреть» goes to Home from wherever it was opened.
/// [step]: where it starts — the library opens it at what was found on the
/// network.
Future<void> openOnboarding(
  BuildContext context, {
  OnboardingStep step = OnboardingStep.welcome,
}) {
  final shell = context.findAncestorStateOfType<AppShellState>();
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (route) {
        void close() {
          unawaited(Services.read(route).completeOnboarding());
          // BUG-707: «Смотреть» after the devices were found goes to the first
          // page by itself. One more pop would take Home away.
          if (ModalRoute.of(route)?.isActive ?? false) {
            Navigator.of(route).pop();
          }
        }

        return OnboardingScreen(
          initialStep: step,
          reopened: true,
          onFinish: close,
          onWatch: () {
            close();
            if (shell == null || !shell.mounted) return;
            shell.select(Section.home);
            shell.navigatorOf(Section.home)?.popUntil((r) => r.isFirst);
          },
        );
      },
    ),
  );
}

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.onFinish,
    this.onWatch,
    this.onTryDemo,
    this.initialStep = OnboardingStep.welcome,
    this.reopened = false,
  });

  /// "Open home" on the last step or "Skip" on any.
  final VoidCallback onFinish;

  /// «Смотреть»: this device is among the person's others, there is something
  /// to watch. Null: [onFinish].
  final VoidCallback? onWatch;

  /// Loads the built-in demo library (open films) to look around;
  /// null hides the button (setup opened again later).
  final VoidCallback? onTryDemo;

  final OnboardingStep initialStep;

  /// Opened by the person later ([openOnboarding]), not the first run.
  final bool reopened;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late var _step = widget.initialStep;

  /// Which way the last step went, for the words that come in.
  int _way = 0;

  /// The moon is one object: it moves from step to step (DSN-054).
  final _moonKey = GlobalKey(debugLabel: 'onboarding-moon');

  /// The page does not cut the moon off while it flies.
  bool _flying = false;
  Timer? _landed;

  /// «Next»: the remote goes on to it when the first source is there.
  final _onward = FocusNode(debugLabel: 'onboarding-next');

  bool get _last => _step == OnboardingStep.values.last;

  /// Opened at what is on the network («Найти в сети»): one page of its own,
  /// not a step on the way to something.
  bool get _only => widget.initialStep == OnboardingStep.sources;

  void _go(int by) {
    // The first step shares no button with the others, so the pressed one goes
    // away. The scope would hand the remote back to where it was before, the
    // language or «Skip» in the corner, and one more OK left the setup
    // (BUG-665). Without that memory the new step's own action takes it.
    if (_step == OnboardingStep.welcome ||
        _step.index + by == OnboardingStep.welcome.index) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    _landed?.cancel();
    _landed = Timer(MoonFlight.duration, () {
      if (mounted) setState(() => _flying = false);
    });
    setState(() {
      _flying = true;
      _way = by;
      _step = OnboardingStep.values[_step.index + by];
    });
  }

  void _next() {
    // BUG-748: the last button is «Открыть главную», also from Settings.
    if (_last) {
      (widget.onWatch ?? widget.onFinish)();
    } else {
      _only ? widget.onFinish() : _go(1);
    }
  }

  void _back() => _go(-1);

  CloudSyncController? _cloud;

  /// BUG-796: a page opened again on a device that had joined already is not
  /// closed by that; only by joining while it is open.
  late bool _closesWhenJoined = !widget.reopened;

  @override
  void initState() {
    super.initState();
    cloudSyncOfApp.addListener(_cloudThere);
    WidgetsBinding.instance.addPostFrameCallback((_) => _cloudThere());
  }

  void _cloudThere() {
    if (!mounted) return;
    _cloud?.removeListener(_arrived);
    _cloud = cloudSyncOfApp.value?..addListener(_arrived);
    _arrived();
  }

  /// BUG-721: the app was closed while it waited for the other device, and
  /// the account let this one in since. «Готово» over this page says it
  /// itself.
  void _arrived() {
    final cloud = _cloud;
    if (!mounted || cloud == null) return;
    if (cloud.step != AccountStep.joined) {
      _closesWhenJoined = true;
      return;
    }
    if (!_closesWhenJoined) return;
    if (ModalRoute.of(context)?.isCurrent ?? true) {
      // BUG-795: the people of the account may come after this.
      Services.read(context).profileControl.askWhenOthersCome(cloud);
      (widget.onWatch ?? widget.onFinish)();
    }
  }

  @override
  void dispose() {
    cloudSyncOfApp.removeListener(_cloudThere);
    _cloud?.removeListener(_arrived);
    _landed?.cancel();
    _onward.dispose();
    super.dispose();
  }

  Widget _moon(double size, {bool seeking = false}) => MoonFlight(
    key: _moonKey,
    leg: _step,
    child: MoonLamp(size: size, rise: true, seeking: seeking, place: _step),
  );

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    return PopScope(
      canPop: _step == widget.initialStep || _step.index == 0,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Scaffold(
        body: SafeArea(
          // UI-080: the sides are in pageInsets.
          left: false,
          right: false,
          child: FocusTraversalGroup(
            child: LayoutBuilder(
              builder: (context, box) {
                final fit = _Fit(context, box.biggest);
                final top = d.isTv ? 4.0 : 8.0;
                // The first step ends at the edge of the page: on a TV clear
                // of the frame of the set.
                final bottom = _step != OnboardingStep.welcome
                    ? top
                    : (d.isTv ? d.pageInsets.bottom : 24.0);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // A screen reader hears the page first and the small
                    // choices of the corner after it (QA-009: the code for a
                    // phone comes before the language).
                    if (!_only)
                      Semantics(
                        container: true,
                        explicitChildNodes: true,
                        sortKey: const OrdinalSortKey(2),
                        child: _TopRow(
                          margin: fit.margin,
                          step: _step,
                          onSkip: widget.onFinish,
                        ),
                      ),
                    if (_step == OnboardingStep.welcome)
                      _FileWaits(margin: fit.margin),
                    Expanded(
                      child: Semantics(
                        container: true,
                        explicitChildNodes: true,
                        sortKey: const OrdinalSortKey(1),
                        child: _Way(
                          way: _way,
                          child: LayoutBuilder(
                            builder: (context, room) => _soft(
                              fit.large,
                              SingleChildScrollView(
                                key: ValueKey(_step),
                                clipBehavior: _flying
                                    ? Clip.none
                                    : Clip.hardEdge,
                                padding: EdgeInsets.fromLTRB(
                                  fit.margin,
                                  top,
                                  fit.margin,
                                  bottom,
                                ),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: math.max(
                                      0,
                                      room.maxHeight - top - bottom,
                                    ),
                                  ),
                                  child: switch (_step) {
                                    OnboardingStep.welcome => _WelcomeStep(
                                      fit: fit,
                                      height: room.maxHeight - top - bottom,
                                      moon: _moon,
                                      onStart: _next,
                                      onTryDemo: widget.onTryDemo,
                                      onSetupDone:
                                          widget.onWatch ?? widget.onFinish,
                                    ),
                                    OnboardingStep.sources => _SourcesStep(
                                      only: _only,
                                      fit: fit,
                                      height: room.maxHeight - top - bottom,
                                      moon: _moon,
                                      onward: _onward,
                                      onServerReady: widget.onFinish,
                                    ),
                                    OnboardingStep.done => _DoneStep(
                                      fit: fit,
                                      height: room.maxHeight,
                                      moon: _moon,
                                    ),
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    // The first step has its one action beside its words.
                    if (_step != OnboardingStep.welcome)
                      Semantics(
                        container: true,
                        explicitChildNodes: true,
                        sortKey: const OrdinalSortKey(3),
                        child: _BottomRow(
                          margin: fit.margin,
                          step: _step,
                          nextFocus: _onward,
                          onBack: _only ? null : _back,
                          onNext: _next,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// How the steps lie in the window: beside each other where it is wide, else
/// under each other round one axis.
class _Fit {
  _Fit(BuildContext context, this.size)
    : large = MediaQuery.textScalerOf(context).scale(16) / 16 > 1.35,
      margin = _marginOf(context, size.width);

  final Size size;

  /// Text of 140 % and more: the moon gives its room to the words.
  final bool large;

  /// To both sides: the page is never wider than a hand reads across.
  final double margin;

  bool get wide => size.width >= 720 && size.width > size.height * 1.1;

  static double _marginOf(BuildContext context, double width) {
    final d = KDensity.of(context).pageInsets;
    return math.max(math.max(d.left, d.right), (width - 1240) / 2);
  }
}

/// A file opened from outside plays only after the setup: one line says so
/// (BUG-733).
class _FileWaits extends StatelessWidget {
  const _FileWaits({required this.margin});

  final double margin;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: AppLinkQueue.instance,
    builder: (context, _) =>
        !AppLinkQueue.instance.pending.any((l) => l is FileLink)
        ? const SizedBox.shrink()
        : Padding(
            padding: EdgeInsets.fromLTRB(margin, 8, margin, 4),
            child: Semantics(
              liveRegion: true,
              child: Text(
                context.l10n.onboardingFileWaits,
                key: const ValueKey('onboarding-file-waits'),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: KColors.textSecondary),
              ),
            ),
          ),
  );
}

/// The step, the language and the way out: quiet, in one row.
class _TopRow extends StatelessWidget {
  const _TopRow({
    required this.margin,
    required this.step,
    required this.onSkip,
  });

  /// The one axis of the page: the words and the buttons under it.
  final double margin;
  final OnboardingStep step;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final large = MediaQuery.textScalerOf(context).scale(16) > 22;
    return Padding(
      padding: EdgeInsets.fromLTRB(margin, d.isTv ? 20 : 12, margin, 4),
      child: Row(
        // What large text leaves free lies between, the way out stays at the
        // edge.
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Aligned rather than stretched: the text's own box for screen
          // readers and the contrast audit.
          Flexible(
            flex: large ? 1 : 0,
            child: Align(
              widthFactor: 1,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                l.onboardingStep(step.index + 1, OnboardingStep.values.length),
                key: const ValueKey('onboarding-step'),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: KColors.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (step == OnboardingStep.welcome) const _LanguageChoice(),
                // On the last step «Open home» says the same.
                if (step != OnboardingStep.values.last)
                  FilterPill(
                    key: const ValueKey('onboarding-skip'),
                    label: l.onboardingSkip,
                    selected: false,
                    onTap: onSkip,
                  )
                else
                  // Its height stays, so the step's number does not jump.
                  Visibility(
                    visible: false,
                    maintainState: true,
                    maintainAnimation: true,
                    maintainSize: true,
                    child: ExcludeFocus(
                      child: FilterPill(
                        label: l.onboardingSkip,
                        selected: false,
                        onTap: () {},
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The interface language (Settings → Language, UI-016): a small choice in
/// the corner, the list grows out of it.
class _LanguageChoice extends StatelessWidget {
  const _LanguageChoice();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final names = <(Locale?, String)>[
      (null, l.settingsLanguageSystem),
      (const Locale('en'), l.settingsLanguageEnglish),
      (const Locale('ru'), l.settingsLanguageRussian),
      (const Locale('uk'), l.settingsLanguageUkrainian),
    ];
    return ValueListenableBuilder<Locale?>(
      valueListenable: services.locale,
      builder: (context, current, _) {
        // «As in the system» says nothing about the words on this page.
        final shown =
            current ?? Locale(Localizations.localeOf(context).languageCode);
        final name = names
            .firstWhere((n) => n.$1 == shown, orElse: () => names.first)
            .$2;
        return FilterPill(
          key: const ValueKey('onboarding-language'),
          icon: Icons.language,
          label: name,
          semanticLabel: '${l.onboardingLanguageTitle}: $name',
          selected: false,
          onTap: () async {
            final box = context.findRenderObject()! as RenderBox;
            final picked = await showLongPressMenu<(Locale?,)>(
              context,
              label: l.onboardingLanguageTitle,
              anchor: box.localToGlobal(Offset.zero) & box.size,
              sections: [
                [
                  for (final (locale, name) in names)
                    LongPressMenuAction(
                      value: (locale,),
                      key: ValueKey(
                        'onboarding-language-${locale ?? 'system'}',
                      ),
                      icon: locale == current
                          ? Icons.check_rounded
                          : (locale == null
                                ? Icons.settings_outlined
                                : Icons.language),
                      label: name,
                    ),
                ],
              ],
            );
            if (picked != null) await services.setLocale(picked.$1);
          },
        );
      },
    );
  }
}

/// «Назад» and the way on.
class _BottomRow extends StatelessWidget {
  const _BottomRow({
    required this.margin,
    required this.step,
    required this.nextFocus,
    required this.onBack,
    required this.onNext,
  });

  final double margin;
  final OnboardingStep step;
  final FocusNode nextFocus;

  /// Null: a page of its own, [onNext] is its «Done».
  final VoidCallback? onBack;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final last = step == OnboardingStep.done;
    final services = Services.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        margin,
        8,
        margin,
        d.isTv ? d.pageInsets.bottom : 16,
      ),
      // «Далее» goes above «Назад» when both do not fit in a line (large
      // text, QA-009).
      child: OverflowBar(
        alignment: onBack == null
            ? MainAxisAlignment.end
            : MainAxisAlignment.spaceBetween,
        overflowAlignment: OverflowBarAlignment.end,
        overflowDirection: VerticalDirection.up,
        overflowSpacing: 8,
        children: [
          if (onBack case final back?)
            // A small phone has no room for both words in a line (BUG-456).
            if (d.isPhone)
              RowButton(
                key: const ValueKey('onboarding-back'),
                icon: paBackIcon,
                label: l.onboardingBack,
                filled: true,
                onPressed: back,
              )
            else
              KButton(
                key: const ValueKey('onboarding-back'),
                icon: paBackIcon,
                label: l.onboardingBack,
                tall: last,
                onPressed: back,
              ),
          KButton(
            key: const ValueKey('onboarding-next'),
            focusNode: nextFocus,
            // While nothing is added the page's own action comes first
            // ([_SourcesStep]): one OK must not skip the only question.
            autofocus: !d.isPhone && (last || services.shownSources.isNotEmpty),
            // One white action (DSN-054): while there is something to add,
            // that is «Добавить». A TV keeps white for the focus.
            primary: !d.isTv && services.shownSources.isNotEmpty,
            lens: last,
            icon: last
                ? Icons.play_arrow_rounded
                : onBack == null
                ? Icons.check_rounded
                : Icons.arrow_forward,
            label: last
                ? l.onboardingOpenHome
                : onBack == null
                ? l.commonDone
                : l.onboardingNext,
            onPressed: onNext,
          ),
        ],
      ),
    );
  }
}

/// Large text goes past the page: it melts into the row of the buttons.
Widget _soft(bool soft, Widget page) =>
    soft ? ScrollFade(extent: 28, child: page) : page;

/// Which way the steps went last: 1 on, -1 back, 0 the first one.
class _Way extends InheritedWidget {
  const _Way({required this.way, required super.child});

  final int way;

  @override
  bool updateShouldNotify(_Way old) => false;
}

/// Words of a step coming in from the side the steps go to, one after the
/// other ([order]). The first step of all is simply there: nothing holds the
/// first choice up. So it is under Reduce Motion.
class _ComeIn extends StatefulWidget {
  const _ComeIn({this.order = 0, required this.child});

  final int order;
  final Widget child;

  @override
  State<_ComeIn> createState() => _ComeInState();
}

class _ComeInState extends State<_ComeIn> with SingleTickerProviderStateMixin {
  late final _t = AnimationController(vsync: this, value: 1);
  late final _curve = CurvedAnimation(
    parent: _t,
    curve: Interval(
      (widget.order * .12).clamp(0, .5),
      1,
      curve: Curves.easeOutCubic,
    ),
  );
  int? _way;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_way != null) return;
    final way = _way = context.getInheritedWidgetOfExactType<_Way>()?.way ?? 0;
    final motion = PaMotion.of(context);
    if (way == 0 || motion.reduceMotion) return;
    _t
      ..duration = MoonFlight.duration * .8
      ..forward(from: 0);
  }

  @override
  void dispose() {
    _curve.dispose();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _curve,
    child: AnimatedBuilder(
      animation: _curve,
      builder: (context, child) => Transform.translate(
        offset: Offset((_way ?? 0) * 44 * (1 - _curve.value), 0),
        child: child,
      ),
      child: widget.child,
    ),
  );
}

/// The title of a step.
class _StepTitle extends StatelessWidget {
  const _StepTitle(this.title, {required this.centred, this.large = false});

  final String title;
  final bool centred;

  /// The hello: the largest line of the setup.
  final bool large;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    // UI-059: a heading, so Orca on Linux says «heading», not «panel».
    return Semantics(
      header: true,
      // As large as a hand already: at 200 % words would break.
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.5,
        child: Text(
          title,
          textAlign: centred ? TextAlign.center : TextAlign.start,
          style: large
              ? heroTitleStyle(
                  context,
                  scale: d.isTv ? .74 : (centred ? .86 : .96),
                )
              : heroTitleStyle(context, scale: d.isPhone ? .78 : .72),
        ),
      ),
    );
  }
}

typedef _MoonOf = Widget Function(double size, {bool seeking});

// ----------------------------------------------------------------- welcome

/// The hello: the moon, one sentence, one action.
class _WelcomeStep extends StatelessWidget {
  const _WelcomeStep({
    required this.fit,
    required this.height,
    required this.moon,
    required this.onStart,
    this.onTryDemo,
    this.onSetupDone,
  });

  final _Fit fit;
  final double height;
  final _MoonOf moon;
  final VoidCallback onStart;
  final VoidCallback? onTryDemo;

  /// «Смотреть» after the phone set this device up (UI-046).
  final VoidCallback? onSetupDone;

  /// The QR code of this device in a sheet; closing it withdraws the code.
  Future<void> _transfer(BuildContext context) => showKSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: NewDeviceQrPanel(
          plain: true,
          onDone: () {
            Navigator.of(sheet).pop();
            onSetupDone?.call();
          },
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SignInFirst(builder: _page);

  /// [signIn]: Apple and Google first, the way without an account below
  /// (BUG-488).
  Widget _page(BuildContext context, bool signIn) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final services = Services.of(context);
    // Let into the family on this very step: the films are on their way, and
    // nobody needs others to look at (BUG-700).
    final demo = services.sync.paired || services.sources.isNotEmpty
        ? null
        : onTryDemo;
    final setUp = services.sync.available && !services.sync.paired;
    // BUG-493: an iPhone keeps the sign-in when the app is removed. Then the
    // first button leads to the person's devices and says whose they are.
    final account = setUp && accountOffered && !signIn && !d.isTv
        ? sharedAccountController(services.secureStore)
        : null;
    final known = account?.phase == AccountPhase.signedIn
        ? account?.account?.label ?? l.accountSignedIn
        : null;
    KButton mine({required bool expand}) => KButton(
      key: const ValueKey('onboarding-my-devices'),
      autofocus: !d.isPhone,
      lens: true,
      expand: expand,
      icon: Icons.devices_rounded,
      label: l.findDevicesAction,
      detail: known,
      onPressed: () =>
          openOwnDevices(context, onWatch: onSetupDone, onAlone: onStart),
    );
    final second = signIn || known != null;
    KButton start({required bool expand}) => KButton(
      key: const ValueKey('onboarding-next'),
      autofocus: !d.isPhone && !second,
      lens: !second,
      tall: second && !d.isPhone,
      expand: expand,
      icon: second ? null : Icons.arrow_forward_rounded,
      label: signIn ? l.accountPageSkip : l.onboardingStart,
      onPressed: onStart,
    );
    // SYNC-015: the user's devices in the LAN let this one in with one tap;
    // nothing while none is in sight.
    final family = FamilyJoinOffer(
      // BUG-495: it stands elsewhere once this device is let in.
      key: const ValueKey('onboarding-family'),
      gapAfter: 12,
      art: fit.wide,
      onWatch: onSetupDone,
    );
    // SUB-043: whoever has Kinolune elsewhere signs in, and everything comes
    // from there: nothing is set up a second time.
    final have = !setUp || !accountOffered || second
        ? null
        : FilterPill(
            key: const ValueKey('onboarding-have-devices'),
            icon: Icons.devices_rounded,
            label: l.onboardingHaveDevices,
            selected: false,
            onTap: () =>
                openOwnDevices(context, onWatch: onSetupDone, onAlone: onStart),
          );
    if (!fit.wide) {
      final side = math
          .min(
            // The two ways to sign in take what the moon gives up.
            height * (fit.large ? .22 : (signIn ? .3 : .41)),
            fit.size.width * .74,
          )
          .clamp(84.0, 440.0);
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Column(
                children: [
                  moon(side),
                  SizedBox(height: side * .05),
                  _ComeIn(
                    child: _StepTitle(
                      l.onboardingHeadline,
                      centred: true,
                      large: true,
                    ),
                  ),
                ],
              ),
              _ComeIn(
                order: 1,
                child: Padding(
                  padding: const EdgeInsets.only(top: 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // The sign-in stays in sight when a device shows up.
                      if (!signIn) family,
                      if (signIn) ...[
                        StartSignIn(
                          key: const ValueKey('onboarding-sign-in'),
                          maxWidth: double.infinity,
                          onWatch: onSetupDone,
                          onAlone: onStart,
                        ),
                        const SizedBox(height: 14),
                        family,
                      ],
                      if (known != null) ...[
                        mine(expand: true),
                        const SizedBox(height: 12),
                      ],
                      start(expand: true),
                      const SizedBox(height: 14),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          ?have,
                          // The QR code only when asked for: on a phone it is
                          // the rare way in (UI-046).
                          if (setUp)
                            FilterPill(
                              key: const ValueKey('onboarding-transfer'),
                              icon: Icons.qr_code_2,
                              label: l.onboardingTransfer,
                              selected: false,
                              onTap: () => _transfer(context),
                            ),
                          if (demo != null)
                            FilterPill(
                              key: const ValueKey('onboarding-demo'),
                              icon: Icons.play_circle_outline_rounded,
                              label: l.onboardingTryDemo,
                              selected: false,
                              onTap: demo,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    // Computer and TV: the words on the left, the moon on the right, the
    // code for a phone in one quiet strip under both.
    final strip = setUp ? NewDeviceQrPanel.stripHeight(context) : 0.0;
    final hero = math.max(d.isTv ? 200.0 : 280.0, height - strip - 24);
    final side = math
        .min(hero * (d.isTv ? 1 : .92), fit.size.width * .4)
        .clamp(120.0, 620.0);
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: hero),
          child: Row(
            children: [
              Expanded(
                flex: 11,
                child: _ComeIn(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _StepTitle(
                        l.onboardingHeadline,
                        centred: false,
                        large: true,
                      ),
                      SizedBox(height: d.isTv ? 20 : 32),
                      if (signIn) ...[
                        StartSignIn(
                          key: const ValueKey('onboarding-sign-in'),
                          onWatch: onSetupDone,
                          onAlone: onStart,
                        ),
                        const SizedBox(height: 20),
                      ],
                      Wrap(
                        // The line of the focus stands clear of its neighbour.
                        spacing: d.isTv ? 20 : 12,
                        runSpacing: 12,
                        children: [
                          if (known != null) mine(expand: false),
                          start(expand: false),
                          if (have != null)
                            KButton(
                              tall: true,
                              key: const ValueKey('onboarding-have-devices'),
                              icon: Icons.devices_rounded,
                              label: l.onboardingHaveDevices,
                              onPressed: () => openOwnDevices(
                                context,
                                onWatch: onSetupDone,
                                onAlone: onStart,
                              ),
                            ),
                          if (demo != null)
                            KButton(
                              tall: true,
                              key: const ValueKey('onboarding-demo'),
                              icon: Icons.play_circle_outline_rounded,
                              label: l.onboardingTryDemo,
                              onPressed: demo,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(flex: 10, child: Center(child: moon(side))),
            ],
          ),
        ),
        // UI-046: the phone sets this device up; nothing once paired.
        _ComeIn(
          order: 1,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              family,
              NewDeviceQrPanel(strip: true, onDone: onSetupDone),
            ],
          ),
        ),
      ],
    );
  }
}

// ----------------------------------------------------------------- sources

/// The user's source [found] is already: same kind, same host.
ManagedSource? _sourceOf(List<ManagedSource> sources, DiscoveredSource found) {
  final host = Uri.tryParse(found.url ?? '')?.host;
  final hosts = {found.host, if (host != null && host.isNotEmpty) host};
  return sources
      .where(
        (s) =>
            s.type == found.type &&
            hosts.contains(Uri.tryParse(s.address)?.host),
      )
      .firstOrNull;
}

/// Whether the last scan of source [id] failed and no other is on its way.
bool _failedSource(AppServices services, String id) =>
    services.sessionScans[id]?.error != null &&
    !services.waitsToBeLetIn(id) &&
    !services.scanningSources.contains(id);

/// What was found on the network with a one-tap «Добавить», the two other
/// ways (a folder on this device, an address), and the sources added so
/// far with their scan.
class _SourcesStep extends StatefulWidget {
  const _SourcesStep({
    required this.fit,
    required this.height,
    required this.moon,
    required this.onward,
    this.only = false,
    this.onServerReady,
  });

  /// Opened by «Найти в сети» and not as a step of the setup: the page
  /// answers with the network first, what is there already comes last.
  final bool only;

  final _Fit fit;

  /// Of the page between the rows of buttons.
  final double height;
  final _MoonOf moon;

  /// The way on, for the remote.
  final FocusNode onward;

  /// SRV-021: the own server was set up and the user went on to the
  /// library.
  final VoidCallback? onServerReady;

  @override
  State<_SourcesStep> createState() => _SourcesStepState();
}

class _SourcesStepState extends State<_SourcesStep> {
  /// One subscription while the step is shown: LAN browsing runs as long
  /// as someone listens (NET-020), so rebuilds must not restart it.
  Stream<List<DiscoveredSource>>? _found;

  /// Rows whose «Добавить» is running.
  final Set<String> _adding = {};

  /// After a while without results "searching" becomes "nothing yet".
  Timer? _quiet;
  bool _searchedAWhile = false;

  /// BUG-488: an own server is in this network. «Nothing found» over it was
  /// a lie, and the white button offered a folder instead.
  bool _server = false;

  /// The first «Добавить». It takes the focus once, when the first result
  /// shows up and the focus is still where the page put it ([_start]): one
  /// OK adds.
  final _firstAdd = FocusNode(debugLabel: 'onboarding-first-add');
  String? _firstAddRow;

  /// A folder and an address: a button while nothing is found, a row after.
  final _folder = FocusNode(debugLabel: 'onboarding-folder');
  final _address = FocusNode(debugLabel: 'onboarding-address');

  /// The row of the tour goes down the list when something is found; the
  /// remote on it goes along.
  final _tour = FocusNode(debugLabel: 'onboarding-tour');

  /// Nothing was focused by the user yet.
  bool get _untouched {
    final now = FocusManager.instance.primaryFocus;
    return now == null || now is FocusScopeNode || now == _start;
  }

  /// Where the page put the focus.
  FocusNode? _start;

  /// The first source is there: so the main action is «Далее» now, and a
  /// remote that still stands where it added goes there too.
  Future<void> _thenOnward(Future<void> Function() add) async {
    final before = Services.read(context).shownSources.isEmpty;
    final at = FocusManager.instance.primaryFocus;
    await add();
    if (!mounted || !before || !KDensity.of(context).isTv) return;
    if (Services.read(context).shownSources.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final now = FocusManager.instance.primaryFocus;
      if (!mounted || widget.onward.context == null) return;
      if (now == null || now is FocusScopeNode || now == at) {
        widget.onward.requestFocus();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _quiet = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _searchedAWhile = true);
    });
  }

  @override
  void dispose() {
    _quiet?.cancel();
    _firstAdd.dispose();
    _folder.dispose();
    _address.dispose();
    _tour.dispose();
    super.dispose();
  }

  static String _id(DiscoveredSource d) => '${d.type.name}-${d.host}';

  Future<void> _add(DiscoveredSource d) async {
    final id = _id(d);
    if (_adding.contains(id)) return;
    setState(() => _adding.add(id));
    try {
      await _thenOnward(() => addDiscoveredSource(context, d));
    } finally {
      if (mounted) setState(() => _adding.remove(id));
    }
  }

  /// «Исправить» on a source that failed (BUG-405): its own form as it was
  /// filled in, then the scan again.
  Future<void> _fix(String id) async {
    // BUG-337: a restricted profile needs the parent PIN for this.
    if (!await ensureSourcesAllowed(context) || !mounted) return;
    final services = Services.read(context);
    final source = services.managedSource(id);
    if (source == null) return;
    final saved = await showEditSourceDialog(context, source);
    if (saved == null) return;
    // The scan may have to wait for another one, or not come at all.
    services.forgetScanResult(id);
    if (saved.scanIntoLibrary) unawaited(services.scan(sourceId: id));
    // «Исправить» goes away: the remote does not stay on nothing.
    if (!mounted || !KDensity.of(context).isTv) return;
    widget.onward.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final discovery = services.discovery;
    if (!discovery.supported) return _page(context, const [], quiet: true);
    return StreamBuilder<List<DiscoveredSource>>(
      stream: _found ??= discovery.watch(),
      builder: (context, snap) {
        // Kinds this build cannot add are not offered.
        final list = [
          for (final d in snap.data ?? const <DiscoveredSource>[])
            if (sourceKindBadge(context.l10n, services, d.type) == null) d,
        ];
        final first = list
            .where((d) => _sourceOf(services.managedSources, d) == null)
            .firstOrNull;
        if (_firstAddRow == null && first != null) {
          _firstAddRow = _id(first);
          if (!KDensity.of(context).isPhone && _untouched) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _firstAdd.context != null) {
                _firstAdd.requestFocus();
              }
            });
          }
        }
        return _page(
          context,
          list,
          quiet:
              _searchedAWhile ||
              snap.connectionState == ConnectionState.done ||
              snap.hasError,
        );
      },
    );
  }

  /// [quiet]: enough was searched, nothing more is said to be on its way.
  Widget _page(
    BuildContext context,
    List<DiscoveredSource> found, {
    required bool quiet,
  }) {
    final services = Services.of(context);
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context);
    final fit = widget.fit;
    final wide = fit.wide;
    final supported = services.discovery.supported;
    final localBadge = sourceKindBadge(l, services, SourceType.local);
    // The one white action: the first that can be added while nothing is.
    final main = services.shownSources.isNotEmpty || _server
        ? null
        : found
              .where((d) => _sourceOf(services.managedSources, d) == null)
              .firstOrNull;
    // Sources that are not among the found ones: a folder, an address.
    // With neither found nor added sources the page still has its one main
    // action: a folder here, or an address where folders cannot be read.
    final alone = found.isEmpty && !_server && services.shownSources.isEmpty;
    final byAddress = localBadge != null;
    final start = !alone || d.isPhone ? null : (byAddress ? _address : _folder);
    if (start != null) _start = start;
    void local() => unawaited(
      _thenOnward(() => showAddSourceDialog(context, type: SourceType.local)),
    );
    void address() =>
        unawaited(_thenOnward(() => showAddSourceDialog(context)));
    // UI-058: nobody is left at «nothing found» with an address to type.
    Future<void> tour() async {
      var ready = false;
      await _thenOnward(() async => ready = await openServerTour(context));
      if (ready) widget.onServerReady?.call();
    }

    final steps = SettingsTile(
      key: const ValueKey('onboarding-tour'),
      focusNode: _tour,
      icon: Icons.live_help_outlined,
      title: l.tourEntry,
      subtitle: l.tourEntryHint,
      subtitleLines: 2,
      onTap: () => unawaited(tour()),
    );
    final shown = {
      for (final d in found) ?_sourceOf(services.managedSources, d)?.id,
    };
    final others = [
      for (final s in services.shownSources)
        if (!shown.contains(s.id)) s,
    ];
    final headline = <Widget>[
      _ComeIn(child: _StepTitle(l.onboardingFindTitle, centred: !wide)),
      // Not once a source is there: «nothing found» over it reads as a
      // failure (PKG-013), unless the search is what was asked for.
      if (supported && (alone || widget.only && found.isEmpty)) ...[
        const SizedBox(height: 10),
        _ComeIn(
          order: 1,
          child: Text(
            quiet ? l.onboardingFindNone : l.onboardingFindSearching,
            key: const ValueKey('onboarding-searching'),
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: KColors.textSecondary,
            ),
          ),
        ),
      ],
    ];
    final added = [
      if (others.isNotEmpty) ...[
        _ListTitle(l.onboardingSourceAdded),
        _Panel(
          children: [for (final s in others) _AddedRow(id: s.id, onFix: _fix)],
        ),
        const SizedBox(height: 20),
      ],
    ];
    final lists = _ComeIn(
      order: 1,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // SRV-021: «Найден сервер Kinolune — настроить?» first.
          FoundKinoluneServers(
            onSetUp: widget.onServerReady,
            main: services.shownSources.isEmpty,
            onFound: (there) => setState(() => _server = there),
          ),
          if (found.isNotEmpty) ...[
            _ListTitle(l.onboardingFindFound),
            _Panel(
              children: [
                for (final d in found)
                  _FoundRow(
                    key: ValueKey('onboarding-found-${_id(d)}'),
                    source: d,
                    addKey: ValueKey('onboarding-add-${_id(d)}'),
                    focusNode: _id(d) == _firstAddRow ? _firstAdd : null,
                    added: _sourceOf(services.managedSources, d),
                    busy: _adding.contains(_id(d)),
                    main: identical(d, main),
                    // On a phone the address only tells two apart.
                    host:
                        !KDensity.of(context).isCompact(context) ||
                        found.where((o) => o.name == d.name).length > 1,
                    onAdd: () => _add(d),
                    onFix: _fix,
                  ),
              ],
            ),
            const SizedBox(height: 20),
          ],
          if (!widget.only) ...added,
          // Beside what was added, so that a failure is in sight on a TV too.
          if (services.sources.isNotEmpty && services.scanProgress != null)
            const Padding(
              padding: EdgeInsets.only(bottom: 20),
              child: _ScanLine(inset: 4, gap: 0),
            ),
          if (found.isNotEmpty || _server) _ListTitle(l.onboardingFindOther),
          if (alone) ...[
            KButton(
              key: ValueKey(
                byAddress ? 'onboarding-address' : 'onboarding-local',
              ),
              focusNode: byAddress ? _address : _folder,
              autofocus: !d.isPhone,
              lens: true,
              expand: true,
              icon: byAddress ? Icons.link : Icons.folder_open_rounded,
              label: byAddress ? l.onboardingFindAddress : l.sourcesTypeLocal,
              detail: byAddress
                  ? l.onboardingFindAddressHint
                  : l.onboardingFindFolderHint,
              onPressed: byAddress ? address : local,
            ),
            const SizedBox(height: 14),
          ],
          _Panel(
            children: [
              // Nothing to add in sight: how to get there comes first.
              if (alone) steps,
              if (!alone || byAddress)
                SettingsTile(
                  key: const ValueKey('onboarding-local'),
                  focusNode: _folder,
                  icon: Icons.folder_outlined,
                  title: l.sourcesTypeLocal,
                  subtitle: localBadge ?? l.onboardingFindFolderHint,
                  subtitleLines: 2,
                  onTap: localBadge != null ? null : local,
                ),
              if (!alone || !byAddress)
                SettingsTile(
                  key: const ValueKey('onboarding-address'),
                  focusNode: _address,
                  icon: Icons.link,
                  title: l.onboardingFindAddress,
                  subtitle: l.onboardingFindAddressHint,
                  subtitleLines: 2,
                  onTap: address,
                ),
              if (!alone) steps,
            ],
          ),
          if (widget.only && added.isNotEmpty) ...[
            const SizedBox(height: 20),
            ...added,
          ],
        ],
      ),
    );
    final seeking = supported && found.isEmpty && !quiet;
    if (!wide) {
      final side = math
          .min(fit.size.height * (fit.large ? .12 : .18), 190)
          .clamp(72, 190)
          .toDouble();
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Column(
            children: [
              widget.moon(side, seeking: seeking),
              const SizedBox(height: 4),
              ...headline,
              const SizedBox(height: 24),
              lists,
            ],
          ),
        ),
      );
    }
    final side = math
        .min(
          // Low or with large text: the title comes first.
          fit.size.height *
              (fit.large || (!d.isTv && fit.size.height < 480) ? .2 : .35),
          fit.size.width * .22,
        )
        .clamp(72.0, 320.0);
    // Each side stands in the middle of the page, not of the longer side: a
    // long list must not push the question out of sight, no remote could
    // scroll back to it.
    Widget middle(List<Widget> children, CrossAxisAlignment cross) =>
        ConstrainedBox(
          constraints: BoxConstraints(minHeight: math.max(0, widget.height)),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: cross,
            children: children,
          ),
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 9,
          child: middle([
            // The moon has room round it in its own box: moved so that it
            // starts where the words do.
            Transform.translate(
              offset: Offset(-side * .08, 0),
              child: widget.moon(side, seeking: seeking),
            ),
            SizedBox(height: d.isTv ? 8 : 16),
            ...headline,
          ], CrossAxisAlignment.start),
        ),
        SizedBox(width: d.isTv ? 28 : 56),
        Expanded(flex: 11, child: middle([lists], CrossAxisAlignment.stretch)),
      ],
    );
  }
}

/// A quiet heading over a list.
class _ListTitle extends StatelessWidget {
  const _ListTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4, bottom: 8),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: Theme.of(context).textTheme.titleMedium
              ?.copyWith(color: KColors.textSecondary),
        ),
      ),
    ),
  );
}

class _Panel extends StatelessWidget {
  const _Panel({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => KPanel(
    borderRadius: BorderRadius.circular(KDensity.of(context).panelRadius),
    padding: const EdgeInsets.all(6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

/// The kind of a source on a round lens; the ring round it runs while the
/// source is being added or read, and closes when it is there.
class _SourceDisc extends StatelessWidget {
  const _SourceDisc({required this.type, this.busy = false, this.id});

  final SourceType type;
  final bool busy;

  /// The user's source, once it is one.
  final String? id;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final id = this.id;
    final p = services.scanProgress;
    final scanning = id != null && services.scanningSources.contains(id);
    final share = scanning && (p?.total ?? 0) > 0
        ? (p!.processed / p.total!).clamp(.04, 1.0)
        : null;
    final side = KDensity.of(context).isTv ? 40.0 : 44.0;
    final disc = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: KColors.overlay(.08),
      ),
      child: Center(
        child: SourceTypeIcon(type, size: 22, color: KColors.textPrimary),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: side,
        child: busy || scanning
            ? PaMoonRing(
                busy: share == null,
                progress: share,
                inset: 1.5,
                child: disc,
              )
            : disc,
      ),
    );
  }
}

/// One source found on the network: its kind, name and host, and «Добавить»
/// («Добавлено» once it is one of the user's sources, «Исправить» when it
/// did not open).
class _FoundRow extends StatelessWidget {
  const _FoundRow({
    super.key,
    required this.source,
    required this.addKey,
    required this.added,
    required this.busy,
    required this.main,
    required this.onAdd,
    required this.onFix,
    this.host = true,
    this.focusNode,
  });

  final DiscoveredSource source;
  final Key addKey;

  /// The remote's first stop on TV.
  final FocusNode? focusNode;

  /// The user's source it is already.
  final ManagedSource? added;
  final bool busy;

  /// The one white action of the page.
  final bool main;

  /// Whether the address is said.
  final bool host;
  final VoidCallback onAdd;

  /// Corrects the source with this id after a failure.
  final ValueChanged<String> onFix;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final added = this.added;
    final services = Services.of(context);
    final failed =
        added != null &&
        services.sourceManager.canEdit &&
        _failedSource(services, added.id);
    return _SourceRow(
      disc: _SourceDisc(type: source.type, busy: busy, id: added?.id),
      name: l.placeName(source.name),
      nameKey: added == null ? null : ValueKey('onboarding-added-${added.id}'),
      // The dot stays with the kind when the address goes on to a new line.
      note: host
          ? '${sourceTypeLabel(l, source.type)}\u00A0· ${source.host}'
          : sourceTypeLabel(l, source.type),
      failed: added?.id,
      // One button that stays in place while adding and once added, so the
      // remote's focus is never left on a widget that went away (TV).
      trailing: KButton(
        key: addKey,
        focusNode: focusNode,
        primary: main && !d.isTv,
        // On a phone and on a TV the name of the source needs the room.
        icon: d.isTv || d.isCompact(context)
            ? null
            : failed
            ? Icons.edit_outlined
            : added != null
            ? Icons.check_rounded
            : Icons.add_rounded,
        label: failed
            ? l.errorFix
            : added != null
            ? l.onboardingFindAdded
            : l.onboardingFindAdd,
        onPressed: failed
            ? () => onFix(added.id)
            : added != null || busy
            ? null
            : onAdd,
      ),
    );
  }
}

/// A source of the user's that was not found but told: a folder, an address.
class _AddedRow extends StatelessWidget {
  const _AddedRow({required this.id, required this.onFix});

  final String id;

  /// Corrects the source with this id after a failure.
  final ValueChanged<String> onFix;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final services = Services.of(context);
    final managed = services.managedSource(id);
    final type = managed?.type ?? SourceType.local;
    final name = services.sources
        .where((s) => s.id == id)
        .map((s) => l.placeName(s.name))
        .firstOrNull;
    final done =
        !services.scanningSources.contains(id) &&
        services.sessionScans[id]?.error == null;
    return _SourceRow(
      disc: _SourceDisc(type: type, id: id),
      name: name ?? '',
      nameKey: ValueKey('onboarding-added-$id'),
      note: sourceTypeLabel(l, type),
      failed: id,
      trailing: done
          ? Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Icon(
                Icons.check_rounded,
                size: 22,
                color: KColors.textPrimary,
              ),
            )
          : services.sourceManager.canEdit && _failedSource(services, id)
          ? KButton(
              key: ValueKey('onboarding-fix-$id'),
              label: l.errorFix,
              onPressed: () => onFix(id),
            )
          : null,
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.disc,
    required this.name,
    required this.note,
    this.nameKey,
    this.failed,
    this.trailing,
  });

  final Widget disc;
  final String name;
  final Key? nameKey;
  final String note;

  /// The source whose failed scan is marked here.
  final String? failed;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final services = Services.of(context);
    final id = failed;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: LayoutBuilder(
        builder: (context, box) {
          final words = Row(
            children: [
              disc,
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      key: nameKey,
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      note,
                      // DSN-030: small muted text in the caption colour.
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: KColors.textCaption,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (id != null && _failedSource(services, id))
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    Icons.error_outline,
                    key: ValueKey('onboarding-failed-$id'),
                    size: 20,
                    color: KColors.statusProblem,
                  ),
                ),
            ],
          );
          final trailing = this.trailing;
          if (trailing == null) return words;
          // Large text on a phone: the button under the name.
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          if (box.maxWidth < 300 * scale) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [words, const SizedBox(height: 10), trailing],
            );
          }
          return Row(
            children: [
              Expanded(child: words),
              // Room for the line of the focus on a TV.
              SizedBox(width: KDensity.of(context).isTv ? 20 : 12),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

/// What the scan of the added sources does, in one line.
class _ScanLine extends StatelessWidget {
  const _ScanLine({
    this.centred = false,
    this.inset = 0,
    this.gap = 14,
    this.done = false,
  });

  /// Over the line.
  final double gap;

  /// On the last step: what was found, not that it is up to date.
  final bool done;

  final bool centred;

  /// Under a list the line starts where its heading does.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final p = services.scanProgress;
    final String text;
    if (services.sources.isEmpty || p == null) {
      return const SizedBox.shrink();
    } else if (services.scanning) {
      text = scanStatusText(l, p);
    } else if (p.error != null) {
      final failed = services.sources.where(
        (s) => services.sessionScans[s.id]?.error != null,
      );
      final wrong = failed.where((s) => !services.waitsToBeLetIn(s.id));
      if (failed.isNotEmpty && wrong.isEmpty) {
        // The own server lets a new device in a minute later (BUG-700).
        text = l.onboardingServerLetsIn;
      } else {
        final one = wrong.firstOrNull;
        // What to do about it, not the core's own words (BUG-230).
        final why = sourceErrorText(
          l,
          classifySourceMessage(
            one == null ? p.error! : services.sessionScans[one.id]!.error!,
          ),
        );
        // The step before marks it in its list.
        text = one == null || !done || services.sources.length < 2
            ? why
            : '${l.placeName(one.name)}: $why';
      }
    } else {
      text = done
          ? l.onboardingDoneFound(p.filesFound)
          : l.settingsScanUpToDate(p.filesFound);
    }
    return Padding(
      padding: EdgeInsets.only(left: inset, top: gap),
      child: Align(
        alignment: centred
            ? Alignment.center
            : AlignmentDirectional.centerStart,
        child: Text(
          text,
          key: const ValueKey('onboarding-scan-status'),
          textAlign: centred ? TextAlign.center : TextAlign.start,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: KColors.textSecondary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

// -------------------------------------------------------------------- done

/// The user's films come out from behind the moon while the scan runs;
/// pairing with another device (UI-019) is offered, not required.
class _DoneStep extends StatelessWidget {
  const _DoneStep({
    required this.fit,
    required this.height,
    required this.moon,
  });

  final _Fit fit;
  final double height;
  final _MoonOf moon;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final l = context.l10n;
    final d = KDensity.of(context);
    final sync = services.sync;
    final wide = fit.wide;
    final any = services.sources.isNotEmpty;
    final paired = sync.available
        ? sync.devices().where((d) => !d.thisDevice).length
        : 0;
    final account = accountOffered
        ? sharedAccountController(services.secureStore)
        : null;
    final words = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: [
        _ComeIn(
          child: _StepTitle(
            any ? l.onboardingDoneTitle : l.onboardingDoneLaterTitle,
            centred: !wide,
          ),
        ),
        if (any)
          _ComeIn(order: 1, child: _ScanLine(centred: !wide, done: true)),
        SizedBox(height: d.isTv ? 20 : 28),
        _ComeIn(
          order: 2,
          child: ListenableBuilder(
            listenable: Listenable.merge([account]),
            builder: (context, _) {
              // In the family or signed in there is nothing to pair: the
              // devices of one account find each other.
              final joined =
                  sync.available && sync.paired ||
                  account?.phase == AccountPhase.signedIn;
              final devices = paired > 0 || !joined;
              if (!devices && !accountOffered) return const SizedBox.shrink();
              return _Panel(
                children: [
                  if (devices)
                    SettingsTile(
                      key: const ValueKey('onboarding-pair'),
                      icon: Icons.devices,
                      title: paired > 0
                          ? l.devicesTitle
                          : l.onboardingDevicesTitle(kAppName),
                      subtitle: !sync.available
                          ? l.devicesUnavailable
                          : paired > 0
                          ? l.settingsDevicesCount(paired)
                          : l.onboardingDevicesPair,
                      subtitleLines: 2,
                      onTap: !sync.available
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const DevicesScreen(),
                              ),
                            ),
                    ),
                  // Never in the way: «Открыть главную» goes on without it.
                  if (accountOffered)
                    const AccountEntry(
                      key: ValueKey('onboarding-account'),
                      firstRun: true,
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
    final area = wide
        ? math.min(height * .98, fit.size.width * .44).clamp(200.0, 600.0)
        : math
              .min(
                // The title and the two offers are whole on a small phone:
                // the films take what they leave.
                math.min(height * .5, height - (accountOffered ? 330 : 240)),
                fit.size.width - 24,
              )
              .clamp(fit.large ? 110.0 : 120.0, 460.0);
    // Too little room for the films: the moon alone says it.
    final films = any && (wide || !fit.large && area >= 170);
    final picture = _FilmsRound(
      side: area,
      films: films,
      moon: moon(area * (films ? .46 : .72)),
    );
    if (!wide) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [picture, const SizedBox(height: 12), words],
          ),
        ),
      );
    }
    return Row(
      children: [
        Expanded(flex: 10, child: words),
        SizedBox(width: d.isTv ? 24 : 48),
        Expanded(flex: 11, child: Center(child: picture)),
      ],
    );
  }
}

/// The first films of the library on an arc over the moon: each comes out
/// from behind it when the scan has found it.
class _FilmsRound extends StatefulWidget {
  const _FilmsRound({
    required this.side,
    required this.films,
    required this.moon,
  });

  final double side;
  final bool films;
  final Widget moon;

  @override
  State<_FilmsRound> createState() => _FilmsRoundState();
}

class _FilmsRoundState extends State<_FilmsRound> {
  Library? _lib;
  Stream<List<LibraryItem>>? _movies, _shows;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final lib = Services.of(context).library;
    if (identical(lib, _lib)) return;
    _lib = lib;
    _movies = lib.movies();
    _shows = lib.shows();
  }

  static const _most = 5;

  @override
  Widget build(BuildContext context) {
    final side = widget.side;
    if (!widget.films) {
      return SizedBox.square(
        dimension: side * .78,
        child: Center(child: widget.moon),
      );
    }
    return SizedBox(
      width: side,
      height: side * .92,
      child: StreamBuilder<List<LibraryItem>>(
        stream: _movies,
        builder: (context, movies) => StreamBuilder<List<LibraryItem>>(
          stream: _shows,
          builder: (context, shows) {
            final all = [...?movies.data, ...?shows.data];
            bool pictured(LibraryItem i) =>
                i.storedPosterUrl != null || i.posterFolder != null;
            final items = [
              ...all.where(pictured),
              ...all.where((i) => !pictured(i)),
            ].take(_most).toList();
            // From the middle outwards: 0, -1, 1, -2, 2. The outer ones lie
            // under the inner ones.
            final places = <(int, LibraryItem)>[
              for (final (i, item) in items.indexed)
                ((i.isOdd ? -1 : 1) * ((i + 1) ~/ 2), item),
            ];
            return Stack(
              clipBehavior: Clip.none,
              children: [
                for (final (at, item) in places.reversed)
                  _RoundFilm(
                    key: ValueKey('onboarding-film-${item.id}'),
                    side: side,
                    at: at,
                    item: item,
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Center(child: widget.moon),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _RoundFilm extends StatelessWidget {
  const _RoundFilm({
    super.key,
    required this.side,
    required this.at,
    required this.item,
  });

  final double side;

  /// Its place on the arc, 0 in the middle.
  final int at;
  final LibraryItem item;

  @override
  Widget build(BuildContext context) {
    final still = PaMotion.of(context).reduceMotion;
    final w = side * (.235 - .032 * at.abs());
    final h = w * 1.5;
    final angle = at * .52;
    // The middle of the moon, and the arc round it.
    final centre = Offset(side * .5, side * .69);
    final rest =
        centre +
        Offset(math.sin(angle), -math.cos(angle)) *
            (side * (.375 + .04 * (2 - at.abs())));
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: still
          ? Duration.zero
          : Duration(milliseconds: 760 + 90 * at.abs()),
      curve: Curves.easeOutBack,
      builder: (context, t, child) {
        final to = Offset.lerp(centre, rest, t)!;
        return Positioned(
          left: to.dx - w / 2,
          top: to.dy - h / 2,
          width: w,
          height: h,
          child: Opacity(
            opacity: (t * 1.6).clamp(0, 1),
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.rotationZ(angle * .62 * t)
                ..scaleByDouble(.3 + .7 * t, .3 + .7 * t, 1, 1),
              child: child,
            ),
          ),
        );
      },
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(w * .09),
            boxShadow: const [
              BoxShadow(
                color: KColors.scrimStrong,
                blurRadius: 24,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(w * .09),
            child: ColorFiltered(
              // The further from the moon, the darker.
              colorFilter: ColorFilter.mode(
                KColors.bgBase.withValues(alpha: .16 * at.abs()),
                BlendMode.srcATop,
              ),
              child: Artwork(
                url: posterOf(context, item),
                seed: item.id,
                style: ArtStyle.poster,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------- again

/// «Найти в сети»: the setup again at what was found on the network
/// (UI-042), from the empty library and the list of sources.
class FindSourcesButton extends StatelessWidget {
  const FindSourcesButton({super.key, this.primary = true});

  final bool primary;

  @override
  Widget build(BuildContext context) => FittedBox(
    // A narrow phone: smaller rather than cut off.
    fit: BoxFit.scaleDown,
    child: KButton(
      icon: Icons.travel_explore,
      label: context.l10n.onboardingFindAgain,
      primary: primary,
      onPressed: () => openOnboarding(context, step: OnboardingStep.sources),
    ),
  );
}

/// The quiet second action of an empty Home: what is on the network. Once
/// something was seen there the button says how much («Нашли рядом: 2»). The
/// network is watched for two minutes, as for our own servers
/// ([ServerFoundBanner]), then left alone.
class FoundNearbyButton extends StatefulWidget {
  const FoundNearbyButton({super.key});

  @override
  State<FoundNearbyButton> createState() => _FoundNearbyButtonState();
}

class _FoundNearbyButtonState extends State<FoundNearbyButton> {
  StreamSubscription<List<DiscoveredSource>>? _sub;
  Timer? _stop;
  int _count = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final services = Services.of(context);
    if (_sub != null || !services.discovery.supported) return;
    _sub = services.discovery.watch().listen((list) {
      if (!mounted) return;
      final l = context.l10n;
      final count = list
          .where((d) => sourceKindBadge(l, services, d.type) == null)
          .length;
      if (count != _count) setState(() => _count = count);
    }, onError: (Object _) {});
    _stop = Timer(const Duration(minutes: 2), () => _sub?.cancel());
  }

  @override
  void dispose() {
    _stop?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KButton(
      icon: Icons.travel_explore,
      tall: true,
      label: _count > 0 ? l.homeFoundNearby(_count) : l.onboardingFindAgain,
      onPressed: () => openOnboarding(context, step: OnboardingStep.sources),
    );
  }
}
