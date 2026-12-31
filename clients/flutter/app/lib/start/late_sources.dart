// SPDX-License-Identifier: MPL-2.0
//
// UI-076: the source manager, the LAN discovery, the availability monitor
// and the union of the user's servers while they are being opened.

import 'package:flutter/foundation.dart';

import '../integration/library.dart' show ItemKind;
import '../sources/availability.dart';
import '../sources/discovery.dart';
import '../sources/server_family.dart';
import '../sources/source_manager.dart';
import 'late.dart';

class LateSourceManager extends SourceManager {
  final _late = Late<SourceManager>();
  bool? _sshRsa;

  void attach(SourceManager manager) {
    if (_sshRsa case final allowed?) manager.setSshRsaAllowed(allowed);
    _late.attach(manager);
  }

  /// Local folders only, until [attach] after all.
  void giveUp(SourceManager reduced) => _late.giveUp(reduced);

  bool get opened => _late.value != null;

  @override
  void setSshRsaAllowed(bool allowed) {
    _sshRsa = allowed;
    _late.value?.setSshRsaAllowed(allowed);
  }

  @override
  bool get reduced => _late.value?.reduced ?? false;

  @override
  Set<SourceType> get creatableTypes =>
      _late.value?.creatableTypes ?? SourceType.available;

  @override
  bool get canEdit => _late.value?.canEdit ?? true;

  @override
  bool get canSpeedTest => _late.value?.canSpeedTest ?? true;

  @override
  bool get canSync => _late.value?.canSync ?? true;

  @override
  String? get secretWarning => _late.value?.secretWarning;

  @override
  Future<List<ManagedSource>> list() async => (await _late.future).list();

  @override
  Future<ManagedSource> create(SourceDraft draft) async =>
      (await _late.future).create(draft);

  @override
  Future<ManagedSource> update(String id, SourceDraft draft) async =>
      (await _late.future).update(id, draft);

  @override
  Future<void> tryUpdate(String id, SourceDraft draft) async =>
      (await _late.future).tryUpdate(id, draft);

  @override
  Future<void> delete(String id) async => (await _late.future).delete(id);

  @override
  Future<SourceStatusInfo> check(String id) async =>
      (await _late.future).check(id);

  @override
  Future<SpeedResult> speedTest(String id, {int maxSeconds = 10}) async =>
      (await _late.future).speedTest(id, maxSeconds: maxSeconds);

  @override
  Future<List<SourceFolderEntry>> listFolder(String id, String dir) async =>
      (await _late.future).listFolder(id, dir);

  @override
  bool get canBrowseSmb => _late.value?.canBrowseSmb ?? true;

  @override
  Future<List<SmbShareInfo>> smbShares(SmbLogin login) async =>
      (await _late.future).smbShares(login);

  @override
  Future<List<SourceFolderEntry>> smbListFolder(
    SmbLogin login,
    String share,
    String folder,
  ) async => (await _late.future).smbListFolder(login, share, folder);

  @override
  Future<List<SmbPlace>> smbFind(
    SmbLogin login,
    String share,
    String folder,
  ) async => (await _late.future).smbFind(login, share, folder);
}

class LateDiscovery implements SourceDiscovery {
  final _late = Late<SourceDiscovery>();

  void attach(SourceDiscovery discovery) => _late.attach(discovery);
  void giveUp() => _late.giveUp(const NoSourceDiscovery());

  @override
  bool get supported => _late.value?.supported ?? true;

  @override
  Stream<List<DiscoveredSource>> watch() => _late.follow((d) => d.watch());

  @override
  Stream<List<DiscoveredServer>> watchServers() =>
      _late.follow((d) => d.watchServers());
}

class LateAvailability extends ChangeNotifier implements AvailabilityService {
  AvailabilityService? _service;

  void attach(AvailabilityService service) {
    if (_service != null) return;
    _service = service..addListener(notifyListeners);
    notifyListeners();
  }

  @override
  List<TargetAvailability> get targets => _service?.targets ?? const [];

  @override
  TargetAvailability? ofSource(String sourceId) => _service?.ofSource(sourceId);

  @override
  void retry([String? targetId]) => _service?.retry(targetId);

  @override
  List<AvailabilityTransition> history() => _service?.history() ?? const [];

  @override
  void dispose() {
    _service?.removeListener(notifyListeners);
    super.dispose();
  }
}

class LateServerFamilyLink implements ServerFamilyLink {
  final _late = Late<ServerFamilyLink>();

  void attach(ServerFamilyLink link) => _late.attach(link);
  void giveUp() => _late.giveUp(const NoServerFamilyLink());

  @override
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  }) async => (await _late.future).catalog(kind, posterWait: posterWait);

  @override
  Future<String?> itemOf(FamilyTitle title, FamilySource source) async =>
      (await _late.future).itemOf(title, source);

  @override
  Future<void> recheck(String sourceId) async =>
      (await _late.future).recheck(sourceId);

  @override
  Future<FamilyCatalogSnapshot> search(String text, {int limit = 40}) async =>
      (await _late.future).search(text, limit: limit);

  @override
  Future<String?> streamUri(FamilySource source) async =>
      (await _late.future).streamUri(source);

  @override
  Future<FamilyAdmin> admin(String sourceId) async =>
      (await _late.future).admin(sourceId);

  @override
  Future<FamilyAdmin> signIn(
    FamilyServer server, {
    required String user,
    required String password,
  }) async =>
      (await _late.future).signIn(server, user: user, password: password);

  @override
  String newKey() =>
      _late.value?.newKey() ??
      (throw StateError('Own servers are not open yet')); // l10n-ignore
}

/// No own server could be opened: the union stays empty.
class NoServerFamilyLink implements ServerFamilyLink {
  const NoServerFamilyLink();

  static Never _off() => throw StateError('No own servers here'); // l10n-ignore

  @override
  Future<FamilyCatalogSnapshot> catalog(
    ItemKind kind, {
    Duration posterWait = const Duration(seconds: 2),
  }) async => FamilyCatalogSnapshot.empty;

  @override
  Future<String?> itemOf(FamilyTitle title, FamilySource source) async => null;

  @override
  Future<void> recheck(String sourceId) async {}

  @override
  Future<FamilyCatalogSnapshot> search(String text, {int limit = 40}) async =>
      FamilyCatalogSnapshot.empty;

  @override
  Future<String?> streamUri(FamilySource source) async => null;

  @override
  Future<FamilyAdmin> admin(String sourceId) async => _off();

  @override
  Future<FamilyAdmin> signIn(
    FamilyServer server, {
    required String user,
    required String password,
  }) async => _off();

  @override
  String newKey() => _off();
}
