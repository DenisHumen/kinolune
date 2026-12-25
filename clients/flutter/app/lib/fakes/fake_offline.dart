// SPDX-License-Identifier: MPL-2.0
//
// Offline downloads in memory (NET-019): demo mode and widget tests. A
// download is queued, runs when [FakeOfflineBackend.advance] is called and
// is done at 100 %.

import 'dart:async';

import '../offline/offline_downloads.dart';

class FakeOfflineBackend implements OfflineBackend {
  FakeOfflineBackend({Map<String, String> titles = const {}})
    : titles = {...titles};

  /// Demo: a finished copy, one downloading and one waiting for Wi-Fi.
  factory FakeOfflineBackend.demo() {
    final b = FakeOfflineBackend();
    b._items.addAll([
      OfflineDownload(
        jobId: 1,
        itemId: 'demo-m2',
        title: 'Arrival',
        state: OfflineState.running,
        bytesDone: 1610612736,
        bytesTotal: 3865470566,
        createdAt: DateTime(2026, 11, 14, 21),
      ),
      OfflineDownload(
        jobId: 2,
        itemId: 'demo-e3',
        title: 'S1 · E3',
        state: OfflineState.waiting,
        waitingFor: 'network',
        bytesTotal: 1288490188,
        createdAt: DateTime(2026, 11, 14, 20),
      ),
      OfflineDownload(
        copyId: 1,
        itemId: 'demo-m1',
        title: 'Dune',
        version: '4K · HDR10',
        state: OfflineState.done,
        bytesDone: 6442450944,
        bytesTotal: 6442450944,
        createdAt: DateTime(2026, 11, 13, 18),
      ),
    ]);
    return b;
  }

  /// Titles of item ids, for the list.
  final Map<String, String> titles;
  final List<OfflineDownload> _items = [];
  final _changes = StreamController<OfflineChange>.broadcast();
  OfflineSettings _settings = const OfflineSettings(
    folder: '/storage/emulated/0/Android/data/app/files/downloads/offline',
    usedBytes: 6442450944,
    availableBytes: 45000000000,
    totalBytes: 120000000000,
    reserveBytes: 6000000000,
  );
  OfflineNetwork network = OfflineNetwork.unmetered;
  int _nextJob = 100;
  int _nextCopy = 100;

  /// Targets passed to [download], in order.
  final List<OfflineTarget> requested = [];

  /// Size of a fake download.
  int size = 1 << 30;

  /// Item ids on a Kinolune server: they can be optimized (SRV-012).
  final Set<String> optimizable = {};

  @override
  Future<bool> canOptimize(OfflineTarget target) async =>
      optimizable.contains(target.id);

  List<OfflineDownload> get items => List.unmodifiable(_items);

  @override
  Future<int> download(OfflineTarget target) async {
    requested.add(target);
    if (_items.any(
      (d) => d.itemId == target.id && d.state != OfflineState.cancelled,
    )) {
      return 0;
    }
    // An optimized copy: the server works on it at once (SRV-012).
    final optimize = optimizable.contains(target.id)
        ? target.optimizeKbps
        : null;
    _items.insert(
      0,
      OfflineDownload(
        jobId: _nextJob++,
        itemId: target.id,
        title: titles[target.id] ?? target.id,
        state: optimize != null ? OfflineState.running : OfflineState.queued,
        bytesTotal: size,
        createdAt: DateTime.now(),
        optimizeKbps: optimize,
        preparing: optimize != null ? 0 : null,
      ),
    );
    _changes.add(const OfflineChange.reload());
    return 1;
  }

  /// Moves the first unfinished download on by [fraction] of its size;
  /// at 100 % it becomes a copy.
  void advance(double fraction) {
    final i = _items.indexWhere((d) => d.state.isActive);
    if (i < 0) return;
    final d = _items[i];
    final total = d.bytesTotal ?? size;
    final done = (d.bytesDone + total * fraction).round().clamp(0, total);
    if (done >= total) {
      _items[i] = OfflineDownload(
        copyId: _nextCopy++,
        itemId: d.itemId,
        title: d.title,
        version: d.version,
        state: OfflineState.done,
        bytesDone: total,
        bytesTotal: total,
        createdAt: d.createdAt,
        optimizeKbps: d.optimizeKbps,
      );
      _changes.add(const OfflineChange.reload());
      return;
    }
    if (d.state != OfflineState.running) {
      _items[i] = _with(d, OfflineState.running);
      _changes.add(OfflineChange.state(d.jobId!, OfflineState.running));
    }
    _items[i] = _items[i].withBytes(done, total);
    _changes.add(OfflineChange.progress(d.jobId!, done, total));
  }

