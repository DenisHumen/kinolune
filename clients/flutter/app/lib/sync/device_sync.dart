// SPDX-License-Identifier: MPL-2.0
//
// Pairing and LAN sync of devices (UI-019) and the playback session that
// hands a title over between them (SYNC-003). The app talks to [DeviceSync];
// [CoreDeviceSync] runs it on the Rust core (pa-sync through pa_core), the
// demo and tests use FakeDeviceSync (lib/fakes/fake_device_sync.dart), and
// the v0 library fallback has [NoDeviceSync].

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugPrint, immutable, visibleForTesting;
import 'package:pa_core/pa_core.dart';

import '../account/sync_events.dart';

export 'package:pa_core/pa_core.dart' show CoreDeviceClass;

/// What kind of device a family member is.
enum SyncDeviceKind { phone, tablet, tv, desktop, server }

SyncDeviceKind _kind(String s) => switch (s) {
  'tablet' => SyncDeviceKind.tablet,
  'tv' => SyncDeviceKind.tv,
  'desktop' => SyncDeviceKind.desktop,
  'server' => SyncDeviceKind.server,
  _ => SyncDeviceKind.phone,
};

/// A device of this device's family.
class SyncDevice {
  const SyncDevice({
    required this.id,
    required this.name,
    required this.kind,
    required this.fingerprint,
    this.thisDevice = false,
    this.online = false,
    this.away = false,
    this.clockDiverged = false,
  });

  final String id;
  final String name;
  final SyncDeviceKind kind;

  /// Fingerprint of the device key; the same on both screens.
  final String fingerprint;
  final bool thisDevice;

  /// Linked or visible on the LAN now.
  final bool online;

  /// Not at home, but the remote reaches it (SUB-039, Kinolune+).
  final bool away;

  /// The remote gets to it, whichever way.
  bool get reachable => online || away;

  /// «Часы расходятся» (SYNC-018): its clock is more than 10 minutes off
  /// the family's time. Sync still works; only the order of conflicting
  /// edits from it may be off.
  final bool clockDiverged;
}

/// An open invitation: the 6-digit [code] and the [qr] payload.
class SyncInvite {
  const SyncInvite({
    required this.code,
    required this.qr,
    required this.expiresAt,
  });

  final String code;
  final String qr;
  final DateTime expiresAt;
}

/// What a new device shows to be set up from a phone (UI-046): the
/// one-time 6-digit [code] and the [qr] payload (`kinolune://setup?…`).
class SetupOffer {
  const SetupOffer({required this.code, required this.qr});

  final String code;
  final String qr;

  @override
  String toString() => 'SetupOffer(***)';
}

/// A new device was set up from a phone (UI-046): it is in the phone's
/// family now. Sources with their passwords are already added by the core
/// (passwords only in this device's secret store); profiles come over
/// sync; [settings] are the phone's app settings to apply here.
class SetupReceived {
  const SetupReceived({
    required this.deviceName,
    this.bundle = true,
    this.sourcesAdded = 0,
    this.sourcesUpdated = 0,
    this.settings = const {},
  });

  /// The phone.
  final String deviceName;

  /// Whether the phone's data arrived (false: only paired).
  final bool bundle;
  final int sourcesAdded;
  final int sourcesUpdated;
  final Map<String, String> settings;
}

/// A family whose devices this new device sees on the LAN (SYNC-015).
class NearbyFamily {
  const NearbyFamily({
    required this.familyId,
    required this.devices,
    this.sharedSources = 0,
    this.own = false,
  });

  final String familyId;

  /// One of its devices is signed in to the same account (SUB-043).
  final bool own;

  /// Names of its visible devices.
  final List<String> devices;

  /// How many of this device's network sources a lone device of it has
  /// too (BUG-072): «Там тот же источник».
  final int sharedSources;
}

/// This new device's open request to join a family (SYNC-015).
class FamilyJoinAsk {
  const FamilyJoinAsk({
    required this.familyId,
    required this.shortCode,
    required this.expiresAt,
  });

  final String familyId;

  /// `XXXX-XXXX`: the trusted device shows the same. Null until a trusted
  /// device answered the request (BUG-043): read [DeviceSync.joinAskCode].
  final String? shortCode;
  final DateTime expiresAt;
}

/// A new device asking to join this family (SYNC-015).
class FamilyJoinRequest {
  const FamilyJoinRequest({
    required this.id,
    required this.deviceId,
    required this.name,
    required this.kind,
    required this.shortCode,
    required this.expiresAt,
    this.duplicateName = false,
    this.pictures,
    this.accountDevice,
  });

  /// The four pictures both screens show, each 0..63 (SUB-043); null: an
  /// older build there, both show [shortCode].
  final List<int>? pictures;

  /// It asks through the account, away from home: its device id at the
  /// backend, to sign it out after «Нет, не я».
  final String? accountDevice;

  /// The same for every request of one device; [ask] tells them apart.
  final String id;
  final String deviceId;
  final String name;
  final SyncDeviceKind kind;

  /// This very request: the code is new each time the device asks (BUG-652).
  String get ask => '$id/$shortCode';

  /// `XXXX-XXXX`: the new device shows the same.
  final String shortCode;
  final DateTime expiresAt;

  /// Another request has the same name: compare the codes.
  final bool duplicateName;
}

/// Devices of the same person that answered a new one (SUB-043).
@immutable
class OwnFamily {
  const OwnFamily({
    required this.familyId,
    required this.devices,
    this.away = false,
  });

  final String familyId;

  /// Names of its devices that are open now.
  final List<String> devices;

  /// Found through the account (Kinolune+), not in this network.
  final bool away;
}

/// Where a new device is in its search for the others (SUB-043).
enum OwnSearchState { looking, choose, asking, refused, joined }

/// What a new device shows while it looks for the others (SUB-043).
@immutable
class OwnSearch {
  const OwnSearch(
    this.state, {
    this.families = const [],
    this.pictures,
    this.shortCode,
    this.confirm = false,
    this.joined,
  });

  final OwnSearchState state;

  /// [OwnSearchState.choose]: all of them; asking, refused: the one.
  final List<OwnFamily> families;

  /// The four pictures both screens show, each 0..63.
  final List<int>? pictures;

  /// Instead of [pictures] when the other device is an older build.
  final String? shortCode;

  /// The person has to say here, too, that the pictures are the same.
  final bool confirm;

  /// [OwnSearchState.joined]: the device that let this one in.
  final SyncDevice? joined;
}

/// A device that joined and the person was not told of here (SUB-043).
@immutable
class NewFamilyDevice {
  const NewFamilyDevice({
    required this.deviceId,
    required this.name,
    required this.kind,
    this.letInBy,
  });

  final String deviceId;
  final String name;
  final SyncDeviceKind kind;

  /// The name of the device that let it in, if it is still known.
  final String? letInBy;
}

/// A device that got «Нет, не я» (SUB-043).
@immutable
class RefusedFamilyDevice {
  const RefusedFamilyDevice({
    required this.key,
    required this.name,
    required this.kind,
    required this.at,
  });

  final String key;
  final String name;
  final SyncDeviceKind kind;
  final DateTime at;
}

/// A source here that the family removed before this device came (SUB-043).
typedef LeftSource = ({String sourceId, String name});

/// Whether cloud sync went on by itself (SUB-043).
enum CloudNews {
  none,

  /// It did, just now: said once, with the switch.
  turnedOn,

  /// The same, but nothing is sent before the person has read it, or before
  /// the next start.
  ask,
}

/// How the account and the devices of the person stand (SUB-051).
enum AccountStep {
  /// Whoever signs in next gets everything.
  ready,

  /// This device has just joined the others.
  joined,

  /// This device has just made room for the others.
  created,

  /// One of the other devices has to be opened (and updated) once.
  waiting,

  /// The person has to agree first: the key goes to our backend.
  ask,

