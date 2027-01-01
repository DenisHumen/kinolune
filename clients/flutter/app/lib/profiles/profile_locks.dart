// SPDX-License-Identifier: MPL-2.0
//
// Locks of UI-015 (01 §1.5, §3 item 6):
// * [SectionLock] — Settings of a restricted profile and Search with
//   Search Lock show a PIN pad instead of their pages (the pages are not
//   even built) until the parent PIN is entered;
// * [AppLockScreen] — App Lock: covers the app when it starts or comes
//   back from the background.

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/backdrop.dart';
import '../theme/kinolune_theme.dart';
import 'pin_pad.dart';
import 'profile_avatar.dart';
import 'profile_controller.dart';

enum LockKind { settings, search }

/// Shows [child] only when the section is not locked.
class SectionLock extends StatelessWidget {
  const SectionLock({
    super.key,
    required this.kind,
    this.onOpened,
    required this.child,
  });

  final LockKind kind;

  /// The PIN was right and the section is there instead of the digits.
  final VoidCallback? onOpened;
  final Widget child;

  /// What the remote walks in on the PIN page [context] is on, if it is one.
  static FocusNode? scopeOf(BuildContext context) =>
      context.findAncestorStateOfType<_LockedPageState>()?._scope;

  @override
  Widget build(BuildContext context) {
    final ctl = Services.of(context).profileControl;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final locked = switch (kind) {
          LockKind.settings => ctl.settingsLocked,
          LockKind.search => ctl.searchLocked,
        };
        if (!locked) return child;
        return _LockedPage(kind: kind, controller: ctl, onOpened: onOpened);
      },
    );
  }
}

class _LockedPage extends StatefulWidget {
  const _LockedPage({
    required this.kind,
    required this.controller,
    this.onOpened,
  });

  final LockKind kind;
  final VoidCallback? onOpened;
  final ProfileController controller;

  @override
  State<_LockedPage> createState() => _LockedPageState();
}

class _LockedPageState extends State<_LockedPage> {
  /// A page of its own for the remote: without it Left from «1» was on the
  /// top menu, and «Movies» opened (BUG-740). Up still leaves for the menu.
  final _scope = FocusScopeNode(
    debugLabel: 'profiles-gate',
    skipTraversal: true,
    directionalTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
  );

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FocusScope(node: _scope, child: _page(context));

  Widget _page(BuildContext context) {
    final kind = widget.kind;
    final controller = widget.controller;
    final l = context.l10n;
    final d = KDensity.of(context);
    return Material(
      key: ValueKey('profiles-gate-${kind.name}'),
      color: KColors.bgBase,
      child: SafeArea(
        // UI-080: the sides are in pageInsets.
        left: false,
        right: false,
        child: Center(
          child: PinPadScroll(
            padding: EdgeInsets.fromLTRB(
              d.pageInsets.left,
              16,
              d.pageInsets.right,
              16,
            ),
            child: PinPad(
              // On TV the menu keeps the focus; Down reaches the pad.
              autofocus: !d.isTv,
              title: l.profilesParentPinTitle,
              subtitle: switch (kind) {
                LockKind.settings => l.profilesGateSettings,
                LockKind.search => l.profilesGateSearch,
              },
              limiter: controller.limiter,
              onSubmit: (pin) async {
                final opened = widget.onOpened;
                final r = await switch (kind) {
                  LockKind.settings => controller.unlockSettings(pin),
                  LockKind.search => controller.unlockSearch(pin),
                };
                if (r == PinCheck.ok) opened?.call();
                return r;
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// App Lock: the active profile's avatar and the PIN pad over everything.
class AppLockScreen extends StatelessWidget {
  const AppLockScreen({super.key, required this.controller});

  final ProfileController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final active = controller.active;
    // Nothing of the app shows through, but the page has the light of the
    // person it waits for (DSN-054).
    return KBackdrop(
      key: const ValueKey('profiles-app-lock'),
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          // UI-080: the sides are in pageInsets.
          left: false,
          right: false,
          child: Center(
            child: PinPadScroll(
              padding: EdgeInsets.fromLTRB(
                d.pageInsets.left,
                16,
                d.pageInsets.right,
                16,
              ),
              child: PinPad(
                head: active == null
                    ? null
                    : PersonLamp(
                        key: ValueKey('app-lock-${active.id}'),
                        avatar: AvatarRef.parse(active.avatar),
                        size: d.isTv ? 72 : 88,
                        child: ProfileAvatar.of(active, size: d.isTv ? 72 : 88),
                      ),
                // A profile without a PIN of its own opens with the parent's,
                // and the pad says so (BUG-506).
                title: active == null || active.hasPin
                    ? l.profilesAppLockTitle
                    : l.profilesParentPinTitle,
                subtitle: active == null
                    ? null
                    : l.profilesAppLockBody(profileName(l, active)),
                limiter: controller.limiter,
                onSubmit: controller.unlockApp,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
