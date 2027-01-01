// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../services/app_services.dart';
import 'movie_detail_screen.dart';
import 'show_detail_screen.dart';

/// Keeps an open title page on its title when the recognition changes
/// (BUG-322). The page is opened with a [LibraryItem], a copy of what the
/// library knew then. After «Исправить распознавание», or a metadata run in
/// the background, the title, the pictures and the description are others:
/// the item is read again, and a page of another title starts anew.
class FollowedItem extends StatefulWidget {
  const FollowedItem({super.key, required this.item, required this.builder});
  final LibraryItem item;

  /// The page of the item as it is now; the key changes with the title.
  final Widget Function(LibraryItem item, Key key) builder;

  /// A fix of the item [from] was saved: when it joined another work of the
  /// library, or changed its type, the page around [context] goes there.
  static void fixed(BuildContext context, String from, FixReport report) {
    if (!context.mounted) return;
    final state = context.findAncestorStateOfType<_FollowedItemState>();
    if (state == null || state._id != from) return;
    state._follow('${report.kind == 'movie' ? 'm' : 's'}${report.workId}');
  }

  @override
  State<FollowedItem> createState() => _FollowedItemState();
}

class _FollowedItemState extends State<FollowedItem> {
  late LibraryItem _item = widget.item;

  /// The item read; another than [_item]'s after a fix that joined works.
  late String _id = widget.item.id;

  /// The item as the library had it at the last read; null before the
  /// first. The page may be opened with less than the library knows (a
  /// search hit), so only a change between two reads counts.
  LibraryItem? _known;
  int _title = 0;
  ReviewInbox? _inbox;
  StreamSubscription<void>? _changes;
  bool _reading = false;
  bool _again = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inbox = Services.of(context).reviewInbox;
    if (identical(inbox, _inbox)) return;
    unawaited(_changes?.cancel());
    _inbox = inbox;
    _changes = inbox?.changes.listen((_) => _read());
    if (inbox != null) unawaited(_read());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  void _follow(String id) {
    _id = id;
    unawaited(_read());
  }

  Future<void> _read() async {
    if (_reading) {
      _again = true;
      return;
    }
    _reading = true;
    try {
      do {
        _again = false;
        final id = _id;
        final now = await Services.read(context).library.item(id);
        if (!mounted) return;
        if (now != null && id == _id) _take(now);
      } while (_again);
    } catch (e) {
      debugPrint('Item $_id not read: $e');
    } finally {
      _reading = false;
    }
  }

  void _take(LibraryItem now) {
    final known = _known ?? (now.id == _item.id ? null : _item);
    _known = now;
    if (known == null) return;
    final other =
        now.id != known.id ||
        now.tmdbId != known.tmdbId ||
        now.title != known.title ||
        now.year != known.year;
    final looks =
        now.storedPosterUrl != known.storedPosterUrl ||
        now.backdropUrl != known.backdropUrl ||
        now.overview != known.overview;
    // BUG-758: a second version came, or the file it plays is another one.
    final plays =
        now.versionCount != known.versionCount ||
        now.filePath != known.filePath ||
        now.durationMs != known.durationMs;
    if (!other && !looks && !plays) return;
    setState(() {
      _item = now;
      if (other) _title++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final key = ValueKey('title-$_title');
    if ((_item.kind == ItemKind.show) == (widget.item.kind == ItemKind.show)) {
      return widget.builder(_item, key);
    }
    // A film that turned out to be a series, or the other way round.
    return _item.kind == ItemKind.show
        ? ShowDetailScreen(key: key, show: _item)
        : MovieDetailScreen(key: key, item: _item);
  }
}
