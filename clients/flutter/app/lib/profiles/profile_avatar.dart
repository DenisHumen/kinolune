// SPDX-License-Identifier: MPL-2.0
//
// Profile avatars (UI-015): a colour with the first letter of the name
// (`color:<c>`, as the first-run setup UI-004 stores it) or a colour with a
// picture (`icon:<i>:<c>`). The core keeps the reference as text.
//
// TWI-032: the Twitch avatar of the signed-in user,
// `twitch:<user_id>;<previous>;<profile_image_url>`. The previous colour or
// picture comes back when Twitch is signed out (and is the fallback while
// the picture loads). The public picture URL travels with the profile to
// the other devices (ADR-0102), each downloads the picture itself; no
// token ever does.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;

import '../integration/library.dart' show LibraryProfile;
import '../l10n/l10n.dart';
import '../services/local_profile.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/art_room.dart';
import '../widgets/focusable.dart';
import '../widgets/round_photo.dart';
import '../widgets/comes_to_chosen.dart';

/// Pictures for avatars, by index.
const kProfileAvatarIcons = <IconData>[
  Icons.face_rounded,
  Icons.pets_rounded,
  Icons.rocket_launch_rounded,
  Icons.star_rounded,
  Icons.sports_esports_rounded,
  Icons.music_note_rounded,
  Icons.cruelty_free_rounded,
  Icons.sports_soccer_rounded,
  Icons.palette_rounded,
  Icons.emoji_nature_rounded,
];

/// A parsed avatar reference.
class AvatarRef {
  const AvatarRef({
    this.color = 0,
    this.icon,
    this.twitchUserId,
    this.twitchUrl,
  });

  /// Index into [kProfileAvatarColors].
  final int color;

  /// Index into [kProfileAvatarIcons]; null = the initial of the name.
  final int? icon;

  /// The Twitch user whose avatar this is (TWI-032); null: [color] and
  /// [icon] only.
  final String? twitchUserId;

  /// The Twitch picture as last seen (`profile_image_url`).
  final String? twitchUrl;

  bool get isTwitch => twitchUserId != null;

  /// The longest reference the core keeps.
  static const maxLength = 256;

  static int _index(String? s, int length) {
    final i = int.tryParse(s ?? '') ?? 0;
    return i >= 0 && i < length ? i : 0;
  }

  /// `color:3`, `icon:2:5`, `twitch:<id>;<one of those>;<url>`; anything
  /// else is colour 0 with the initial.
  static AvatarRef parse(String? ref) {
    final r = ref ?? '';
    if (r.startsWith('twitch:')) {
      final parts = r.substring('twitch:'.length).split(';');
      final id = parts[0];
      if (id.isEmpty) return const AvatarRef();
      final base = parse(parts.length > 1 ? parts[1] : null);
      final url = parts.length > 2 ? parts.sublist(2).join(';') : '';
      return AvatarRef(
        color: base.color,
        icon: base.icon,
        twitchUserId: id,
        twitchUrl: url.isEmpty ? null : url,
      );
    }
    final parts = r.split(':');
    final colors = kProfileAvatarColors.length;
    if (parts.length == 2 && parts[0] == 'color') {
      return AvatarRef(color: _index(parts[1], colors));
    }
    if (parts.length == 3 && parts[0] == 'icon') {
      return AvatarRef(
        color: _index(parts[2], colors),
        icon: _index(parts[1], kProfileAvatarIcons.length),
      );
    }
    return const AvatarRef();
  }

  String get _base => icon == null ? 'color:$color' : 'icon:$icon:$color';

  String get ref {
    final id = twitchUserId;
    if (id == null) return _base;
    final bare = 'twitch:$id;$_base';
    final full = twitchUrl == null ? bare : '$bare;$twitchUrl';
    // A URL too long for the core: the picture comes from this device's
    // account only.
    return full.length <= maxLength ? full : bare;
  }

  /// The colour or picture under the Twitch avatar (the one to go back to).
  AvatarRef get base => AvatarRef(color: color, icon: icon);

  /// Its colour.
  Color get colour =>
      kProfileAvatarColors[color.clamp(0, kProfileAvatarColors.length - 1)];

  /// The light a person throws on the page (DSN-054): the colour, as bright
  /// as a lamp of it would be.
  Color get light {
    final hsl = HSLColor.fromColor(colour);
    return hsl
        .withLightness(math.max(hsl.lightness, .52))
        .withSaturation((hsl.saturation * 1.35).clamp(0, 1))
        .toColor();
  }

