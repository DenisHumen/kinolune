// SPDX-License-Identifier: MPL-2.0
//
// "Who is watching?" (UI-015, 01 §2.5 item 2): at start when there are two
// or more profiles (can be turned off in Settings), and from Settings →
// Switch profile. Profiles with a PIN show a lock; leaving a kid profile
// asks for the parent PIN.

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaMotion;

import '../integration/library.dart' show LibraryProfile;
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../theme/tv_colours.dart';
import '../screens/detail_sections.dart' show heroTitleStyle;
import '../platform/app_menu.dart' show AppMenuModel;
import '../shell/app_shell.dart' show Section;
import '../tv_mode/parts/tv_parts.dart' show TvMatte, tvPx;
import '../tv_mode/shell/tv_top_bar.dart' show TvMattePlace, TvTopBar;
import '../widgets/focusable.dart';
import '../widgets/k_overlays.dart' show onCanvas;
import 'profile_avatar.dart';
import 'profile_flows.dart';

/// The picker as a whole screen: at start ([onDone] closes it) or pushed
/// from Settings (pops after a switch).
class ProfilePickerScreen extends StatelessWidget {
  const ProfilePickerScreen({
    super.key,
    this.atStart = false,
    this.canLeave = true,
  });

  /// Shown instead of the app at start; otherwise a pushed page.
  final bool atStart;

  /// False: pushed right after joining, there is nowhere to go back to.
  final bool canLeave;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final route = ModalRoute.of(context);
    final picker = SafeArea(
      // UI-080: the sides are in pageInsets.
      left: false,
      right: false,
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            24,
            d.pageInsets.right,
            24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                header: true,
                child: MediaQuery.withClampedTextScaling(
                  // As large as a hand already: at 200 % words would break.
                  maxScaleFactor: 1.5,
                  child: Text(
                    l.profilesWhoIsWatching,
                    textAlign: TextAlign.center,
                    style: heroTitleStyle(context, scale: d.isPhone ? .9 : .84),
                  ),
                ),
              ),
              SizedBox(height: d.isTv ? 34 : (d.isPhone ? 44 : 60)),
              ProfileGrid(
                onPicked: () {
                  // BUG-678: this page once, not Home under it after a
                  // double click.
                  if (!atStart && context.mounted && route!.isActive) {
                    Navigator.of(context).pop();
                  }
                },
              ),
              if (d.isTv && !atStart) const _PersonalButton(),
            ],
          ),
        ),
      ),
    );
    return Scaffold(
      key: ValueKey(atStart ? 'profile-picker-start' : 'profile-picker'),
      // The page says itself what it is: only the way back above it.
      appBar: atStart || !canLeave ? null : AppBar(),
      body: picker,
    );
  }
}

/// DSN-073: the way to «Personal» on a TV, where it is no tab of the bar.
class _PersonalButton extends StatelessWidget {
  const _PersonalButton();