  /// They do not want that.
  off,

  /// This device has others of its own; it moves only when told to.
  separate,

  /// This device was removed; it comes back only when told to.
  removed,

  /// The backend does not know of it.
  unsupported,
}

/// Why a pairing call failed.
enum SyncErrorCode {
  invalidCode,
  wrongCode,
  expired,
  notFound,
  alreadyPaired,
  refused,

  /// The own server syncs other devices already (SYNC-023).
  serverInUse,

  /// The own server has no TLS (SYNC-023).
  insecure,

  /// Not signed in to an account (SUB-043).
  noAccount,
  unavailable,
  other,
}

class SyncException implements Exception {
  const SyncException(this.code, [this.detail = '']);

  final SyncErrorCode code;
  final String detail;

  static SyncErrorCode codeOf(String code) => switch (code) {
    'invalid_code' => SyncErrorCode.invalidCode,
    'wrong_code' => SyncErrorCode.wrongCode,
    'expired' => SyncErrorCode.expired,
    'not_found' => SyncErrorCode.notFound,
    'already_paired' => SyncErrorCode.alreadyPaired,
    'refused' || 'unknown_device' => SyncErrorCode.refused,
    'server_in_use' => SyncErrorCode.serverInUse,
    'insecure' => SyncErrorCode.insecure,
    'no_account' => SyncErrorCode.noAccount,
    'secrets' => SyncErrorCode.unavailable,
    _ => SyncErrorCode.other,
  };

  @override
  String toString() =>
      'SyncException($code${detail.isEmpty ? '' : ': $detail'})';
}

/// Kind of a [SyncEvent].
enum SyncEventKind {
  /// Changes from another device are in the library.
  libraryChanged,

  /// This device has changes the cloud has not taken yet (SYNC-022); once,
  /// until the next [DeviceSync.cloudSyncNow].
  cloudPending,

  /// The device list or online states changed.
  devicesChanged,

  /// A device joined through this device's invitation ([SyncEvent.name]).
  paired,

  /// An attempt on the invitation failed; it stays open.
  pairingFailed,

  /// The invitation closed (expired, used up or used).
  inviteClosed,

  /// What another device plays now ([SyncEvent.payload]: JSON `pb.update`,
  /// [SyncEvent.itemId]: the title here, if this library has it).
  playback,

  /// Another device of this profile started a title ([SyncEvent.payload]:
  /// `pb.takeover`, [SyncEvent.itemId] as for [playback]).
  takeover,

  /// A frame of a remote input session (UI-027, [SyncEvent.input]).
  input,

  /// Music handed to or asked of this device (MUS-015, [SyncEvent.music]).
  music,

  /// New devices asking to join came or went (SYNC-015): read
  /// [DeviceSync.joinRequests].
  joinRequests,

  /// Live progress of another device's library uploads changed (LIB-028).
  uploads,

  /// Another device asks this one to cancel uploads (LIB-028,
  /// [SyncEvent.payload]: a JSON array of upload ids).
  uploadCancel,

  /// A Twitch stream on another device of the family (TWI-038,
  /// [SyncEvent.twitch]).
  twitchWatch,

  /// The player of another device, or a command for this one (UI-050,
  /// [SyncEvent.remote]).
  remote,

  /// The remote for devices away from home (SUB-039, [SyncEvent.payload]:
  /// the ready body of `POST v1/sync/remote`).
  remoteAway,

  /// Joining away from home (SUB-043, [SyncEvent.payload]: the ready body
  /// of `POST v1/sync/join`).
  joinAway,

  /// A device joined the family that this one did not let in itself
  /// (SUB-043).
  newDevices,

  /// [DeviceSync.reconnect] was called: the app is awake, maybe not in
  /// front (a phone the watch woke).
  reconnecting,
}

/// What a remote frame says (UI-050).
enum RemoteFrameKind {
  /// What the sender's player does ([RemoteControlFrame.body]).
  state,

  /// The sender's player closed.
  ended,

  /// This device does what [RemoteControlFrame.body] says.
  command,
}

/// A remote frame of another device (UI-050). [toString] never shows what
/// is being watched.
class RemoteControlFrame {
  const RemoteControlFrame({
    required this.kind,
    required this.deviceId,
    this.deviceName,
    required this.body,
  });

  final RemoteFrameKind kind;

  /// The sender.
  final String deviceId;
  final String? deviceName;

  /// JSON (`lib/remote/remote_protocol.dart`).
  final String body;

  @override
  String toString() => 'RemoteControlFrame(${kind.name}, from $deviceId)';
}

/// What a watched-stream frame says (TWI-038).
enum TwitchWatchAction {
  /// The device plays the live stream in the state (resent every 10 s).
  watching,

  /// The device stopped playing a live stream.
  ended,

  /// A link to open on the phone ([TwitchWatchFrame.state] `url`).
  link,

  /// The phone posted a chat message to this device's stream: the
  /// «Отправлено» bubble here too ([TwitchWatchFrame.state] `text`).
  sent,
}

/// A Twitch stream another device of the family plays (TWI-038).
@immutable
class TwitchWatchFrame {
  const TwitchWatchFrame({
    required this.action,
    required this.deviceId,
    this.deviceName,
    required this.state,
  });

  final TwitchWatchAction action;
  final String deviceId;
  final String? deviceName;

  /// The sender app's state JSON: `login`, `userId`, `displayName`,
  /// `title`, `latencyMs`, `profile`; for a link, `url`.
  final String state;

  @override
  String toString() => 'TwitchWatchFrame(${action.name}, from $deviceId)';
}

/// What a text field is for (UI-027): the phone picks its keyboard by it.
enum RemoteInputField { text, search, address, username, password, pin }

/// What a remote input frame does (UI-027).
enum RemoteInputAction {
  /// The TV asks for input into its focused field.
  request,

  /// A phone opened its input sheet.
  open,

  /// The whole text so far.
  text,

  /// The final text.
  submit,

  /// The session ends (either side).
  cancel,
}

/// A frame of a remote input session from another device (UI-027).
/// [toString] never shows the text.
class RemoteInputFrame {
  const RemoteInputFrame({
    required this.session,
    required this.action,
    required this.deviceId,
    this.deviceName,
    this.field,
    this.label,
    this.secret = false,
    this.text,
  });

  final String session;
  final RemoteInputAction action;

  /// The sender.
  final String deviceId;
  final String? deviceName;

  /// [RemoteInputAction.request]: what the field is for and its label.
  final RemoteInputField? field;
  final String? label;

  /// A password or PIN: never log or keep [text].
  final bool secret;

  /// The request: what the field holds; text and submit: what is typed.
  final String? text;

  @override
  String toString() =>
      'RemoteInputFrame($session, ${action.name}, from $deviceId'
      '${secret ? ', secret' : ''})';
}

/// A music handoff frame of another device (MUS-015). [toString] never
/// shows the queue.
class MusicHandoffFrame {
  const MusicHandoffFrame({
    required this.session,
    required this.pull,
    required this.deviceId,
    this.deviceName,
    this.queue,
  });

  final String session;

  /// The sender asks for this device's queue; else it hands its [queue].
  final bool pull;

  /// The sender.
  final String deviceId;
  final String? deviceName;

  /// A push: the sender's queue JSON.
  final String? queue;

  @override
  String toString() =>
      'MusicHandoffFrame($session, ${pull ? 'pull' : 'push'}, from $deviceId)';
}

class SyncEvent {
  const SyncEvent(
    this.kind, {
    this.deviceId,
    this.name,
    this.payload,
    this.itemId,
    this.input,
    this.music,
    this.twitch,
    this.remote,
  });

  final SyncEventKind kind;
  final String? deviceId;
  final String? name;
  final String? payload;

  /// [SyncEventKind.playback] / [SyncEventKind.takeover]: the library item.
  final String? itemId;

