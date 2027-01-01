// SPDX-License-Identifier: MPL-2.0
//
// In-memory [DeviceSync] for the demo mode and tests (UI-019): invitations,
// joining by code or QR payload between fakes registered in one [hub], and
// unpairing. Progress itself is not moved: tests call [remoteChange] to
// simulate ops arriving from another device. The playback session
// (SYNC-003) is: heartbeats and takeovers go to the paired fakes of the
// same [FakeSyncLan], and tests inject another device's heartbeat with
// [receiveHeartbeat] / [receiveTakeover].

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../account/sync_events.dart';
import '../sync/device_sync.dart';

/// Fakes that can find each other's invitations ("the LAN").
class FakeSyncLan {
  final List<FakeDeviceSync> devices = [];
}

class FakeDeviceSync implements DeviceSync {
  FakeDeviceSync({
    required this.id,
    required this.name,
    this.kind = SyncDeviceKind.desktop,
    FakeSyncLan? lan,
    this.available = true,
  }) : lan = lan ?? FakeSyncLan() {
    this.lan.devices.add(this);
  }

  /// A demo device already paired with a TV (online) and a phone (away).
  factory FakeDeviceSync.demo() {
    final me = FakeDeviceSync(
      id: 'kdemo-desktop',
      name: 'Workstation',
    ); // l10n-ignore
    me._family = [
      me._self,
      const SyncDevice(
        id: 'kdemo-tv',
        name: 'Living room TV', // l10n-ignore
        kind: SyncDeviceKind.tv,
        fingerprint: '7f3a 91c2 0b44',
        online: true,
      ),
      const SyncDevice(
        id: 'kdemo-phone',
        name: 'Pixel 8',
        kind: SyncDeviceKind.phone,
        fingerprint: 'c81e 55d0 a9f7',
      ),
    ];
    return me;
  }

  final String id;
  final String name;
  final SyncDeviceKind kind;
  final FakeSyncLan lan;

  @override
  bool available;

  /// Codes of invitations this fake answers, and the open one.
  SyncInvite? openInvite;
  bool running = false;
  int starts = 0;

  List<SyncDevice> _family = [];
  final _events = StreamController<SyncEvent>.broadcast();

  SyncDevice get _self => SyncDevice(
    id: id,
    name: name,
    kind: kind,
    fingerprint: fingerprint,
    thisDevice: true,
    online: true,
  );

