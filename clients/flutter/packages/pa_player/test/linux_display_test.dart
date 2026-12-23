// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-008 on Linux: what each desktop answers, the command sent back,
// and the guard that puts the rate back when the app is gone.
@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_player/src/system/linux_display.dart';

const _xrandr = '''
Screen 0: minimum 320 x 200, current 4480 x 1440, maximum 16384 x 16384
DP-1 connected primary 2560x1440+0+0 (normal left inverted right x axis y axis) 597mm x 336mm
   2560x1440     59.95*+ 143.97    23.98
   1920x1080     60.00    59.94    24.00
HDMI-1 connected 1080x1920+2560+0 left (normal left inverted right x axis y axis) 530mm x 300mm
   1920x1080     60.00 +  50.00*   23.98
   1920x1080i    60.00    50.00
DP-2 disconnected (normal left inverted right x axis y axis)
''';

const _sway = '''
[{"name":"DP-1","active":true,"rect":{"x":0,"y":0,"width":1920,"height":1080},
  "modes":[{"width":1920,"height":1080,"refresh":60000,"picture_aspect_ratio":"16:9"},
           {"width":1920,"height":1080,"refresh":23976,"picture_aspect_ratio":"none"},
           {"width":1280,"height":720,"refresh":50000,"picture_aspect_ratio":"none"}],
  "current_mode":{"width":1920,"height":1080,"refresh":60000,"picture_aspect_ratio":"16:9"}},
 {"name":"DP-2","active":false,"rect":{"x":0,"y":0,"width":0,"height":0},"modes":[]}]''';

const _wlrRandr = '''
[{"name":"HDMI-A-1","enabled":true,"position":{"x":100,"y":0},
  "modes":[{"width":1920,"height":1080,"refresh":60.000000,"preferred":true,"current":true},
           {"width":1920,"height":1080,"refresh":23.976000,"preferred":false,"current":false}]},
 {"name":"DP-2","enabled":false,"modes":[]}]''';

const _kscreen = '''
{"outputs":[{"id":1,"name":"DP-1","enabled":true,"connected":true,"currentModeId":"1",
  "pos":{"x":0,"y":0},
  "modes":[{"id":"1","name":"3840x2160@60","refreshRate":60,"size":{"width":3840,"height":2160}},
           {"id":"2","name":"3840x2160@24","refreshRate":23.976,"size":{"width":3840,"height":2160}},
           {"id":"4","name":"3840x2160@60","refreshRate":60,"size":{"width":3840,"height":2160}},
           {"id":"3","name":"1920x1080@24","refreshRate":24,"size":{"width":1920,"height":1080}}]},
 {"id":2,"name":"DP-2","enabled":false,"connected":false,"modes":[]}]}''';

DBusValue _mode(
  String id,
  double rate, [
  Map<String, DBusValue> properties = const {},
]) => DBusStruct([
  DBusString(id),
  const DBusInt32(1920),
  const DBusInt32(1080),
  DBusDouble(rate),
  const DBusDouble(1),
  DBusArray.double(const [1, 1.25]),
  DBusDict.stringVariant(properties),
]);

DBusValue _spec(String connector) => DBusStruct([
  DBusString(connector),
  const DBusString('V'),
  const DBusString('P'),
  const DBusString('S'),
]);

const _current = {'is-current': DBusBoolean(true)};

/// Two monitors, the second in HDR.
List<DBusValue> _gnome({Map<String, DBusValue> layout = const {}}) => [
  const DBusUint32(7),
  DBusArray(DBusSignature('((ssss)a(siiddada{sv})a{sv})'), [
    DBusStruct([
      _spec('DP-1'),
      DBusArray(DBusSignature('(siiddada{sv})'), [
        _mode('1920x1080@60.000', 60, _current),
        _mode('1920x1080@23.976', 23.976),
        _mode('1920x1080@24.000+vrr', 24, const {
          'refresh-rate-mode': DBusString('variable'),
        }),
        _mode('1920x1080i@50.000', 50, const {
          'is-interlaced': DBusBoolean(true),
        }),
      ]),
      DBusDict.stringVariant(const {'is-builtin': DBusBoolean(false)}),
    ]),
    DBusStruct([
      _spec('HDMI-1'),
      DBusArray(DBusSignature('(siiddada{sv})'), [
        _mode('1920x1080@50.000', 50, _current),
      ]),
      DBusDict.stringVariant(const {
        'color-mode': DBusUint32(1),
        'is-underscanning': DBusBoolean(true),
      }),
    ]),
  ]),
  DBusArray(DBusSignature('(iiduba(ssss)a{sv})'), [
    DBusStruct([
      const DBusInt32(0),
      const DBusInt32(0),
      const DBusDouble(1.25),
      const DBusUint32(0),
      const DBusBoolean(true),
      DBusArray(DBusSignature('(ssss)'), [_spec('DP-1')]),
      DBusDict.stringVariant(const {}),
    ]),
    DBusStruct([
      const DBusInt32(1536),
      const DBusInt32(-10),
      const DBusDouble(1),
      const DBusUint32(1),
      const DBusBoolean(false),
      DBusArray(DBusSignature('(ssss)'), [_spec('HDMI-1')]),
      DBusDict.stringVariant(const {}),
    ]),
  ]),
  DBusDict.stringVariant(layout),
];