  /// [SyncEventKind.input]: the frame.
  final RemoteInputFrame? input;

  /// [SyncEventKind.music]: the frame.
  final MusicHandoffFrame? music;

  /// [SyncEventKind.twitchWatch]: the frame.
  final TwitchWatchFrame? twitch;

  /// [SyncEventKind.remote]: the frame.
  final RemoteControlFrame? remote;
}

/// Player state in a heartbeat (SYNC-003).
enum SyncPlayState { playing, paused, stopped }

/// Where a title continues: the newest point by HLC of the stored progress
/// (other devices' included) and of another device's last heartbeat.
class ResumeHint {
  const ResumeHint({
    required this.positionMs,
    required this.durationMs,
    required this.deviceId,
    this.deviceName,
    this.remote = false,
    this.playing = false,
    required this.stampMs,
    this.stampCounter = 0,
  });

  /// Position now (a title another device still plays has moved on since
  /// its heartbeat).
  final int positionMs;

  /// 0 if unknown.
  final int durationMs;
  final String deviceId;
  final String? deviceName;

  /// Set by another device.
  final bool remote;

  /// That device was playing at its last heartbeat.
  final bool playing;

  /// HLC of the point: (stampMs, stampCounter, deviceId) order.
  final int stampMs;
  final int stampCounter;

  /// Whether this point was set after [other] (last writer wins).
  bool isNewerThan(ResumeHint? other) {
    if (other == null) return true;
    if (stampMs != other.stampMs) return stampMs > other.stampMs;
    if (stampCounter != other.stampCounter) {
      return stampCounter > other.stampCounter;
    }
    return deviceId.compareTo(other.deviceId) > 0;
  }
}

/// A title another device of the family plays right now.
class RemotePlayback {
  const RemotePlayback({
    required this.itemId,
    required this.deviceId,
    this.deviceName,
    required this.positionMs,
    this.durationMs = 0,
    required this.stampMs,
  });

  /// The title in this library; null if this library does not have it.
  final String? itemId;
  final String deviceId;
  final String? deviceName;

  /// Position now (moved on since the heartbeat).
  final int positionMs;

  /// 0 if unknown.
  final int durationMs;
  final int stampMs;
}

/// Why the last round of folder sync failed.
enum FolderSyncError {
  unavailable,
  denied,
  full,

  /// This device is in no family: the folder carries only signed
  /// operations of family members (BUG-040), so nothing moves (UI-064).
  unpaired,
  other,
}

/// Who picks the sync folder (SYNC-015).
enum FolderSyncMode {
  /// The core picks it itself: joins the folder of the other devices or
  /// makes one on the first network source it can write (the default).
  auto,

  /// The user picked [FolderSyncState.sourceId].
  manual,

  /// The user turned folder sync off.
  off,
}

/// Sync through a shared folder of a source (SYNC-007, SYNC-015): every
/// device keeps a journal in `.kinolune/state/` of the folder and reads
/// the others'. The folder picks itself unless the user chose; no pairing
/// needed; passwords never go there.
class FolderSyncState {
  const FolderSyncState({
    this.mode = FolderSyncMode.auto,
    this.sourceId,
    this.lastSync,
    this.error,
    this.devices = 0,
    this.readOnly = false,
    this.pending = 0,
  });

  /// Automatic, no folder found yet (the default).
  static const none = FolderSyncState();

  /// Turned off by the user.
  static const off = FolderSyncState(mode: FolderSyncMode.off);

  /// Who picks the folder.
  final FolderSyncMode mode;

  /// The source of the folder ([ManagedSource.id]); null while there is
  /// none (off, or automatic and nothing found yet).
  final String? sourceId;

  /// When a round last reached the folder.
  final DateTime? lastSync;

  /// Why the last round failed; null when it went through.
  final FolderSyncError? error;

  /// Other devices with a journal in the folder.
  final int devices;

  /// The folder cannot be written: this device only receives.
  final bool readOnly;

  /// Own changes not in the folder yet.
  final int pending;

  bool get enabled => sourceId != null;
}

/// Sync through our cloud (SUB-012, Kinolune+): the same journals as a
/// shared folder, every change sealed with the family key, so the cloud
/// keeps only ciphertext. Needs a family (pairing) and Kinolune+; after
/// the subscription ends the cloud copy can still be read.
class CloudSyncState {
  const CloudSyncState({
    this.enabled = false,
    this.lastSync,
    this.error,
    this.devices = 0,
    this.readOnly = false,
    this.pending = 0,
    this.retryAfter,
  });

  static const off = CloudSyncState();

  final bool enabled;

  /// When a round last reached the cloud.
  final DateTime? lastSync;

  /// Why the last round failed; null when it went through.
  final FolderSyncError? error;

  /// Other family devices with a journal in the cloud.
  final int devices;

  /// The subscription ended: this device only receives.
  final bool readOnly;

  /// Own changes not in the cloud yet.
  final int pending;

  /// The server is busy and wants no round before this (BUG-246).
  final Duration? retryAfter;
}

/// Pairing and sync of this app.
abstract class DeviceSync {
  /// False when sync cannot run here (no Rust core); the Devices screen
  /// explains it.
  bool get available;

  /// The family, this device first; empty before the first pairing.
  List<SyncDevice> devices();

  /// Whether other devices are paired.
  bool get paired;

  /// Fingerprint of this device's key.
  String get fingerprint;

  /// Starts syncing if paired; returns whether it runs.
  Future<bool> start();

  /// Sync through a shared folder (SYNC-007); [FolderSyncState.none]
  /// where it cannot run.
  Future<FolderSyncState> folderSync();

  /// The user picks the source whose folder syncs this device with the
  /// others (null turns it off) and it syncs once right away. The choice
  /// stays until [setFolderSyncAuto].
  Future<FolderSyncState> setFolderSync(String? sourceId);

  /// Lets the folder pick itself again (SYNC-015, the default) and syncs
  /// once right away.
  Future<FolderSyncState> setFolderSyncAuto();

  /// Own changes no other device has acknowledged yet (the LAN outbox):
  /// «N изменений ждут на этом устройстве» while a sync channel is down
  /// (UI-053). Folder sync counts its own in [FolderSyncState.pending].
  Future<int> outboxPending();

  /// SUB-013: [content] sealed with the family key for a push, null
  /// without a family (then nothing is pushed).
  String? sealPush(String content);

  /// SUB-013: the content of a received push, null when it does not open
  /// with this family's key.
  String? openPush(String sealed);

  /// SUB-048: `<epoch>.<hex>`, the key that opens this family's pushes and
  /// nothing else; null without a family.
  String? pushKey();

  /// Sync through our cloud (SUB-012); [CloudSyncState.off] where it
  /// cannot run.
  Future<CloudSyncState> cloudSync();

  /// Turns cloud sync on or off.
  Future<CloudSyncState> setCloudSync(bool on);

