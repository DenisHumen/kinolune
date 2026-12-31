// SPDX-License-Identifier: MPL-2.0
//
// The right to read videos and music of an Android phone.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

enum StorageAnswer {
  allowed,
  denied,

  /// Android 14: the user picked single videos, so a folder looks empty
  /// (BUG-470).
  someFiles,

  /// Android asks twice at most: after the second refusal only its own
  /// settings can give the right (BUG-469).
  onlyInSettings,
}

class StorageAccess {
  const StorageAccess();

  /// Tests put their own here.
  static StorageAccess instance = const StorageAccess();

  /// Asks the system, or answers at once when it was asked before.
  Future<StorageAnswer> ask() async {
    if (kIsWeb || !Platform.isAndroid) return StorageAnswer.allowed;
    final answers = await [
      Permission.videos,
      Permission.audio,
      Permission.storage,
    ].request();
    // Even with music allowed: a folder of films would be empty.
    if (answers[Permission.videos]!.isLimited) return StorageAnswer.someFiles;
    final statuses = answers.values;
    if (statuses.any((s) => s.isGranted)) {
      return StorageAnswer.allowed;
    }
    // A right this Android version does not have is never «denied forever».
    return statuses.any((s) => s.isPermanentlyDenied)
        ? StorageAnswer.onlyInSettings
        : StorageAnswer.denied;
  }

  /// Opens the page of this app in the system settings.
  Future<void> openSettings() => openAppSettings();
}
