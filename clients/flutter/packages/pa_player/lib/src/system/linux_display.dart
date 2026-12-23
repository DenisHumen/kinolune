// SPDX-License-Identifier: MPL-2.0
//
// The refresh rate of a monitor on Linux (PLAY-DSK-008). Wayland has no
// common way to change it, so every desktop is asked by its own means:
// GNOME over D-Bus, KDE Plasma by `kscreen-doctor`, sway by `swaymsg`, the
// other wlroots desktops by `wlr-randr`, X11 by `xrandr`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'display_match.dart' show MonitorModes;

/// Where the app's window is, as GTK sees it.
typedef LinuxWindow = ({bool fullscreen, String? connector, int x, int y});

/// One monitor: its mode now and what it can do at this resolution.
@immutable
class LinuxMonitor {
  const LinuxMonitor({
    required this.name,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.rate,
    required this.commands,
  });

  /// The connector: `DP-1`.
  final String name;
  final int x, y;

  /// The size of the mode, not of the desktop on it.
  final int width, height;

  /// Hertz.
  final double rate;

  /// The command that sets each rate the monitor has at this resolution.
  final Map<double, List<String>> commands;
}

/// How one desktop tells its monitors.
abstract interface class LinuxDesktop {
  Future<List<LinuxMonitor>> monitors();
}

/// Runs a program and gives its output, null when it failed.
typedef RunProgram = Future<String?> Function(List<String> command);

Future<String?> _run(List<String> command) async {
  try {
    final r = await Process.run(
      command.first,
      command.sublist(1),
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 10));
    if (r.exitCode == 0) return r.stdout as String;
    debugPrint('pa_player: ${command.first}: ${r.stderr}');
  } on Exception catch (e) {
    debugPrint('pa_player: ${command.first}: $e');
  }
  return null;
}

/// The monitor under a full-screen film on Linux.
class LinuxDisplay implements MonitorModes {
  LinuxDisplay({
    required this.desktop,
    required this.window,
    this.run = _run,
    this.guard = RateGuard.start,
  });

  final LinuxDesktop desktop;
  final Future<LinuxWindow?> Function() window;
  final RunProgram run;
  final Future<RateGuard> Function(List<String> command) guard;

  /// This desktop's way, null when there is none.
  static final LinuxDesktop? detected = _detect(Platform.environment);

  static LinuxDisplay? forThisDesktop() => switch (detected) {
    null => null,
    final d => LinuxDisplay(desktop: d, window: _askWindow),
  };

  static LinuxDesktop? _detect(Map<String, String> env) => detect(env, (name) {
    for (final dir in (env['PATH'] ?? '').split(':')) {
      if (dir.isNotEmpty && File('$dir/$name').existsSync()) return true;
    }
    return false;
  });

  @visibleForTesting
  static LinuxDesktop? detect(
    Map<String, String> env,
    bool Function(String program) has,
  ) {
    bool set(String name) => (env[name] ?? '').isNotEmpty;
    // The guard needs a shell, GNOME's one also `gdbus`.
    if (!has('sh')) return null;
    if (set('SWAYSOCK') && has('swaymsg')) return const SwayDesktop();
    final names = (env['XDG_CURRENT_DESKTOP'] ?? '').toUpperCase().split(':');
    if (names.contains('GNOME') && has('gdbus')) return const GnomeDesktop();
    if (names.contains('KDE') && has('kscreen-doctor')) {
      return const KdeDesktop();
    }
    if (set('WAYLAND_DISPLAY')) {
      return has('wlr-randr') ? const WlrootsDesktop() : null;
    }
    return set('DISPLAY') && has('xrandr') ? const X11Desktop() : null;
  }

  static const _channel = MethodChannel('app.kinolune/display');

  static Future<LinuxWindow?> _askWindow() async {
    final w = await _channel.invokeMapMethod<String, Object?>('window');
    if (w == null) return null;
    return (
      fullscreen: w['fullscreen'] == true,
      connector: w['connector'] as String?,
      x: w['x']! as int,
      y: w['y']! as int,
    );
  }

  /// The monitor whose rate was changed, and the rate it had.
  ({String name, double rate})? _changed;
  RateGuard? _guard;

  Future<LinuxMonitor?> _monitor(LinuxWindow w) async {
    final all = await desktop.monitors();
    return all.where((m) => m.name == w.connector).firstOrNull ??
        all.where((m) => m.x == w.x && m.y == w.y).firstOrNull ??
        (all.length == 1 ? all.single : null);
  }

