// SPDX-License-Identifier: MPL-2.0
//
// SUB-043 (ADR-0263): the four pictures a new device and the ones the person
// already uses show side by side. The core gives four numbers; which picture
// a number is, is settled here and must be the same in every build and on
// Apple TV.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';

/// The 64 pictures by their number. Never change the order or a picture:
/// the other device may run another version of the app.
const joinPictureSet = <(String, IconData)>[
  ('moon', Icons.bedtime_rounded),
  ('anchor', Icons.anchor_rounded),
  ('key', Icons.vpn_key_rounded),
  ('sun', Icons.wb_sunny_rounded),
  ('star', Icons.star_rounded),
  ('cloud', Icons.cloud_rounded),
  ('umbrella', Icons.umbrella_rounded),
  ('lightning', Icons.bolt_rounded),
  ('flower', Icons.local_florist_rounded),
  ('tree', Icons.park_rounded),
  ('paw', Icons.pets_rounded),
  ('sailboat', Icons.sailing_rounded),
  ('plane', Icons.flight_rounded),
  ('car', Icons.directions_car_rounded),
  ('bicycle', Icons.pedal_bike_rounded),
  ('train', Icons.train_rounded),
  ('rocket', Icons.rocket_launch_rounded),
  ('cake', Icons.cake_rounded),
  ('cup', Icons.local_cafe_rounded),
  ('pizza', Icons.local_pizza_rounded),
  ('icecream', Icons.icecream_rounded),
  ('burger', Icons.lunch_dining_rounded),
  ('fish', Icons.set_meal_rounded),
  ('egg', Icons.egg_rounded),
  ('house', Icons.home_rounded),
  ('castle', Icons.castle_rounded),
  ('watch', Icons.watch_rounded),
  ('camera', Icons.photo_camera_rounded),
  ('piano', Icons.piano_rounded),
  ('note', Icons.music_note_rounded),
  ('headphones', Icons.headphones_rounded),
  ('book', Icons.menu_book_rounded),
  ('brush', Icons.brush_rounded),
  ('scissors', Icons.content_cut_rounded),
  ('wrench', Icons.build_rounded),
  ('hammer', Icons.hardware_rounded),
  ('bulb', Icons.lightbulb_rounded),
  ('flame', Icons.local_fire_department_rounded),
  ('drop', Icons.water_drop_rounded),
  ('snowflake', Icons.ac_unit_rounded),
  ('mountains', Icons.terrain_rounded),
  ('padlock', Icons.lock_rounded),
  ('envelope', Icons.mail_rounded),
  ('chair', Icons.chair_rounded),
  ('bed', Icons.bed_rounded),
  ('bath', Icons.bathtub_rounded),
  ('backpack', Icons.backpack_rounded),
  ('diamond', Icons.diamond_rounded),
  ('heart', Icons.favorite_rounded),
  ('trophy', Icons.emoji_events_rounded),
  ('ball', Icons.sports_soccer_rounded),
  ('die', Icons.casino_rounded),
  ('puzzle', Icons.extension_rounded),
  ('robot', Icons.smart_toy_rounded),
  ('rabbit', Icons.cruelty_free_rounded),
  ('beetle', Icons.bug_report_rounded),
  ('flag', Icons.flag_rounded),
  ('hanger', Icons.checkroom_rounded),
  ('scales', Icons.balance_rounded),
  ('piggybank', Icons.savings_rounded),
  ('globe', Icons.public_rounded),
  ('hourglass', Icons.hourglass_bottom_rounded),
  ('bell', Icons.notifications_rounded),
  ('tractor', Icons.agriculture_rounded),
];

/// «луна, якорь, ключ, солнце» for a screen reader.
String joinPictureNames(AppLocalizations l, List<int> ids) => ids
    .map((i) => l.joinPictureName(joinPictureSet[i % joinPictureSet.length].$1))
    .join(', ');

/// The four pictures in a row, each on a plate of its own.
class JoinPictures extends StatelessWidget {
  const JoinPictures(this.ids, {super.key});

  final List<int> ids;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final l = context.l10n;
    final gap = d.isTv ? 14.0 : 10.0;
    return Semantics(
      container: true,
      label: l.joinPicturesRead(joinPictureNames(l, ids)),
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: d.isTv ? 378 : 334),
        // One row, always: in two rows they would be compared in the wrong
        // order.
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final (n, id) in ids.indexed) ...[
              if (n > 0) SizedBox(width: gap),
              Expanded(
                child: AspectRatio(
                  aspectRatio: 1,
                  child: LayoutBuilder(
                    builder: (context, box) => DecoratedBox(
                      key: ValueKey('join-picture-$n'),
                      decoration: BoxDecoration(
                        color: KColors.overlay(.08),
                        borderRadius: BorderRadius.circular(box.maxWidth * .28),
                      ),
                      child: Icon(
                        joinPictureSet[id % joinPictureSet.length].$2,
                        size: box.maxWidth * .56,
                        color: KColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
