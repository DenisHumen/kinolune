// SPDX-License-Identifier: MPL-2.0
// TWI-053 through the Dart bindings: the history opens with a library, its
// settings stay after a reopen, a deletion is accepted, and the made-up chat
// of the demo leaves nothing.
import 'dart:io';

import 'package:pa_core/pa_core.dart';
import 'package:test/test.dart';

import 'native_library.dart';

void main() {
  setUpAll(() async {
    await RustLib.init(externalLibrary: openBuiltCoreLibrary());
  });

  tearDownAll(RustLib.dispose);

  test('the history of a library, its settings and the demo chat', () async {
    final dir = Directory.systemTemp.createTempSync('pa_chat_history_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final options = CoreChatOptions(
      cacheDir: '${dir.path}/cache',
      devicePixelRatio: 1,
      dark: true,
      animate: false,
      flushMs: 50,
      thirdPartyEmotes: false,
    );
    final path = '${dir.path}/library.db';
    var library = await CoreLibrary.open(path: path);
    var history = CoreChatHistory.open(
      library_: library,
      smallDevice: true,
      options: options,
    );
    var status = await history.status();
    expect((status.keep, status.sync_, status.recentMb), (true, null, 256));

    final chat = CoreTwitchChat.demo(ratePerSecond: 50, options: options)
      ..record(history: history);
    final batch = await chat
        .events()
        .firstWhere((b) => b.any((e) => e.message != null))
        .timeout(const Duration(seconds: 20));
    expect(batch, isNotEmpty);
    chat.close();
    chat.dispose();
    const all = CoreHistoryFilter();
    expect(await history.people(query: '', limit: 10), isEmpty);
    expect(
      await history.searchRecent(query: 'a', filter: all, limit: 10),
      isEmpty,
    );

    final revision = history.revision();
    await history.forget(
      scope: CoreForgetScope.person,
      id: '',
      login: 'viewer_one',
      forever: true,
    );
    expect(history.revision(), greaterThan(revision));
    await history.setKeep(keep: false);
    await history.setSync(sync_: true);
    await history.setRecentMb(mb: 0);
    history.dispose();
    library.dispose();

    library = await CoreLibrary.open(path: path);
    history = CoreChatHistory.open(
      library_: library,
      smallDevice: true,
      options: options,
    );
    status = await history.status();
    expect((status.keep, status.sync_, status.recentMb), (false, true, 0));
    history.dispose();
    library.dispose();
  });
}
