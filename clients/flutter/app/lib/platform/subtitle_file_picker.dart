// SPDX-License-Identifier: MPL-2.0

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

/// The window of the Files app for a subtitle file: an iPhone shows the
/// player's own browser nothing but the documents of the app (BUG-729). Null
/// elsewhere: the browser sees the disk there.
Future<String?> Function()? get subtitleFilePicker =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS ? _pick : null;

/// Any file: the system has no type for some subtitle files and would grey
/// them out. The player checks the name.
Future<String?> _pick() async => (await FilePicker.pickFile())?.path;
