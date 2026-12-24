// SPDX-License-Identifier: MPL-2.0
//
// BUG-294: on Linux the file picker asks the desktop portal
// (org.freedesktop.portal.FileChooser). A system without one, or with one
// that has no file window (Sway and Hyprland with only their own portal),
// answered with an error, and no folder could be added to the library. There
// the window of GTK opens: the app is linked with it anyway.

import 'dart:async';
import 'dart:io';

import 'package:file_picker_linux/file_picker_linux.dart';
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:file_selector_linux/file_selector_linux.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';

class LinuxFileDialogs extends FilePickerPlatform {
  LinuxFileDialogs({FilePickerPlatform? portal, FileSelectorPlatform? gtk})
    : _portal = portal ?? FilePickerLinux(),
      _gtk = gtk ?? FileSelectorLinux();

  /// The dialogs of every `FilePicker` call; nothing to do off Linux.
  static void install() {
    if (!kIsWeb && Platform.isLinux) {
      FilePickerPlatform.instance = LinuxFileDialogs();
    }
  }

  final FilePickerPlatform _portal;
  final FileSelectorPlatform _gtk;

  /// The portal did not answer once: the next dialog does not ask it again.
  bool _noPortal = false;

  Future<T> _ask<T>(
    Future<T> Function() portal,
    Future<T> Function() gtk,
  ) async {
    if (!_noPortal) {
      try {
        return await portal();
      } on FileSystemException {
        // The dialog worked, the file did not.
        rethrow;
      } on Exception catch (e) {
        debugPrint('No file window of the desktop portal, GTK opens its: $e');
        _noPortal = true;
      }
    }
    return gtk();
  }

  /// GTK starts in the folder the app was started in: `/` from a menu, where
  /// nothing can be saved.
  static String? _start(String? directory) =>
      directory ?? Platform.environment['HOME'];

  static List<XTypeGroup> _types(FileType type, List<String>? extensions) => [
    if (type == FileType.custom && extensions != null)
      XTypeGroup(
        label: [for (final e in extensions) '*.$e'].join(', '),
        extensions: extensions,
      ),
  ];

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
  }) => _ask(
    () => _portal.pickFile(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
      onFileLoading: onFileLoading,
      linuxOptions: linuxOptions,
    ),
    () async {
      final file = await _gtk.openFile(
        acceptedTypeGroups: _types(type, allowedExtensions),
        initialDirectory: _start(initialDirectory),
      );
      return file == null ? null : LinuxPlatformFile.fromPath(file.path);
    },
  );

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
  }) => _ask(
    () => _portal.pickFiles(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
      onFileLoading: onFileLoading,
      linuxOptions: linuxOptions,
    ),
    () async => [
      for (final f in await _gtk.openFiles(
        acceptedTypeGroups: _types(type, allowedExtensions),
        initialDirectory: _start(initialDirectory),
      ))
        LinuxPlatformFile.fromPath(f.path),
    ],
  );

  @override
  Future<List<String>> pickFileAndDirectoryPaths({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
  }) async => [
    for (final f in await pickFiles(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      type: type,
      allowedExtensions: allowedExtensions,
    ))
      ?f.path,
  ];

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => _ask(
    () => _portal.getDirectoryPath(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      linuxOptions: linuxOptions,
    ),
    () => _gtk.getDirectoryPathWithOptions(
      FileDialogOptions(initialDirectory: _start(initialDirectory)),
    ),
  );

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
  }) => _ask(
    () => _portal.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType,
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
      onFileSaving: onFileSaving,
      linuxOptions: linuxOptions,
    ),
    () async {
      final to = await _gtk.getSaveLocation(
        options: SaveDialogOptions(
          initialDirectory: _start(initialDirectory),
          suggestedName: fileName,
        ),
      );
      if (to == null) return null;
      await File(to.path).writeAsBytes(bytes);
      return Uri.file(to.path);
    },
  );
}
