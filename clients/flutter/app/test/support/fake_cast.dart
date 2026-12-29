// SPDX-License-Identifier: MPL-2.0
//
// A TV to cast to that only notes what it is asked (PLAY-012).

import 'dart:async';

import 'package:kinolune/cast/cast_controller.dart';
import 'package:kinolune/cast/cast_platform.dart';
import 'package:kinolune/cast/cast_plan.dart';
import 'package:kinolune/cast/cast_progress.dart';
import 'package:kinolune/integration/library.dart';
import 'package:material_ui/material_ui.dart';

class FakeCastPlatform implements CastPlatform {
  // Synchronous: the controller subscribes in setUp, outside the test's
  // fake-async zone, where an async event would wait for the real loop.
  final devicesCtl = StreamController<List<CastDevice>>.broadcast(sync: true);
  final calls = <String>[];
  CastStatus? next;

  @override
  Future<bool> available() async => true;
  @override
  Stream<List<CastDevice>> get devices => devicesCtl.stream;
  @override
  Stream<void> get sessionEnded => const Stream.empty();
  @override
  Future<void> startDiscovery() async => calls.add('startDiscovery');
  @override
  Future<void> stopDiscovery() async => calls.add('stopDiscovery');
  @override
  Future<CastConnection?> connect(CastDevice device) async =>
      const CastConnection(model: 'Chromecast');
  @override
  Future<bool> load(CastLoad load) async => true;
  @override
  Future<bool> airPlay(CastLoad load, Rect anchor) async => true;
  @override
  Future<CastStatus?> status() async => next;
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> seek(Duration position) async => calls.add('seek');
  @override
  Future<void> stop() async => calls.add('stop');
}

/// A film of a server on [device]: no relay and no sockets in a test.
Future<CastController> castingTo(CastDevice device) async {
  final c = CastController(
    platform: FakeCastPlatform(),
    techs: const [CastTech.googleCast],
    lanAddress: (_) async => null,
    pollInterval: const Duration(hours: 1),
  );
  await c.cast(
    CastRequest(
      itemId: 'm1',
      title: 'Dune',
      playbackUri: '/m/dune.mkv',
      fileName: '/m/dune.mkv',
      tech: const TechInfo(container: 'matroska,webm', videoCodec: 'hevc'),
      durationMs: 9000000,
      serverItem: true,
      serverStream: (_) async => 'http://192.0.2.10:8096/master.m3u8',
      onProgress: (_, _) {},
    ),
    device,
  );
  return c;
}