  @override
  Future<Map<String, Object?>?> state() async {
    final w = await window();
    final m = w == null ? null : await _monitor(w);
    if (w == null || m == null) return null;
    return {
      'fullscreen': w.fullscreen,
      'width': m.width,
      'height': m.height,
      'rate': m.rate,
      'rates': m.commands.keys.toList(),
    };
  }

  @override
  Future<bool> set(num rate) async {
    final w = await window();
    final before = w == null ? null : await _monitor(w);
    if (before == null) return false;
    // The film moved to another monitor: the first one is done with.
    if (_changed != null && _changed!.name != before.name) await restore();
    final command = before.commands[rate];
    if (command == null || await run(command) == null) return false;
    // Asked again: GNOME takes the next change only against the state after
    // this one, and a desktop may refuse without a word.
    final after = (await desktop.monitors())
        .where((m) => m.name == before.name)
        .firstOrNull;
    if (after == null || (after.rate - rate).abs() > .01) return false;
    final original = _changed ??= (name: before.name, rate: before.rate);
    final back = after.commands[original.rate];
    final old = _guard;
    _guard = back == null ? null : await guard(back);
    old?.dismiss();
    return true;
  }

  @override
  Future<void> restore() async {
    final original = _changed;
    final guard = _guard;
    _changed = null;
    _guard = null;
    if (original == null || (guard != null && await guard.release())) return;
    // The monitors changed since (one was plugged in): ask once more.
    final m = (await desktop.monitors())
        .where((m) => m.name == original.name)
        .firstOrNull;
    final command = m?.commands[original.rate];
    if (command != null && m!.rate != original.rate) await run(command);
  }
}

/// Puts the rate back whichever way the player ends: no desktop here undoes
/// the change by itself when the app dies. A shell waits for its input to
/// close, by [release] or with the app, and runs the command.
class RateGuard {
  RateGuard._(this._process);

  final Process _process;

  static Future<RateGuard> start(List<String> command) async {
    final process = await Process.start('sh', [
      '-c',
      r'trap "" INT TERM HUP; read -r _; exec "$@"',
      'sh',
      ...command,
    ]);
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    return RateGuard._(process);
  }

  /// Runs the command now; false when it failed.
  Future<bool> release() async {
    try {
      await _process.stdin.close();
      return await _process.exitCode.timeout(const Duration(seconds: 10)) == 0;
    } on Exception {
      return false;
    }
  }

  /// Never runs it.
  void dismiss() => _process.kill(ProcessSignal.sigkill);
}

/// X11: `xrandr`. It gives two digits (23.98), enough to tell 23.976 from 24.
class X11Desktop implements LinuxDesktop {
  const X11Desktop([this.run = _run]);

  final RunProgram run;

  static final _output = RegExp(
    r'^(\S+) connected (?:primary )?\d+x\d+\+(-?\d+)\+(-?\d+)',
  );
  static final _mode = RegExp(r'^\s+((\d+)x(\d+)) ');

  @override
  Future<List<LinuxMonitor>> monitors() async =>
      parse(await run(['xrandr', '--query']) ?? '');

  @visibleForTesting
  static List<LinuxMonitor> parse(String text) {
    final monitors = <LinuxMonitor>[];
    RegExpMatch? output;
    for (final line in const LineSplitter().convert(text)) {
      if (!line.startsWith(' ')) {
        output = _output.firstMatch(line);
        continue;
      }
      final mode = _mode.firstMatch(line);
      if (output == null || mode == null || !line.contains('*')) continue;
      final name = output[1]!;
      double? current;
      final commands = <double, List<String>>{};
      for (final part in line.substring(mode.end).split(RegExp(r'\s+'))) {
        final digits = part.replaceAll(RegExp(r'[*+]'), '');
        final rate = double.tryParse(digits);
        if (rate == null) continue;
        if (part.contains('*')) current = rate;
        commands[rate] = [
          'xrandr', '--output', name, //
          '--mode', mode[1]!, '--rate', digits,
        ];
      }
      if (current == null) continue;
      monitors.add(
        LinuxMonitor(
          name: name,
          x: int.parse(output[2]!),
          y: int.parse(output[3]!),
          width: int.parse(mode[2]!),
          height: int.parse(mode[3]!),
          rate: current,
          commands: commands,
        ),
      );
    }
    return monitors;
  }
}

typedef _Json = Map<String, Object?>;

List<_Json> _objects(Object? list) => [
  if (list is List)
    for (final o in list)
      if (o is Map) o.cast<String, Object?>(),
];