  @override
  Widget build(BuildContext context) {
    final shell = AppMenuModel.instance.shell;
    final services = Services.of(context);
    if (shell == null ||
        !shell.mounted ||
        !shell.showPersonal ||
        services.profileControl.guest ||
        services.tvMode.personalTab.value) {
      return const SizedBox.shrink();
    }
    final label = context.l10n.navPersonal;
    return Padding(
      padding: EdgeInsets.only(top: tvPx(64)),
      child: KFocusable(
        key: const ValueKey('profile-personal'),
        onActivate: () {
          Navigator.of(context).pop();
          shell.openSection(Section.personal);
        },
        radius: 999,
        focusScale: 1,
        light: false,
        shadow: false,
        frame: false,
        semanticLabel: label,
        builder: (context, focused) => TvMattePlace(
          focused: focused,
          chosen: true,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tvPx(36),
              vertical: tvPx(16),
            ),
            child: ExcludeSemantics(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: tvPx(29),
                  fontWeight: FontWeight.w500,
                  color: TvMatte.ink(focused: focused),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The people as large discs of glass. The one that is pointed at, focused
/// or watching now is the lamp of the page; the picked one opens into the
/// app ([_grow]).
class ProfileGrid extends StatefulWidget {
  const ProfileGrid({super.key, this.onPicked});

  final VoidCallback? onPicked;

  @override
  State<ProfileGrid> createState() => _ProfileGridState();
}

class _ProfileGridState extends State<ProfileGrid> {
  /// Pointed at or in focus.
  int? _lit;

  /// Picked, while the PIN is asked for: still the lamp.
  int? _asked;

  /// The disc of the picked person opens over the app that is there already:
  /// it is gone while the first page draws itself, and holds nothing up.
  void _grow(OverlayState overlay, Rect from, LibraryProfile p) {
    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _Opening(
        from: from,
        profile: p,
        onDone: () => entry
          ..remove()
          ..dispose(),
      ),
    );
    overlay.insert(entry);
  }

  Future<void> _pick(BuildContext tile, LibraryProfile p) async {
    // BUG-678: a double click picks once.
    if (_asked != null) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final still = PaMotion.of(context).reduceMotion;
    final box = tile.findRenderObject();
    // On the canvas: the TV mode of a computer draws it larger.
    final from = box is RenderBox && box.hasSize
        ? Rect.fromPoints(
            onCanvas(context, box.localToGlobal(Offset.zero)),
            onCanvas(
              context,
              box.localToGlobal(box.size.bottomRight(Offset.zero)),
            ),
          )
        : null;
    setState(() => _asked = p.id);
    final bool switched;
    try {
      switched = await switchProfileFlow(context, p);
    } finally {
      if (mounted) setState(() => _asked = null);
    }
    if (!switched) return;
    if (!still && from != null && overlay != null && overlay.mounted) {
      _grow(overlay, from, p);
    }
    widget.onPicked?.call();
  }

  @override
  Widget build(BuildContext context) {
    final ctl = Services.of(context).profileControl;
    final d = KDensity.of(context);
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final all = ctl.all;
        // Before anyone is pointed at, the one who watched last is the lamp.
        final lamp = _asked ?? _lit ?? ctl.active?.id ?? all.firstOrNull?.id;
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: d.isPhone ? 12 : 28,
          runSpacing: d.isPhone ? 28 : 32,
          children: [
            for (final p in all)
              _ProfileTile(
                key: ValueKey('profile-tile-${p.id}'),
                profile: p,
                active: p.id == ctl.active?.id,
                lamp: p.id == lamp,
                onLit: (v) {
                  if (v) {
                    setState(() => _lit = p.id);
                  } else if (_lit == p.id) {
                    setState(() => _lit = null);
                  }
                },
                onTap: (tile) => unawaited(_pick(tile, p)),
              ),
            if (d.isTv && ctl.canBeGuest)
              _GuestTile(
                onTap: () {
                  ctl.watchAsGuest();
                  widget.onPicked?.call();
                },
              ),
          ],
        );
      },
    );
  }
}

/// «Просто посмотреть»: the last circle on a TV, nobody's
/// ([ProfileController.guest]).
class _GuestTile extends StatelessWidget {
  const _GuestTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    const size = _tvDisc;
    return SizedBox(
      width: size + 32,
      child: Column(
        children: [
          KFocusable(
            key: const ValueKey('profile-guest'),
            onActivate: onTap,
            radius: size / 2,
            light: false,
            focusScale: 1.08,
            semanticLabel: '${l.profilesGuest}, ${l.profilesGuestAbout}',
            builder: (context, focused) => DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: focused ? TvColours.focus : TvColours.matte,
              ),
              child: SizedBox.square(
                dimension: size,
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: size * .42,
                  color: focused ? TvColours.onFocus : TvColours.text,
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          ExcludeSemantics(
            child: Column(
              children: [
                Text(
                  l.profilesGuest,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: text.titleLarge?.copyWith(
                    color: KColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  l.profilesGuestAbout,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  style: text.bodySmall?.copyWith(color: KColors.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The disc of a person on a TV.
const _tvDisc = 132.0;

class _ProfileTile extends StatelessWidget {
  const _ProfileTile({
    super.key,
    required this.profile,
    required this.active,
    required this.lamp,
    required this.onLit,
    required this.onTap,
  });

  final LibraryProfile profile;
  final bool active, lamp;
  final ValueChanged<bool> onLit;
  final ValueChanged<BuildContext> onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    // DSN-030: large avatars on a computer and a TV; the focused or
    // pointed-at one lifts (×1.08), and its name under it brightens.
    final size = d.isTv
        ? _tvDisc
        : (d.isCompact(context)
              ? 118.0
              : (MediaQuery.sizeOf(context).width < 800 ? 140.0 : 168.0));
    final name = profileName(l, profile);
    final avatar = AvatarRef.parse(profile.avatar);
    // Seen from the sofa the discs of the others step back into the dark (the
    // veil of [KFocusable]); their names stay to be read.
    return SizedBox(
      width: size + 32,
      child: Column(
        children: [
          PersonLamp(
            key: ValueKey('profile-lamp-${profile.id}'),
            avatar: avatar,
            size: size,
            lit: lamp,
            // The sign of a child stands over the rim: the focusable cuts its
            // child to the disc.
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Builder(
                  builder: (tile) => KFocusable(
                    key: ValueKey('profile-pick-${profile.id}'),
                    onActivate: () => onTap(tile),
                    autofocus: active,
                    radius: size / 2,
                    light: false,
                    lift: true,
                    focusScale: d.isPhone ? 1.0 : 1.08,
                    semanticLabel: profile.hasPin
                        ? '$name, ${l.profilesHasPin}'
                        : name,
                    onHighlightChange: onLit,
                    builder: (context, focused) => ProfileAvatar(
                      avatar: avatar,
                      name: profile.name,
                      size: size,
                    ),
                  ),
                ),
                if (profile.isKid) KidBadge(size: size),
              ],
            ),
          ),
          SizedBox(height: d.isTv ? 18 : 16),
          GestureDetector(
            onTap: () => onTap(context),
            // The disc above is the button and says the name (BUG-402).
            excludeFromSemantics: true,
            child: ExcludeSemantics(
              child: Text.rich(
                TextSpan(
                  children: [
                    // In the line of the name: beside a name of two lines it
                    // stood away from it.
                    if (profile.hasPin)
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(end: 5),
                          child: Icon(
                            Icons.lock_outline_rounded,
                            size: 17,
                            color: KColors.textSecondary,
                          ),
                        ),
                      ),
                    TextSpan(text: name),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: lamp ? KColors.textPrimary : KColors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The disc of the picked person growing over the window and clearing.
class _Opening extends StatefulWidget {
  const _Opening({
    required this.from,
    required this.profile,
    required this.onDone,
  });

  final Rect from;
  final LibraryProfile profile;
  final VoidCallback onDone;

  @override
  State<_Opening> createState() => _OpeningState();
}

class _OpeningState extends State<_Opening>
    with SingleTickerProviderStateMixin {
  late final _t =
      AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 460),
        )
        ..addStatusListener((s) {
          if (s == AnimationStatus.completed) widget.onDone();
        })
        ..forward();

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: AnimatedBuilder(
        animation: _t,
        builder: (context, child) {
          final t = Curves.easeOutCubic.transform(_t.value);
          final from = widget.from;
          // A TV has a place for the one who watches: the circle flies there
          // (docs/design/tv-mode.md 10.9) and is it at the end.
          if (KDensity.of(context).isTv) {
            if (TvTopBar.who case final who?) {
              final to = Rect.fromPoints(
                onCanvas(context, who.topLeft),
                onCanvas(context, who.bottomRight),
              );
              return Stack(
                children: [
                  Positioned.fromRect(
                    rect: Rect.lerp(from, to, t)!,
                    child: KeyedSubtree(
                      key: const ValueKey('profile-flight'),
                      child: child!,
                    ),
                  ),
                ],
              );
            }
          }
          return Stack(
            children: [
              Positioned.fromRect(
                rect: Rect.fromCenter(
                  center: from.center,
                  width: from.width * (1 + 1.6 * t),
                  height: from.height * (1 + 1.6 * t),
                ),
                child: Opacity(opacity: 1 - t, child: child),
              ),
            ],
          );
        },
        child: FittedBox(
          child: Material(
            type: MaterialType.transparency,
            child: ProfileAvatar.of(widget.profile, size: 168),
          ),
        ),
      ),
    ),
  );
}
