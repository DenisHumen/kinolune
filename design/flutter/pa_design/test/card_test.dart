// SPDX-License-Identifier: MPL-2.0
//
// DSN-026: PaCard and PaCardRow on fake clocks. Hover and remote focus lift
// the card at once; the glass preview opens exactly after the token delay
// on the roomier side; the row greys the other cards out over the dim
// transition and brings them back; a phone (touch, no pointer) never opens
// the preview; Reduce Motion drops the scale; goldens of the states.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_design/pa_design.dart';

const _screen = Size(1280, 720);
const _cardWidth = 200.0;
const _delay = PaTokens.motionPreviewDelay;
const _grace = PaTokens.motionDurationFast;
const _out = PaTokens.motionPreviewOut;
const _dimT = PaTokens.motionDimTransition;

Key _card(int i) => ValueKey<String>('card-$i');
const _previewRight = ValueKey<String>('pa-card-preview-right');
const _previewLeft = ValueKey<String>('pa-card-preview-left');
const _board = ValueKey<String>('board');

/// Art made of token colours so goldens show the dimming.
Widget _art(int i) => ColoredBox(
      color: const [
        PaTokens.accentDefault,
        PaTokens.accentLive,
        PaTokens.cardProgressFill,
        PaTokens.textOnAccent,
      ][i % 4],
    );

PaCard _pa(
  int i, {
  VoidCallback? onTap,
  bool enabled = true,
  FocusNode? focusNode,
  List<PaCardState?>? states,
  bool preview = true,
}) =>
    PaCard(
      key: _card(i),
      width: _cardWidth,
      art: _art(i),
      badges: const [
        SizedBox(
          width: 32,
          height: 14,
          child: ColoredBox(color: PaTokens.mediaBadgeLiveBg),
        ),
      ],
      live: const SizedBox(
        width: 48,
        height: 12,
        child: ColoredBox(color: PaTokens.mediaBadgeLabel),
      ),
      progress: 0.4,
      title: Builder(builder: (context) {
        states?.add(PaCard.stateOf(context));
        return const SizedBox(
          height: 14,
          child: ColoredBox(color: PaTokens.mediaBadgeBorder),
        );
      }),
      onTap: onTap ?? () {},
      enabled: enabled,
      focusNode: focusNode,
      previewBuilder: preview
          ? (context) => const SizedBox(
                height: 160,
                child: Center(
                  child: SizedBox(
                    width: 120,
                    height: 24,
                    child: ColoredBox(color: PaTokens.textOnAccent),
                  ),
                ),
              )
          : null,
    );

