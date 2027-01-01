// SPDX-License-Identifier: MPL-2.0
//
// Updates in Settings → About and the banner across the app (PKG-018,
// ADR-0088). The full flavor checks GitHub Releases and installs; store
// builds only point to their store.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../branding.dart';
import '../../l10n/l10n.dart';
import '../../services/external_links.dart';
import '../../theme/kinolune_theme.dart';
import '../../widgets/expand_reveal.dart';
import '../../widgets/focusable.dart';
import '../../widgets/form_window.dart';
import '../../widgets/popup_route_watch.dart';
import '../../widgets/settings_tiles.dart';
import '../../widgets/thing_row.dart';
import '../../widgets/k_waiting.dart';
import '../../widgets/notice_capsule.dart';
import 'release_notes.dart';
import 'releases.dart';
import 'update_controller.dart';
import 'update_platform.dart';
import '../../widgets/format.dart';

/// The product id Partner Center gives the app (PKG-007):
/// `--dart-define=KINOLUNE_MS_STORE_ID=9…`; empty until it is known.
const kMicrosoftStoreId = String.fromEnvironment('KINOLUNE_MS_STORE_ID');

/// Store pages of the store flavor, by platform; the App Store has no known
/// address yet.
const kStorePages = <String, String>{
  'android': 'https://play.google.com/store/apps/details?id=app.kinolune',
  if (kMicrosoftStoreId != '')
    'windows': 'https://apps.microsoft.com/detail/$kMicrosoftStoreId',
};

/// The store that updates a store build on [os] (`Platform.operatingSystem`):
/// Google Play, the App Store (iOS, iPadOS, macOS) or the Microsoft Store;
/// null where store builds come from no store (Linux).
String? storeNameFor(String os) => switch (os) {
  'android' => 'Google Play', // l10n-ignore
  'ios' || 'macos' => 'App Store', // l10n-ignore
  'windows' => 'Microsoft Store', // l10n-ignore
  _ => null,
};

/// The releases page of the repository.
const kReleasesUrl = '$kRepoUrl/releases';

/// Opens [url] in the browser, or copies it where there is none (TVs).
Future<void> _open(BuildContext context, Uri url) async {
  if (await openExternalLink(url)) return;
  if (context.mounted) await copyLink(context, url.toString());
}

/// The Updates section of About in full builds (callers check
/// `AppFlavor.selfUpdate`, so store builds compile none of this).
class UpdatesSection extends StatelessWidget {
  const UpdatesSection({super.key, required this.controller});

  /// Null: this install is updated by the system (Flatpak, Snap) or runs
  /// without the core.
  final UpdateController? controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c == null) return const NoSelfUpdateSection(storeBuild: false);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => _UpdatesBody(controller: c),
    );
  }
}

/// Store builds (a link to the store) and installs updated by the system.
///
/// [storeBuild]: a store flavor build (`!AppFlavor.selfUpdate`), updated by
/// the store of its platform: Google Play, the App Store or the Microsoft
/// Store (QA-015: these said "Flatpak, Snap" before). Otherwise a full
/// build that the system updates (Flatpak, Snap, a package manager).
class NoSelfUpdateSection extends StatelessWidget {
  const NoSelfUpdateSection({super.key, this.storeBuild = true, this.os});

  final bool storeBuild;

  /// `Platform.operatingSystem` by default; tests pass another.
  final String? os;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final system = os ?? Platform.operatingSystem;
    // BUG-347: a full build on an iPhone or iPad was put there by hand, and
    // nothing updates it: the words about Flatpak are not for it.
    if (!storeBuild && system == 'ios') return const SizedBox.shrink();
    final storeName = storeBuild ? storeNameFor(system) : null;
    final store = storeBuild ? kStorePages[system] : null;
    return SettingsSection(
      key: const ValueKey('about-updates'),
      icon: Icons.system_update_alt,
      title: l.updatesTitle,
      subtitle: storeName != null
          ? l.updatesStoreNamedBody(kAppName, storeName)
          : l.updatesManagedBody(kAppName),
      children: [
        if (store != null)
          SettingsLinkTile(
            key: const ValueKey('updates-store'),
            icon: Icons.storefront_outlined,
            title: l.updatesStoreLink,
            url: store,
          ),
      ],
    );
  }
}