Object? _decode(String? text) {
  try {
    return text == null ? null : jsonDecode(text);
  } on FormatException {
    return null;
  }
}

/// sway: `swaymsg`.
class SwayDesktop implements LinuxDesktop {
  const SwayDesktop([this.run = _run]);

  final RunProgram run;

  @override
  Future<List<LinuxMonitor>> monitors() async =>
      parse(await run(['swaymsg', '--raw', '--type', 'get_outputs']) ?? '');

  @visibleForTesting
  static List<LinuxMonitor> parse(String text) => [
    for (final o in _objects(_decode(text)))
      if (o case {
        'name': final String name,
        'rect': {'x': final int x, 'y': final int y},
        'current_mode': {
          'width': final int width,
          'height': final int height,
          'refresh': final int refresh,
        },
      })
        LinuxMonitor(
          name: name,
          x: x,
          y: y,
          width: width,
          height: height,
          rate: refresh / 1000,
          commands: {
            for (final m in _objects(o['modes']))
              if (m case {
                'width': final int w,
                'height': final int h,
                'refresh': final int r,
              } when w == width && h == height)
                r / 1000: [
                  'swaymsg', 'output', name, 'mode', //
                  '${w}x$h@${(r / 1000).toStringAsFixed(3)}Hz',
                ],
          },
        ),
  ];
}

/// Other desktops on wlroots, Hyprland and labwc among them: `wlr-randr`.
class WlrootsDesktop implements LinuxDesktop {
  const WlrootsDesktop([this.run = _run]);

  final RunProgram run;

  @override
  Future<List<LinuxMonitor>> monitors() async =>
      parse(await run(['wlr-randr', '--json']) ?? '');

  @visibleForTesting
  static List<LinuxMonitor> parse(String text) {
    final monitors = <LinuxMonitor>[];
    for (final o in _objects(_decode(text))) {
      final modes = _objects(o['modes']);
      final current = modes.where((m) => m['current'] == true).firstOrNull;
      if ((o, current) case (
        {
          'name': final String name,
          'position': {'x': final int x, 'y': final int y},
        },
        {
          'width': final int width,
          'height': final int height,
          'refresh': final num rate,
        },
      )) {
        monitors.add(
          LinuxMonitor(
            name: name,
            x: x,
            y: y,
            width: width,
            height: height,
            rate: rate.toDouble(),
            commands: {
              for (final m in modes)
                if (m case {
                  'width': final int w,
                  'height': final int h,
                  'refresh': final num r,
                } when w == width && h == height)
                  r.toDouble(): [
                    'wlr-randr', '--output', name, '--mode', //
                    '${w}x$h@${r.toStringAsFixed(6)}Hz',
                  ],
            },
          ),
        );
      }
    }
    return monitors;
  }
}

/// KDE Plasma, on Wayland and X11: `kscreen-doctor`.
class KdeDesktop implements LinuxDesktop {
  const KdeDesktop([this.run = _run]);

  final RunProgram run;

  @override
  Future<List<LinuxMonitor>> monitors() async =>
      parse(await run(['kscreen-doctor', '--json']) ?? '');

  @visibleForTesting
  static List<LinuxMonitor> parse(String text) {
    final root = _decode(text);
    final monitors = <LinuxMonitor>[];
    for (final o in _objects(root is Map ? root['outputs'] : null)) {
      if (o['enabled'] != true) continue;
      final modes = _objects(o['modes']);
      final current = modes
          .where((m) => m['id'] == o['currentModeId'])
          .firstOrNull;
      if ((o, current) case (
        {
          'name': final String name,
          'pos': {'x': final int x, 'y': final int y},
        },
        {
          'size': {'width': final int width, 'height': final int height},
          'refreshRate': final num rate,
        },
      )) {
        monitors.add(
          LinuxMonitor(
            name: name,
            x: x,
            y: y,
            width: width,
            height: height,
            rate: rate.toDouble(),
            commands: {
              for (final m in modes)
                if (m case {
                  'id': final String id,
                  'size': {'width': final int w, 'height': final int h},
                  'refreshRate': final num r,
                } when w == width && h == height)
                  r.toDouble(): ['kscreen-doctor', 'output.$name.mode.$id'],
              // Two modes may share a rate: back to the very one in use.
              rate.toDouble(): [
                'kscreen-doctor',
                'output.$name.mode.${current!['id']}',
              ],
            },
          ),
        );
      }
    }
    return monitors;
  }
}

