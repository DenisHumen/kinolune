// SPDX-License-Identifier: MPL-2.0
//
// Remote access of the own server for tests (SRV-029): keeps what was asked
// and answers what the test says.

import 'package:kinolune/sources/remote_access.dart';

class FakeRemoteAccess extends RemoteAccessLink {
  FakeRemoteAccess([this.current = const RemoteAccessState()]);

  RemoteAccessState current;

  /// What changes something, in order.
  final calls = <String>[];

  /// What [check] finds; [current] by default.
  RemoteAccessState Function()? onCheck;
  int checks = 0;

  /// The answer of [letFamilyIn].
  bool letIn = true;

  @override
  Future<RemoteAccessState> state(String sourceId) async => current;

  @override
  Future<RemoteAccessState> check(String sourceId) async {
    checks++;
    return onCheck?.call() ?? current;
  }

  @override
  Future<RemoteAccessState> save(
    String sourceId,
    RemoteAccessSettings s,
  ) async {
    calls.add('save ${s.enabled} ${s.relay.name}');
    return current;
  }

  @override
  Future<void> told(String sourceId) async => calls.add('told $sourceId');

  @override
  Future<bool> follow(String sourceId) async {
    calls.add('follow $sourceId');
    return true;
  }

  /// What the server itself has; null: not its owner, or out of reach.
  ServerRemote? own;

  @override
  Future<ServerRemote?> server(String sourceId) async => own;

  @override
  Future<ServerRemote?> saveServer(
    String sourceId, {
    bool? enabled,
    RemoteRelay? relay,
    String? relayUrl,
  }) async {
    calls.add('server $enabled');
    return own;
  }

  /// What the system of the server tells, and the languages it was asked in.
  List<ServerSystemNotice> system = [];
  final languages = <String>[];

  @override
  Future<List<ServerSystemNotice>> systemNotices(
    String sourceId, {
    required String language,
  }) async {
    languages.add(language);
    return system;
  }

  /// Whether the other devices are let in; null: no family there.
  FamilyAccess? others;

  @override
  Future<FamilyAccess?> family(String sourceId) async => others;

  @override
  Future<void> keepFamilyOut(String sourceId) async {
    calls.add('keepFamilyOut $sourceId');
    others = (allowed: false, canChange: true);
  }

  @override
  Future<bool> letFamilyIn(String sourceId) async {
    calls.add('letFamilyIn $sourceId');
    return letIn;
  }
}