  /// A colour or picture of one's own: no Twitch avatar any more.
  AvatarRef withColor(int c) => AvatarRef(color: c, icon: icon);
  AvatarRef withIcon(int? i) => AvatarRef(color: color, icon: i);

  /// The Twitch avatar of [userId] over this colour or picture.
  AvatarRef withTwitch(String userId, String? url) =>
      AvatarRef(color: color, icon: icon, twitchUserId: userId, twitchUrl: url);

  @override
  bool operator ==(Object other) =>
      other is AvatarRef &&
      other.color == color &&
      other.icon == icon &&
      other.twitchUserId == twitchUserId &&
      other.twitchUrl == twitchUrl;

  @override
  int get hashCode => Object.hash(color, icon, twitchUserId, twitchUrl);
}

/// Whether [ref] is a standard avatar (a colour or a picture): the Twitch
/// avatar is set on it by itself after signing in (TWI-032).
bool isStandardAvatar(String? ref) {
  final r = ref ?? '';
  return r.isEmpty || r.startsWith('color:') || r.startsWith('icon:');
}

/// The display name of [p]: the first profile has none until named.
String profileName(AppLocalizations l, LibraryProfile p) =>
    p.name.trim().isEmpty ? l.profilesDefaultName : p.name;

/// A person's disc is lit from the upper left, as all glass is.
RadialGradient _glassOf(Color c) => RadialGradient(
  center: const Alignment(-.42, -.62),
  radius: 1.15,
  colors: [
    Color.lerp(c, KColors.onArt, .16)!,
    c,
    Color.lerp(c, KColors.scrimStrong, .55)!.withValues(alpha: 1),
  ],
  stops: const [0, .42, 1],
);

/// A round avatar.
class ProfileAvatar extends StatelessWidget {
  const ProfileAvatar({
    super.key,
    required this.avatar,
    required this.name,
    this.size = 40,
    this.kid = false,
  });

  ProfileAvatar.of(LibraryProfile p, {Key? key, double size = 40})
    : this(
        key: key,
        avatar: AvatarRef.parse(p.avatar),
        name: p.name,
        size: size,
        kid: p.isKid,
      );

  final AvatarRef avatar;
  final String name;
  final double size;

  /// Draws a small kid badge.
  final bool kid;

  @override
  Widget build(BuildContext context) {
    final runes = name.trim().runes;
    final initial = runes.isEmpty
        ? ''
        : String.fromCharCode(runes.first).toUpperCase();
    final icon = avatar.icon;
    // The letter is a picture: the name beside it is what is read (VoiceOver
    // said «Denis, D»).
    final plain = ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: _glassOf(avatar.colour),
        ),
        child: Center(
          child: icon != null
              ? Icon(
                  kProfileAvatarIcons[icon],
                  size: size * .5,
                  color: KColors.onArt,
                )
              : initial.isEmpty
              ? Icon(Icons.person, size: size * .5, color: KColors.onArt)
              : Text(
                  initial,
                  // A picture of a letter: it does not grow with the text.
                  textScaler: TextScaler.noScaling,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontSize: size * .42,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0,
                    color: KColors.onArt,
                  ),
                ),
        ),
      ),
    );
    final twitchId = avatar.twitchUserId;
    Widget circle = twitchId == null
        ? SizedBox.square(dimension: size, child: plain)
        : RoundPhoto(
            key: const ValueKey('profile-avatar-twitch'),
            url: avatar.twitchUrl,
            seed: 'avatar-twitch-$twitchId',
            size: size,
            fallback: plain,
          );
    // A large one is a disc of glass: the light runs along its rim. In a row
    // of settings that would be a hair too much.
    if (size >= 56) {
      circle = PaSpectralEdge(
        radius: size / 2,
        scale: size >= 100 ? 1.5 : 1.1,
        child: circle,
      );
    }
    if (!kid) return SizedBox.square(dimension: size, child: circle);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(child: circle),
          KidBadge(size: size),
        ],
      ),
    );
  }
}

