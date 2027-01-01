// SPDX-License-Identifier: MPL-2.0
//
// BUG-761: a server is called the same on every device. The owner gives it a
// name once; the source of each device takes it over, unless the person gave
// the source a name of their own there.

import '../services/app_services.dart';
import '../services/preferences.dart';
import 'server_family.dart';
import 'source_manager.dart';

/// What a source is called when nobody chose a name.
const _unnamed = 'Kinolune'; // l10n-ignore

/// Twelve hex digits: the number of a Docker container, which servers before
/// API 1.31 may still say. No name for a person.
final _container = RegExp(r'^[0-9a-f]{12}$');

/// Gives the sources of [services] the names their [servers] say.
Future<void> takeServerNames(
  AppServices services,
  List<FamilyServer> servers,
) async {
  for (final s in servers) {
    final name = s.ownName?.trim() ?? '';
    final source = services.managedSource(s.sourceId);
    if (source == null || name.isEmpty || _container.hasMatch(name)) continue;
    final key = Preferences.serverSaid(s.sourceId);
    final before = await services.preferences.read(key);
    if (before != name) await services.preferences.write(key, name);
    if (source.name == name) continue;
    // Anything else was written by hand.
    if (source.name != before && source.name != _unnamed) continue;
    await services.updateSource(source.id, draftOf(source, name: name));
  }
}