/// A screen with an overlay, shortcuts (Enter → activate) and the motion
/// settings; [child] sits at the top start.
Widget _app(
  Widget child, {
  bool reduceMotion = false,
  PaMotionTokens tokens = PaMotionTokens.standard,
}) =>
    WidgetsApp(
      color: PaColorScheme.dark.bgBase,
      debugShowCheckedModeBanner: false,
      builder: (context, _) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: PaMotionSettings(
          tokens: tokens,
          child: RepaintBoundary(
            key: _board,
            child: ColoredBox(
              color: PaColorScheme.dark.bgBase,
              child: Overlay.wrap(
                child: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );

Widget _row(
        {int n = 4,
        double gap = PaTokens.cardRowGap,
        List<FocusNode>? nodes}) =>
    PaCardRow(
      gap: gap,
      children: [
        for (var i = 0; i < n; i++) _pa(i, focusNode: nodes?[i]),
      ],
    );

double _scale(WidgetTester tester, int i) {
  final t = tester.widget<Transform>(find.descendant(
    of: find.byKey(_card(i)),
    matching: find.byKey(const ValueKey('pa-spring-scale')),
  ));
  return t.transform.getMaxScaleOnAxis();
}

double _dim(WidgetTester tester, int i) => tester
    .widget<PaDim>(find.descendant(
      of: find.byKey(_card(i)),
      matching: find.byType(PaDim),
    ))
    .amount;

Rect _artRect(WidgetTester tester, int i) => tester.getRect(find
    .descendant(of: find.byKey(_card(i)), matching: find.byType(AspectRatio))
    .first);

Future<void> _setScreen(WidgetTester tester, [Size size = _screen]) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<TestGesture> _mouse(WidgetTester tester) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: const Offset(1, 700));
  addTearDown(g.removePointer);
  return g;
}

/// Moves the mouse away and lets the preview and the dimming settle, so no
/// timer is left at the end of a test.
Future<void> _leave(WidgetTester tester, TestGesture mouse) async {
  await mouse.moveTo(const Offset(1, 700));
  await tester.pump();
  await tester.pump(_grace + _out.duration + _dimT.duration);
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  group('lift', () {
    testWidgets('hover scales the card at once, with the token scale',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      expect(_scale(tester, 1), 1);

      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(_scale(tester, 1), greaterThan(1), reason: 'no delay before lift');
      await tester.pump(const Duration(milliseconds: 600));
      expect(_scale(tester, 1), closeTo(PaTokens.cardHoverScale, 0.005));
      expect(_scale(tester, 0), 1, reason: 'neighbours keep their size');
      expect(find.byKey(_previewRight), findsNothing);
      await _leave(tester, mouse);
      expect(_scale(tester, 1), 1);
    });

    testWidgets('remote focus scales the card at once; OK activates',
        (tester) async {
      await _setScreen(tester);
      final nodes = List.generate(4, (_) => FocusNode());
      addTearDown(() {
        for (final n in nodes) {
          n.dispose();
        }
      });
      var taps = 0;
      await tester.pumpWidget(_app(PaCardRow(children: [
        for (var i = 0; i < 4; i++)
          _pa(i, focusNode: nodes[i], onTap: () => taps++),
      ])));
      // A D-pad key switches the app to remote / keyboard highlighting.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      nodes[2].requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(_scale(tester, 2), greaterThan(1));
      await tester.pump(const Duration(milliseconds: 600));
      expect(_scale(tester, 2), closeTo(PaTokens.cardHoverScale, 0.005));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(taps, 1);

      // Moving right hands the lift to the next card.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(nodes[3].hasFocus, isTrue);
      expect(_scale(tester, 3), closeTo(PaTokens.cardHoverScale, 0.005));
      expect(_scale(tester, 2), 1);

      nodes[3].unfocus();
      await tester.pump(_delay + const Duration(seconds: 1));
    });

    testWidgets('the row raises the lifted card over its neighbours',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row(n: 3)));
      final mouse = await _mouse(tester);
      PaCardGroup group() => tester
          .widget<PaCardGroupScope>(find.byType(PaCardGroupScope))
          .notifier!;
      expect(group().lifted, isNull);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      final lifted = group().lifted;
      expect(lifted, isA<State>());
      expect((lifted! as State).widget.key, _card(1));
      // Painted last: see the card_overlap golden.
      await _leave(tester, mouse);
      expect(group().lifted, isNull);
    });

    testWidgets('states reach the slots', (tester) async {
      await _setScreen(tester);
      final states = <PaCardState?>[];
      await tester.pumpWidget(_app(_pa(0, states: states)));
      expect(states.last, PaCardState.normal);
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 0).center);
      await tester.pump();
      expect(states.last, PaCardState.hovered);
      await mouse.down(_artRect(tester, 0).center);
      await tester.pump();
      expect(states.last, PaCardState.pressed);
      await mouse.up();
      await tester.pump();
      expect(states.last, PaCardState.hovered);
      await _leave(tester, mouse);
      expect(states.last, PaCardState.normal);

      await tester.pumpWidget(_app(_pa(0, states: states, enabled: false)));
      expect(states.last, PaCardState.disabled);
      expect(
        find.descendant(
            of: find.byKey(_card(0)), matching: find.byType(Opacity)),
        findsOneWidget,
      );
    });

    testWidgets('an inactive card does not lift nor preview', (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_pa(0, enabled: false)));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 0).center);
      await tester.pump(_delay + const Duration(seconds: 1));
      expect(_scale(tester, 0), 1);
      expect(find.byKey(_previewRight), findsNothing);
    });
  });

  group('preview', () {
    testWidgets('opens exactly after the token delay, on glass',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(_delay - const Duration(milliseconds: 1));
      expect(find.byKey(_previewRight), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(_previewRight), findsOneWidget);
      expect(
        find.descendant(
            of: find.byKey(_previewRight), matching: find.byType(PaGlass)),
        findsOneWidget,
      );
      await tester.pump(PaTokens.motionPreviewIn.duration);
      final popup = tester.getRect(find.byKey(_previewRight));
      expect(popup.width, PaTokens.cardPreviewWidth);
      await _leave(tester, mouse);
      expect(find.byKey(_previewRight), findsNothing);
    });

    testWidgets('a substituted token set changes the delay', (tester) async {
      await _setScreen(tester);
      final tokens = PaMotionTokens.standard
          .copyWith(previewDelay: const Duration(milliseconds: 1200));
      await tester.pumpWidget(_app(_row(), tokens: tokens));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 0).center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1199));
      expect(find.byKey(_previewRight), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(find.byKey(_previewRight), findsOneWidget);
      await _leave(tester, mouse);
    });

    testWidgets('leaving before the delay cancels it', (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump(_delay - const Duration(milliseconds: 100));
      await mouse.moveTo(const Offset(1, 700));
      await tester.pump(const Duration(seconds: 5));
      expect(find.byKey(_previewRight), findsNothing);
    });

    testWidgets('right of a card near the left edge', (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      final card = _artRect(tester, 0);
      await mouse.moveTo(card.center);
      await tester.pump(_delay + PaTokens.motionPreviewIn.duration);
      final popup = tester.getRect(find.byKey(_previewRight));
      final lifted = Rect.fromCenter(
        center: card.center,
        width: card.width * PaTokens.cardHoverScale,
        height: card.height * PaTokens.cardHoverScale,
      );
      expect(popup.left, closeTo(lifted.right + PaTokens.cardPreviewGap, 0.5));
      // Level with the lifted card, but never closer to the edge than the
      // margin.
      final top = lifted.top < PaTokens.cardPreviewMargin
          ? PaTokens.cardPreviewMargin
          : lifted.top;
      expect(popup.top, closeTo(top, 0.5));
      await _leave(tester, mouse);
    });

    testWidgets('left of a card near the right edge, inside the screen',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(Padding(
        padding: EdgeInsetsDirectional.only(
          start: _screen.width - _cardWidth - PaTokens.cardPreviewMargin,
          top: 8,
        ),
        child: _pa(0),
      )));
      final mouse = await _mouse(tester);
      final card = _artRect(tester, 0);
      await mouse.moveTo(card.center);
      await tester.pump(_delay + PaTokens.motionPreviewIn.duration);
      expect(find.byKey(_previewRight), findsNothing);
      final popup = tester.getRect(find.byKey(_previewLeft));
      final lifted = Rect.fromCenter(
        center: card.center,
        width: card.width * PaTokens.cardHoverScale,
        height: card.height * PaTokens.cardHoverScale,
      );
      expect(popup.right, closeTo(lifted.left - PaTokens.cardPreviewGap, 0.5));
      // Clamped below the top margin, never off screen.
      expect(popup.top, greaterThanOrEqualTo(PaTokens.cardPreviewMargin));
      expect(popup.left, greaterThanOrEqualTo(PaTokens.cardPreviewMargin));
      await _leave(tester, mouse);
    });

    testWidgets('remote focus held for the delay opens it too', (tester) async {
      await _setScreen(tester);
      final nodes = List.generate(4, (_) => FocusNode());
      addTearDown(() {
        for (final n in nodes) {
          n.dispose();
        }
      });
      await tester.pumpWidget(_app(_row(nodes: nodes)));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      nodes[1].requestFocus();
      await tester.pump();
      await tester.pump(_delay);
      expect(find.byKey(_previewRight), findsOneWidget);
      // The popup takes no focus: the D-pad keeps moving along the row.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(nodes[2].hasFocus, isTrue);
      await tester.pump(_grace + _out.duration);
      expect(find.byKey(_previewRight), findsNothing);
      nodes[2].unfocus();
      await tester.pump(_delay + const Duration(seconds: 1));
    });

    testWidgets('the pointer may cross over to the popup', (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 0).center);
      await tester.pump(_delay + PaTokens.motionPreviewIn.duration);
      final popup = tester.getRect(find.byKey(_previewRight));
      await mouse.moveTo(popup.center);
      await tester.pump(_grace + _out.duration + const Duration(seconds: 1));
      expect(find.byKey(_previewRight), findsOneWidget);
      await _leave(tester, mouse);
      expect(find.byKey(_previewRight), findsNothing);
    });

    testWidgets('a phone (touch, no pointer) never opens it', (tester) async {
      await _setScreen(tester, const Size(400, 800));
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTouch;
      final node = FocusNode();
      addTearDown(node.dispose);
      await tester.pumpWidget(_app(_pa(0, focusNode: node)));
      final at = _artRect(tester, 0).center;

      // A long touch hold: pressed feedback, no lift, no popup.
      final finger = await tester.startGesture(at);
      await tester.pump(_delay + const Duration(seconds: 1));
      expect(find.byKey(_previewRight), findsNothing);
      expect(find.byKey(_previewLeft), findsNothing);
      await finger.up();
      await tester.pump(const Duration(seconds: 1));

      // Focus without a visible highlight (touch) does not lift either.
      node.requestFocus();
      await tester.pump(_delay + const Duration(seconds: 1));
      expect(_scale(tester, 0), 1);
      expect(find.byKey(_previewRight), findsNothing);
      expect(find.byKey(_previewLeft), findsNothing);
    });
  });

  group('dimming', () {
    testWidgets('neighbours grey out over the dim transition and come back',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row()));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(_delay - const Duration(milliseconds: 1));
      expect(_dim(tester, 0), 0, reason: 'nothing greys before the popup');

      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump(); // the group announces the popup
      await tester.pump(_dimT.duration ~/ 2);
      final half = _dim(tester, 0);
      // Ease-in: slow start, so less than half way at half time.
      expect(half, greaterThan(0));
      expect(half, lessThan(0.5));
      await tester.pump(_dimT.duration);
      for (final i in [0, 2, 3]) {
        expect(_dim(tester, i), 1, reason: 'card $i greyed');
      }
      expect(_dim(tester, 1), 0, reason: 'the lifted card stays bright');

      // The colour matrix keeps the token saturation and brightness.
      final m = PaDim.matrix(
          1, PaTokens.motionDimSaturation, PaTokens.motionDimBrightness);
      final grey = 0.2126 + 0.7152 + 0.0722;
      expect(m[0] + m[1] + m[2],
          closeTo(grey * PaTokens.motionDimBrightness, 1e-9));

      await mouse.moveTo(const Offset(1, 700));
      await tester.pump();
      await tester.pump(_grace);
      await tester.pump();
      await tester.pump(_dimT.duration ~/ 2);
      expect(_dim(tester, 0), inExclusiveRange(0, 1), reason: 'smooth return');
      await tester.pump(_dimT.duration + _out.duration);
      for (final i in [0, 2, 3]) {
        expect(_dim(tester, i), 0);
      }
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('Reduce Motion: no scale, the popup and greying at once',
        (tester) async {
      await _setScreen(tester);
      await tester.pumpWidget(_app(_row(), reduceMotion: true));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(_scale(tester, 1), 1);
      await tester.pump(_delay);
      await tester.pump();
      expect(find.byKey(_previewRight), findsOneWidget);
      expect(_dim(tester, 0), 1);
      await _leave(tester, mouse);
      expect(_dim(tester, 0), 0);
      expect(find.byKey(_previewRight), findsNothing);
    });
  });

  group('goldens', () {
    Future<TestGesture> board(WidgetTester tester) async {
      await _setScreen(tester, const Size(900, 360));
      await tester.pumpWidget(_app(_row(n: 3)));
      return _mouse(tester);
    }

    Future<void> expectBoard(WidgetTester tester, String name) =>
        expectLater(find.byKey(_board), matchesGoldenFile('goldens/$name.png'));

    testWidgets('normal', (tester) async {
      await board(tester);
      await expectBoard(tester, 'card_normal');
    });

    testWidgets('hovered', (tester) async {
      final mouse = await board(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await expectBoard(tester, 'card_hovered');
      await _leave(tester, mouse);
    });

    testWidgets('overlap: the lifted card over both neighbours',
        (tester) async {
      await _setScreen(tester, const Size(900, 360));
      await tester.pumpWidget(_app(_row(n: 3, gap: 0)));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await expectBoard(tester, 'card_overlap');
      await _leave(tester, mouse);
    });

    testWidgets('focused', (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await _setScreen(tester, const Size(900, 360));
      await tester.pumpWidget(_app(PaCardRow(children: [
        _pa(0),
        _pa(1, focusNode: node),
        _pa(2),
      ])));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      node.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await expectBoard(tester, 'card_focused');
      node.unfocus();
      await tester.pump(_delay + const Duration(seconds: 1));
    });

    testWidgets('pressed', (tester) async {
      await _setScreen(tester, const Size(900, 360));
      await tester.pumpWidget(_app(_row(n: 3)));
      final finger = await tester.startGesture(_artRect(tester, 1).center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await expectBoard(tester, 'card_pressed');
      await finger.up();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('disabled', (tester) async {
      await _setScreen(tester, const Size(900, 360));
      await tester.pumpWidget(_app(PaCardRow(children: [
        _pa(0),
        _pa(1, enabled: false),
        _pa(2),
      ])));
      await expectBoard(tester, 'card_disabled');
    });

    testWidgets('preview with greyed neighbours', (tester) async {
      final mouse = await board(tester);
      await mouse.moveTo(_artRect(tester, 1).center);
      await tester.pump(_delay);
      await tester.pump();
      await tester.pump(_dimT.duration + PaTokens.motionPreviewIn.duration);
      await expectBoard(tester, 'card_preview');
      await _leave(tester, mouse);
    });
  });

  group('PaCardHover (cards with their own focus and gestures)', () {
    Widget board(ValueNotifier<(bool, bool)> flags) => Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => _GroupHost(
                  child: ValueListenableBuilder<(bool, bool)>(
                    valueListenable: flags,
                    builder: (context, f, _) => Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final (i, on) in [(0, f.$1), (1, f.$2)])
                          PaCardHover(
                            key: ValueKey('hover-$i'),
                            active: on,
                            previewBuilder: (_) => Text('preview $i'),
                            child: const SizedBox(width: 100, height: 150),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );

    double dim(WidgetTester tester, int i) {
      final d = tester.widgetList<PaDim>(find.descendant(
          of: find.byKey(ValueKey('hover-$i')),
          matching: find.byType(PaDim)));
      return d.isEmpty ? 0 : d.first.amount;
    }

    Future<void> frames(WidgetTester tester, int n) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('opens after the delay and greys the others out',
        (tester) async {
      final flags = ValueNotifier((true, false));
      addTearDown(flags.dispose);
      await tester.pumpWidget(board(flags));
      await frames(tester, 29);
      expect(find.text('preview 0'), findsNothing);
      await frames(tester, 8);
      expect(find.text('preview 0'), findsOneWidget);
      expect(dim(tester, 1), closeTo(1, 1e-6));
      expect(dim(tester, 0), 0);
      flags.value = (false, false);
      await frames(tester, 12);
      expect(find.text('preview 0'), findsNothing);
      expect(dim(tester, 1), 0);
    });

    testWidgets('never opens while not active', (tester) async {
      final flags = ValueNotifier((false, false));
      addTearDown(flags.dispose);
      await tester.pumpWidget(board(flags));
      await frames(tester, 50);
      expect(find.textContaining('preview'), findsNothing);
    });
  });
}

/// Owns a PaCardGroup for the cards below it.
class _GroupHost extends StatefulWidget {
  const _GroupHost({required this.child});

  final Widget child;

  @override
  State<_GroupHost> createState() => _GroupHostState();
}

class _GroupHostState extends State<_GroupHost> {
  final _group = PaCardGroup();

  @override
  void dispose() {
    _group.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PaCardGroupScope(group: _group, child: widget.child);
}
