// SPDX-License-Identifier: MPL-2.0
//
// SUB-042: the photo of the account in the round place of the person. Without
// one, until it is here and when it does not open, the disc of the profile
// stands there as before.

import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart' show PaSpectralEdge;

import '../profiles/profile_avatar.dart';
import 'account_avatar.dart';

class AccountPhoto extends StatelessWidget {
  const AccountPhoto({
    super.key,
    required this.photo,
    required this.avatar,
    required this.name,
    required this.size,
  });

  /// Null: no account in this build.
  final AccountAvatar? photo;

  /// The profile that watches now.
  final AvatarRef avatar;
  final String name;
  final double size;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([photo]),
    builder: (context, _) {
      final disc = ProfileAvatar(avatar: avatar, name: name, size: size);
      final image = photo?.image;
      if (image == null) return disc;
      final round = ClipOval(
        child: Image(
          key: const ValueKey('account-photo'),
          image: image,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          // The name beside it is what is read.
          excludeFromSemantics: true,
          frameBuilder: (_, child, frame, sync) =>
              frame == null && !sync ? disc : child,
          errorBuilder: (_, _, _) => disc,
        ),
      );
      return SizedBox.square(
        dimension: size,
        // The rim of glass, as on the disc of a person.
        child: size < 56
            ? round
            : PaSpectralEdge(
                radius: size / 2,
                scale: size >= 100 ? 1.5 : 1.1,
                child: round,
              ),
      );
    },
  );
}