class _UpdatesBody extends StatelessWidget {
  const _UpdatesBody({required this.controller});

  final UpdateController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final c = controller;
    final theme = Theme.of(context);
    final release = c.release;
    final checking = c.phase == UpdatePhase.checking;
    return SettingsSection(
      key: const ValueKey('about-updates'),
      icon: Icons.system_update_alt,
      title: l.updatesTitle,
      subtitle: l.updatesCurrent(c.current.text),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              if (checking || _running(c)) ...[
                KWaiting(
                  size: 28,
                  progress: c.phase == UpdatePhase.downloading
                      ? c.progress
                      : null,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Text(
                  key: const ValueKey('updates-status'),
                  updateStatusText(context, c),
                  // A problem is a paragraph, a state one line.
                  style: c.phase == UpdatePhase.failed
                      ? theme.textTheme.bodyLarge
                      : theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            c.lastCheck == null
                ? l.updatesNeverChecked
                : l.updatesLastChecked(_when(context, c.lastCheck!)),
            style: theme.textTheme.bodySmall,
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              KButton(
                key: const ValueKey('updates-check'),
                label: l.updatesCheck,
                icon: Icons.refresh,
                primary: release == null,
                onPressed: checking || _running(c)
                    ? null
                    : () => unawaited(c.check()),
              ),
              ..._actions(context, c),
            ],
          ),
        ),
        if (release != null) ...[
          const SizedBox(height: 14),
          _Changelog(controller: c, release: release),
        ],
        const SizedBox(height: 8),
        SettingsSwitchTile(
          key: const ValueKey('updates-auto-check'),
          icon: Icons.schedule,
          title: l.updatesAutoCheckEvery,
          subtitle: l.updatesAutoCheckEveryHint,
          value: c.autoCheck,
          onChanged: (v) => unawaited(c.setAutoCheck(v)),
        ),
        // PKG-022: only where the app can install in the background.
        if (c.target.downloadsInBackground && c.canInstall)
          SettingsChoiceTile<UpdateMode>(
            key: const ValueKey('updates-mode'),
            icon: Icons.download_for_offline_outlined,
            title: l.updatesMode,
            hint: l.updatesModeHint,
            value: c.mode,
            options: UpdateMode.values,
            label: (m) => switch (m) {
              UpdateMode.auto => l.updatesModeAuto,
              UpdateMode.notify => l.updatesModeNotify,
            },
            onChanged: (m) => unawaited(c.setMode(m)),
          ),
        // SUB-008: hidden until Kinolune+ launches (M13), then with the
        // `beta_channel` entitlement.
        if (c.canChooseChannel)
          SettingsChoiceTile<UpdateChannel>(
            key: const ValueKey('updates-channel'),
            icon: Icons.alt_route,
            title: l.updatesChannel,
            value: c.channel,
            options: UpdateChannel.values,
            label: (ch) => switch (ch) {
              UpdateChannel.stable => l.updatesChannelStable,
              UpdateChannel.beta => l.updatesChannelBeta,
            },
            onChanged: (ch) => unawaited(c.setChannel(ch)),
          ),
      ],
    );
  }

  static String _when(BuildContext context, DateTime t) {
    final m = MaterialLocalizations.of(context);
    final local = t.toLocal();
    return '${m.formatMediumDate(local)}, '
        '${clockTimeOf(context, local)}';
  }
}

bool _running(UpdateController c) => switch (c.phase) {
  UpdatePhase.downloading ||
  UpdatePhase.verifying ||
  UpdatePhase.installing => true,
  _ => false,
};

