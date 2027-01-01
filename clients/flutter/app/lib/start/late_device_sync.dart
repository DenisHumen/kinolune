// SPDX-License-Identifier: MPL-2.0
//
// UI-076: device sync while it is being opened. Calls wait for it; events
// reach those who listened before it was there. What the player asks and
// tells does not wait: a film plays without the other devices, and a
// heartbeat told minutes later would be wrong.

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import '../account/sync_events.dart';
import '../sync/device_sync.dart';
import 'late.dart';

class LateDeviceSync implements DeviceSync {
  final _late = Late<DeviceSync>();
  final _events = StreamController<SyncEvent>.broadcast();
  ({bool foreground, bool metered})? _appState;
  bool _started = false;

  /// The opened service itself; null until [attach].
  DeviceSync? get opened => _late.value;

  /// [sync] takes over. It must not have been started yet: its first events
  /// go to everyone who listens already.
  void attach(DeviceSync sync) {
    if (_late.value != null && !_late.standIn) return;
    final after = _late.standIn;
    sync.events.listen(_events.add, onError: _events.addError);
    if (_appState case (:final foreground, :final metered)?) {
      sync.setAppState(foreground: foreground, metered: metered);
    }
    _late.attach(sync);
    // Whether there is a family is known now.
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
    // It came after [giveUp]: the start of the sync has been and gone.
    if (after && _started) {
      unawaited(
        sync.start().then(
          (_) {},
          onError: (Object e) => debugPrint('Late sync not started: $e'),
        ),
      );
    }
  }

