// SPDX-License-Identifier: MPL-2.0
//
// UI-076: pictures that lie next to local films. The library looks for them
// in the background (a folder of a mapped network drive may take a second),
// so a card is drawn without its picture and once more when it is found.

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../integration/library.dart';

/// The poster of [item] for a widget: null while it is looked for, then
/// [context] is built again.
String? posterOf(BuildContext context, LibraryItem? item) {
  final folder = item?.posterFolder;
  if (folder != null) {
    InheritedModel.inheritFrom<_Found>(context, aspect: folder);
  }
  return item?.posterUrl;
}

/// [url], the cover of an album, an artist or a mix, taken from its track
/// [from]: like [posterOf], [context] is built again when it is found.
String? coverOf(BuildContext context, LibraryItem? from, String? url) {
  posterOf(context, from);
  return url;
}

/// Waits until the posters of [items] have been looked for, for code that
/// hands them to the system once; not longer than [atMost].
Future<void> findPosters(
  Iterable<LibraryItem?> items, {
  Duration atMost = const Duration(seconds: 5),
}) async {
  final looking = [
    for (final i in items)
      if (i != null && i.posterFolder != null) i.findPoster(),
  ];
  if (looking.isEmpty) return;
  await Future.wait(looking).timeout(atMost, onTimeout: () => const []);
}

/// Tells the widgets of [child] that used [posterOf] when a picture of
/// theirs has been found.
class LocalPictures extends StatefulWidget {
  const LocalPictures({
    super.key,
    required this.library,
    this.onFound,
    required this.child,
  });

  final Library library;

  /// For what is not a widget of [child] (the music in the system's media
  /// controls).
  final VoidCallback? onFound;
  final Widget child;

  @override
  State<LocalPictures> createState() => _LocalPicturesState();
}

class _LocalPicturesState extends State<LocalPictures> {
  StreamSubscription<String>? _sub;

  /// Found since the last build: many folders cost one build.
  Set<String> _folders = {};
  bool _told = true;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(LocalPictures old) {
    super.didUpdateWidget(old);
    if (!identical(old.library, widget.library)) _listen();
  }

  void _listen() {
    unawaited(_sub?.cancel());
    final library = widget.library;
    _sub = library is LibraryLocalPictures
        ? (library as LibraryLocalPictures).picturesFound.listen(_onFound)
        : null;
  }

  void _onFound(String folder) {
    if (_told) {
      _told = false;
      _folders = {};
      setState(() {});
    }
    _folders.add(folder);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_told) {
      _told = true;
      if (widget.onFound case final found?) {
        WidgetsBinding.instance.addPostFrameCallback((_) => found());
      }
    }
    return _Found(folders: _folders, child: widget.child);
  }
}

class _Found extends InheritedModel<String> {
  const _Found({required this.folders, required super.child});

  final Set<String> folders;

  @override
  bool updateShouldNotify(_Found old) => !identical(folders, old.folders);

  @override
  bool updateShouldNotifyDependent(_Found old, Set<String> dependencies) =>
      dependencies.any(folders.contains);
}
