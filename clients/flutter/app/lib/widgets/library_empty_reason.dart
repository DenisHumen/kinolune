// SPDX-License-Identifier: MPL-2.0
//
// BUG-683, BUG-719: why there are no films although there is a folder or a
// server: Home and the library say the same.
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../sources/source_manager.dart'
    show ManagedSource, classifySourceMessage;
import '../sources/source_text.dart' show sourceErrorText, sourceSpokenName;
import '../sync/cloud_sync_controller.dart' show cloudSyncOfApp;
import '../sync/device_sync.dart' show AccountStep, FolderSyncError;
import 'scan_status.dart' show scanStatusText;

/// [trouble]: something is wrong with the source. [searching]: the films are
/// on their way, and nothing is to be done.
typedef LibraryEmptyReason = ({
  String title,
  String message,
  bool trouble,
  bool searching,
});

/// Builds again when the cloud has its say: [whyLibraryEmpty] looks at it
/// (BUG-792).
class CloudSaid extends StatelessWidget {
  const CloudSaid({super.key, required this.builder});

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: cloudSyncOfApp,
    builder: (context, cloud, _) => ListenableBuilder(
      listenable: Listenable.merge([cloud]),
      builder: (context, _) => builder(context),
    ),
  );
}

/// Null: nothing was added, or nobody looked yet.
LibraryEmptyReason? whyLibraryEmpty(AppServices services, AppLocalizations l) {
  final sources = [
    for (final s in services.shownManagedSources)
      if (s.enabled && s.scanIntoLibrary && s.type.indexable) s,
  ];
  if (sources.isEmpty) return _fromOtherDevices(services, l);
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

/// BUG-792: this device is among the person's others, and the cloud has not
/// brought their sources yet. Null: nothing is to come from there.
LibraryEmptyReason? _fromOtherDevices(
  AppServices services,
  AppLocalizations l,
) {
  final cloud = cloudSyncOfApp.value;
  if (cloud == null ||
      !services.sync.paired ||
      !cloud.state.enabled ||
      cloud.state.lastSync != null ||
      // The first device of an account has nobody to wait for.
      cloud.step == AccountStep.created ||
      cloud.baseUrl() == null ||
      cloud.accountId() == null ||
      !cloud.allowed()) {
    return null;
  }
  final error = cloud.state.error;
  final failed =
      cloud.blocked != null ||
      // The key of the family is a moment late (BUG-705).
      (error != null && error != FolderSyncError.unpaired);
  return (
    title: l.homeEmptySearching,
    message: failed ? l.accountCloudSyncFailed : l.findDevicesDoneHint,
    trouble: false,
    searching: true,
  );
}