/// GNOME, on Wayland and X11: Mutter's `DisplayConfig`. It takes the whole
/// layout at once, so everything but the mode is sent back as it was, HDR
/// among it. The change is «temporary»: Mutter does not write it down.
class GnomeDesktop implements LinuxDesktop {
  const GnomeDesktop();

  static const _name = 'org.gnome.Mutter.DisplayConfig';
  static const _path = '/org/gnome/Mutter/DisplayConfig';

  @override
  Future<List<LinuxMonitor>> monitors() async {
    final bus = DBusClient.session();
    try {
      final reply = await DBusRemoteObject(
        bus,
        name: _name,
        path: DBusObjectPath(_path),
      ).callMethod(_name, 'GetCurrentState', []);
      return parse(reply.returnValues);
    } on Exception catch (e) {
      debugPrint('pa_player: GNOME monitors: $e');
      return const [];
    } finally {
      await bus.close();
    }
  }

  /// [state]: the reply of `GetCurrentState`,
  /// `ua((ssss)a(siiddada{sv})a{sv})a(iiduba(ssss)a{sv})a{sv}`.
  @visibleForTesting
  static List<LinuxMonitor> parse(List<DBusValue> state) {
    final serial = state[0].asUint32();
    // By connector: its modes and its properties.
    final physical = {
      for (final m in state[1].asArray().map((m) => m.asStruct()))
        m[0].asStruct().first.asString(): (
          modes: [for (final mode in m[1].asArray()) _GnomeMode(mode)],
          properties: m[2].asStringVariantDict(),
        ),
    };
    final logical = [for (final l in state[2].asArray()) l.asStruct()];
    final layout = state[3].asStringVariantDict();

    List<String> command(String connector, String mode) {
      final all = logical.map((l) {
        final outputs = l[5].asArray().map((o) {
          final name = o.asStruct().first.asString();
          final p = physical[name]!;
          final id = name == connector
              ? mode
              : p.modes.firstWhere((m) => m.isCurrent).id;
          final keep = [
            if (p.properties['is-underscanning']?.asBoolean() ?? false)
              "'underscanning': <true>",
            for (final key in const ['color-mode', 'rgb-range'])
              if (p.properties[key] case final value?)
                "'$key': <uint32 ${value.asUint32()}>",
          ];
          return "('$name', '$id', @a{sv} {${keep.join(', ')}})";
        });
        return '(${l[0].asInt32()}, ${l[1].asInt32()}, ${l[2].asDouble()}, '
            'uint32 ${l[3].asUint32()}, ${l[4].asBoolean()}, '
            '[${outputs.join(', ')}])';
      });
      final mayChange =
          layout['supports-changing-layout-mode']?.asBoolean() ?? false;
      final layoutMode = layout['layout-mode'];
      return [
        'gdbus', 'call', '--session', '--dest', _name, //
        '--object-path', _path, '--method', '$_name.ApplyMonitorsConfig',
        '$serial', '1', '[${all.join(', ')}]',
        mayChange && layoutMode != null
            ? "{'layout-mode': <uint32 ${layoutMode.asUint32()}>}"
            : '@a{sv} {}',
      ];
    }

    return [
      for (final l in logical)
        for (final output in l[5].asArray().map(
          (o) => o.asStruct().first.asString(),
        ))
          if (physical[output] case (:final modes, properties: _))
            for (final current in modes.where((m) => m.isCurrent))
              LinuxMonitor(
                name: output,
                x: l[0].asInt32(),
                y: l[1].asInt32(),
                width: current.width,
                height: current.height,
                rate: current.rate,
                commands: {
                  for (final m in modes)
                    if (m.width == current.width &&
                        m.height == current.height &&
                        m.variable == current.variable &&
                        !m.interlaced)
                      m.rate: command(output, m.id),
                },
              ),
    ];
  }
}

/// `(siiddada{sv})`.
class _GnomeMode {
  _GnomeMode(DBusValue value) : this._(value.asStruct());

  _GnomeMode._(List<DBusValue> s)
    : id = s[0].asString(),
      width = s[1].asInt32(),
      height = s[2].asInt32(),
      rate = s[3].asDouble(),
      _properties = s[6].asStringVariantDict();

  final String id;
  final int width, height;
  final double rate;
  final Map<String, DBusValue> _properties;

  bool get isCurrent => _properties['is-current']?.asBoolean() ?? false;
  bool get interlaced => _properties['is-interlaced']?.asBoolean() ?? false;

  /// Variable refresh rate is a mode of its own with the same numbers.
  bool get variable =>
      _properties['refresh-rate-mode']?.asString() == 'variable';
}