/// One line about where the update flow is.
String updateStatusText(BuildContext context, UpdateController c) {
  final l = context.l10n;
  final version = c.release?.version.text ?? '';
  return switch (c.phase) {
    UpdatePhase.idle => l.updatesCurrent(c.current.text),
    UpdatePhase.checking => l.updatesChecking,
    UpdatePhase.upToDate => l.updatesUpToDate(c.current.text),
    UpdatePhase.available => l.updatesAvailable(version),
    UpdatePhase.downloading =>
      c.progress == null
          ? l.updatesDownloadingUnknown
          : l.updatesDownloading('${(c.progress! * 100).floor()}'),
    UpdatePhase.verifying => l.updatesVerifying,
    UpdatePhase.installing => l.updatesInstalling,
    UpdatePhase.restartNeeded when c.restartsQuietly => l.updatesQuietReady(
      version,
    ),
    UpdatePhase.restartNeeded =>
      c.target.kind == UpdateKind.windowsInstaller
          ? l.updatesReadyToInstall(version)
          : l.updatesRestartNeeded(version),
    UpdatePhase.readyToInstall => l.updatesApkReady(version),
    UpdatePhase.installed => l.updatesInstalled(kAppName),
    UpdatePhase.handedOver => l.updatesDmgOpened(kAppName),
    UpdatePhase.failed => updateProblemText(context, c),
  };
}

/// What went wrong, in words.
String updateProblemText(BuildContext context, UpdateController c) {
  final l = context.l10n;
  return switch (c.problem) {
    UpdateProblem.network || null => l.updatesErrorNetwork,
    UpdateProblem.rateLimited => l.updatesErrorRateLimited,
    UpdateProblem.noAsset => l.updatesErrorNoAsset,
    UpdateProblem.checksum => l.updatesErrorChecksum,
    UpdateProblem.signature => l.updatesErrorSignature,
    UpdateProblem.signatureMismatch => l.updatesErrorSignatureMismatch(
      kAppName,
    ),
    UpdateProblem.needsPermission => l.updatesErrorNeedsPermission(kAppName),
    UpdateProblem.aborted => l.updatesErrorAborted,
    UpdateProblem.notWritable => l.updatesErrorNotWritable,
    UpdateProblem.killed => l.updatesErrorKilled,
    UpdateProblem.installFailed => l.updatesErrorInstall(c.detail ?? '?'),
  };
}

/// The buttons that fit the state and this installation.
List<Widget> _actions(BuildContext context, UpdateController c) {
  final l = context.l10n;
  final release = c.release;
  if (release == null) return const [];
  Widget page({bool primary = false}) => KButton(
    key: const ValueKey('updates-release-page'),
    label: l.updatesOpenReleasePage,
    icon: Icons.open_in_new,
    primary: primary,
    onPressed: () => unawaited(_open(context, release.page)),
  );
  switch (c.phase) {
    case UpdatePhase.downloading:
      return [
        KButton(
          key: const ValueKey('updates-cancel'),
          label: l.commonCancel,
          icon: Icons.close,
          onPressed: c.cancel,
        ),
      ];
    case UpdatePhase.verifying || UpdatePhase.installing:
    case UpdatePhase.installed:
    case UpdatePhase.handedOver:
      return const [];
    case UpdatePhase.restartNeeded:
      return [
        KButton(
          key: const ValueKey('updates-restart'),
          label: l.updatesRestart,
          icon: Icons.restart_alt,
          primary: true,
          onPressed: () => unawaited(c.restart()),
        ),
      ];
    case UpdatePhase.failed when c.problem == UpdateProblem.needsPermission:
      return [
        KButton(
          key: const ValueKey('updates-allow'),
          label: l.updatesAllowInstalls,
          icon: Icons.security,
          primary: true,
          onPressed: () => unawaited(c.openInstallPermission()),
        ),
        KButton(
          key: const ValueKey('updates-install'),
          label: l.updatesTryAgain,
          icon: Icons.download,
          onPressed: () => unawaited(c.update()),
        ),
      ];
    case UpdatePhase.failed
        when c.problem == UpdateProblem.signatureMismatch ||
            c.problem == UpdateProblem.notWritable ||
            c.problem == UpdateProblem.killed ||
            c.problem == UpdateProblem.noAsset:
      return [page(primary: true)];
    default:
      if (!c.canInstall) {
        // Only notifies (the Windows zip, packages, tar.gz): the file of
        // this platform, and the page with the rest.
        return [
          if (c.target.assetIn(release) != null)
            KButton(
              key: const ValueKey('updates-download-file'),
              label: l.updatesDownload,
              icon: Icons.download,
              primary: c.target.updateCommand == null,
              onPressed: () =>
                  unawaited(_open(context, c.target.downloadLink(release))),
            ),
          page(primary: c.target.assetIn(release) == null),
        ];
      }
      return [
        KButton(
          key: const ValueKey('updates-install'),
          label: switch (c.phase) {
            UpdatePhase.failed => l.updatesTryAgain,
            UpdatePhase.readyToInstall => l.updatesInstallNow,
            _ => l.updatesInstall,
          },
          icon: Icons.download,
          primary: true,
          onPressed: () => unawaited(c.update()),
        ),
        page(),
      ];
  }
}

