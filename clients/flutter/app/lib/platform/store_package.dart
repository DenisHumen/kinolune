// SPDX-License-Identifier: MPL-2.0
//
// PKG-007: where the app from the Microsoft Store keeps its data.
//
// Windows gives a packaged program its own copy of what it writes under
// AppData and mixes it with the real folder file by file. A library database
// left there by the installed version would open in the real folder while its
// journal goes to the private one, and that breaks the database. So the
// packaged app keeps everything in the folders of its package, which Windows
// does not touch, and brings the library of the installed version over once.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../flavor.dart';

class StorePackagePaths extends PathProviderPlatform {
  /// [home]: `%LOCALAPPDATA%\Packages\<family>`. [system]: the folders of a
  /// program without a package.
  StorePackagePaths({required this.home, required PathProviderPlatform system})
    : _system = system;

  /// Before anything asks for a folder; nothing to do outside the package.
  static void install() {
    if (AppFlavor.isFull || kIsWeb || !Platform.isWindows) return;
    final family = ownPackageFamily();
    final local = Platform.environment['LOCALAPPDATA'] ?? '';
    if (family == null || local.isEmpty) return;
    PathProviderPlatform.instance = StorePackagePaths(
      home: p.windows.join(local, 'Packages', family),
      system: PathProviderPlatform.instance,
    );
  }

  final String home;
  final PathProviderPlatform _system;
  Future<String>? _data;

  /// What the installed version had downloaded may be many gigabytes. The
  /// library knows those folders by their full path and finds them there.
  static const _staysThere = {'downloads', 'recordings'};

  @override
  Future<String?> getApplicationSupportPath() => _data ??= _openData();

  Future<String> _openData() async {
    final data = Directory(p.join(home, 'LocalState', 'Kinolune'));
    if (await data.exists()) return data.path;
    // A start cut short leaves only this one: the next start copies again.
    final coming = Directory('${data.path}.coming');
    try {
      if (await coming.exists()) await coming.delete(recursive: true);
      await coming.create(recursive: true);
      final old = await _system.getApplicationSupportPath();
      // One copy of Kinolune runs at a time (the runner's mutex), so nobody
      // writes to the old folder now.
      if (old != null) await _copy(Directory(old), coming, top: true);
      await coming.rename(data.path);
    } on FileSystemException catch (e) {
      debugPrint('The library of the installed version stays there: $e');
      await data.create(recursive: true);
    }
    return data.path;
  }

  static Future<void> _copy(
    Directory from,
    Directory to, {
    bool top = false,
  }) async {
    if (!await from.exists()) return;
    await for (final entry in from.list(followLinks: false)) {
      final name = p.basename(entry.path);
      if (top && _staysThere.contains(name)) continue;
      final target = p.join(to.path, name);
      if (entry is Directory) {
        await _copy(entry, await Directory(target).create());
      } else if (entry is File) {
        await entry.copy(target);
      }
    }
  }

  @override
  Future<String?> getApplicationCachePath() async {
    final cache = Directory(p.join(home, 'LocalCache', 'Kinolune'));
    return (await cache.create(recursive: true)).path;
  }

  @override
  Future<String?> getTemporaryPath() => _system.getTemporaryPath();

  @override
  Future<String?> getApplicationDocumentsPath() =>
      _system.getApplicationDocumentsPath();

  @override
  Future<String?> getDownloadsPath() => _system.getDownloadsPath();
}

typedef _PackageC = Int32 Function(Pointer<Uint32>, Pointer<Utf16>);
typedef _Package = int Function(Pointer<Uint32>, Pointer<Utf16>);

/// The family name of the package this program lies in, or null. A program
/// started by another packaged one (a terminal, an editor) may run under that
/// one's identity: ours is the package whose folder holds our executable.
String? ownPackageFamily() {
  final folder = _ofPackage('GetCurrentPackagePath');
  if (folder == null) return null;
  final exe = File(Platform.resolvedExecutable).absolute.path;
  return p.windows.isWithin(folder, exe)
      ? _ofPackage('GetCurrentPackageFamilyName')
      : null;
}

String? _ofPackage(String function) {
  final ask = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<_PackageC, _Package>(function);
  const size = 1024;
  final length = calloc<Uint32>()..value = size;
  final text = calloc<Uint16>(size).cast<Utf16>();
  try {
    // Without a package: APPMODEL_ERROR_NO_PACKAGE.
    return ask(length, text) == 0 ? text.toDartString() : null;
  } finally {
    calloc
      ..free(length)
      ..free(text);
  }
}