  /// The first unfinished download fails with the core's [error]
  /// (`source_missing: …`).
  void fail([String? error]) {
    final i = _items.indexWhere((d) => d.state.isActive);
    if (i < 0) return;
    _items[i] = _with(_items[i], OfflineState.failed, error: error);
    _changes.add(const OfflineChange.reload());
  }

  OfflineDownload _with(OfflineDownload d, OfflineState s, {String? error}) =>
      OfflineDownload(
        jobId: d.jobId,
        copyId: d.copyId,
        itemId: d.itemId,
        title: d.title,
        version: d.version,
        state: s,
        // As the core names the user's own pause.
        waitingFor: s == OfflineState.paused ? 'user' : null,
        error: error,
        bytesDone: d.bytesDone,
        bytesTotal: d.bytesTotal,
        watched: d.watched,
        createdAt: d.createdAt,
        preparing: d.preparing,
        optimizeKbps: d.optimizeKbps,
      );

  /// Adds a finished copy (tests and screenshots); [watched] marks it
  /// watched.
  void addCopy(String itemId, String title, int bytes, {bool watched = false}) {
    _items.add(
      OfflineDownload(
        copyId: _nextCopy++,
        itemId: itemId,
        title: title,
        state: OfflineState.done,
        bytesDone: bytes,
        bytesTotal: bytes,
        watched: watched,
        createdAt: DateTime(2026, 11, 10),
      ),
    );
    _changes.add(const OfflineChange.reload());
  }

  /// Emits a raw change, as the core's event bus would.
  void emit(OfflineChange change) => _changes.add(change);

  @override
  Future<List<OfflineDownload>> downloads() async => List.of(_items);

  @override
  Future<void> control(OfflineDownload d, OfflineAction action) async {
    final i = _items.indexWhere(
      (x) => x.jobId == d.jobId && x.copyId == d.copyId,
    );
    if (i < 0) return;
    switch (action) {
      case OfflineAction.pause:
        _items[i] = _with(_items[i], OfflineState.paused);
      case OfflineAction.resume || OfflineAction.retry:
        _items[i] = _with(_items[i], OfflineState.queued);
      case OfflineAction.cancel || OfflineAction.remove || OfflineAction.delete:
        _items.removeAt(i);
    }
    _changes.add(const OfflineChange.reload());
  }

  @override
  Future<void> deleteItem(String itemId) async {
    _items.removeWhere((d) => d.itemId == itemId);
    _changes.add(const OfflineChange.reload());
  }

  @override
  Future<OfflineSettings> settings() async {
    final copies = _items.where((d) => d.state == OfflineState.done);
    if (copies.isEmpty) return _settings;
    // The folder holds the copies: their bytes are its used space.
    final used = copies.fold(0, (n, d) => n + d.bytesDone);
    return OfflineSettings(
      folder: _settings.folder,
      wifiOnly: _settings.wifiOnly,
      deleteWatchedAfterDays: _settings.deleteWatchedAfterDays,
      usedBytes: used,
      availableBytes: _settings.availableBytes,
      totalBytes: _settings.totalBytes,
      reserveBytes: _settings.reserveBytes,
    );
  }

  @override
  Future<void> setFolder(String folder) async {
    if (_items.isNotEmpty) throw const OfflineException('busy');
    _settings = _copy(folder: folder);
  }

  @override
  Future<void> setWifiOnly(bool on) async => _settings = _copy(wifiOnly: on);

  @override
  Future<void> setDeleteWatched(int? days) async =>
      _settings = _copy(deleteWatched: days, setDeleteWatched: true);

  OfflineSettings _copy({
    String? folder,
    bool? wifiOnly,
    int? deleteWatched,
    bool setDeleteWatched = false,
  }) => OfflineSettings(
    folder: folder ?? _settings.folder,
    wifiOnly: wifiOnly ?? _settings.wifiOnly,
    deleteWatchedAfterDays: setDeleteWatched
        ? deleteWatched
        : _settings.deleteWatchedAfterDays,
    usedBytes: _settings.usedBytes,
    availableBytes: _settings.availableBytes,
    totalBytes: _settings.totalBytes,
    reserveBytes: _settings.reserveBytes,
  );

  /// Items whose source is gone: the next [cleanup] deletes their copies
  /// without a word, as the core does (BUG-234).
  Set<String> leftBySource = {};

  @override
  Future<int> cleanup() async {
    _items.removeWhere((d) => leftBySource.contains(d.itemId));
    return 0;
  }

  @override
  Future<void> setNetwork(OfflineNetwork network) async =>
      this.network = network;

  @override
  Stream<OfflineChange> changes() => _changes.stream;
}