Future<void> _copy(BuildContext context, String text) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final copied = context.l10n.statusCopied;
  await Clipboard.setData(ClipboardData(text: text));
  messenger?.showSnackBar(SnackBar(content: Text(copied)));
}

/// "What's new" of the offered release, and how to update by hand where
/// the app does not install.
class _Changelog extends StatelessWidget {
  const _Changelog({required this.controller, required this.release});

  final UpdateController controller;
  final AppRelease release;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    final c = controller;
    final command = c.target.updateCommand;
    final hint = switch (c.target.kind) {
      UpdateKind.linuxArchive => l.updatesArchiveHint(
        c.target.assetIn(release)?.name ?? 'tar.gz', // l10n-ignore
      ),
      UpdateKind.windowsPortable => l.updatesPortableHint,
      UpdateKind.linuxPackage when command != null =>
        l.updatesPackageCommandHint,
      UpdateKind.linuxPackage => l.updatesPackageHint(
        c.target.packageType ?? '?',
      ),
      UpdateKind.releasePage => l.updatesReleasePageHint,
      _ => null,
    };
    final notes = release.changelog;
    return Container(
      key: const ValueKey('updates-changelog'),
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: KColors.overlay(.05),
        borderRadius: BorderRadius.circular(KDensity.of(context).controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hint != null) ...[
            Text(hint, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 12),
          ],
          if (command != null) ...[
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    command,
                    key: const ValueKey('updates-package-command'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontFamily: 'monospace', // l10n-ignore
                    ),
                  ),
                ),
                RowButton(
                  key: const ValueKey('updates-package-command-copy'),
                  label: l.updatesPackageCommandCopy,
                  icon: Icons.copy_rounded,
                  onPressed: () => unawaited(_copy(context, command)),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          Text(l.updatesWhatsNew, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          ReleaseNotesView(
            notes: notes,
            version: release.version.text,
            maxHeight: 260,
            emptyText: l.updatesNoNotes,
          ),
        ],
      ),
    );
  }
}

/// The capsule of the app's update (PKG-022): «Доступна версия X» with the
/// changelog, «Скачать» and «Позже»; the download's progress;
/// «Перезапустить» once the update is ready; what went wrong. It stands
/// where every notice does ([InAppNoticeHost.standing], DSN-054). «Что
/// нового» opens in the same glass, on a TV in a window of its own.
class UpdateBanner extends StatefulWidget {
  const UpdateBanner({
    super.key,
    required this.controller,
    this.showAvailable = true,
    this.navigatorKey,
  });

  final UpdateController controller;

  /// The app's navigator: it is above the capsule, and the window with the
  /// changelog opens in it.
  final GlobalKey<NavigatorState>? navigatorKey;

