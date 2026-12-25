// SPDX-License-Identifier: MPL-2.0
//
// What starts from outside the app (BUG-272): links, opened files, titles
// handed over by another device, a start from the watch or a family remote.
// All of them take turns here, and only here what plays gives way to them:
// two players never play at once, and the newest wish wins.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart';
import '../integration/player.dart';
import '../profiles/profile_controller.dart';
import '../services/app_services.dart';
import '../twitch/twitch_mini_player.dart';

/// The routes of the root navigator, the lowest first. The navigator itself
/// does not tell what lies under the top one.
class RootRoutes extends NavigatorObserver {
  final _routes = <Route<dynamic>>[];

  static RootRoutes? of(NavigatorState navigator) =>
      navigator.widget.observers.whereType<RootRoutes>().firstOrNull;

  Route<dynamic>? get top => _routes.lastOrNull;

  /// The lowest page over the app and what lies on it; empty when only
  /// dialogs are open. Every player is a page.
  List<Route<dynamic>> get pages {
    final at = _routes.indexWhere((r) => r is! PopupRoute, 1);
    return at < 0 ? const [] : _routes.sublist(at);
  }

  /// Closes [routes], a top part of the stack.
  void close(List<Route<dynamic>> routes) {
    if (routes.isEmpty) return;
    final at = _routes.indexOf(routes.first);
    if (at < 1) return;
    final below = _routes[at - 1];
    navigator?.popUntil((r) => identical(r, below) || r.isFirst);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _routes.add(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _routes.remove(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _routes.remove(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final at = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (at < 0 || newRoute == null) return;
    _routes[at] = newRoute;
  }
}

/// One wish from outside, made the moment it comes. It takes its turn once
/// it is known to lead somewhere, so a link to a deleted title neither
/// closes the film nor calls off what was asked before.
class OutsideStart {
  OutsideStart() : _number = ++_last;

  final int _number;
  static int _last = 0;

  /// The newest one that took its turn.
  static int _taken = 0;

  /// No newer one took its turn.
  bool get wanted => _number >= _taken;

  /// The older ones give way. False: a newer one was faster.
  bool take() {
    if (!wanted) return false;
    _taken = _number;
    return true;
  }

  /// Who may be asking something (which version to play), and the route on
  /// top before that.
  static ({OutsideStart by, Route<dynamic> over})? _question;

  /// Takes the turn before the app asks anything: what an older one asks
  /// needs no answer any more. What plays stays, and so do the dialogs the
  /// user opened. Belongs inside [asking].
  bool takeToAsk(BuildContext context) {
    if (!take()) return false;
    final nav = Navigator.of(context, rootNavigator: true);
    _closeQuestion(nav);
    final top = RootRoutes.of(nav)?.top;
    if (top != null) _question = (by: this, over: top);
    return true;
  }

  /// Runs [open], which may ask something until [clear] or its end.
  Future<void> asking(Future<void> Function() open) async {
    try {
      await open();
    } finally {
      _answered();
    }
  }

  void _answered() {
    if (identical(_question?.by, this)) _question = null;
  }

  void _closeQuestion(NavigatorState nav) {
    final question = _question;
    if (question == null || identical(question.by, this)) return;
    _question = null;
    if (!question.over.isActive) return;
    nav.popUntil((r) => identical(r, question.over) || r.isFirst);
  }

  /// Closes what covers the shell, for a page. A stream in the mini window
  /// goes on. False: a newer wish came meanwhile.
  Future<bool> uncover(BuildContext context) async {
    if (!await _turn(context) || !context.mounted) return false;
    Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    return true;
  }

  Future<bool> _turn(BuildContext context) async {
    if (!take()) return false;
    // A player pushed just now is built in the next frame; one that never
    // was could not end its session.
    await WidgetsBinding.instance.endOfFrame;
    return wanted && context.mounted;
  }

  /// Closes what plays, for another player, and waits until it is gone: it
  /// saves its position and ends its session as it goes. Dialogs over the
  /// app itself stay, with what is typed in them: the player covers them.
  /// False: a newer wish came meanwhile.
  Future<bool> clear(BuildContext context) async {
    final handoff = Services.read(context).handoff;
    _answered();
    if (!await _turn(context) || !context.mounted) return false;
    final nav = Navigator.of(context, rootNavigator: true);
    _closeQuestion(nav);
    TwitchMiniPlayerController.closeWindow();
    if (RootRoutes.of(nav) case final routes?) {
      final pages = routes.pages;
      routes.close(pages);
      // [PlayerScreen.anyOpen] leaves out a player that still comes in.
      await Future.wait([
        for (final r in pages)
          if (r is TransitionRoute) r.completed,
      ]).timeout(const Duration(seconds: 2), onTimeout: () => const []);
    } else {
      nav.popUntil((r) => r.isFirst);
    }
    final open = PlayerScreen.anyOpen;
    // [PlayerScreen.anyOpen] changes only after the frame.
    bool here() => open.value || handoff.engine != null;
    if (here()) {
      final gone = Completer<void>();
      void check() {
        if (!here() && !gone.isCompleted) gone.complete();
      }

      final changes = Listenable.merge([open, handoff.session])
        ..addListener(check);
      await gone.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      changes.removeListener(check);
    }
    return wanted;
  }
}

/// The title of the library that plays here now; one that ended or failed
/// does not.
String? playingTitle(AppServices services) {
  final s = services.handoff.engine?.state.value;
  if (s == null || s.completed || s.error != null) return null;
  return services.handoff.playingItemId;
}

/// The film that is open here goes on, also after a pause.
void playOn(AppServices services) => unawaited(services.handoff.engine?.play());

/// [item], or an episode of it, plays here now.
Future<bool> playsHere(AppServices services, LibraryItem item) async {
  final playing = playingTitle(services);
  if (playing == null || playing == item.id) return playing != null;
  if (item.kind != ItemKind.show) return false;
  return (await services.library.item(playing))?.showId == item.id;
}

/// Until App Lock is open.
Future<void> unlocked(ProfileController control) {
  if (!control.locked) return Future.value();
  final open = Completer<void>();
  void check() {
    if (control.locked) return;
    control.removeListener(check);
    open.complete();
  }

  control.addListener(check);
  return open.future;
}
