// SPDX-License-Identifier: MPL-2.0
//
// "Who is watching?" (UI-015, 01 §2.5 item 2): at start when there are two
// or more profiles (can be turned off in Settings), and from Settings →
// Switch profile. Profiles with a PIN show a lock; leaving a kid profile
// asks for the parent PIN.

import 'package:material_ui/material_ui.dart';

import '../integration/library.dart' show LibraryProfile;
import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import 'profile_avatar.dart';
import 'profile_flows.dart';

/// The picker as a whole screen: at start ([onDone] closes it) or pushed
/// from Settings (pops after a switch).
class ProfilePickerScreen extends StatelessWidget {
  const ProfilePickerScreen({super.key, this.atStart = false});

  /// Shown instead of the app at start; otherwise a pushed page.
  final bool atStart;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final picker = SafeArea(
      // UI-080: the sides are in pageInsets.
      left: false,
      right: false,
      child: Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            24,
            d.pageInsets.right,
            24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l.profilesWhoIsWatching,
                textAlign: TextAlign.center,
                style: d.isPhone
                    ? Theme.of(context).textTheme.headlineMedium
                    : Theme.of(context).textTheme.displayMedium,
              ),
              SizedBox(height: d.isTv ? 28 : 40),
              ProfileGrid(
                onPicked: () {
                  if (!atStart && context.mounted) Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
      ),
    );
    return Scaffold(
      key: ValueKey(atStart ? 'profile-picker-start' : 'profile-picker'),
      appBar: atStart ? null : AppBar(title: Text(l.profilesSwitch)),
      body: picker,
    );
  }
}

/// The profiles as large avatars.
class ProfileGrid extends StatelessWidget {
  const ProfileGrid({super.key, this.onPicked});

  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context) {
    final ctl = Services.of(context).profileControl;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) => Wrap(
        alignment: WrapAlignment.center,
        spacing: KDensity.of(context).isPhone ? 16 : 32,
        runSpacing: 24,
        children: [
          for (final p in ctl.all)
            _ProfileTile(
              profile: p,
              active: p.id == ctl.active?.id,
              onTap: () async {
                if (await switchProfileFlow(context, p)) onPicked?.call();
              },
            ),
        ],
      ),
    );
  }
}

class _ProfileTile extends StatefulWidget {
  const _ProfileTile({
    required this.profile,
    required this.active,
    required this.onTap,
  });

  final LibraryProfile profile;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_ProfileTile> createState() => _ProfileTileState();
}

class _ProfileTileState extends State<_ProfileTile> {
  bool _lit = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final profile = widget.profile;
    // DSN-030: large avatars on a computer and a TV; the focused or
    // pointed-at avatar lifts (×1.08) with the focus ring and glow of the
    // cards, and its name under it brightens.
    final size = d.isTv ? 120.0 : (d.isPhone ? 104.0 : 148.0);
    final name = profileName(l, profile);
    return SizedBox(
      width: size + 32,
      child: Column(
        children: [
          KFocusable(
            key: ValueKey('profile-pick-${profile.id}'),
            onActivate: widget.onTap,
            autofocus: widget.active,
            radius: size / 2,
            light: false,
            lift: true,
            focusScale: d.isPhone ? 1.0 : 1.08,
            semanticLabel: name,
            onHighlightChange: (v) => setState(() => _lit = v),
            builder: (context, focused) =>
                ProfileAvatar.of(profile, size: size),
          ),
          const SizedBox(height: 12),
          GestureDetector(
            onTap: widget.onTap,
            child: ExcludeSemantics(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: _lit || widget.active
                      ? KColors.textPrimary
                      : KColors.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 18,
            child: profile.hasPin
                ? Icon(
                    Icons.lock_outline,
                    size: 16,
                    semanticLabel: l.profilesHasPin,
                    color: KColors.textSecondary,
                  )
                : null,
          ),
        ],
      ),
    );
  }
}