  /// Also for a release that is only available (false: the strip appears
  /// once an update runs, needs a restart or failed).
  final bool showAvailable;

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  bool _notes = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      if (!c.bannerVisible ||
          (!widget.showAvailable && c.phase == UpdatePhase.available)) {
        // PKG-024: after an update, a short «Что нового» instead.
        return c.whatsNewVisible
            ? _whatsNewStrip(context, c, c.whatsNew!)
            : const SizedBox.shrink();
      }
      final l = context.l10n;
      final release = c.release!;
      final version = release.version.text;
      // Short: the whole explanation is in About.
      final text = switch (c.phase) {
        UpdatePhase.available => l.updatesAvailable(version),
        UpdatePhase.failed when c.problem == UpdateProblem.signatureMismatch =>
          l.updatesBannerReinstall(kAppName, version),
        UpdatePhase.failed when c.problem == UpdateProblem.needsPermission =>
          l.updatesErrorNeedsPermission(kAppName),
        UpdatePhase.failed => l.updatesBannerFailed(kAppName, version),
        _ => updateStatusText(context, c),
      };
      final notes = release.changelog;
      final showsNotes =
          c.phase == UpdatePhase.available ||
          c.phase == UpdatePhase.restartNeeded ||
          c.phase == UpdatePhase.readyToInstall;
      final failed = c.phase == UpdatePhase.failed;
      final command = c.target.updateCommand;
      final actions = <Widget>[
        // PKG-002: apt or dnf updates this copy, a downloaded file would not.
        if (c.phase == UpdatePhase.available && command != null)
          _button(
            key: const ValueKey('update-banner-command'),
            label: l.updatesPackageCommandCopy,
            main: true,
            onPressed: () => unawaited(_copy(context, command)),
          )
        else if (c.phase == UpdatePhase.available)
          _button(
            key: const ValueKey('update-banner-update'),
            label: l.updatesDownload,
            main: true,
            onPressed: () => unawaited(
              c.canInstall
                  ? c.update()
                  : _open(context, c.target.downloadLink(release)),
            ),
          ),
        if (c.phase == UpdatePhase.readyToInstall)
          _button(
            key: const ValueKey('update-banner-install'),
            label: l.updatesInstallNow,
            main: true,
            onPressed: () => unawaited(c.update()),
          ),
        if (c.phase == UpdatePhase.restartNeeded)
          _button(
            key: const ValueKey('update-banner-restart'),
            label: l.updatesRestart,
            main: true,
            onPressed: () => unawaited(c.restart()),
          ),
        if (failed && c.problem == UpdateProblem.needsPermission) ...[
          _button(
            label: l.updatesAllowInstalls,
            main: true,
            onPressed: () => unawaited(c.openInstallPermission()),
          ),
          _button(
            key: const ValueKey('update-banner-retry'),
            label: l.updatesTryAgain,
            onPressed: () => unawaited(c.update()),
          ),
        ],
        if (failed && c.problem == UpdateProblem.signatureMismatch)
          _button(
            label: l.updatesOpenReleasePage,
            onPressed: () => unawaited(_open(context, release.page)),
          ),
      ];
      return _strip(
        context,
        key: const ValueKey('update-banner'),
        text: text,
        actions: actions,
        closeKey: const ValueKey('update-banner-later'),
        closeLabel: l.updatesLater,
        onClose: _running(c) ? null : () => unawaited(c.dismiss()),
        busy: _running(c),
        notesButton: const ValueKey('update-banner-notes'),
        progress: c.phase == UpdatePhase.downloading ? c.progress : null,
        problem: failed,
        notes: showsNotes && notes.isNotEmpty ? notes : null,
        notesKey: const ValueKey('update-banner-changelog'),
        version: version,
      );
    },
  );

  /// The note after an update (PKG-024): «Kinolune обновлён до X», its
  /// changelog under «Что нового», «Закрыть».
  Widget _whatsNewStrip(BuildContext context, UpdateController c, WhatsNew w) {
    final l = context.l10n;
    final notes = w.notes;
    return _strip(
      context,
      key: const ValueKey('update-whats-new'),
      text: l.updatesUpdatedTo(kAppName, w.version.text),
      actions: const [],
      notesButton: const ValueKey('update-whats-new-notes'),
      closeKey: const ValueKey('update-whats-new-close'),
      closeLabel: l.commonDismiss,
      onClose: () => unawaited(c.dismissWhatsNew()),
      notes: notes.isNotEmpty ? notes : null,
      notesKey: const ValueKey('update-whats-new-changelog'),
      version: w.version.text,
    );
  }

  Widget _button({
    Key? key,
    required String label,
    required VoidCallback onPressed,
    bool main = false,
  }) => NoticeButton(
    key: key,
    label: label,
    name: label,
    main: main,
    onPressed: onPressed,
  );

  /// A TV reads the changelog in a window: the remote scrolls it, «Back»
  /// closes it, nothing of the page lies under it.
  Future<void> _readNotes(
    String title,
    String notes,
    String? version,
    Key key,
  ) async {
    final at = widget.navigatorKey?.currentContext ?? context;
    await showKForm<void>(
      context: at,
      maxWidth: 620,
      builder: (context) => FormWindow(
        title: title,
        cancelLabel: context.l10n.commonDismiss,
        children: [
          ReleaseNotesView(
            key: key,
            notes: notes,
            version: version,
            maxHeight: 300,
            autofocus: true,
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _strip(
    BuildContext context, {
    required Key key,
    required String text,
    required List<Widget> actions,
    required Key notesButton,
    required Key closeKey,
    required String closeLabel,
    VoidCallback? onClose,
    bool busy = false,
    double? progress,
    bool problem = false,
    String? notes,
    required Key notesKey,
    String? version,
  }) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final tv = d.isTv;
    void toggle() => setState(() => _notes = !_notes);
    final open = _notes && notes != null && !tv;
    // DSN-047, DSN-054: a capsule in the corner, as every notice. It floats
    // over the page and is as big as what it says, not as wide as the
    // window. All of it opens «What is new», in the same glass.
    return FloatingCard(
      child: Material(
        key: key,
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: tv ? 0 : 300,
            maxWidth: tv
                ? double.infinity
                : d.isCompact(context)
                ? 560
                : kUpdateCardWidth,
          ),
          child: NoticeCapsule(
            glassKey: const ValueKey('update-banner-glass'),
            leading: NoticeSign(
              problem
                  ? Icons.error_outline_rounded
                  : Icons.auto_awesome_rounded,
              tone: problem ? KColors.statusWarning : null,
              busy: busy ? true : null,
              progress: progress,
            ),
            title: text,
            titleKey: const ValueKey('update-banner-text'),
            titleLines: 3,
            detail: notes == null || tv || open ? null : l.updatesWhatsNew,
            hug: tv,
            onTap: notes == null || tv ? null : toggle,
            actions: [
              if (tv && notes != null)
                _button(
                  key: notesButton,
                  label: l.updatesWhatsNew,
                  onPressed: () =>
                      unawaited(_readNotes(text, notes, version, notesKey)),
                ),
              ...actions,
            ],
            ends: [
              if (notes != null && !tv)
                NoticeButton(
                  key: notesButton,
                  icon: open
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  name: open ? l.updatesHideNotes : l.updatesWhatsNew,
                  onPressed: toggle,
                ),
              if (onClose != null)
                NoticeButton.close(
                  key: closeKey,
                  name: closeLabel,
                  onPressed: onClose,
                ),
            ],
            // Closed, the reveal below stands at nothing.
            open: !tv,
            below: notes == null || tv
                ? null
                : ExpandReveal(
                    expanded: _notes,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 10, 16),
                      child: ReleaseNotesView(
                        key: notesKey,
                        notes: notes,
                        version: version,
                        maxHeight: d.isCompact(context) ? 260 : 320,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// The update card in the corner of a computer, tablet or phone (DSN-047).
const double kUpdateCardWidth = 500;