  /// One round of cloud sync against [baseUrl] with a Kinolune+ service
  /// token for `sync` of [accountId] (the core signs each request with
  /// this device's key). [heard]: the last number of the open event stream,
  /// so that only what changed is asked for (BUG-246); null looks at
  /// everything. [changed]: the files written up to it, if the stream named
  /// them (SYNC-025).
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
    SyncChanged? changed,
  });

  /// One round of folder sync now (rounds also run on their own: every
  /// second while a title plays, after a look every 1.5 s in front when
  /// another device wrote, every 30 s otherwise; SYNC-014).
  Future<FolderSyncState> folderSyncNow();

  /// The app is in front or not and its network is metered or not:
  /// folder sync slows down in the background and on mobile data
  /// (SYNC-014). No setting.
  void setAppState({required bool foreground, required bool metered});

  /// Opens an invitation for another device (5 minutes, 5 attempts).
  Future<SyncInvite> invite();

  Future<void> cancelInvite();

  /// Joins the family of the device showing [input]: a scanned QR payload or
  /// the typed 6-digit code. Returns that device.
  Future<SyncDevice> join(String input);

  /// Connects the user's own server [serverId] at [address] (SYNC-023) with
  /// the one-time [code] of its owner: the family then syncs through
  /// it. For a server of the family only the address is
  /// kept, the code is not used. Fails with [SyncErrorCode.serverInUse]
  /// when both the server and this device have other devices.
  Future<SyncDevice> connectServer({
    required String serverId,
    required String address,
    String? fingerprint,
    required String code,
  });

  /// Removes [deviceId] from the family; this device's id leaves it.
  Future<void> unpair(String deviceId);

  /// A new device (UI-046): a fresh one-time code to show as the QR code
  /// «Перенести настройки с телефона». Fails with
  /// [SyncErrorCode.alreadyPaired] once this device has a family.
  Future<SetupOffer> setupOffer();

  /// A new device (UI-046): waits up to [timeout] for a phone that scanned
  /// the offer, joins its family and adds what it sent. Null: no phone yet
  /// (call again while the code is shown).
  Future<SetupReceived?> setupWait(Duration timeout);

  /// Withdraws the offer; a running [setupWait] ends.
  Future<void> setupCancel();

  /// A phone (UI-046): sets up the new device that shows [request] (its
  /// scanned QR code or typed 6 digits): opens an invitation with that
  /// code; the device that joins gets this device's sources with their
  /// passwords and [settings], sealed with the family key. A
  /// [SyncEventKind.paired] event tells when it joined; [cancelInvite]
  /// withdraws it.
  Future<void> setupSend(String request, Map<String, String> settings);

  /// A new device (SYNC-015): families whose devices it sees on the LAN,
  /// the largest first. Poll every few seconds while the offer shows.
  Future<List<NearbyFamily>> familiesNearby();

  /// BUG-072: the addresses (without credentials) of this device's
  /// sources. Only short hashed marks of the network ones go on the LAN
  /// (local folders never), so a lone device with the same source shows it
  /// in [NearbyFamily.sharedSources]. Cheap when nothing changed.
  Future<void> setSourceMarks(List<String> addresses);

  /// A new device (SYNC-015): asks to join [familyId] without a code; the
  /// trusted devices show the request with the same short code.
  Future<FamilyJoinAsk> joinAsk(String familyId);

  /// A new device (SYNC-015): waits up to [timeout] for a trusted device to
  /// allow it and joins. Null: not yet (call again while it shows); throws
  /// [SyncErrorCode.expired] once the request ran out.
  Future<SyncDevice?> joinAskWait(Duration timeout);

  /// A new device (SYNC-015): withdraws its request.
  Future<void> joinAskCancel();

  /// A new device (BUG-043): the short code of its request once a trusted
  /// device answered it, a second or so after [joinAsk]; null before.
  String? joinAskCode();

  /// The same for the four pictures (SUB-043); null with an older build
  /// there, both show the code then.
  List<int>? joinAskPictures();

  /// A trusted device (SYNC-015): new devices asking to join now.
  Future<List<FamilyJoinRequest>> joinRequests();

  /// A trusted device (SYNC-015): «Разрешить».
  Future<void> joinAllow(String requestId);

  /// The network sources of this device go to the family with their
  /// passwords, sealed with its key (SYNC-010); sources in «Личное» and
  /// folders of this device stay.
  Future<void> shareSources();

  /// A trusted device (SYNC-015): «Отклонить»; not shown again for ten
  /// minutes.
  Future<void> joinDecline(String requestId);

  // The devices of one person find each other (SUB-043, ADR-0263).

  /// This device's id, also before it has a family; empty without sync.
  String get deviceId;

  /// The account the person is signed in to, null after signing out. It
  /// stays on the device: at home only a salted mark is announced.
  Future<void> setAccount(String? accountId);

  /// A new device: looks for the others of the account and asks them. Fails
  /// with [SyncErrorCode.noAccount] or [SyncErrorCode.alreadyPaired].
  Future<void> findOwn();

  /// Goes on for up to [timeout], sooner when there is something else to
  /// show. Called in a loop while the screen shows. Fails with
  /// [SyncErrorCode.expired] once nobody looks any more and with
  /// [SyncErrorCode.alreadyPaired] when it joined another way.
  Future<OwnSearch> findOwnStep(Duration timeout);

  /// Several families answered: asks this one.
  Future<void> findOwnChoose(String familyId);

  /// Away from home: «Да, одинаковые».
  Future<void> findOwnConfirm();

  /// Anew: «Спросить снова», or «Нет» to the pictures.
  Future<void> findOwnAgain();

  /// The person left the screen.
  Future<void> findOwnStop();

  /// A frame for this device from the account's stream (`event: join`).
  Future<void> joinAwayFrame(String json);

  /// Devices that joined and the person was not told of here.
  Future<List<NewFamilyDevice>> newDevices();

  /// The person has read about [deviceId].
  Future<void> newDeviceSeen(String deviceId);

  Future<List<RefusedFamilyDevice>> refusedDevices();

  /// Lets a refused device ask again.
  Future<void> forgiveDevice(String key);

  /// Sources here that the family removed before this device joined.
  Future<List<LeftSource>> sourcesLeftHere();

  /// The source stays on this device only.
  Future<void> keepSourceHere(String sourceId);

  /// Turns cloud sync on for a subscriber with another device, unless the
  /// person ever switched it off.
  Future<CloudNews> cloudByItself({required bool signedIn});

  /// SUB-051: brings this device to the others of the account, or makes room
  /// for them. [agreed], [alone] and [moves] answer [AccountStep.ask],
  /// [AccountStep.waiting] («Других устройств нет») and
  /// [AccountStep.separate].
  Future<AccountStep> accountStep({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  });

  /// Whether our backend keeps the key that lets new devices in.
  Future<AccountStep> setAccountKeys({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    required bool on,
  });

  /// The person signed in here or looks for the other devices: one that was
  /// removed may come back.
  Future<void> accountForgive();

  /// Events from now on (broadcast).
  Stream<SyncEvent> get events;

  /// Heartbeat of the playback session (SYNC-003): every second while
  /// playing (SYNC-014) and at once on pause, seek, stop and going to the
  /// background.
  /// Ephemeral: nothing is stored. No-op while sync does not run.
  Future<void> heartbeat(
    String itemId, {
    required int positionMs,
    required int durationMs,
    required SyncPlayState state,
  });

  /// This device starts [itemId]: the other devices of the profile pause it
  /// if their setting allows (takeover).
  Future<void> startPlaying(String itemId);

  /// Where [itemId] continues. Pulls from the hub for at most [timeout]
  /// first (500–800 ms before playing; zero skips the pull).
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  });

  /// Titles other devices play right now, newest first.
  Future<List<RemotePlayback>> playingElsewhere();

  /// Asks the family for input into a focused text field here (UI-027):
  /// a phone opens its input sheet. [text] is what the field holds (never
  /// sent for a [secret] field). Returns the session id; null while sync
  /// does not run.
  Future<String?> requestInput({
    required RemoteInputField field,
    String? label,
    bool secret = false,
    String text = '',
  });

  /// Sends a frame of the input [session] to [to] (null: every device):
  /// open, text or submit with the whole [text], or cancel. The text goes
  /// sealed with the family key.
  Future<void> sendInput(
    String session, {
    String? to,
    required RemoteInputAction action,
    String? text,
    bool secret = false,
  });

  /// Hands music to the device [to] (MUS-015): with [queue] (the queue
  /// JSON, sealed with the family key) it plays there; without, [to] is
  /// asked for its queue. [session] answers a pull. Returns the session
  /// id; null while sync does not run.
  Future<String?> sendMusic({
    required String to,
    String? queue,
    String? session,
  });

  /// Tells the family which Twitch stream this device plays (TWI-038):
  /// [state] is the app's JSON (sealed with the family key on the way);
  /// [to] one device or, null, all. Resend [TwitchWatchAction.watching]
  /// every 10 s while it plays. False while sync does not run.
  Future<bool> sendTwitchWatch(
    TwitchWatchAction action, {
    required String state,
    String? to,
  });

  /// Connects to the family again: iOS closes the connections of an app
  /// that slept.
  Future<void> reconnect();

  /// The profile that is active here, as the other devices know it.
  Future<String> syncProfile();

  /// A remote for another device (UI-050): [RemoteFrameKind.state] and
  /// [RemoteFrameKind.ended] tell the family what plays here,
  /// [RemoteFrameKind.command] goes to the device [to]. [body] is JSON,
  /// sealed with the family key on the way; a late command is dropped.
  /// Who is not at home gets it as [SyncEventKind.remoteAway] (SUB-039).
  /// False when there is no way out.
  Future<bool> sendRemote(RemoteFrameKind kind, String body, {String? to});

  /// The other devices that listen on the event stream of the account now
  /// (SUB-039); empty when this app stopped listening.
  void remoteHere(List<String> devices);

  /// A frame of the event stream: checked by the core, then it comes as
  /// [SyncEventKind.remote], like one from home.
  void remoteFrame(String json);

  /// The names other libraries of the family know [itemId] by (EXT-005);
  /// null for what has none: a show, a track, an unrecognised title.
  Future<ItemKeys?> itemKeys(String itemId);

  /// The film or episode with this [key] or one of [aliases] here; null when
  /// there is none, its file is missing or the active profile hides it.
  Future<String?> itemByKeys(String key, List<String> aliases);

  /// Changes when the library file is made anew: ids of its items do not
  /// outlive it.
  Future<String> libraryId();
}

