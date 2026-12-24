// SPDX-License-Identifier: MPL-2.0
//
// UI-079: «File → Open…» and «Open Recent» of the macOS menu bar. The runner
// (macos/Runner/OpenFiles.swift) shows the panel and keeps the list with
// bookmarks, so that the sandboxed build may read the files again.
//
// The list belongs to the profile. With App Lock, a PIN or a restricted
// profile there is none, and what was kept is deleted.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../profiles/profile_controller.dart';

/// A file opened before.
class RecentFile {
  const RecentFile(this.path, this.name);

  final String path;
  final String name;
}

/// Where a file lies for the library (see [OpenRecent.places]).
typedef FilePlaces = ({String? path, String? share});

class OpenRecent extends ChangeNotifier {
  OpenRecent({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('app.kinolune/open-files');

  static OpenRecent instance = OpenRecent();

  final MethodChannel _channel;
  ProfileController? _control;
  String? _profile;
  bool _private = true;
  bool _notifyScheduled = false;
  List<RecentFile> _files = const [];

  static bool get _onMac =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// Newest first; null where there is no «Open Recent».
  List<RecentFile>? get files => !_onMac || _private ? null : _files;

  /// The profile whose files are listed: the active one of [control].
  void follow(ProfileController control) {
    if (!_onMac || identical(control, _control)) return;
    _control?.removeListener(_changed);
    _control = control..addListener(_changed);
    _profile = null;
    _changed();
  }

  void _changed() {
    final p = _control!;
    final private =
        p.appLock ||
        p.locked ||
        p.restricted ||
        p.justWatchActive ||
        (p.active?.hasPin ?? false);
    final profile = p.active?.syncId ?? 'default';
    if (profile == _profile && private == _private) return;
    _profile = profile;
    _private = private;
    _set(const []);
    unawaited(private ? _invoke('forget') : _list('recents'));
  }

  /// The files the user picks in the open panel, as `file://` URIs.
  Future<List<String>> pick() async => [
    for (final f in await _invoke('panel') as List? ?? const [])
      if (f is String) f,
  ];

  /// [paths] were opened.
  Future<void> note(List<String> paths) async {
    if (paths.isEmpty || files == null) return;
    await _list('note', {'paths': paths});
  }

  /// The URI of [file] where it is now; null when it is gone.
  Future<String?> open(RecentFile file) async =>
      await _invoke('openRecent', {'path': file.path}) as String?;

  Future<void> clear() async {
    _set(const []);
    await _invoke('forget');
  }

  /// [path] with composed letters, as the library keeps names, and its place
  /// `/share/folder/film.mkv` on the server when the Finder mounted it.
  Future<FilePlaces> places(String path) async {
    final places = _onMac ? await _invoke('places', {'path': path}) : null;
    if (places is! Map) return (path: null, share: null);
    return (path: places['path'] as String?, share: places['share'] as String?);
  }

  Future<void> _list(String method, [Map<String, Object?>? args]) async {
    final profile = _profile;
    final list = await _invoke(method, args);
    // Another profile by now.
    if (list is! List || profile != _profile || _private) return;
    _set([
      for (final f in list)
        if (f case {'path': final String path, 'name': final String name})
          RecentFile(path, name),
    ]);
  }

  Future<Object?> _invoke(String method, [Map<String, Object?>? args]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, {
        'profile': _profile ?? '',
        ...?args,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('Open files: $method failed: $e');
      return null;
    }
  }

  /// Out of the build of the shell: the menu bar sits above it.
  void _set(List<RecentFile> files) {
    _files = files;
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      notifyListeners();
    });
  }
}
