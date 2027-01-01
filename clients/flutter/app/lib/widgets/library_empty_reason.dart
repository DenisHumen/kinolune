// SPDX-License-Identifier: MPL-2.0
//
// BUG-683, BUG-719: why there are no films although there is a folder or a
// server: Home and the library say the same.
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart'
    show ManagedSource, classifySourceMessage;
import '../sources/source_text.dart' show sourceErrorText, sourceSpokenName;
import 'scan_status.dart' show scanStatusText;

/// [trouble]: something is wrong with the source. [searching]: the films are
/// on their way, and nothing is to be done.
typedef LibraryEmptyReason = ({
  String title,
  String message,
  bool trouble,
  bool searching,
});

/// Null: nothing was added, or nobody looked yet.
LibraryEmptyReason? whyLibraryEmpty(AppServices services, AppLocalizations l) {
  final sources = [
    for (final s in services.shownManagedSources)
      if (s.enabled && s.scanIntoLibrary && s.type.indexable) s,
  ];
  if (sources.isEmpty) return null;
  if (services.scanProgress case final p? when services.scanning) {
    return (
      title: l.homeEmptySearching,
      message: scanStatusText(l, p),
      trouble: false,
      searching: true,
    );
  }
  // The own server asks for a minute, and is asked again by itself.
  if (sources.any((s) => services.waitsToBeLetIn(s.id))) {
    return (
      title: l.homeEmptySearching,
      message: l.onboardingServerLetsIn,
      trouble: false,
      searching: true,
    );
  }
  String? error(ManagedSource s) =>
      s.status.currentError ?? services.scanErrorOf(s.id);
  for (final s in sources) {
    final e = error(s);
    if (e == null) continue;
    return (
      title: l.homeEmptyTrouble(sourceSpokenName(l, s.name, s.type)),
      message: sourceErrorText(l, classifySourceMessage(e)),
      trouble: true,
      searching: false,
    );
  }
  bool read(ManagedSource s) =>
      s.status.lastScanFinishedAt != null ||
      services.sessionScans[s.id] != null;
  if (!sources.every(read)) return null;
  return (
    title: sources.length == 1
        ? l.homeEmptyNothing(l.placeName(sources.single.name))
        : l.homeEmptyNothingSeveral,
    message: l.homeEmptyNothingHint,
    trouble: false,
    searching: false,
  );
}