  /// No sync, until [attach] after all.
  void giveUp() {
    if (_late.value != null) return;
    _late.giveUp(const NoDeviceSync());
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  @override
  Stream<SyncEvent> get events => _events.stream;

  @override
  void setAppState({required bool foreground, required bool metered}) {
    _appState = (foreground: foreground, metered: metered);
    _late.value?.setAppState(foreground: foreground, metered: metered);
  }

  @override
  bool get available => _late.value?.available ?? true;

  @override
  List<SyncDevice> devices() => _late.value?.devices() ?? const [];

  @override
  bool get paired => _late.value?.paired ?? false;

  @override
  String get fingerprint => _late.value?.fingerprint ?? '';

  @override
  Future<bool> start() async {
    _started = true;
    return (await _late.future).start();
  }

  @override
  Future<FolderSyncState> folderSync() async =>
      (await _late.future).folderSync();

  @override
  Future<FolderSyncState> setFolderSync(String? sourceId) async =>
      (await _late.future).setFolderSync(sourceId);

  @override
  Future<FolderSyncState> setFolderSyncAuto() async =>
      (await _late.future).setFolderSyncAuto();

  @override
  Future<int> outboxPending() async => (await _late.future).outboxPending();

  @override
  String? sealPush(String content) => _late.value?.sealPush(content);

  @override
  String? openPush(String sealed) => _late.value?.openPush(sealed);

  @override
  String? pushKey() => _late.value?.pushKey();

  @override
  Future<CloudSyncState> cloudSync() async => (await _late.future).cloudSync();

  @override
  Future<CloudSyncState> setCloudSync(bool on) async =>
      (await _late.future).setCloudSync(on);

  @override
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
    SyncChanged? changed,
  }) async => (await _late.future).cloudSyncNow(
    baseUrl: baseUrl,
    accountId: accountId,
    serviceToken: serviceToken,
    heard: heard,
    changed: changed,
  );

  @override
  Future<FolderSyncState> folderSyncNow() async =>
      (await _late.future).folderSyncNow();

  @override
  Future<SyncInvite> invite() async => (await _late.future).invite();

  @override
  Future<void> cancelInvite() async => (await _late.future).cancelInvite();

  @override
  Future<SyncDevice> join(String input) async =>
      (await _late.future).join(input);

  @override
  Future<SyncDevice> connectServer({
    required String serverId,
    required String address,
    String? fingerprint,
    required String code,
  }) async => (await _late.future).connectServer(
    serverId: serverId,
    address: address,
    fingerprint: fingerprint,
    code: code,
  );

  @override
  Future<void> unpair(String deviceId) async =>
      (await _late.future).unpair(deviceId);

  @override
  Future<SetupOffer> setupOffer() async => (await _late.future).setupOffer();

  @override
  Future<SetupReceived?> setupWait(Duration timeout) async =>
      (await _late.future).setupWait(timeout);

  @override
  Future<void> setupCancel() async => (await _late.future).setupCancel();

  @override
  Future<void> setupSend(String request, Map<String, String> settings) async =>
      (await _late.future).setupSend(request, settings);

  @override
  Future<List<NearbyFamily>> familiesNearby() async =>
      (await _late.future).familiesNearby();

  @override
  Future<void> setSourceMarks(List<String> addresses) async =>
      (await _late.future).setSourceMarks(addresses);

  @override
  Future<FamilyJoinAsk> joinAsk(String familyId) async =>
      (await _late.future).joinAsk(familyId);

  @override
  Future<SyncDevice?> joinAskWait(Duration timeout) async =>
      (await _late.future).joinAskWait(timeout);

  @override
  Future<void> joinAskCancel() async => (await _late.future).joinAskCancel();

  @override
  String? joinAskCode() => _late.value?.joinAskCode();

  @override
  List<int>? joinAskPictures() => _late.value?.joinAskPictures();

  @override
  Future<List<FamilyJoinRequest>> joinRequests() async =>
      (await _late.future).joinRequests();

  @override
  Future<void> joinAllow(String requestId) async =>
      (await _late.future).joinAllow(requestId);

  @override
  Future<void> shareSources() async => (await _late.future).shareSources();

  @override
  Future<void> joinDecline(String requestId) async =>
      (await _late.future).joinDecline(requestId);

  /// Known only once the sync is there.
  @override
  String get deviceId => _late.value?.deviceId ?? '';

  @override
  Future<void> setAccount(String? accountId) async =>
      (await _late.future).setAccount(accountId);

  @override
  Future<void> findOwn() async => (await _late.future).findOwn();

  @override
  Future<OwnSearch> findOwnStep(Duration timeout) async =>
      (await _late.future).findOwnStep(timeout);

  @override
  Future<void> findOwnChoose(String familyId) async =>
      (await _late.future).findOwnChoose(familyId);

  @override
  Future<void> findOwnConfirm() async => (await _late.future).findOwnConfirm();

  @override
  Future<void> findOwnAgain() async => (await _late.future).findOwnAgain();

  @override
  Future<void> findOwnStop() async => (await _late.future).findOwnStop();

  @override
  Future<void> joinAwayFrame(String json) async =>
      (await _late.future).joinAwayFrame(json);

  @override
  Future<List<NewFamilyDevice>> newDevices() async =>
      (await _late.future).newDevices();

  @override
  Future<void> newDeviceSeen(String deviceId) async =>
      (await _late.future).newDeviceSeen(deviceId);

  @override
  Future<List<RefusedFamilyDevice>> refusedDevices() async =>
      (await _late.future).refusedDevices();

  @override
  Future<void> forgiveDevice(String key) async =>
      (await _late.future).forgiveDevice(key);

  @override
  Future<List<LeftSource>> sourcesLeftHere() async =>
      (await _late.future).sourcesLeftHere();

  @override
  Future<void> keepSourceHere(String sourceId) async =>
      (await _late.future).keepSourceHere(sourceId);

  @override
  Future<CloudNews> cloudByItself({required bool signedIn}) async =>
      (await _late.future).cloudByItself(signedIn: signedIn);

  @override
  Future<AccountStep> accountStep({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) async => (await _late.future).accountStep(
    baseUrl: baseUrl,
    accountId: accountId,
    serviceToken: serviceToken,
    agreed: agreed,
    alone: alone,
    moves: moves,
  );

  @override
  Future<AccountStep> setAccountKeys({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    required bool on,
  }) async => (await _late.future).setAccountKeys(
    baseUrl: baseUrl,
    accountId: accountId,
    serviceToken: serviceToken,
    on: on,
  );

  @override
  Future<void> accountForgive() async => (await _late.future).accountForgive();

  @override
  Future<void> heartbeat(
    String itemId, {
    required int positionMs,
    required int durationMs,
    required SyncPlayState state,
  }) async => _late.value?.heartbeat(
    itemId,
    positionMs: positionMs,
    durationMs: durationMs,
    state: state,
  );

  @override
  Future<void> startPlaying(String itemId) async =>
      _late.value?.startPlaying(itemId);

  @override
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  }) async => _late.value?.resumeHint(itemId, timeout: timeout);

  @override
  Future<List<RemotePlayback>> playingElsewhere() async =>
      (await _late.future).playingElsewhere();

  @override
  Future<String?> requestInput({
    required RemoteInputField field,
    String? label,
    bool secret = false,
    String text = '',
  }) async => (await _late.future).requestInput(
    field: field,
    label: label,
    secret: secret,
    text: text,
  );

  @override
  Future<void> sendInput(
    String session, {
    String? to,
    required RemoteInputAction action,
    String? text,
    bool secret = false,
  }) async => (await _late.future).sendInput(
    session,
    to: to,
    action: action,
    text: text,
    secret: secret,
  );

  @override
  Future<String?> sendMusic({
    required String to,
    String? queue,
    String? session,
  }) async =>
      (await _late.future).sendMusic(to: to, queue: queue, session: session);

  @override
  Future<bool> sendTwitchWatch(
    TwitchWatchAction action, {
    required String state,
    String? to,
  }) async =>
      (await _late.future).sendTwitchWatch(action, state: state, to: to);

  @override
  Future<void> reconnect() async => (await _late.future).reconnect();

  @override
  Future<String> syncProfile() async => (await _late.future).syncProfile();

  @override
  Future<ItemKeys?> itemKeys(String itemId) async =>
      (await _late.future).itemKeys(itemId);

  @override
  Future<String?> itemByKeys(String key, List<String> aliases) async =>
      (await _late.future).itemByKeys(key, aliases);

  @override
  Future<String> libraryId() async => (await _late.future).libraryId();

  @override
  Future<bool> sendRemote(
    RemoteFrameKind kind,
    String body, {
    String? to,
  }) async => (await _late.future).sendRemote(kind, body, to: to);

  /// Nobody is known to be away before the sync is there: nothing to keep.
  @override
  void remoteHere(List<String> devices) => _late.value?.remoteHere(devices);

  @override
  void remoteFrame(String json) => _late.value?.remoteFrame(json);
}
