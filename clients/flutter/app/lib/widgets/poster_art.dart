// SPDX-License-Identifier: MPL-2.0
//
// The poster of a movie or a show. A rare title no provider has a poster
// of shows a frame of its own file instead of a drawn tile (META-043).

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../services/app_services.dart';
import 'artwork.dart';
import 'local_pictures.dart';
import 'video_frame_image.dart';

class PosterArt extends StatelessWidget {
  const PosterArt({super.key, required this.item, this.url, this.subtitle});

  final LibraryItem item;

  /// Shown instead of the item's own poster (a season's).
  final String? url;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final poster = url ?? posterOf(context, item);
    final art = Artwork(
      url: poster,
      seed: item.id,
      style: ArtStyle.poster,
      title: item.title,
      subtitle: subtitle,
    );
    if (poster != null && poster.isNotEmpty) return art;
    if (item.kind != ItemKind.movie && item.kind != ItemKind.show) return art;
    return switch (Services.of(context).library) {
      final LibraryTitleFrames frames => VideoFrameImage(
        key: ValueKey('title-frame-box-${item.id}'),
        load: () => frames.titleFrame(item.id),
        imageKey: ValueKey('title-frame-${item.id}'),
        fallback: art,
      ),
      _ => art,
    };
  }
}