/// The sign of a child's profile on a disc of [size], in a [Stack].
class KidBadge extends StatelessWidget {
  const KidBadge({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Positioned(
    right: -2,
    bottom: -2,
    child: IgnorePointer(
      child: Container(
        padding: EdgeInsets.all(size * .05),
        decoration: BoxDecoration(
          color: KColors.bgBase,
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.child_care_rounded,
          size: size * .28,
          color: KColors.textPrimary,
        ),
      ),
    ),
  );
}

/// Colours and pictures to choose from (focusable for the remote).
class AvatarPicker extends StatelessWidget {
  const AvatarPicker({
    super.key,
    required this.value,
    required this.name,
    required this.onChanged,
  });

  final AvatarRef value;
  final String name;
  final ValueChanged<AvatarRef> onChanged;

  Widget _choice({
    required Key key,
    required bool selected,
    required String label,
    required VoidCallback onTap,
    required Widget child,
    bool autofocus = false,
  }) => KFocusable(
    key: key,
    autofocus: autofocus,
    onActivate: onTap,
    radius: 999,
    light: false,
    semanticLabel: label,
    // BUG-187: screen readers hear which one is chosen.
    selected: selected,
    // The chosen one stands in a ring of its own light; the white line is
    // the focus and nothing else (DSN-053).
    builder: (context, focused) => PaSpectralEdge(
      radius: 999,
      light: PaEdgeLight.lit,
      visible: selected && !focused,
      scale: 1.2,
      child: AnimatedPadding(
        duration: PaMotion.of(context).fast,
        padding: EdgeInsets.all(selected ? _ringed : 2),
        child: child,
      ),
    ),
  );

  static const _side = 46.0;

  /// The room between the chosen disc and its ring.
  static const _ringed = 5.0;

  Widget _row(
    BuildContext context,
    String title,
    int chosen,
    List<Widget> children,
  ) => Column(
    children: [
      // Read on its own, not glued to the next title (BUG-504).
      Semantics(
        container: true,
        header: true,
        child: Text(
          title,
          style: Theme.of(context).textTheme.titleSmall
              ?.copyWith(color: KColors.textSecondary),
        ),
      ),
      const SizedBox(height: 10),
      // On a TV the line of the focus stands clear of the neighbours.
      ComesToChosen(
        chosen: chosen,
        count: children.length,
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: KDensity.of(context).isTv ? 8 : 0,
          runSpacing: KDensity.of(context).isTv ? 8 : 0,
          children: [
            // Every one has the place of the chosen one with its ring: the
            // chosen one neither drops out of the row nor moves it.
            for (final child in children)
              SizedBox.square(
                dimension: _side + 2 * _ringed,
                child: Center(child: child),
              ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    Widget disc(AvatarRef a) => SizedBox.square(
      dimension: _side,
      child: Center(
        child: LayoutBuilder(
          builder: (context, box) => ProfileAvatar(
            avatar: a,
            name: name,
            size: box.biggest.shortestSide,
          ),
        ),
      ),
    );
    Widget bare(Color c) => SizedBox.square(
      dimension: _side,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: _glassOf(c),
        ),
      ),
    );
    return Column(
      children: [
        _row(context, l.profilesAvatarColor, value.color, [
          for (var i = 0; i < kProfileAvatarColors.length; i++)
            _choice(
              key: ValueKey('profile-avatar-color-$i'),
              selected: value.color == i,
              // The name field would open the keyboard over the page.
              autofocus: KDensity.of(context).isTv && value.color == i,
              label: l.onboardingProfileAvatarItem(i + 1),
              onTap: () => onChanged(value.withColor(i)),
              child: bare(kProfileAvatarColors[i]),
            ),
        ]),
        const SizedBox(height: 20),
        _row(context, l.profilesAvatarPicture, (value.icon ?? -1) + 1, [
          _choice(
            key: const ValueKey('profile-avatar-icon-none'),
            selected: value.icon == null,
            label: l.profilesAvatarInitial,
            onTap: () => onChanged(value.withIcon(null)),
            child: disc(value.withIcon(null)),
          ),
          for (var i = 0; i < kProfileAvatarIcons.length; i++)
            _choice(
              key: ValueKey('profile-avatar-icon-$i'),
              selected: value.icon == i,
              label: l.profilesAvatarPictureItem(i + 1),
              onTap: () => onChanged(value.withIcon(i)),
              child: disc(value.withIcon(i)),
            ),
        ]),
      ],
    );
  }
}

/// A person as the lamp of the page (DSN-054): [child], the disc, lights the
/// room round it with the person's colour.
class PersonLamp extends StatelessWidget {
  const PersonLamp({
    super.key,
    required this.avatar,
    required this.size,
    required this.child,
    this.lit = true,
  });

  final AvatarRef avatar;
  final double size;
  final Widget child;

  /// One lamp to a page: of several people the one that is pointed at.
  final bool lit;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      // The light is wider than the disc: it stands in it.
      if (lit)
        Positioned(
          left: -size * .6,
          right: -size * .6,
          top: -size * .6,
          bottom: -size * .6,
          child: IgnorePointer(
            child: ColourRoomSource(
              colour: avatar.light,
              place: key,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      child,
    ],
  );
}
