// SPDX-License-Identifier: MPL-2.0
//
// BUG-729: on an iPhone a subtitle file is chosen in the window of the system.
import 'package:file_picker/file_picker.dart';
import 'package:file_picker_linux/file_picker_linux.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/subtitle_file_picker.dart';

class _Window extends FilePickerPlatform {
  PlatformFile? file;
  FileType? type;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    this.type = type;
    return file;
  }
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('an iPhone: any file of the system window', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final window = _Window();
    FilePickerPlatform.instance = window;
    final pick = subtitleFilePicker!;
    expect(await pick(), isNull);
    window.file = LinuxPlatformFile.fromPath('/tmp/Film.ass');
    expect(await pick(), Uri.file('/tmp/Film.ass').toFilePath());
    expect(window.type, FileType.any);
  });

  test('elsewhere the player has its own browser', () {
    for (final platform in TargetPlatform.values) {
      if (platform == TargetPlatform.iOS) continue;
      debugDefaultTargetPlatformOverride = platform;
      expect(subtitleFilePicker, isNull, reason: '$platform');
    }
  });
}