/// The stable name of a title and its other names (EXT-005).
typedef ItemKeys = ({String key, List<String> aliases});

/// No sync (the v0 library fallback has no Rust core).
class NoDeviceSync implements DeviceSync {
  const NoDeviceSync();

  static const _off = SyncException(SyncErrorCode.unavailable);

  @override
  bool get available => false;
  @override
  List<SyncDevice> devices() => const [];
  @override
  bool get paired => false;
  @override
  String get fingerprint => '';
  @override
  Future<bool> start() async => false;
  @override
  Future<FolderSyncState> folderSync() async => FolderSyncState.none;
  @override
  Future<FolderSyncState> setFolderSync(String? sourceId) async => throw _off;
  @override
  Future<FolderSyncState> setFolderSyncAuto() async => throw _off;
  @override
  Future<FolderSyncState> folderSyncNow() async => FolderSyncState.none;
  @override
  String? sealPush(String content) => null;
  @override
  String? openPush(String sealed) => null;
  @override
  String? pushKey() => null;
  @override
  Future<CloudSyncState> cloudSync() async => CloudSyncState.off;
  @override
  Future<CloudSyncState> setCloudSync(bool on) async => throw _off;
  @override
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
    SyncChanged? changed,
  }) async => CloudSyncState.off;
  @override
  Future<int> outboxPending() async => 0;
  @override
  void setAppState({required bool foreground, required bool metered}) {}
  @override
  Future<SyncInvite> invite() async => throw _off;
  @override
  Future<void> cancelInvite() async {}
  @override
  Future<SyncDevice> join(String input) async => throw _off;
  @override
  Future<SyncDevice> connectServer({
    required String serverId,
    required String address,
    String? fingerprint,
    required String code,
  }) async => throw _off;
  @override
  Future<void> unpair(String deviceId) async => throw _off;
  @override
  Future<SetupOffer> setupOffer() async => throw _off;
  @override
  Future<SetupReceived?> setupWait(Duration timeout) async => throw _off;
  @override
  Future<void> setupCancel() async {}
  @override
  Future<void> setupSend(String request, Map<String, String> settings) async =>
      throw _off;
  @override
  Future<List<NearbyFamily>> familiesNearby() async => const [];
  @override
  Future<void> setSourceMarks(List<String> addresses) async {}
  @override
  Future<FamilyJoinAsk> joinAsk(String familyId) async => throw _off;
  @override
  Future<SyncDevice?> joinAskWait(Duration timeout) async => throw _off;
  @override
  Future<void> joinAskCancel() async {}
  @override
  String? joinAskCode() => null;
  @override
  Future<List<FamilyJoinRequest>> joinRequests() async => const [];
  @override
  Future<void> joinAllow(String requestId) async => throw _off;
  @override
  Future<void> shareSources() async => throw _off;
  @override
  Future<void> joinDecline(String requestId) async {}
  @override
  Stream<SyncEvent> get events => const Stream.empty();
  @override
  Future<void> heartbeat(
    String itemId, {
    required int positionMs,
    required int durationMs,
    required SyncPlayState state,
  }) async {}
  @override
  Future<void> startPlaying(String itemId) async {}
  @override
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  }) async => null;
  @override
  Future<List<RemotePlayback>> playingElsewhere() async => const [];
  @override
  Future<String?> requestInput({
    required RemoteInputField field,
    String? label,
    bool secret = false,
    String text = '',
  }) async => null;
  @override
  Future<void> sendInput(
    String session, {
    String? to,
    required RemoteInputAction action,
    String? text,
    bool secret = false,
  }) async {}
  @override
  Future<String?> sendMusic({
    required String to,
    String? queue,
    String? session,
  }) async => null;
  @override
  Future<bool> sendTwitchWatch(
    TwitchWatchAction action, {
    required String state,
    String? to,
  }) async => false;
  @override
  Future<void> reconnect() async {}
  @override
  Future<String> syncProfile() async => '';
  @override
  Future<ItemKeys?> itemKeys(String itemId) async => null;
  @override
  Future<String?> itemByKeys(String key, List<String> aliases) async => null;
  @override
  Future<String> libraryId() async => '';
  @override
  Future<bool> sendRemote(
    RemoteFrameKind kind,
    String body, {
    String? to,
  }) async => false;
  @override
  void remoteHere(List<String> devices) {}
  @override
  void remoteFrame(String json) {}
  @override
  List<int>? joinAskPictures() => null;
  @override
  String get deviceId => '';
  @override
  Future<void> setAccount(String? accountId) async {}
  @override
  Future<void> findOwn() async => throw _off;
  @override
  Future<OwnSearch> findOwnStep(Duration timeout) async => throw _off;
  @override
  Future<void> findOwnChoose(String familyId) async {}
  @override
  Future<void> findOwnConfirm() async {}
  @override
  Future<void> findOwnAgain() async {}
  @override
  Future<void> findOwnStop() async {}
  @override
  Future<void> joinAwayFrame(String json) async {}
  @override
  Future<List<NewFamilyDevice>> newDevices() async => const [];
  @override
  Future<void> newDeviceSeen(String deviceId) async {}
  @override
  Future<List<RefusedFamilyDevice>> refusedDevices() async => const [];
  @override
  Future<void> forgiveDevice(String key) async {}
  @override
  Future<List<LeftSource>> sourcesLeftHere() async => const [];
  @override
  Future<void> keepSourceHere(String sourceId) async {}
  @override
  Future<CloudNews> cloudByItself({required bool signedIn}) async =>
      CloudNews.none;
  @override
  Future<AccountStep> accountStep({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) async => AccountStep.unsupported;
  @override
  Future<AccountStep> setAccountKeys({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    required bool on,
  }) async => AccountStep.unsupported;
  @override
  Future<void> accountForgive() async {}
}

/// [DeviceSync] on the Rust core.
class CoreDeviceSync implements DeviceSync {
  CoreDeviceSync._(this._core) {
    _sub = _core.events().listen((e) => _events.add(_event(e)));
  }

  final CoreSync _core;

