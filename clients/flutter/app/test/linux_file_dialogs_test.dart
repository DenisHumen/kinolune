// SPDX-License-Identifier: MPL-2.0
//
// BUG-294: without a file window in the desktop portal the window of GTK
// opens; with one it never does.
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/platform/linux_file_dialogs.dart';

class _Portal extends FilePickerPlatform {
  _Portal(this.error, {this.folder});
  final Exception? error;
  final String? folder;
  int asked = 0;

  Future<T> _answer<T>(T value) async {
    asked++;
    if (error case final e?) throw e;
    return value;
  }

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => _answer(folder);

  @override
  Future<List<PlatformFile>> pickFiles({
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
  }) => _answer(const []);

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => _answer(null);
}

class _Gtk extends FileSelectorPlatform {
  _Gtk({this.path});
  final String? path;
  int opened = 0;
  List<XTypeGroup>? types;
  String? from;

  @override
  Future<String?> getDirectoryPathWithOptions(FileDialogOptions options) async {
    opened++;
    from = options.initialDirectory;
    return path;
  }

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened++;
    types = acceptedTypeGroups;
    return [if (path case final p?) XFile(p)];
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    opened++;
    from = options.initialDirectory;
    return path == null ? null : FileSaveLocation(path!);
  }
}

void main() {
  final missing = [
    DBusServiceUnknownException(
      DBusMethodErrorResponse('org.freedesktop.DBus.Error.ServiceUnknown'),
    ),
    DBusUnknownInterfaceException(
      DBusMethodErrorResponse('org.freedesktop.DBus.Error.UnknownInterface'),
    ),
    const SocketException('no session bus'),
  ];

  for (final e in missing) {
    test('a folder without a portal: ${e.runtimeType}', () async {
      final portal = _Portal(e), gtk = _Gtk(path: '/films');
      final d = LinuxFileDialogs(portal: portal, gtk: gtk);
      expect(await d.getDirectoryPath(), '/films');
      expect(await d.getDirectoryPath(), '/films');
      expect(portal.asked, 1, reason: 'asked once');
      expect(gtk.opened, 2);
      expect(gtk.from, Platform.environment['HOME'], reason: 'not in `/`');
      await d.getDirectoryPath(initialDirectory: '/media');
      expect(gtk.from, '/media');
    });
  }

  test('with a portal GTK stays closed, a cancel is a cancel', () async {
    final gtk = _Gtk(path: '/films');
    expect(
      await LinuxFileDialogs(
        portal: _Portal(null, folder: '/from-portal'),
        gtk: gtk,
      ).getDirectoryPath(),
      '/from-portal',
    );
    expect(
      await LinuxFileDialogs(
        portal: _Portal(null),
        gtk: gtk,
      ).getDirectoryPath(),
      isNull,
    );
    expect(gtk.opened, 0);
  });

  test('GTK shows only the files that fit', () async {
    final gtk = _Gtk(path: '/music/mix.m3u');
    final d = LinuxFileDialogs(portal: _Portal(missing.first), gtk: gtk);
    final files = await d.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['m3u', 'm3u8'],
    );
    expect(files.single.path, '/music/mix.m3u');
    expect(files.single.name, 'mix.m3u');
    expect(gtk.types!.single.extensions, ['m3u', 'm3u8']);
  });

  test('a file is saved where GTK says', () async {
    final dir = Directory.systemTemp.createTempSync('bug294');
    addTearDown(() => dir.deleteSync(recursive: true));
    final d = LinuxFileDialogs(
      portal: _Portal(missing.first),
      gtk: _Gtk(path: '${dir.path}/mix.m3u8'),
    );
    final at = await d.saveFile(
      fileName: 'mix.m3u8',
      bytes: utf8.encode('#EXTM3U'),
      mimeType: 'audio/x-mpegurl',
    );
    expect(at!.toFilePath(), '${dir.path}/mix.m3u8');
    expect(File(at.toFilePath()).readAsStringSync(), '#EXTM3U');
  });

  test('a disk that is full is not a missing portal', () async {
    final gtk = _Gtk(path: '/x');
    await expectLater(
      LinuxFileDialogs(
        portal: _Portal(const FileSystemException('full')),
        gtk: gtk,
      ).saveFile(fileName: 'a', bytes: Uint8List(0), mimeType: 'b'),
      throwsA(isA<FileSystemException>()),
    );
    expect(gtk.opened, 0);
  });
}