  @override
  String get fingerprint =>
      id.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0xffffff).toRadixString(16);

  @override
  List<SyncDevice> devices() => [
    for (final d in _family)
      if (gone.contains(d.id))
        SyncDevice(
          id: d.id,
          name: d.name,
          kind: d.kind,
          fingerprint: d.fingerprint,
        )
      else
        d,
  ];

  /// Devices of the family that do not answer now ([setGone]).
  final gone = <String>{};

  void setGone(String id, bool isGone) {
    isGone ? gone.add(id) : gone.remove(id);
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  @override
  bool get paired => _family.length > 1;

  @override
  Future<bool> start() async {
    starts++;
    running = paired;
    return running;
  }

  /// Folder sync (SYNC-007): what [setFolderSync] picked or the automatic
  /// pick found; tests and the demo set it directly.
  FolderSyncState folder = FolderSyncState.none;

  /// SUB-012: cloud sync, and the tokens its rounds were given.
  CloudSyncState cloud = CloudSyncState.off;
  final cloudRounds = <(Uri, String, String)>[];

  /// BUG-246: the number of the event stream each round was given, and how
  /// long the server wants to be left alone.
  final cloudHeard = <int?>[];
  final cloudChanged = <SyncChanged?>[];
  Duration? cloudRetryAfter;

  /// SYNC-022: a change made here, as the core tells of it.
  void changeHere() => _events.add(const SyncEvent(SyncEventKind.cloudPending));

  /// Another device changed the library, as the core tells of it.
  void changeElsewhere() =>
      _events.add(const SyncEvent(SyncEventKind.libraryChanged));

  /// SYNC-022: why the next round fails; null: it goes through.
  FolderSyncError? cloudError;

  /// What [outboxPending] returns (UI-053); tests set it.
  int outbox = 0;

  @override
  Future<int> outboxPending() async => outbox;

  /// The source the automatic pick (SYNC-015) takes; null: none found.
  String? autoSourceId;

  /// Sources [setFolderSync] treats as read-only.
  final Set<String> readOnlySources = {};

  FolderSyncState _synced(FolderSyncMode mode, String? sourceId) =>
      sourceId == null
      ? FolderSyncState(mode: mode)
      : FolderSyncState(
          mode: mode,
          sourceId: sourceId,
          lastSync: clock(),
          devices: lan.devices.where((d) => d != this).length,
          readOnly: readOnlySources.contains(sourceId),
        );

  @override
  Future<FolderSyncState> folderSync() async => folder;

  @override
  Future<FolderSyncState> setFolderSync(String? sourceId) async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    folder = sourceId == null
        ? FolderSyncState.off
        : _synced(FolderSyncMode.manual, sourceId);
    return folder;
  }

  @override
  Future<FolderSyncState> setFolderSyncAuto() async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    folder = _synced(FolderSyncMode.auto, autoSourceId);
    return folder;
  }

  /// What [setAppState] was told last (SYNC-014).
  ({bool foreground, bool metered})? appState;

  @override
  void setAppState({required bool foreground, required bool metered}) =>
      appState = (foreground: foreground, metered: metered);

  /// SUB-013: a reversible stand-in for sealing (base64 behind `sb1.`),
  /// only while paired.
  @override
  String? sealPush(String content) =>
      paired ? 'sb1.fake.${base64Url.encode(utf8.encode(content))}' : null;

  @override
  String? pushKey() => paired ? '1.${'07' * 32}' : null;

  @override
  String? openPush(String sealed) {
    if (!paired || !sealed.startsWith('sb1.fake.')) return null;
    try {
      return utf8.decode(base64Url.decode(sealed.substring(9)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<CloudSyncState> cloudSync() async => cloud;

  /// The core refuses the switch with this (BUG-416).
  SyncErrorCode? cloudSwitchError;

  @override
  Future<CloudSyncState> setCloudSync(bool on) async {
    if (cloudSwitchError case final code?) throw SyncException(code);
    return cloud = CloudSyncState(enabled: on);
  }

  @override
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
    SyncChanged? changed,
  }) async {
    if (!cloud.enabled) return cloud;
    cloudRounds.add((baseUrl, accountId, serviceToken));
    cloudHeard.add(heard);
    cloudChanged.add(changed);
    return cloud = CloudSyncState(
      enabled: true,
      lastSync: clock(),
      error: cloudError ?? (paired ? null : FolderSyncError.unpaired),
      devices: paired ? 1 : 0,
      retryAfter: cloudRetryAfter,
    );
  }

  @override
  Future<FolderSyncState> folderSyncNow() async {
    if (folder.mode == FolderSyncMode.auto && !folder.enabled) {
      folder = _synced(FolderSyncMode.auto, autoSourceId);
    } else if (folder.enabled) {
      folder = FolderSyncState(
        mode: folder.mode,
        sourceId: folder.sourceId,
        lastSync: clock(),
        // BUG-040: the folder works once this device is in a family.
        error: folder.error == FolderSyncError.unpaired && paired
            ? null
            : folder.error,
        devices: folder.devices,
        readOnly: folder.readOnly,
      );
    }
    return folder;
  }

  @override
  Future<SyncInvite> invite() async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    if (_family.isEmpty) _family = [_self];
    final code = (Random().nextInt(900000) + 100000).toString();
    final invite = SyncInvite(
      code: code,
      qr: 'projectalpha://pair?v=1&c=$code&k=${id.hashCode}',
      expiresAt: DateTime.now().add(const Duration(minutes: 5)),
    );
    openInvite = invite;
    return invite;
  }

  /// SYNC-023: servers connected here, and the error the next one gets.
  final servers = <({String id, String address, String code})>[];
  SyncErrorCode? serverError;

  @override
  Future<SyncDevice> connectServer({
    required String serverId,
    required String address,
    String? fingerprint,
    required String code,
  }) async {
    if (serverError case final e?) throw SyncException(e);
    servers.add((id: serverId, address: address, code: code));
    final known = _family.where((d) => d.id == serverId).firstOrNull;
    if (known != null) return known;
    final server = SyncDevice(
      id: serverId,
      name: 'Kinolune server', // l10n-ignore
      kind: SyncDeviceKind.server,
      fingerprint: '19c4 77e0 d2ab',
      online: true,
    );
    _family = [if (_family.isEmpty) _self else ..._family, server];
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
    return server;
  }

  @override
  Future<SyncDevice> join(String input) async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    final text = input.trim();
    final code = text.startsWith('projectalpha://')
        ? RegExp(r'c=(\d{6})').firstMatch(text)?.group(1)
        : text.replaceAll(' ', '');
    if (code == null || !RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const SyncException(SyncErrorCode.invalidCode);
    }
    if (paired) throw const SyncException(SyncErrorCode.alreadyPaired);
    final hosts = lan.devices.where((d) => d != this && d.openInvite != null);
    if (hosts.isEmpty) throw const SyncException(SyncErrorCode.notFound);
    final host = hosts.where((d) => d.openInvite!.code == code).firstOrNull;
    if (host == null) throw const SyncException(SyncErrorCode.wrongCode);
    host.openInvite = null;
    host._familyId ??= 'fam-${host.id}';
    _familyId = host._familyId;
    final me = _self;
    host._family = [...host._family, _asPeer(me)];
    _family = [
      me,
      for (final d in host._family)
        if (d.id != id) _asPeer(d),
    ];
    running = true;
    host.running = true;
    host._events.add(SyncEvent(SyncEventKind.paired, deviceId: id, name: name));
    host._events.add(const SyncEvent(SyncEventKind.inviteClosed));
    host._events.add(const SyncEvent(SyncEventKind.devicesChanged));
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
    return _asPeer(host._self);
  }

  /// Marks a device of the family with «часы расходятся» (SYNC-018).
  void markClockDiverged(String deviceId) {
    _family = [
      for (final d in _family)
        d.id == deviceId
            ? SyncDevice(
                id: d.id,
                name: d.name,
                kind: d.kind,
                fingerprint: d.fingerprint,
                thisDevice: d.thisDevice,
                online: d.online,
                away: d.away,
                clockDiverged: true,
              )
            : d,
    ];
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  static SyncDevice _asPeer(SyncDevice d) => SyncDevice(
    id: d.id,
    name: d.name,
    kind: d.kind,
    fingerprint: d.fingerprint,
    online: true,
  );

  @override
  Future<void> unpair(String deviceId) async {
    if (deviceId == id) {
      _family = [];
    } else {
      _family = _family.where((d) => d.id != deviceId).toList();
      fresh.removeWhere((d) => d.deviceId == deviceId);
    }
    running = paired;
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  // A new device set up from a phone (UI-046).

  /// The offer this fake shows as a new device.
  SetupOffer? setupOpen;
  Completer<SetupReceived?>? _setupWaiter;

  /// As a phone: how many sources the new device adds from it.
  int setupSources = 0;

  /// As a phone: the settings it sent last.
  Map<String, String>? sentSettings;

  /// As a phone: the open setup invitation (the new device's code).
  ({String code, Map<String, String> settings})? _setupInvite;

  /// The 6 digits of a setup QR payload or of typed text.
  static String? setupCode(String text) {
    final t = text.trim();
    final code = t.startsWith('kinolune://setup?')
        ? RegExp(r'[?&]c=(\d{6})').firstMatch(t)?.group(1)
        : t.replaceAll(RegExp(r'[ -]'), '');
    return code != null && RegExp(r'^\d{6}$').hasMatch(code) ? code : null;
  }

  @override
  Future<SetupOffer> setupOffer() async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    if (paired) throw const SyncException(SyncErrorCode.alreadyPaired);
    final code = (Random().nextInt(900000) + 100000).toString();
    return setupOpen = SetupOffer(
      code: code,
      qr: 'kinolune://setup?v=1&c=$code&n=${Uri.encodeComponent(name)}',
    );
  }

  @override
  Future<SetupReceived?> setupWait(Duration timeout) {
    final offer = setupOpen;
    if (offer == null) {
      return Future.error(const SyncException(SyncErrorCode.expired));
    }
    final phone = lan.devices
        .where((d) => d != this && d._setupInvite?.code == offer.code)
        .firstOrNull;
    if (phone != null) return Future.value(_takeSetup(phone));
    final waiter = Completer<SetupReceived?>();
    _setupWaiter = waiter;
    return waiter.future;
  }

  /// Joins [phone]'s family and takes what it sends.
  SetupReceived _takeSetup(FakeDeviceSync phone) {
    final settings = phone._setupInvite!.settings;
    phone._setupInvite = null;
    phone.openInvite = null;
    setupOpen = null;
    if (phone._family.isEmpty) phone._family = [phone._self];
    phone._familyId ??= 'fam-${phone.id}';
    _familyId = phone._familyId;
    final me = _self;
    phone._family = [...phone._family, _asPeer(me)];
    _family = [
      me,
      for (final d in phone._family)
        if (d.id != id) _asPeer(d),
    ];
    running = true;
    phone.running = true;
    phone._events
      ..add(SyncEvent(SyncEventKind.paired, deviceId: id, name: name))
      ..add(const SyncEvent(SyncEventKind.inviteClosed))
      ..add(const SyncEvent(SyncEventKind.devicesChanged));
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
    return SetupReceived(
      deviceName: phone.name,
      sourcesAdded: phone.setupSources,
      settings: Map.of(settings),
    );
  }

  @override
  Future<void> setupCancel() async {
    setupOpen = null;
    final waiter = _setupWaiter;
    _setupWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete(null);
  }

  @override
  Future<void> setupSend(String request, Map<String, String> settings) async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    final code = setupCode(request);
    if (code == null) throw const SyncException(SyncErrorCode.invalidCode);
    if (_family.isEmpty) _family = [_self];
    sentSettings = Map.of(settings);
    _setupInvite = (code: code, settings: Map.of(settings));
    final device = lan.devices
        .where(
          (d) =>
              d != this && d.setupOpen?.code == code && d._setupWaiter != null,
        )
        .firstOrNull;
    if (device != null) {
      final waiter = device._setupWaiter!;
      device._setupWaiter = null;
      waiter.complete(device._takeSetup(this));
    }
  }

  @override
  Future<void> cancelInvite() async {
    openInvite = null;
    _setupInvite = null;
  }

  // Joining the family over the LAN without a code (SYNC-015).

  String? _familyId;

  /// The family a new device asks for to join this one.
  String get offeredFamilyId => _familyId ?? 'fam-$id';

  /// This new device's open request.
  FamilyJoinAsk? asking;

  /// The core says again that the requests changed.
  void emitJoinRequests() =>
      _events.add(const SyncEvent(SyncEventKind.joinRequests));

  /// Every request has its own code and pictures, as in the core.
  int _asks = 0;
  String get _askSeed => _asks > 1 ? '$id#$_asks' : id;

  /// BUG-043: the short code comes only once a trusted device answered
  /// ([answered]), as with the core; off by default.
  bool answerLater = false;
  bool answered = false;
  String? _askCode;
  Completer<SyncDevice?>? _joinWaiter;

  /// Both builds know the pictures (SUB-043). False: an older one, the short
  /// code is compared.
  bool pictured = false;

  static List<int> _pictures(String deviceId, String familyId) {
    final h = '$deviceId/$familyId'.codeUnits.fold(
      11,
      (a, b) => (a * 31 + b) & 0xffffff,
    );
    return [for (var i = 0; i < 4; i++) (h >> (6 * i)) & 63];
  }

  /// As a trusted device: requests shown here.
  final List<FamilyJoinRequest> requests = [];

  /// As a trusted device: requests allowed and declined here.
  final List<String> allowed = [], declined = [];

  static String _shortCode(String deviceId, String familyId) {
    final h = '$deviceId/$familyId'.codeUnits.fold(
      7,
      (a, b) => (a * 31 + b) & 0xffffffff,
    );
    final hex = h.toRadixString(16).toUpperCase().padLeft(8, '0');
    return '${hex.substring(0, 4)}-${hex.substring(4)}';
  }

  @override
  Future<List<NearbyFamily>> familiesNearby() async {
    if (!available || paired) return const [];
    final families = <String, List<String>>{};
    final shared = <String, int>{};
    for (final d in lan.devices) {
      if (d == this || !d.available) continue;
      final fam = d.offeredFamilyId;
      if (fam == offeredFamilyId) continue;
      (families[fam] ??= []).add(d.name);
      // As the core: only a lone device carries its marks.
      if (!d.paired) {
        final same = d.sourceMarks.intersection(sourceMarks).length;
        if (same > (shared[fam] ?? 0)) shared[fam] = same;
      }
    }
    final out = [
      for (final e in families.entries)
        NearbyFamily(
          familyId: e.key,
          devices: e.value..sort(),
          sharedSources: shared[e.key] ?? 0,
          own: accountId != null && _members(e.key).any(_samePerson),
        ),
    ]..sort((a, b) => b.devices.length.compareTo(a.devices.length));
    return out;
  }

  /// BUG-072: the network source addresses this device announces (the
  /// core sends hashed marks; the fake keeps them lowercased, local
  /// folders skipped).
  Set<String> sourceMarks = {};

  /// How often [setSourceMarks] was called.
  int sourceMarkCalls = 0;

  @override
  Future<void> setSourceMarks(List<String> addresses) async {
    sourceMarkCalls++;
    sourceMarks = {
      for (final a in addresses)
        if (a.contains('://')) a.trim().toLowerCase(),
    };
  }

  Iterable<FakeDeviceSync> _members(String familyId) =>
      lan.devices.where((d) => d != this && d.offeredFamilyId == familyId);

  @override
  Future<FamilyJoinAsk> joinAsk(String familyId) async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    if (paired) throw const SyncException(SyncErrorCode.alreadyPaired);
    _asks++;
    final code = _askCode = _shortCode(_askSeed, familyId);
    final ask = FamilyJoinAsk(
      familyId: familyId,
      shortCode: answerLater ? null : code,
      expiresAt: clock().add(const Duration(minutes: 2)),
    );
    asking = ask;
    for (final m in _members(familyId)) {
      if (m.declined.contains(id)) continue;
      m.requests
        ..removeWhere((r) => r.deviceId == id)
        ..add(
          FamilyJoinRequest(
            id: id,
            deviceId: id,
            name: name,
            kind: kind,
            shortCode: code,
            expiresAt: ask.expiresAt,
            pictures: pictured ? _pictures(_askSeed, familyId) : null,
            accountDevice: _ownFamily?.away ?? false ? 'backend-$id' : null,
          ),
        );
      m._events.add(const SyncEvent(SyncEventKind.joinRequests));
    }
    return ask;
  }

  @override
  Future<SyncDevice?> joinAskWait(Duration timeout) {
    final ask = asking;
    if (ask == null || clock().isAfter(ask.expiresAt)) {
      asking = null;
      return Future.error(const SyncException(SyncErrorCode.expired));
    }
    final waiter = _joinWaiter ??= Completer<SyncDevice?>();
    return waiter.future.timeout(timeout, onTimeout: () => null);
  }

  @override
  String? joinAskCode() =>
      asking == null || (answerLater && !answered) ? null : _askCode;

  @override
  List<int>? joinAskPictures() => joinAskCode() == null || !pictured
      ? null
      : _pictures(_askSeed, asking!.familyId);

  @override
  Future<void> joinAskCancel() async {
    final ask = asking;
    asking = null;
    if (ask == null) return;
    for (final m in _members(ask.familyId)) {
      if (m.requests.any((r) => r.deviceId == id)) {
        m.requests.removeWhere((r) => r.deviceId == id);
        m._events.add(const SyncEvent(SyncEventKind.joinRequests));
      }
    }
  }

  @override
  Future<List<FamilyJoinRequest>> joinRequests() async =>
      List.unmodifiable(requests);

  /// How often the sources were handed to the family.
  int sharedSources = 0;

  @override
  Future<void> shareSources() async => sharedSources++;

  @override
  Future<void> joinAllow(String requestId) async {
    final request = requests.where((r) => r.id == requestId).firstOrNull;
    final device = lan.devices
        .where((d) => d.id == request?.deviceId)
        .firstOrNull;
    if (request == null || device == null || device.asking == null) {
      requests.removeWhere((r) => r.id == requestId);
      throw const SyncException(SyncErrorCode.expired);
    }
    if (!allowed.contains(requestId)) allowed.add(requestId);
    if (device._ownFamily case final f?
        when (f.away || device.ownSources) && !device._ownSaid) {
      // Away from home, or with sources, the new device has to say yes, too.
      device._ownLetIn = () => joinAllow(requestId);
      return;
    }
    final familyId = device.asking!.familyId;
    device.asking = null;
    if (_family.isEmpty) _family = [_self];
    _familyId ??= familyId;
    device._familyId = _familyId;
    final peer = _asPeer(device._self);
    for (final m in lan.devices.where((d) => d.offeredFamilyId == _familyId)) {
      if (m == device) continue;
      m._family = [...m._family.where((d) => d.id != device.id), peer];
      m.requests.removeWhere((r) => r.deviceId == device.id);
      m.running = true;
      if (m != this && m.id != id) {
        m.fresh.add(
          NewFamilyDevice(
            deviceId: device.id,
            name: device.name,
            kind: device.kind,
            letInBy: name,
          ),
        );
        m._events.add(const SyncEvent(SyncEventKind.newDevices));
      }
      m._events
        ..add(const SyncEvent(SyncEventKind.joinRequests))
        ..add(const SyncEvent(SyncEventKind.devicesChanged));
    }
    device._family = [
      device._self,
      for (final d in _family)
        if (d.id != device.id) _asPeer(d),
    ];
    device.running = true;
    _events.add(
      SyncEvent(SyncEventKind.paired, deviceId: device.id, name: device.name),
    );
    device._events.add(const SyncEvent(SyncEventKind.devicesChanged));
    final waiter = device._joinWaiter;
    device._joinWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete(_asPeer(_self));
    if (device._ownLooks) {
      device._ownJoined = _asPeer(_self);
      device._ownNews();
    }
  }

  @override
  Future<void> joinDecline(String requestId) async {
    final request = requests.where((r) => r.id == requestId).firstOrNull;
    declined.add(requestId);
    if (request != null) {
      refused.add(
        RefusedFamilyDevice(
          key: request.deviceId,
          name: request.name,
          kind: request.kind,
          at: clock(),
        ),
      );
      lan.devices.where((d) => d.id == request.deviceId).firstOrNull
        ?.._ownRefused = true
        .._ownNews();
    }
    requests.removeWhere((r) => r.id == requestId);
    _events.add(const SyncEvent(SyncEventKind.joinRequests));
  }

  // The devices of one person find each other (SUB-043).

  /// What [setAccount] was told, and how often.
  String? accountId;
  int accountCalls = 0;

  /// In another network: the others reach it through the account only.
  bool elsewhere = false;

  /// [newDevices], [refusedDevices] and [sourcesLeftHere] here.
  final List<NewFamilyDevice> fresh = [];
  final List<RefusedFamilyDevice> refused = [];
  final List<LeftSource> left = [];

  /// Sources the person keeps here ([keepSourceHere]).
  final List<String> kept = [];

  /// Frames of the account's stream ([joinAwayFrame]).
  final List<String> joinFrames = [];

  /// What the next [cloudByItself] with Kinolune+ says.
  CloudNews cloudNews = CloudNews.none;
  final List<bool> cloudAsked = [];

  /// It has sources: their passwords go to the family, so it asks here, too.
  bool ownSources = false;

  bool _ownLooks = false, _ownSaid = false, _ownRefused = false;
  String? _ownChosen, _ownTold;
  OwnFamily? _ownFamily;
  SyncDevice? _ownJoined;
  Future<void> Function()? _ownLetIn;
  Completer<void>? _ownWake;

  /// Whether the search runs.
  bool get finding => _ownLooks;

  void _ownNews() {
    final wake = _ownWake;
    _ownWake = null;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  bool _samePerson(FakeDeviceSync d) => d.accountId == accountId;

  /// A new device of the person came or went: who looks, looks again.
  void lanChanged() {
    for (final d in lan.devices) {
      d._ownNews();
    }
  }

  @override
  String get deviceId => id;

  @override
  Future<void> setAccount(String? accountId) async {
    accountCalls++;
    this.accountId = accountId;
    lanChanged();
  }

  /// SUB-051: nobody but the account in the family.
  bool onlyAccount = false;

  @override
  Future<void> findOwn() async {
    if (!available) throw const SyncException(SyncErrorCode.unavailable);
    if (paired || onlyAccount) {
      throw const SyncException(SyncErrorCode.alreadyPaired);
    }
    if (accountId == null) throw const SyncException(SyncErrorCode.noAccount);
    _ownForget();
    _ownLooks = true;
  }

  void _ownForget() {
    _ownLooks = _ownSaid = _ownRefused = false;
    _ownChosen = _ownTold = _ownFamily = _ownJoined = _ownLetIn = null;
  }

  @override
  Future<OwnSearch> findOwnStep(Duration timeout) async {
    var now = await _ownOnce();
    if (_ownTold != '$now') return _ownSay(now);
    final wake = _ownWake = Completer<void>();
    await wake.future.timeout(timeout, onTimeout: () {});
    now = await _ownOnce();
    return _ownSay(now);
  }

  OwnSearch _ownSay((OwnSearchState, String) now) {
    _ownTold = '$now';
    final f = _ownFamily;
    final said = switch (now.$1) {
      OwnSearchState.joined => OwnSearch(now.$1, joined: _ownJoined),
      OwnSearchState.choose => OwnSearch(now.$1, families: _ownFamilies()),
      OwnSearchState.looking => OwnSearch(now.$1),
      _ => OwnSearch(
        now.$1,
        families: [f!],
        pictures: pictured ? _pictures(_askSeed, f.familyId) : null,
        shortCode: pictured ? null : _askCode,
        confirm: (f.away || ownSources) && !_ownSaid,
      ),
    };
    if (now.$1 == OwnSearchState.joined) _ownForget();
    return said;
  }

  List<OwnFamily> _ownFamilies() {
    final found = <String, List<FakeDeviceSync>>{};
    for (final d in lan.devices) {
      if (d == this || !d.available || !_samePerson(d)) continue;
      (found[d.offeredFamilyId] ??= []).add(d);
    }
    return [
      for (final e in found.entries)
        if (_ownChosen == null || _ownChosen == e.key)
          OwnFamily(
            familyId: e.key,
            devices: [for (final d in e.value) d.name],
            away: elsewhere || e.value.every((d) => d.elsewhere),
          ),
    ];
  }

  Future<(OwnSearchState, String)> _ownOnce() async {
    if (_ownJoined != null) return (OwnSearchState.joined, '');
    if (paired) throw const SyncException(SyncErrorCode.alreadyPaired);
    if (!_ownLooks) throw const SyncException(SyncErrorCode.expired);
    if (_ownRefused) return (OwnSearchState.refused, '');
    final found = _ownFamilies();
    if (found.isEmpty) return (OwnSearchState.looking, '');
    if (found.length > 1) {
      return (OwnSearchState.choose, '${found.map((f) => f.familyId)}');
    }
    if (asking == null) {
      _ownFamily = found.single;
      await joinAsk(found.single.familyId);
    }
    return (OwnSearchState.asking, '$_ownSaid');
  }

  @override
  Future<void> findOwnChoose(String familyId) async {
    _ownChosen = familyId;
    _ownNews();
  }

  @override
  Future<void> findOwnConfirm() async {
    _ownSaid = true;
    final letIn = _ownLetIn;
    _ownLetIn = null;
    await letIn?.call();
    _ownNews();
  }

  @override
  Future<void> findOwnAgain() async {
    await joinAskCancel();
    _ownForget();
    _ownLooks = true;
    _ownNews();
  }

  @override
  Future<void> findOwnStop() async {
    if (_ownFamily != null) await joinAskCancel();
    _ownForget();
    _ownNews();
  }

  @override
  Future<void> joinAwayFrame(String json) async => joinFrames.add(json);

  /// The core has a frame for the other devices of the account.
  void sendJoinAway(String body) =>
      _events.add(SyncEvent(SyncEventKind.joinAway, payload: body));

  @override
  Future<List<NewFamilyDevice>> newDevices() async => List.unmodifiable(fresh);

  /// One more was let in elsewhere.
  void comes(NewFamilyDevice device) {
    fresh.add(device);
    _events.add(const SyncEvent(SyncEventKind.newDevices));
  }

  @override
  Future<void> newDeviceSeen(String deviceId) async =>
      fresh.removeWhere((d) => d.deviceId == deviceId);

  @override
  Future<List<RefusedFamilyDevice>> refusedDevices() async =>
      List.unmodifiable(refused);

  @override
  Future<void> forgiveDevice(String key) async {
    refused.removeWhere((d) => d.key == key);
    declined.remove(key);
  }

  @override
  Future<List<LeftSource>> sourcesLeftHere() async => List.unmodifiable(left);

  @override
  Future<void> keepSourceHere(String sourceId) async {
    kept.add(sourceId);
    left.removeWhere((s) => s.sourceId == sourceId);
  }

  @override
  Future<CloudNews> cloudByItself({required bool signedIn}) async {
    cloudAsked.add(signedIn);
    if (!signedIn || !paired) return CloudNews.none;
    final news = cloudNews;
    if (news == CloudNews.turnedOn) {
      cloudNews = CloudNews.none;
      cloud = const CloudSyncState(enabled: true);
    }
    return news;
  }

  /// What the account step answers, one after another; the last one stays.
  List<AccountStep> accountSteps = [AccountStep.unsupported];

  /// How it was asked.
  final List<String> accountAsked = [];

  /// Runs before a step answers: a device that joins gets its family here.
  void Function(AccountStep step)? onAccountStep;

  @override
  Future<AccountStep> accountStep({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) async {
    accountAsked.add(
      [
        'step',
        if (agreed) 'agreed',
        if (alone) 'alone',
        if (moves) 'moves',
      ].join(' '),
    );
    final step = accountSteps.length > 1
        ? accountSteps.removeAt(0)
        : accountSteps.first;
    onAccountStep?.call(step);
    return step;
  }

  @override
  Future<AccountStep> setAccountKeys({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    required bool on,
  }) async {
    accountAsked.add(on ? 'keys on' : 'keys off');
    accountSteps = [on ? AccountStep.ready : AccountStep.off];
    return on ? AccountStep.created : AccountStep.off;
  }

  @override
  Future<void> accountForgive() async => accountAsked.add('forgive');

  /// Simulates ops from another device landing in the library.
  void remoteChange() =>
      _events.add(const SyncEvent(SyncEventKind.libraryChanged));

  @override
  Stream<SyncEvent> get events => _events.stream;

  // Playback session (SYNC-003).

  /// Heartbeats this fake sent, oldest first.
  final List<({String itemId, int positionMs, SyncPlayState state})>
  heartbeats = [];

  /// Items this fake started (takeovers it sent).
  final List<String> started = [];

  /// Pull timeouts asked for by [resumeHint].
  final List<Duration> pulls = [];

  /// The newest point of each item known here (local or another device's).
  final Map<String, ResumeHint> points = {};

  /// Clock of the fake (stamps, "playing now").
  DateTime Function() clock = DateTime.now;
  int _counter = 0;

  /// How long a playing heartbeat counts as "playing now".
  static const playingTtl = Duration(seconds: 15);

  Iterable<FakeDeviceSync> get _peers =>
      lan.devices.where((d) => d != this && d._family.any((m) => m.id == id));

  @override
  Future<void> heartbeat(
    String itemId, {
    required int positionMs,
    required int durationMs,
    required SyncPlayState state,
  }) async {
    heartbeats.add((itemId: itemId, positionMs: positionMs, state: state));
    final stamp = clock().millisecondsSinceEpoch;
    for (final peer in _peers) {
      peer.receiveHeartbeat(
        deviceId: id,
        deviceName: name,
        itemId: itemId,
        positionMs: positionMs,
        durationMs: durationMs,
        state: state,
        stampMs: stamp,
        counter: ++_counter,
      );
    }
  }

  @override
  Future<void> startPlaying(String itemId) async {
    started.add(itemId);
    for (final peer in _peers) {
      peer.receiveTakeover(deviceId: id, itemId: itemId);
    }
  }

  @override
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  }) async {
    if (timeout > Duration.zero) pulls.add(timeout);
    return points[itemId];
  }

  @override
  Future<List<RemotePlayback>> playingElsewhere() async {
    final now = clock().millisecondsSinceEpoch;
    final list = [
      for (final e in points.entries)
        if (e.value.remote &&
            e.value.playing &&
            now - e.value.stampMs < playingTtl.inMilliseconds)
          RemotePlayback(
            itemId: e.key,
            deviceId: e.value.deviceId,
            deviceName: e.value.deviceName,
            positionMs: e.value.positionMs,
            durationMs: e.value.durationMs,
            stampMs: e.value.stampMs,
          ),
    ]..sort((a, b) => b.stampMs.compareTo(a.stampMs));
    return list;
  }

  /// Another device's heartbeat arrives (as `pb.update`).
  void receiveHeartbeat({
    required String deviceId,
    String? deviceName,
    required String itemId,
    required int positionMs,
    int durationMs = 0,
    SyncPlayState state = SyncPlayState.playing,
    int? stampMs,
    int counter = 0,
  }) {
    final hint = ResumeHint(
      positionMs: positionMs,
      durationMs: durationMs,
      deviceId: deviceId,
      deviceName: deviceName,
      remote: true,
      playing: state == SyncPlayState.playing,
      stampMs: stampMs ?? clock().millisecondsSinceEpoch,
      stampCounter: counter,
    );
    if (hint.isNewerThan(points[itemId])) points[itemId] = hint;
    _events.add(
      SyncEvent(
        SyncEventKind.playback,
        deviceId: deviceId,
        name: deviceName,
        itemId: itemId,
      ),
    );
  }

  /// Another device started [itemId] (as `pb.takeover`).
  void receiveTakeover({required String deviceId, required String itemId}) =>
      _events.add(
        SyncEvent(SyncEventKind.takeover, deviceId: deviceId, itemId: itemId),
      );

  // Remote input (UI-027): frames go to the paired fakes of the same lan.

  /// Input frames this fake sent, oldest first (with their text: tests
  /// only).
  final List<({String session, RemoteInputAction action, String? text})>
  sentInputs = [];
  int _sessions = 0;

  @override
  Future<String?> requestInput({
    required RemoteInputField field,
    String? label,
    bool secret = false,
    String text = '',
  }) async {
    if (!paired) return null;
    final session = '$id-input-${++_sessions}';
    _sendInput(
      RemoteInputFrame(
        session: session,
        action: RemoteInputAction.request,
        deviceId: id,
        deviceName: name,
        field: field,
        label: label,
        secret: secret,
        text: secret || text.isEmpty ? null : text,
      ),
      null,
    );
    return session;
  }

  @override
  Future<void> sendInput(
    String session, {
    String? to,
    required RemoteInputAction action,
    String? text,
    bool secret = false,
  }) async => _sendInput(
    RemoteInputFrame(
      session: session,
      action: action,
      deviceId: id,
      deviceName: name,
      secret: secret,
      text: text,
    ),
    to,
  );

  void _sendInput(RemoteInputFrame frame, String? to) {
    sentInputs.add((
      session: frame.session,
      action: frame.action,
      text: frame.text,
    ));
    for (final peer in _peers) {
      if (to == null || peer.id == to) peer.receiveInput(frame);
    }
  }

  /// An input frame of another device arrives.
  void receiveInput(RemoteInputFrame frame) => _events.add(
    SyncEvent(SyncEventKind.input, deviceId: frame.deviceId, input: frame),
  );

  /// Music handoff frames this fake sent (MUS-015).
  final sentMusic = <({String to, String? queue, String? session})>[];

  @override
  Future<String?> sendMusic({
    required String to,
    String? queue,
    String? session,
  }) async {
    if (!paired) return null;
    final id = session ?? '${this.id}-music-${++_sessions}';
    sentMusic.add((to: to, queue: queue, session: session));
    final frame = MusicHandoffFrame(
      session: id,
      pull: queue == null,
      deviceId: this.id,
      deviceName: name,
      queue: queue,
    );
    for (final peer in _peers) {
      if (peer.id == to) peer.receiveMusic(frame);
    }
    return id;
  }

  /// A music handoff frame of another device arrives.
  void receiveMusic(MusicHandoffFrame frame) => _events.add(
    SyncEvent(SyncEventKind.music, deviceId: frame.deviceId, music: frame),
  );

  /// Watched-stream frames this fake sent (TWI-038).
  final sentTwitch = <({TwitchWatchAction action, String state, String? to})>[];

  @override
  Future<bool> sendTwitchWatch(
    TwitchWatchAction action, {
    required String state,
    String? to,
  }) async {
    if (!paired) return false;
    sentTwitch.add((action: action, state: state, to: to));
    final frame = TwitchWatchFrame(
      action: action,
      deviceId: id,
      deviceName: name,
      state: state,
    );
    for (final peer in _peers) {
      if (to == null || peer.id == to) peer.receiveTwitch(frame);
    }
    return true;
  }

  /// A watched-stream frame of another device arrives.
  void receiveTwitch(TwitchWatchFrame frame) => _events.add(
    SyncEvent(
      SyncEventKind.twitchWatch,
      deviceId: frame.deviceId,
      name: frame.deviceName,
      twitch: frame,
    ),
  );

  /// Remote frames this fake sent (UI-050).
  final sentRemote = <({RemoteFrameKind kind, String body, String? to})>[];

  int reconnects = 0;

  @override
  Future<void> reconnect() async {
    reconnects++;
    _events.add(const SyncEvent(SyncEventKind.reconnecting));
  }

  /// SUB-039: every list [remoteHere] got, and the frames that came away
  /// from home.
  final heres = <List<String>>[];
  final awayFrames = <String>[];

  /// As the core: who listens and is not at home is away.
  @override
  void remoteHere(List<String> devices) {
    heres.add(devices);
    _family = [
      for (final d in _family)
        SyncDevice(
          id: d.id,
          name: d.name,
          kind: d.kind,
          fingerprint: d.fingerprint,
          thisDevice: d.thisDevice,
          online: d.online,
          away: !d.online && devices.contains(d.id),
          clockDiverged: d.clockDiverged,
        ),
    ];
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  @override
  void remoteFrame(String json) => awayFrames.add(json);

  /// The core has a frame for devices away from home: [body] to post.
  void postAway(String body) =>
      _events.add(SyncEvent(SyncEventKind.remoteAway, payload: body));

  /// What [syncProfile] answers.
  String profile = 'default';

  @override
  Future<String> syncProfile() async => profile;

  /// Items without a name the family knows (EXT-005).
  final Set<String> noKeys = {};

  /// Items this device does not have, though another one does.
  final Set<String> missing = {};

  /// What [libraryId] answers.
  String library = 'fakelibrary';

  static const _keyPrefix = 'fake:';

  /// The fakes hold the same demo library: the name is made of the id.
  @override
  Future<ItemKeys?> itemKeys(String itemId) async => noKeys.contains(itemId)
      ? null
      : (key: '$_keyPrefix$itemId', aliases: const <String>[]);

  @override
  Future<String?> itemByKeys(String key, List<String> aliases) async {
    for (final name in [key, ...aliases]) {
      if (!name.startsWith(_keyPrefix)) continue;
      final id = name.substring(_keyPrefix.length);
      if (!missing.contains(id)) return id;
    }
    return null;
  }

  @override
  Future<String> libraryId() async => library;

  /// [deviceId] of the family came into the network or left it.
  void setOnline(String deviceId, bool online) {
    _family = [
      for (final d in _family)
        d.id == deviceId
            ? SyncDevice(
                id: d.id,
                name: d.name,
                kind: d.kind,
                fingerprint: d.fingerprint,
                thisDevice: d.thisDevice,
                online: online,
                clockDiverged: d.clockDiverged,
              )
            : d,
    ];
    _events.add(const SyncEvent(SyncEventKind.devicesChanged));
  }

  @override
  Future<bool> sendRemote(
    RemoteFrameKind kind,
    String body, {
    String? to,
  }) async {
    if (!paired) return false;
    sentRemote.add((kind: kind, body: body, to: to));
    final frame = RemoteControlFrame(
      kind: kind,
      deviceId: id,
      deviceName: name,
      body: body,
    );
    for (final peer in _peers) {
      if (to == null || peer.id == to) peer.receiveRemote(frame);
    }
    return true;
  }

  /// A remote frame of another device arrives.
  void receiveRemote(RemoteControlFrame frame) => _events.add(
    SyncEvent(
      SyncEventKind.remote,
      deviceId: frame.deviceId,
      name: frame.deviceName,
      remote: frame,
    ),
  );
}