  /// The core's sync service (NET-024 watches its devices).
  CoreSync get core => _core;
  final _events = StreamController<SyncEvent>.broadcast();
  StreamSubscription<CoreSyncEvent>? _sub;

  /// Opens the sync service over [library] (the core library of the app),
  /// keeping the family roster in [dataDir].
  static Future<CoreDeviceSync> open({
    required CoreLibrary library,
    required String dataDir,
    required String deviceName,
    required CoreDeviceClass deviceClass,
    @visibleForTesting bool loopback = false,
  }) async {
    try {
      return CoreDeviceSync._(
        await CoreSync.open(
          library_: library,
          config: CoreSyncConfig(
            dataDir: dataDir,
            deviceName: deviceName,
            deviceClass: deviceClass,
            loopback: loopback,
          ),
        ),
      );
    } on CoreSyncError catch (e) {
      throw SyncException(SyncException.codeOf(e.code), e.message);
    }
  }

  static SyncEvent _event(CoreSyncEvent e) => SyncEvent(
    switch (e.kind) {
      CoreSyncEventKind.libraryChanged => SyncEventKind.libraryChanged,
      CoreSyncEventKind.cloudPending => SyncEventKind.cloudPending,
      CoreSyncEventKind.devicesChanged => SyncEventKind.devicesChanged,
      CoreSyncEventKind.paired => SyncEventKind.paired,
      CoreSyncEventKind.pairingFailed => SyncEventKind.pairingFailed,
      CoreSyncEventKind.inviteClosed => SyncEventKind.inviteClosed,
      CoreSyncEventKind.playback => SyncEventKind.playback,
      CoreSyncEventKind.takeover => SyncEventKind.takeover,
      CoreSyncEventKind.input => SyncEventKind.input,
      CoreSyncEventKind.music => SyncEventKind.music,
      CoreSyncEventKind.joinRequests => SyncEventKind.joinRequests,
      CoreSyncEventKind.uploads => SyncEventKind.uploads,
      CoreSyncEventKind.uploadCancel => SyncEventKind.uploadCancel,
      CoreSyncEventKind.twitchWatch => SyncEventKind.twitchWatch,
      CoreSyncEventKind.remote => SyncEventKind.remote,
      CoreSyncEventKind.remoteAway => SyncEventKind.remoteAway,
      CoreSyncEventKind.joinAway => SyncEventKind.joinAway,
      CoreSyncEventKind.newDevices => SyncEventKind.newDevices,
    },
    deviceId: e.deviceId,
    name: e.name,
    payload: e.payload,
    itemId: e.itemId,
    input: switch (e.input) {
      final i? => RemoteInputFrame(
        session: i.session,
        action: switch (i.action) {
          CoreInputAction.request => RemoteInputAction.request,
          CoreInputAction.open => RemoteInputAction.open,
          CoreInputAction.text => RemoteInputAction.text,
          CoreInputAction.submit => RemoteInputAction.submit,
          CoreInputAction.cancel => RemoteInputAction.cancel,
        },
        deviceId: i.deviceId,
        deviceName: i.deviceName,
        field: switch (i.field) {
          null => null,
          CoreInputField.text => RemoteInputField.text,
          CoreInputField.search => RemoteInputField.search,
          CoreInputField.address => RemoteInputField.address,
          CoreInputField.username => RemoteInputField.username,
          CoreInputField.password => RemoteInputField.password,
          CoreInputField.pin => RemoteInputField.pin,
        },
        label: i.label,
        secret: i.secret,
        text: i.text,
      ),
      null => null,
    },
    music: e.kind == CoreSyncEventKind.music && e.itemId != null
        ? MusicHandoffFrame(
            session: e.itemId!,
            pull: e.message == 'pull',
            deviceId: e.deviceId ?? '',
            deviceName: e.name,
            queue: e.payload,
          )
        : null,
    twitch: e.kind == CoreSyncEventKind.twitchWatch
        ? _twitch(e.message, e.deviceId, e.name, e.payload)
        : null,
    remote: e.kind == CoreSyncEventKind.remote ? _remote(e) : null,
  );

  static RemoteControlFrame? _remote(CoreSyncEvent e) {
    final kind = RemoteFrameKind.values
        .where((k) => k.name == e.message)
        .firstOrNull;
    final device = e.deviceId, body = e.payload;
    if (kind == null || device == null || body == null) return null;
    return RemoteControlFrame(
      kind: kind,
      deviceId: device,
      deviceName: e.name,
      body: body,
    );
  }

  static TwitchWatchFrame? _twitch(
    String? message,
    String? deviceId,
    String? name,
    String? state,
  ) {
    final action = switch (message) {
      'watching' => TwitchWatchAction.watching,
      'ended' => TwitchWatchAction.ended,
      'link' => TwitchWatchAction.link,
      'sent' => TwitchWatchAction.sent,
      _ => null,
    };
    if (action == null || state == null || deviceId == null) return null;
    return TwitchWatchFrame(
      action: action,
      deviceId: deviceId,
      deviceName: name,
      state: state,
    );
  }

  static SyncDevice _device(CoreSyncDevice d) => SyncDevice(
    id: d.deviceId,
    name: d.name,
    kind: _kind(d.kind),
    fingerprint: d.fingerprint,
    thisDevice: d.thisDevice,
    online: d.online,
    away: d.away,
    clockDiverged: d.clockDiverged,
  );

