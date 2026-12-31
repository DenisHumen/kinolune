// SPDX-License-Identifier: MPL-2.0
//
// BUG-216: on iPhone and iPad a path is not enough to read a folder outside
// the app (iCloud Drive, a USB drive, another app's folder): the system lets
// in only the app that keeps the folder's bookmark and opens it on every
// start, and once more when a drive is connected later (BUG-266). The runner
// (ios/Runner/FolderAccess.swift) shows the picker, keeps the bookmarks and
// opens them; elsewhere the path is enough.

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class FolderAccess {
  FolderAccess({MethodChannel? channel, bool? onIos})
    : _channel = channel ?? const MethodChannel('app.kinolune/folders'),
      _onIos =
          onIos ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  static FolderAccess instance = FolderAccess();

  final MethodChannel _channel;
  final bool _onIos;

  /// A path typed by hand opens nothing here: only the picker lets in.
  bool get byPickerOnly => _onIos;

  /// The folder the user chooses; null if they close the picker.
  Future<String?> pick({String? title}) => _onIos
      ? _channel.invokeMethod<String>('pick')
      : FilePicker.getDirectoryPath(dialogTitle: title);

  /// Opens the folders chosen before; call it before anything reads them, and
  /// again when one may be there that was not (open ones stay as they are).
  /// The answer: folders that are at another path now, old to new. A folder
  /// that is slow to open (a drive that is not connected) does not hold the
  /// start for longer than [wait].
  Future<Map<String, String>> restore({
    Duration wait = const Duration(seconds: 2),
  }) async {
    if (!_onIos) return const {};
    try {
      final moved = await _channel
          .invokeMapMethod<String, String>('restore')
          .timeout(wait);
      return moved ?? const {};
    } on TimeoutException {
      return const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException catch (e) {
      debugPrint('Folders are not open: $e');
      return const {};
    }
  }

  /// UI-076: the first screen waits for the folders of [restored] only this
  /// long: a poster kept next to a film there is drawn at once, and a drive
  /// that is not connected does not hold the start.
  static Future<void> soon(Future<Map<String, String>> restored) => restored
      .timeout(const Duration(milliseconds: 250), onTimeout: () => const {});

  /// The app uses the new paths of [restore] now; until then every start
  /// brings them again.
  Future<void> followed(Map<String, String> moved) => _tell('followed', moved);

  /// The app no longer needs [path] (its source is removed).
  Future<void> forget(String path) => _tell('forget', path);

  Future<void> _tell(String method, Object arguments) async {
    if (!_onIos) return;
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Nothing is kept without the runner.
    }
  }
}