/// A monitor that does what it is told: `['rate', '24.0']`.
class _FakeDesktop implements LinuxDesktop {
  double rate = 60;
  bool obeys = true;
  bool unplugged = false;
  final ran = <String>[];

  @override
  Future<List<LinuxMonitor>> monitors() async => unplugged
      ? const []
      : [
          LinuxMonitor(
            name: 'DP-1',
            x: 0,
            y: 0,
            width: 1920,
            height: 1080,
            rate: rate,
            commands: {
              for (final r in [24.0, 50.0, 60.0]) r: ['rate', '$r'],
            },
          ),
        ];

  Future<String?> run(List<String> command) async {
    ran.add(command.last);
    if (obeys) rate = double.parse(command.last);
    return '';
  }
}

void main() {
  test('X11: the resolution in use, turned monitors, no interlaced', () {
    final [dp, hdmi] = X11Desktop.parse(_xrandr);
    expect(
      (dp.name, dp.width, dp.height, dp.rate),
      (
        'DP-1', 2560, 1440, 59.95, //
      ),
    );
    expect(dp.commands.keys, [59.95, 143.97, 23.98]);
    expect(
      dp.commands[23.98]!.join(' '),
      'xrandr --output DP-1 '
      '--mode 2560x1440 --rate 23.98',
    );
    expect(
      (hdmi.name, hdmi.x, hdmi.width, hdmi.rate),
      (
        'HDMI-1', 2560, 1920, 50, //
      ),
    );
    expect(hdmi.commands.keys, [60, 50, 23.98]);
  });

  test('sway', () {
    final m = SwayDesktop.parse(_sway).single;
    expect((m.name, m.rate), ('DP-1', 60));
    expect(m.commands.keys, [60, 23.976]);
    expect(
      m.commands[23.976]!.join(' '),
      'swaymsg output DP-1 mode 1920x1080@23.976Hz',
    );
  });

  test('other wlroots desktops', () {
    final m = WlrootsDesktop.parse(_wlrRandr).single;
    expect((m.name, m.x, m.rate), ('HDMI-A-1', 100, 60));
    expect(
      m.commands[23.976]!.join(' '),
      'wlr-randr --output HDMI-A-1 --mode 1920x1080@23.976000Hz',
    );
  });

  test('KDE', () {
    final m = KdeDesktop.parse(_kscreen).single;
    expect((m.name, m.width, m.rate), ('DP-1', 3840, 60));
    expect(m.commands.keys, [60, 23.976]);
    expect(m.commands[23.976]!.join(' '), 'kscreen-doctor output.DP-1.mode.2');
    expect(m.commands[60]!.last, 'output.DP-1.mode.1');
  });

  test('GNOME: the other monitors, scale and HDR stay as they are', () {
    final [dp, hdmi] = GnomeDesktop.parse(_gnome());
    expect((dp.name, dp.rate, hdmi.name, hdmi.y), ('DP-1', 60, 'HDMI-1', -10));
    expect(dp.commands.keys, [60, 23.976], reason: 'no VRR, no interlaced');
    final command = dp.commands[23.976]!;
    expect(command.sublist(command.length - 4), [
      '7',
      '1',
      "[(0, 0, 1.25, uint32 0, true, [('DP-1', '1920x1080@23.976', "
          '@a{sv} {})]), '
          "(1536, -10, 1.0, uint32 1, false, [('HDMI-1', '1920x1080@50.000', "
          "@a{sv} {'underscanning': <true>, 'color-mode': <uint32 1>})])]",
      '@a{sv} {}',
    ]);
  });

  test('GNOME: the layout mode is sent only where it may be', () {
    String last(Map<String, DBusValue> layout) =>
        GnomeDesktop.parse(_gnome(layout: layout)).first.commands[60]!.last;
    expect(last(const {'layout-mode': DBusUint32(1)}), '@a{sv} {}');
    expect(
      last(const {
        'layout-mode': DBusUint32(1),
        'supports-changing-layout-mode': DBusBoolean(true),
      }),
      "{'layout-mode': <uint32 1>}",
    );
  });

  test('answers nobody expected give no monitors', () {
    for (final text in ['', 'oops', '[]', '{}', '[1]', '{"outputs":3}']) {
      expect(X11Desktop.parse(text), isEmpty);
      expect(SwayDesktop.parse(text), isEmpty);
      expect(WlrootsDesktop.parse(text), isEmpty);
      expect(KdeDesktop.parse(text), isEmpty);
    }
  });

  test('which desktop it is', () {
    LinuxDesktop? of(
      Map<String, String> env, [
      Set<String> missing = const {},
    ]) => LinuxDisplay.detect(env, (p) => !missing.contains(p));
    const wayland = {'WAYLAND_DISPLAY': 'wayland-0', 'DISPLAY': ':0'};
    expect(
      of({...wayland, 'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME'}),
      isA<GnomeDesktop>(),
    );
    expect(of({...wayland, 'XDG_CURRENT_DESKTOP': 'KDE'}), isA<KdeDesktop>());
    expect(of({...wayland, 'SWAYSOCK': '/run/s'}), isA<SwayDesktop>());
    expect(of(wayland), isA<WlrootsDesktop>());
    expect(
      of(wayland, {'wlr-randr'}),
      isNull,
      reason: 'xrandr cannot change anything under Wayland',
    );
    expect(of({'DISPLAY': ':0'}), isA<X11Desktop>());
    expect(of(const {}), isNull);
    expect(of({'DISPLAY': ':0'}, {'sh'}), isNull);
  });

  group('LinuxDisplay', () {
    late _FakeDesktop desktop;
    late List<String> guarded;
    late LinuxDisplay display;

    setUp(() {
      desktop = _FakeDesktop();
      guarded = [];
      display = LinuxDisplay(
        desktop: desktop,
        window: () async => (fullscreen: true, connector: 'DP-1', x: 0, y: 0),
        run: desktop.run,
        guard: (command) {
          guarded.add(command.last);
          return RateGuard.start(['true']);
        },
      );
    });

    test('the state', () async {
      expect(await display.state(), {
        'fullscreen': true,
        'width': 1920,
        'height': 1080,
        'rate': 60.0,
        'rates': [24.0, 50.0, 60.0],
      });
      desktop.unplugged = true;
      expect(await display.state(), isNull);
    });

    test('the guard always returns to the very first rate', () async {
      expect(await display.set(24.0), isTrue);
      expect(await display.set(50.0), isTrue);
      expect(desktop.ran, ['24.0', '50.0']);
      expect(guarded, ['60.0', '60.0']);
      await display.restore();
      await display.restore();
      expect(desktop.ran, ['24.0', '50.0'], reason: 'the guard did it');
    });

    test('a desktop that said yes and did nothing', () async {
      desktop.obeys = false;
      expect(await display.set(24.0), isFalse);
      expect(await display.set(25.0), isFalse, reason: 'no such rate');
      expect(guarded, isEmpty);
    });

    test('the guard failed: asked once more', () async {
      final d = LinuxDisplay(
        desktop: desktop,
        window: () async => (fullscreen: true, connector: null, x: 0, y: 0),
        run: desktop.run,
        guard: (_) => RateGuard.start(['false']),
      );
      expect(await d.set(24.0), isTrue);
      await d.restore();
      expect(desktop.rate, 60);
    });
  });

  group('RateGuard', () {
    late Directory dir;
    late File mark;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('rate-guard');
      mark = File('${dir.path}/mark');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('waits, then runs the command', () async {
      final guard = await RateGuard.start(['touch', mark.path]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mark.existsSync(), isFalse);
      expect(await guard.release(), isTrue);
      expect(mark.existsSync(), isTrue);
    });

    test('dismissed: never', () async {
      (await RateGuard.start(['touch', mark.path])).dismiss();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(mark.existsSync(), isFalse);
    });
  });
}