  Future<T> _call<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on CoreSyncError catch (e) {
      throw SyncException(SyncException.codeOf(e.code), e.message);
    }
  }

  @override
  bool get available => true;

  @override
  List<SyncDevice> devices() => _core.devices().map(_device).toList();

  @override
  bool get paired => _core.isPaired();

  @override
  String get fingerprint => _core.fingerprint();

  @override
  Future<bool> start() => _call(_core.start);

  static FolderSyncState _folder(CoreFolderSync s) => FolderSyncState(
    mode: switch (s.mode) {
      'manual' => FolderSyncMode.manual,
      'off' => FolderSyncMode.off,
      _ => FolderSyncMode.auto,
    },
    sourceId: s.sourceId?.toString(),
    lastSync: switch (s.lastSyncMs) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      null => null,
    },
    error: switch (s.lastError) {
      null => null,
      'unavailable' => FolderSyncError.unavailable,
      'denied' => FolderSyncError.denied,
      'full' => FolderSyncError.full,
      'unpaired' => FolderSyncError.unpaired,
      _ => FolderSyncError.other,
    },
    devices: s.devices,
    readOnly: s.readOnly,
    pending: s.pending.toInt(),
  );

  @override
  Future<FolderSyncState> folderSync() =>
      _call(() async => _folder(await _core.folderSync()));

  @override
  Future<FolderSyncState> setFolderSync(String? sourceId) => _call(
    () async => _folder(
      await _core.setFolderSync(
        sourceId: sourceId == null ? null : int.parse(sourceId),
      ),
    ),
  );

  @override
  Future<FolderSyncState> setFolderSyncAuto() =>
      _call(() async => _folder(await _core.setFolderSyncAuto()));

  @override
  Future<FolderSyncState> folderSyncNow() =>
      _call(() async => _folder(await _core.folderSyncNow()));

  static FolderSyncError? _syncError(String? code) => switch (code) {
    null => null,
    'unavailable' => FolderSyncError.unavailable,
    'denied' => FolderSyncError.denied,
    'full' => FolderSyncError.full,
    'unpaired' => FolderSyncError.unpaired,
    _ => FolderSyncError.other,
  };

  static CloudSyncState _cloud(CoreCloudSync s) => CloudSyncState(
    enabled: s.enabled,
    lastSync: switch (s.lastSyncMs) {
      final ms? => DateTime.fromMillisecondsSinceEpoch(ms.toInt()),
      null => null,
    },
    error: _syncError(s.lastError),
    devices: s.devices,
    readOnly: s.readOnly,
    pending: s.pending.toInt(),
    retryAfter: switch (s.retryAfterMs) {
      final ms? => Duration(milliseconds: ms.toInt()),
      null => null,
    },
  );

  @override
  String? sealPush(String content) => _core.sealPush(content: content);

  @override
  String? openPush(String sealed) => _core.openPush(sealed: sealed);

  @override
  String? pushKey() => _core.pushKey();

  @override
  Future<CloudSyncState> cloudSync() =>
      _call(() async => _cloud(await _core.cloudSync()));

  @override
  Future<CloudSyncState> setCloudSync(bool on) =>
      _call(() async => _cloud(await _core.setCloudSync(on_: on)));

  @override
  Future<CloudSyncState> cloudSyncNow({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    int? heard,
    SyncChanged? changed,
  }) => _call(
    () async => _cloud(
      await _core.cloudSyncNow(
        baseUrl: baseUrl.toString().replaceAll(RegExp(r'/+$'), ''),
        accountId: accountId,
        serviceToken: serviceToken,
        heard: heard,
        changed: changed == null
            ? null
            : CoreCloudChanged(
                since: changed.since,
                files: [
                  for (final f in changed.files)
                    CoreCloudFile(
                      path: f.path,
                      size: f.size,
                      updatedMs: f.updatedMs,
                    ),
                ],
              ),
      ),
    ),
  );

  @override
  Future<int> outboxPending() =>
      _call(() async => (await _core.outboxPending()).toInt());

  @override
  void setAppState({required bool foreground, required bool metered}) {
    try {
      _core.setAppState(foreground: foreground, metered: metered);
    } catch (e) {
      debugPrint('Sync pace not set: $e');
    }
  }

  @override
  Future<SyncInvite> invite() => _call(() async {
    final i = await _core.invite();
    return SyncInvite(
      code: i.code,
      qr: i.qr,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(i.expiresMs.toInt()),
    );
  });

  @override
  Future<void> cancelInvite() => _call(_core.cancelInvite);

  @override
  Future<SyncDevice> join(String input) =>
      _call(() async => _device(await _core.join(input: input)));

  @override
  Future<SyncDevice> connectServer({
    required String serverId,
    required String address,
    String? fingerprint,
    required String code,
  }) => _call(
    () async => _device(
      await _core.connectServer(
        serverId: serverId,
        address: address,
        fingerprint: fingerprint,
        code: code,
      ),
    ),
  );

  @override
  Future<void> unpair(String deviceId) =>
      _call(() => _core.unpair(deviceId: deviceId));

  @override
  Future<SetupOffer> setupOffer() => _call(() async {
    final o = await _core.setupOffer();
    return SetupOffer(code: o.code, qr: o.qr);
  });

  @override
  Future<SetupReceived?> setupWait(Duration timeout) => _call(() async {
    final r = await _core.setupWait(timeoutMs: timeout.inMilliseconds);
    if (r == null) return null;
    final settings = <String, String>{};
    try {
      final decoded = jsonDecode(r.settingsJson);
      if (decoded is Map) {
        for (final e in decoded.entries) {
          if (e.key is String && e.value is String) {
            settings[e.key as String] = e.value as String;
          }
        }
      }
    } on FormatException {
      // Settings are a nicety: the sources are in already.
    }
    return SetupReceived(
      deviceName: r.deviceName,
      bundle: r.bundle,
      sourcesAdded: r.sourcesAdded,
      sourcesUpdated: r.sourcesUpdated,
      settings: settings,
    );
  });

  @override
  Future<void> setupCancel() => _call(_core.setupCancel);

  @override
  Future<List<NearbyFamily>> familiesNearby() => _call(
    () async => [
      for (final f in await _core.familiesNearby())
        NearbyFamily(
          familyId: f.familyId,
          devices: f.devices,
          sharedSources: f.sharedSources,
          own: f.own,
        ),
    ],
  );

  @override
  Future<void> setSourceMarks(List<String> addresses) =>
      _call(() => _core.setSourceMarks(addresses: addresses));

  @override
  Future<FamilyJoinAsk> joinAsk(String familyId) => _call(() async {
    final a = await _core.joinAsk(familyId: familyId);
    return FamilyJoinAsk(
      familyId: a.familyId,
      shortCode: a.shortCode,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(a.expiresMs.toInt()),
    );
  });

  @override
  Future<SyncDevice?> joinAskWait(Duration timeout) => _call(() async {
    final d = await _core.joinAskWait(timeoutMs: timeout.inMilliseconds);
    return d == null ? null : _device(d);
  });

  @override
  Future<void> joinAskCancel() => _call(_core.joinAskCancel);

  @override
  String? joinAskCode() => _core.joinAskCode();

  @override
  List<int>? joinAskPictures() => _core.joinAskPictures();

  @override
  Future<List<FamilyJoinRequest>> joinRequests() => _call(
    () async => [
      for (final r in await _core.joinRequests())
        FamilyJoinRequest(
          id: r.requestId,
          deviceId: r.deviceId,
          name: r.name,
          kind: _kind(r.kind),
          shortCode: r.shortCode,
          expiresAt: DateTime.fromMillisecondsSinceEpoch(r.expiresMs.toInt()),
          duplicateName: r.duplicateName,
          pictures: r.pictures,
          accountDevice: r.accountDevice,
        ),
    ],
  );

  @override
  Future<void> joinAllow(String requestId) =>
      _call(() => _core.joinAllow(requestId: requestId));

  @override
  Future<void> shareSources() => _call(_core.shareSources);

  @override
  Future<void> joinDecline(String requestId) =>
      _call(() => _core.joinDecline(requestId: requestId));

  @override
  String get deviceId => _core.deviceId();

  @override
  Future<void> setAccount(String? accountId) =>
      _call(() => _core.setAccount(accountId: accountId));

  @override
  Future<void> findOwn() => _call(_core.findOwn);

  @override
  Future<OwnSearch> findOwnStep(Duration timeout) => _call(() async {
    final s = await _core.findOwnStep(timeoutMs: timeout.inMilliseconds);
    return OwnSearch(
      switch (s.state) {
        CoreOwnState.looking => OwnSearchState.looking,
        CoreOwnState.choose => OwnSearchState.choose,
        CoreOwnState.asking => OwnSearchState.asking,
        CoreOwnState.refused => OwnSearchState.refused,
        CoreOwnState.joined => OwnSearchState.joined,
      },
      families: [
        for (final f in s.families)
          OwnFamily(familyId: f.familyId, devices: f.devices, away: f.away),
      ],
      pictures: s.pictures,
      shortCode: s.shortCode,
      confirm: s.confirm,
      joined: switch (s.joined) {
        final d? => _device(d),
        null => null,
      },
    );
  });

  @override
  Future<void> findOwnChoose(String familyId) =>
      _call(() => _core.findOwnChoose(familyId: familyId));

  @override
  Future<void> findOwnConfirm() => _call(_core.findOwnConfirm);

  @override
  Future<void> findOwnAgain() => _call(_core.findOwnAgain);

  @override
  Future<void> findOwnStop() => _call(_core.findOwnStop);

  @override
  Future<void> joinAwayFrame(String json) =>
      _call(() => _core.joinAwayFrame(frame: json));

  @override
  Future<List<NewFamilyDevice>> newDevices() => _call(
    () async => [
      for (final d in await _core.newDevices())
        NewFamilyDevice(
          deviceId: d.deviceId,
          name: d.name,
          kind: _kind(d.kind),
          letInBy: d.letInBy,
        ),
    ],
  );

  @override
  Future<void> newDeviceSeen(String deviceId) =>
      _call(() => _core.newDeviceSeen(deviceId: deviceId));

  @override
  Future<List<RefusedFamilyDevice>> refusedDevices() => _call(
    () async => [
      for (final d in await _core.refusedDevices())
        RefusedFamilyDevice(
          key: d.key,
          name: d.name,
          kind: _kind(d.kind),
          at: DateTime.fromMillisecondsSinceEpoch(d.atMs.toInt()),
        ),
    ],
  );

  @override
  Future<void> forgiveDevice(String key) =>
      _call(() => _core.forgiveDevice(key: key));

  @override
  Future<List<LeftSource>> sourcesLeftHere() => _call(
    () async => [
      for (final s in await _core.sourcesLeftHere())
        (sourceId: s.sourceId.toString(), name: s.name),
    ],
  );

  @override
  Future<void> keepSourceHere(String sourceId) =>
      _call(() => _core.keepSourceHere(sourceId: int.parse(sourceId)));

  @override
  Future<CloudNews> cloudByItself({required bool signedIn}) => _call(
    () async => switch (await _core.cloudByItself(signedIn: signedIn)) {
      CoreCloudNews.none => CloudNews.none,
      CoreCloudNews.turnedOn => CloudNews.turnedOn,
      CoreCloudNews.ask => CloudNews.ask,
    },
  );

  static AccountStep _step(CoreAccountStep s) => switch (s) {
    CoreAccountStep.ready => AccountStep.ready,
    CoreAccountStep.joined => AccountStep.joined,
    CoreAccountStep.created => AccountStep.created,
    CoreAccountStep.waiting => AccountStep.waiting,
    CoreAccountStep.ask => AccountStep.ask,
    CoreAccountStep.off => AccountStep.off,
    CoreAccountStep.separate => AccountStep.separate,
    CoreAccountStep.removed => AccountStep.removed,
    CoreAccountStep.unsupported => AccountStep.unsupported,
  };

  @override
  Future<AccountStep> accountStep({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    bool agreed = false,
    bool alone = false,
    bool moves = false,
  }) => _call(
    () async => _step(
      await _core.accountStep(
        baseUrl: '$baseUrl',
        accountId: accountId,
        serviceToken: serviceToken,
        agreed: agreed,
        alone: alone,
        moves: moves,
      ),
    ),
  );

  @override
  Future<AccountStep> setAccountKeys({
    required Uri baseUrl,
    required String accountId,
    required String serviceToken,
    required bool on,
  }) => _call(
    () async => _step(
      await _core.setAccountKeys(
        baseUrl: '$baseUrl',
        accountId: accountId,
        serviceToken: serviceToken,
        on_: on,
      ),
    ),
  );

  @override
  Future<void> accountForgive() => _call(() => _core.accountForgive());

  @override
  Future<void> setupSend(String request, Map<String, String> settings) => _call(
    () => _core.setupSend(request: request, settingsJson: jsonEncode(settings)),
  );

  @override
  Stream<SyncEvent> get events => _events.stream;

  @override
  Future<void> heartbeat(
    String itemId, {
    required int positionMs,
    required int durationMs,
    required SyncPlayState state,
  }) => _call(
    () => _core.heartbeat(
      itemId: itemId,
      positionMs: positionMs,
      durationMs: durationMs,
      state: switch (state) {
        SyncPlayState.playing => CorePlayState.playing,
        SyncPlayState.paused => CorePlayState.paused,
        SyncPlayState.stopped => CorePlayState.stopped,
      },
    ),
  );

  @override
  Future<void> startPlaying(String itemId) =>
      _call(() => _core.startPlaying(itemId: itemId));

  @override
  Future<ResumeHint?> resumeHint(
    String itemId, {
    Duration timeout = Duration.zero,
  }) => _call(() async {
    final h = await _core.resumeHint(
      itemId: itemId,
      timeoutMs: timeout.inMilliseconds,
    );
    if (h == null) return null;
    return ResumeHint(
      positionMs: h.positionMs.toInt(),
      durationMs: h.durationMs.toInt(),
      deviceId: h.deviceId,
      deviceName: h.deviceName,
      remote: h.remote,
      playing: h.playing,
      stampMs: h.stampMs.toInt(),
      stampCounter: h.stampCounter,
    );
  });

  @override
  Future<List<RemotePlayback>> playingElsewhere() => _call(() async {
    final list = await _core.playingElsewhere();
    return [
      for (final p in list)
        RemotePlayback(
          itemId: p.itemId,
          deviceId: p.deviceId,
          deviceName: p.deviceName,
          positionMs: p.positionMs.toInt(),
          durationMs: p.durationMs.toInt(),
          stampMs: p.stampMs.toInt(),
        ),
    ];
  });

  @override
  Future<String?> requestInput({
    required RemoteInputField field,
    String? label,
    bool secret = false,
    String text = '',
  }) => _call(
    () => _core.inputRequest(
      field: switch (field) {
        RemoteInputField.text => CoreInputField.text,
        RemoteInputField.search => CoreInputField.search,
        RemoteInputField.address => CoreInputField.address,
        RemoteInputField.username => CoreInputField.username,
        RemoteInputField.password => CoreInputField.password,
        RemoteInputField.pin => CoreInputField.pin,
      },
      label: label,
      secret: secret,
      text: secret ? '' : text,
    ),
  );

  @override
  Future<void> sendInput(
    String session, {
    String? to,
    required RemoteInputAction action,
    String? text,
    bool secret = false,
  }) => _call(
    () => _core.inputSend(
      session: session,
      to: to,
      action: switch (action) {
        RemoteInputAction.request => CoreInputAction.request,
        RemoteInputAction.open => CoreInputAction.open,
        RemoteInputAction.text => CoreInputAction.text,
        RemoteInputAction.submit => CoreInputAction.submit,
        RemoteInputAction.cancel => CoreInputAction.cancel,
      },
      text: text,
      secret: secret,
    ),
  );

  @override
  Future<String?> sendMusic({
    required String to,
    String? queue,
    String? session,
  }) => _call(() => _core.musicSend(to: to, queue: queue, session: session));

  @override
  Future<bool> sendTwitchWatch(
    TwitchWatchAction action, {
    required String state,
    String? to,
  }) => _call(
    () => _core.twitchWatchSend(
      action: switch (action) {
        TwitchWatchAction.watching => CoreTwitchWatchAction.watching,
        TwitchWatchAction.ended => CoreTwitchWatchAction.ended,
        TwitchWatchAction.link => CoreTwitchWatchAction.link,
        TwitchWatchAction.sent => CoreTwitchWatchAction.sent,
      },
      to: to,
      state: state,
    ),
  );

  @override
  Future<void> reconnect() {
    _events.add(const SyncEvent(SyncEventKind.reconnecting));
    return _call(() async {
      await _core.stop();
      await _core.start();
    });
  }

  @override
  Future<String> syncProfile() => _call(_core.syncProfile);

  @override
  Future<ItemKeys?> itemKeys(String itemId) => _call(() async {
    final keys = await _core.itemKeys(itemId: itemId);
    return keys == null ? null : (key: keys.key, aliases: keys.aliases);
  });

  @override
  Future<String?> itemByKeys(String key, List<String> aliases) =>
      _call(() => _core.itemByKeys(key: key, aliases: aliases));

  @override
  Future<String> libraryId() => _call(_core.libraryId);

  @override
  Future<bool> sendRemote(RemoteFrameKind kind, String body, {String? to}) =>
      _call(
        () => _core.remoteSend(
          action: switch (kind) {
            RemoteFrameKind.state => CoreRemoteAction.state,
            RemoteFrameKind.ended => CoreRemoteAction.ended,
            RemoteFrameKind.command => CoreRemoteAction.command,
          },
          to: to,
          body: body,
        ),
      );

  @override
  void remoteHere(List<String> devices) =>
      _core.remoteAwayHere(devices: devices);

  @override
  void remoteFrame(String json) => _core.remoteAwayFrame(frame: json);

  Future<void> dispose() async {
    await _sub?.cancel();
    await _core.stop();
    await _events.close();
  }
}
