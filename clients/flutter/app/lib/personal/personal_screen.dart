// SPDX-License-Identifier: MPL-2.0
//
// Personal media (UI-025, ADR-0098): the «Личные медиа» section. The
// user's own videos — home videos, ambient loops, anything — in personal
// libraries, each with no lock, a PIN or a password. The core never
// recognizes them and never shows them in the main library; this section
// is the only way in, and a locked library shows its name only.
//
// * The section root lists the libraries; a locked one asks for its PIN
//   (the pad of UI-015) or password before it opens.
// * A library shows its videos with filters by category, tag and stars,
//   a title search and a sort; a video plays, gets stars, tags and
//   categories (LIB-022, the library's own label space), and a video moved
//   from the main library goes back.
// * Folders of any source join a library, picked by browsing the source
//   (UI-034); in the file browser of a source a folder (or the whole
//   source) moves to «Личное» and back (ADR-0099: a place, not a content
//   type to pick in the source forms).
// * A library keeps where each video was left (UI-033): its own
//   «Продолжить» row, never the shared one, never synced.
// * UI-035: «Файлы» opens the library's folder in the personal storage
//   (the file view: folders, move, trash) and «Загрузить» sends files from
//   this device there; they show up in the library unrecognized.
// * Every library locks again when the app goes to the background
//   ([PersonalPrivacy]); the screen is covered while the app is not in
//   front, so the app switcher shows no preview. What was opened from a
//   library (a video, its sheet, its files) closes with it
//   ([PersonalLockGuard]).

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart'
    show PaEdgeLight, PaMotion, PaSpectralEdge;

import '../branding.dart';
import '../files/personal_files.dart';
import '../files/uploads_panel.dart';
import '../files/web_upload_screen.dart';
import '../integration/library.dart';
import '../integration/player.dart';
import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../profiles/pin_pad.dart';
import '../profiles/profile_flows.dart';
import '../shell/above_tab_bar.dart';
import '../shell/section_active.dart';
import '../screens/add_source_dialog.dart' show showAddSourceDialog;
import '../screens/outside_library.dart';
import '../services/app_services.dart';
import '../sources/source_browser.dart';
import '../sources/source_manager.dart' show ManagedSource;
import '../sources/source_text.dart' show sourceTwinPlace;
import '../theme/kinolune_theme.dart';
import '../widgets/back_icon.dart';
import '../widgets/focusable.dart';
import '../widgets/form_window.dart';
import '../widgets/long_press_menu.dart';
import '../widgets/thing_row.dart';
import '../widgets/waiting.dart';
import '../widgets/whole_words.dart';
import '../widgets/work_page.dart';
import '../widgets/glass_pill.dart';
import '../widgets/cards.dart';
import '../widgets/format.dart';
import '../widgets/video_frame_image.dart';
import '../widgets/k_overlays.dart';
import '../widgets/named_field.dart';

/// The «Личные медиа» section root.
class PersonalScreen extends StatefulWidget {
  const PersonalScreen({super.key});

  @override
  State<PersonalScreen> createState() => _PersonalScreenState();
}

class _PersonalScreenState extends State<PersonalScreen> {
  PersonalMedia? _personal;
  StreamSubscription<void>? _sub;
  StreamSubscription<void>? _filesSub;
  List<PersonalLibrary>? _libraries;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final personal = Services.of(context).personal;
    if (!identical(personal, _personal)) {
      _sub?.cancel();
      _personal = personal;
      _sub = personal?.changes.listen((_) => _load());
      _load();
    }
    // UI-035: uploads change the counts of the libraries.
    _filesSub ??= Services.of(context).filesControl?.changes
        .listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _filesSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final personal = _personal;
    if (personal == null) return;
    try {
      final libraries = await personal.libraries();
      if (mounted) setState(() => _libraries = libraries);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _create() async {
    final personal = _personal;
    if (personal == null) return;
    if (!await askGrownUp(context, why: context.l10n.personalParentPin) ||
        !mounted) {
      return;
    }
    final created = await showCreatePersonalLibraryDialog(context, personal);
    if (created != null && mounted) {
      await openPersonalLibrary(context, created);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final personal = _personal;
    final libraries = _libraries;
    final Widget body;
    if (personal == null) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(
          icon: Icons.lock_outline_rounded,
          title: l.personalTitle,
          message: l.personalUnavailable,
        ),
      );
    } else if (_error != null) {
      body = SliverToBoxAdapter(
        child: WorkFailed(
          icon: Icons.error_outline_rounded,
          text: l.commonScreenErrorTitle,
          action: KButton(
            autofocus: d.isTv,
            icon: Icons.refresh_rounded,
            label: l.commonScreenErrorRetry,
            onPressed: () {
              setState(() => _error = null);
              unawaited(_load());
            },
          ),
        ),
      );
    } else if (libraries == null) {
      body = const SliverToBoxAdapter(child: WorkWaiting(rows: 3));
    } else if (libraries.isEmpty) {
      body = SliverToBoxAdapter(
        child: WorkEmpty(
          icon: Icons.lock_outline_rounded,
          title: l.personalEmptyTitle,
          message: l.personalIntro,
          action: KButton(
            key: const ValueKey('personal-create'),
            lens: true,
            autofocus: d.isTv,
            onPressed: _create,
            icon: Icons.add_rounded,
            label: l.personalCreate,
          ),
        ),
      );
    } else {
      final words = MediaQuery.textScalerOf(context).scale(d.isTv ? 48 : 46);
      body = SliverPadding(
        padding: EdgeInsets.fromLTRB(12, d.isTv ? 8 : 0, 12, 0),
        sliver: SliverGrid.builder(
          key: const ValueKey('personal-libraries'),
          gridDelegate: CardGridDelegate(
            minItemWidth: d.isTv ? 250 : 300,
            mainSpacing: 18,
            crossSpacing: d.gap,
            artAspect: 10 / 16,
            extraHeight: 10 + words,
          ),
          itemCount: libraries.length,
          itemBuilder: (_, i) => _LibraryCover(
            key: ValueKey('personal-library-${libraries[i].id}'),
            library: libraries[i],
            personal: personal,
            autofocus: i == 0 && d.isTv,
          ),
        ),
      );
    }
    final many = personal != null && (libraries?.isNotEmpty ?? false);
    return KeyedSubtree(
      key: const ValueKey('personal-page'),
      child: WorkPage(
        title: l.personalTitle,
        root: true,
        // As wide as a library and its videos: the title stays in its place.
        measure: double.infinity,
        under: many
            ? Text(l.personalIntro, style: rowDetailStyle(context))
            : null,
        actions: [
          if (many)
            d.isCompact(context)
                ? RowButton(
                    key: const ValueKey('personal-create'),
                    onPressed: _create,
                    icon: Icons.add_rounded,
                    label: l.personalCreate,
                    filled: true,
                  )
                : KButton(
                    key: const ValueKey('personal-create'),
                    onPressed: _create,
                    icon: Icons.add_rounded,
                    label: l.personalCreate,
                  ),
        ],
        slivers: [body],
      ),
    );
  }
}

IconData _lockIcon(PersonalLibrary l) => switch (l.lock) {
  PersonalLock.none => Icons.folder_outlined,
  _ when l.locked => Icons.lock_rounded,
  _ => Icons.lock_open_rounded,
};

/// A library as a cover of its own frames: a large one and two beside it. A
/// closed one shows nothing of what is inside, only its lock on dark glass;
/// once it is open the frames come up in its place.
class _LibraryCover extends StatefulWidget {
  const _LibraryCover({
    super.key,
    required this.library,
    required this.personal,
    this.autofocus = false,
  });

  final PersonalLibrary library;
  final PersonalMedia personal;
  final bool autofocus;

  @override
  State<_LibraryCover> createState() => _LibraryCoverState();
}

class _LibraryCoverState extends State<_LibraryCover> {
  List<PersonalVideo> _videos = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_LibraryCover old) {
    super.didUpdateWidget(old);
    final (was, now) = (old.library, widget.library);
    if (now.locked) {
      _videos = const [];
    } else if (was.locked || was.itemCount != now.itemCount) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    if (widget.library.locked) return;
    try {
      final all = await widget.personal.videos(widget.library.id);
      if (mounted && !widget.library.locked) {
        setState(() => _videos = all.take(3).toList());
      }
    } catch (_) {
      // Locked meanwhile, or not read: the cover stays without frames.
    }
  }

  Widget _frame(PersonalVideo v) => _FrameArt(
    seed: v.fileId,
    child: VideoFrameImage(
      load: () => widget.personal.frame(widget.library.id, v),
      imageKey: ValueKey('personal-cover-frame-${v.fileId}'),
      fallback: const SizedBox.expand(),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final library = widget.library;
    final count = library.itemCount;
    final state = library.locked || count == null
        ? l.personalLocked
        : l.personalVideoCount(count);
    final closed = library.locked;
    void open() => openPersonalLibrary(context, library);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          // The line of the focus stands round the picture, the name
          // under it as under every card.
          child: KFocusable(
            autofocus: widget.autofocus,
            onActivate: open,
            radius: d.cardRadius,
            semanticLabel: '${l.placeName(library.name)}, $state',
            builder: (context, active) => ExcludeSemantics(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(d.cardRadius),
                child: AnimatedSwitcher(
                  duration: PaMotion.of(context).duration(KMotion.crossfadeArt),
                  child: _videos.isEmpty
                      ? _ClosedCover(
                          key: ValueKey(closed),
                          icon: closed
                              ? Icons.lock_rounded
                              : Icons.videocam_outlined,
                          lit: active,
                        )
                      : Row(
                          key: const ValueKey('frames'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(flex: 2, child: _frame(_videos.first)),
                            if (_videos.length > 1) ...[
                              const SizedBox(width: 3),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(child: _frame(_videos[1])),
                                    if (_videos.length > 2) ...[
                                      const SizedBox(height: 3),
                                      Expanded(child: _frame(_videos[2])),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
        GestureDetector(
          onTap: open,
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          child: ExcludeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),
                Text(
                  l.placeName(library.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.titleMedium,
                ),
                Text(
                  state,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: rowDetailStyle(context),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Dark glass with a sign in a lens: closed, or nothing inside yet.
class _ClosedCover extends StatelessWidget {
  const _ClosedCover({super.key, required this.icon, required this.lit});

  final IconData icon;
  final bool lit;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [KColors.overlay(.13), KColors.overlay(.04)],
      ),
    ),
    child: Center(
      child: SizedBox.square(
        dimension: 68,
        child: PaSpectralEdge(
          radius: 34,
          light: lit ? PaEdgeLight.lit : PaEdgeLight.quiet,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: KColors.lens,
            ),
            child: Icon(icon, size: 28, color: KColors.onArt),
          ),
        ),
      ),
    ),
  );
}

/// A stable tint per file under its frame until it comes (UI-032), and for
/// a file without one.
class _FrameArt extends StatelessWidget {
  const _FrameArt({required this.seed, required this.child});

  final int seed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hue = (seed * 47) % 360;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            HSLColor.fromAHSL(1, hue.toDouble(), .28, .24).toColor(),
            HSLColor.fromAHSL(1, (hue + 40) % 360, .24, .12).toColor(),
          ],
        ),
      ),
      child: child,
    );
  }
}

/// Unlocks [library] if it is locked (PIN pad or password), then opens it.
Future<void> openPersonalLibrary(
  BuildContext context,
  PersonalLibrary library,
) async {
  final personal = Services.read(context).personal;
  if (personal == null) return;
  if (library.locked && !await unlockPersonalLibrary(context, library)) {
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PersonalLibraryScreen(library: library),
    ),
  );
}

/// Asks for the PIN or password of [library]; true once it is unlocked.
Future<bool> unlockPersonalLibrary(
  BuildContext context,
  PersonalLibrary library,
) async {
  final services = Services.read(context);
  final personal = services.personal;
  if (personal == null) return false;
  final profiles = services.profileControl;
  final l = context.l10n;
  switch (library.lock) {
    case PersonalLock.none:
      return true;
    case PersonalLock.pin:
      return showPinDialog(
        context,
        title: l.personalUnlockTitle(l.placeName(library.name)),
        // BUG-331: too many wrong PINs: the pad says how long to wait.
        limiter: profiles.limiter,
        check: (pin) =>
            profiles.checkCounted(() => personal.unlock(library.id, pin)),
      );
    case PersonalLock.password:
      final ok = await showKForm<bool>(
        context: context,
        maxWidth: 420,
        builder: (_) => _PasswordDialog(library: library, personal: personal),
      );
      return ok ?? false;
  }
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.library, required this.personal});

  final PersonalLibrary library;
  final PersonalMedia personal;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _field = TextEditingController();
  final _focus = FocusNode(debugLabel: 'personal-password');
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _focus.dispose();
    _field.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l = context.l10n;
    setState(() => _busy = true);
    final limiter = Services.read(context).profileControl.limiter;
    final r = await widget.personal.unlock(widget.library.id, _field.text);
    limiter.restore(r.attempts);
    if (!mounted) return;
    if (r.ok) {
      Navigator.pop(context, true);
      return;
    }
    final until = r.attempts.lockedUntil;
    setState(() {
      _busy = false;
      _field.clear();
      _error = r.locked && until != null
          ? l.personalWait(formatPinWait(until.difference(DateTime.now())))
          : l.personalPasswordWrong;
    });
    // BUG-201: Enter and the button take the keyboard away; the next try is
    // typed right here.
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      title: l.personalUnlockTitle(l.placeName(widget.library.name)),
      onCancel: () => Navigator.pop(context, false),
      main: FormAction(
        key: const ValueKey('personal-password-ok'),
        icon: Icons.lock_open_rounded,
        label: l.personalUnlock,
        busy: _busy,
        onPressed: _submit,
      ),
      children: [
        KField(
          fieldKey: const ValueKey('personal-password'),
          label: l.personalPassword,
          controller: _field,
          focusNode: _focus,
          autofocus: true,
          secret: true,
          error: _error,
          gap: 4,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _busy ? null : _submit(),
        ),
      ],
    );
  }
}

/// Asks for a name and a lock and creates a library; null if cancelled.
Future<PersonalLibrary?> showCreatePersonalLibraryDialog(
  BuildContext context,
  PersonalMedia personal,
) async {
  final choice = await showKForm<(String, PersonalLock, String?)>(
    context: context,
    maxWidth: 460,
    builder: (_) => const _LockDialog(askName: true),
  );
  if (choice == null || !context.mounted) return null;
  var (name, lock, secret) = choice;
  if (lock == PersonalLock.pin) {
    secret = await showNewPinDialog(
      context,
      title: context.l10n.personalLockPin,
    );
    if (secret == null) return null;
  }
  return personal.createLibrary(name, lock: lock, secret: secret);
}

/// The name (on create) and lock of a library: none, PIN (asked next on
/// the pad) or a password typed twice.
class _LockDialog extends StatefulWidget {
  const _LockDialog({required this.askName});

  final bool askName;

  @override
  State<_LockDialog> createState() => _LockDialogState();
}

class _LockDialogState extends State<_LockDialog> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  final _repeat = TextEditingController();
  PersonalLock _lock = PersonalLock.pin;
  bool _submitted = false;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    _repeat.dispose();
    super.dispose();
  }

  String? _passwordError(AppLocalizations l) {
    if (!_submitted || _lock != PersonalLock.password) return null;
    if (_password.text.length < 6) return l.personalPasswordShort;
    return null;
  }

  String? _repeatError(AppLocalizations l) {
    if (!_submitted || _lock != PersonalLock.password) return null;
    if (_repeat.text != _password.text) return l.personalPasswordMismatch;
    return null;
  }

  /// The errors follow the text once they are shown.
  void _edited() {
    if (_submitted) setState(() {});
  }

  void _submit() {
    final l = context.l10n;
    setState(() => _submitted = true);
    if (widget.askName && _name.text.trim().isEmpty) return;
    if (_passwordError(l) != null || _repeatError(l) != null) return;
    Navigator.pop(context, (
      _name.text.trim(),
      _lock,
      _lock == PersonalLock.password ? _password.text : null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      title: widget.askName ? l.personalCreate : l.personalChangeLock,
      main: FormAction(
        key: const ValueKey('personal-lock-ok'),
        icon: Icons.check_rounded,
        label: l.commonSave,
        onPressed: _submit,
      ),
      children: [
        if (widget.askName)
          KField(
            fieldKey: const ValueKey('personal-name'),
            label: l.personalName,
            controller: _name,
            autofocus: true,
            maxLength: 100,
            error: _submitted && _name.text.trim().isEmpty
                ? l.personalNameRequired
                : null,
            onChanged: (_) => _edited(),
          ),
        FormChoices<PersonalLock>(
          key: const ValueKey('personal-lock'),
          label: l.personalLockLabel,
          value: _lock,
          keyOf: (v) => ValueKey('personal-lock-${v.name}'),
          options: {
            PersonalLock.none: l.personalLockNone,
            PersonalLock.pin: l.personalLockPin,
            PersonalLock.password: l.personalLockPassword,
          },
          // Another lock asks for other things: no old errors.
          onChanged: (v) => setState(() {
            _lock = v;
            _submitted = false;
          }),
        ),
        if (_lock == PersonalLock.password) ...[
          KField(
            fieldKey: const ValueKey('personal-new-password'),
            label: l.personalPassword,
            controller: _password,
            secret: true,
            help: l.personalPasswordShort,
            error: _passwordError(l),
            onChanged: (_) => _edited(),
          ),
          KField(
            fieldKey: const ValueKey('personal-repeat-password'),
            label: l.personalPasswordRepeat,
            controller: _repeat,
            secret: true,
            error: _repeatError(l),
            gap: 4,
            onChanged: (_) => _edited(),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ],
    );
  }
}

// ------------------------------------------------------------------ library

/// The videos of one unlocked personal library.
class PersonalLibraryScreen extends StatefulWidget {
  const PersonalLibraryScreen({super.key, required this.library});

  final PersonalLibrary library;

  @override
  State<PersonalLibraryScreen> createState() => _PersonalLibraryScreenState();
}

class _PersonalLibraryScreenState extends State<PersonalLibraryScreen> {
  late PersonalLibrary _library = widget.library;
  PersonalMedia? _personal;
  StreamSubscription<void>? _sub;
  StreamSubscription<void>? _filesSub;
  List<PersonalVideo>? _videos;

  /// Nothing to search, sort or filter: the library holds no videos (or is
  /// not read yet).
  bool _bare = true;

  /// UI-033: «Продолжить» of this library (only while it is open).
  List<PersonalVideo> _continue = const [];
  List<MediaCategory> _categories = const [];
  List<MediaTag> _tags = const [];
  PersonalFilter _filter = const PersonalFilter();

  /// The sheet «Загрузить» is open: its button waits.
  bool _choosing = false;
  PersonalSort _sort = PersonalSort.added;
  final _search = TextEditingController();

  /// What a remote starts from: «Add a folder» of an empty library, or the
  /// first video.
  final _first = FocusNode(debugLabel: 'personal-first');

  /// The page has become another one (read, got its first videos, lost the
  /// last): what the focus was on may be gone (BUG-819).
  bool _toFirst = false;

  void _focusFirst() {
    if (!mounted || !_toFirst) return;
    final route = ModalRoute.of(context);
    // A window still over the page: when it has closed.
    if (route == null || !route.isCurrent) return;
    _toFirst = false;
    final on = FocusManager.instance.primaryFocus;
    final at = on?.context;
    // Somebody is at the menu of the app, or types: it stays there. A
    // navigator that holds the focus for its pages after a window has closed,
    // or what is left on the page under this one, is nobody.
    if (on != null &&
        on is! FocusScopeNode &&
        on.children.isEmpty &&
        at != null) {
      final there = ModalRoute.of(at);
      if (there != route && (there?.isCurrent ?? true) ||
          at.findAncestorStateOfType<EditableTextState>() != null) {
        return;
      }
    }
    if (_first.context != null) _first.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final personal = Services.of(context).personal;
    if (!identical(personal, _personal)) {
      _sub?.cancel();
      _personal = personal;
      _sub = personal?.changes.listen((_) => _load());
      _load();
    }
    // UI-035: an upload or a move landed: the library may have changed.
    _filesSub ??= Services.of(context).filesControl?.changes
        .listen((_) => _load());
  }

  @override
  void dispose() {
    _sub?.cancel();
    _filesSub?.cancel();
    _search.dispose();
    _first.dispose();
    super.dispose();
  }

  /// Leaves the page (locked, deleted); safe to call twice.
  void _close() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      Navigator.of(context).removeRoute(route);
    }
  }

  Future<void> _load() async {
    final personal = _personal;
    if (personal == null) return;
    final id = _library.id;
    try {
      final libraries = await personal.libraries();
      final current = libraries.where((l) => l.id == id).firstOrNull;
      if (current == null || current.locked) {
        // Deleted, or locked meanwhile (background, profile change).
        _close();
        return;
      }
      final all = _filter.isEmpty;
      final videos = await personal.videos(id, filter: _filter, sort: _sort);
      final resume = await personal.continueWatching(id);
      final categories = await personal.categories(id);
      final tags = await personal.tags(id);
      if (!mounted) return;
      setState(() {
        _library = current;
        if (all && (_videos == null || _bare != videos.isEmpty)) {
          _toFirst = true;
        }
        _videos = videos;
        if (all) _bare = videos.isEmpty;
        _continue = resume;
        _categories = categories;
        _tags = tags;
      });
    } on PersonalLocked {
      _close();
    }
  }

  /// UI-032: the preview frame of [v]; refused once the library locks.
  Future<Uint8List?> _frame(PersonalVideo v) async {
    final personal = _personal;
    if (personal == null) return null;
    return personal.frame(_library.id, v);
  }

  void _setFilter(PersonalFilter f) {
    setState(() => _filter = f);
    _load();
  }

  List<T> _toggle<T>(List<T> list, T v) =>
      list.contains(v) ? ([...list]..remove(v)) : [...list, v];

  Future<void> _play(PersonalVideo v) async {
    final personal = _personal!;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final guest = Services.read(context).watchesAsGuest;
    final playing = OutsideVideo(context);
    final uris = await personal.playUris(_library.id, v).onError((
      Object e,
      st,
    ) {
      playing.ended(played: false);
      return Error.throwWithStackTrace(e, st);
    });
    if (!mounted) return playing.ended(played: false);
    if (uris.isEmpty) {
      messenger?.showSnackBar(SnackBar(content: Text(l.personalCannotPlay)));
      return playing.ended(played: false);
    }
    final id = _library.id;
    await playOutsideLibrary(
      context,
      PlayRequest(
        uri: uris.first,
        title: v.title,
        durationMs: v.durationMs,
        startPositionMs: personalResumeMs(v),
        // BUG-267: the lock screen shows it before the player is gone, and
        // the media panel of a computer shows it to anyone.
        outsideName: _library.lock == PersonalLock.none ? null : kAppName,
      ),
      // UI-033: the position stays in this library — no shared
      // "Continue", no Watch Next, no sync.
      onProgress: (pos, dur) => guest
          ? null
          : unawaited(
              personal
                  .saveProgress(id, v, pos, dur)
                  .then<void>(
                    (_) {},
                    // Locked meanwhile (the app went to the background).
                    onError: (Object _) {},
                  ),
            ),
      // PLAY-APL-014: the window of iOS would show the video over the home
      // screen after its library has locked.
      pip:
          _library.lock != PersonalLock.none &&
              defaultTargetPlatform == TargetPlatform.iOS
          ? SystemPip(enabled: false, overApp: false)
          : null,
      route: (builder) => _PersonalVideoRoute(
        libraryId: id,
        fullscreenDialog: true,
        builder: builder,
      ),
      video: playing,
    );
    // The row and the tiles show where it was left.
    unawaited(_load());
  }

  Future<void> _menu(String action) async {
    final personal = _personal!;
    final l = context.l10n;
    // BUG-297: closing it is anyone's, changing it is the parent's.
    if (action != 'lock' &&
        (!await askGrownUp(context, why: l.personalParentPin) || !mounted)) {
      return;
    }
    switch (action) {
      case 'lock':
        await personal.lockLibrary(_library.id);
        _close();
      case 'folder':
        await showAddPersonalFolderDialog(context, personal, _library);
      case 'rename':
        final name = await _askText(
          context,
          title: l.personalRename,
          label: l.personalName,
          initial: l.placeName(_library.name),
        );
        if (name != null && name.trim().isNotEmpty) {
          await personal.renameLibrary(_library.id, name.trim());
        }
      case 'lock-change':
        final choice = await showKForm<(String, PersonalLock, String?)>(
          context: context,
          maxWidth: 460,
          builder: (_) => const _LockDialog(askName: false),
        );
        if (choice == null || !mounted) return;
        var (_, lock, secret) = choice;
        if (lock == PersonalLock.pin) {
          secret = await showNewPinDialog(context, title: l.personalLockPin);
          if (secret == null) return;
        }
        await personal.setLock(_library.id, lock, secret: secret);
      case 'delete':
        final ok = await confirmDestructive(
          context,
          title: l.personalDelete,
          message: l.personalDeleteConfirm(l.placeName(_library.name)),
          confirmLabel: l.personalDelete,
          confirmKey: const ValueKey('personal-delete-ok'),
        );
        if (ok) {
          await personal.deleteLibrary(_library.id);
          _close();
        }
    }
  }

  /// The order of the videos, one of a few.
  Future<void> _chooseSort(BuildContext at) async {
    final l = context.l10n;
    final sort = await showLongPressMenu<PersonalSort>(
      context,
      label: l.personalSort,
      anchor: globalBoxOf(at),
      sectionTitles: [l.personalSort],
      sections: [
        [
          for (final s in PersonalSort.values)
            LongPressMenuAction(
              value: s,
              key: ValueKey('personal-sort-${s.name}'),
              icon: Icons.check_rounded,
              label: _sortLabel(l, s),
              selected: s == _sort,
            ),
        ],
      ],
    );
    if (sort == null || !mounted) return;
    setState(() => _sort = sort);
    unawaited(_load());
  }

  /// What can be done with the library itself.
  Future<void> _more(BuildContext at) async {
    final l = context.l10n;
    LongPressMenuAction<String> entry(
      Key key,
      String value,
      IconData icon,
      String label, {
      bool destructive = false,
    }) => LongPressMenuAction(
      value: value,
      key: key,
      icon: icon,
      label: label,
      destructive: destructive,
    );
    final action = await showLongPressMenu<String>(
      context,
      label: l.placeName(_library.name),
      anchor: globalBoxOf(at),
      sections: [
        [
          entry(
            const ValueKey('personal-menu-folder'),
            'folder',
            Icons.create_new_folder_outlined,
            l.personalAddFolder,
          ),
          if (Services.read(context).filesControl != null)
            entry(
              const ValueKey('personal-files'),
              'files',
              Icons.folder_open_outlined,
              l.filesTitle,
            ),
          entry(
            const ValueKey('personal-menu-rename'),
            'rename',
            Icons.edit_outlined,
            l.personalRename,
          ),
          entry(
            const ValueKey('personal-menu-lock'),
            'lock-change',
            Icons.lock_reset_rounded,
            l.personalChangeLock,
          ),
        ],
        [
          entry(
            const ValueKey('personal-menu-delete'),
            'delete',
            Icons.delete_outline_rounded,
            l.personalDelete,
            destructive: true,
          ),
        ],
      ],
    );
    if (action == null || !mounted) return;
    if (action == 'files') {
      // The menu goes first: a page that opens under a closing one had no
      // place yet in the accessibility tree, and the app fell there.
      await Future<void>.delayed(const Duration(milliseconds: 240));
      if (!mounted) return;
      return openPersonalFiles(context, _library);
    }
    await _menu(action);
  }

  PersonalFilter _filterWith({
    List<int>? categories,
    List<String>? tags,
    List<int>? ratings,
    String? text,
  }) => PersonalFilter(
    categories: categories ?? _filter.categories,
    tags: tags ?? _filter.tags,
    ratings: ratings ?? _filter.ratings,
    text: text ?? _filter.text,
  );

  /// The stars are one control: a chip that opens the answers.
  Future<void> _chooseStars() async {
    await showKForm<void>(
      context: context,
      maxWidth: 400,
      builder: (context) => StatefulBuilder(
        builder: (context, redraw) {
          final l = context.l10n;
          return FormWindow(
            title: l.personalRating,
            padded: false,
            cancelLabel: l.networkClose,
            children: [
              for (final s in const [5, 4, 3, 2, 1, 0])
                ThingRow(
                  key: ValueKey('personal-stars-$s'),
                  autofocus: s == 5,
                  semanticLabel: s == 0
                      ? l.personalUnrated
                      : l.personalStars(s),
                  title: s == 0 ? l.personalUnrated : '★' * s,
                  toggled: _filter.ratings.contains(s),
                  trailing: RowTick(on: _filter.ratings.contains(s)),
                  onTap: () {
                    _setFilter(
                      _filterWith(ratings: _toggle(_filter.ratings, s)),
                    );
                    redraw(() {});
                  },
                ),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _chips(AppLocalizations l) {
    final f = _filter;
    final stars = [...f.ratings]..sort((a, b) => b - a);
    return [
      FilterPill(
        key: const ValueKey('personal-stars'),
        icon: Icons.star_rounded,
        label: stars.isEmpty
            ? l.personalRating
            : stars.map((s) => s == 0 ? l.personalUnrated : '$s').join(', '),
        // BUG-460: beside the star icon a bare «5» is clear, read aloud it
        // is not.
        semanticLabel: stars.isEmpty
            ? null
            : '${l.personalRating}: '
                  '${stars.map((s) => s == 0 ? l.personalUnrated : l.personalStars(s)).join(', ')}',
        selected: stars.isNotEmpty,
        onTap: _chooseStars,
      ),
      for (final c in _categories)
        FilterPill(
          key: ValueKey('personal-category-${c.id}'),
          label: c.name,
          selected: f.categories.contains(int.parse(c.id)),
          onTap: () => _setFilter(
            _filterWith(categories: _toggle(f.categories, int.parse(c.id))),
          ),
        ),
      for (final t in _tags)
        FilterPill(
          key: ValueKey('personal-tag-${t.name}'),
          label: '#${t.name}',
          selected: f.tags.contains(t.name),
          onTap: () => _setFilter(_filterWith(tags: _toggle(f.tags, t.name))),
        ),
    ];
  }

  Widget _tile(PersonalVideo v, {String? prefix, bool first = false}) =>
      _VideoTile(
        video: v,
        frame: () => _frame(v),
        keyPrefix: prefix ?? 'personal-video',
        loose: prefix != null,
        autofocus: first,
        focusNode: first ? _first : null,
        onPlay: () => _play(v),
        onMore: () => _videoSheet(v),
      );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final videos = _videos;
    // Rebuilt as well when a window over the page closes.
    ModalRoute.isCurrentOf(context);
    if (_toFirst && d.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusFirst());
    }
    final f = _filter;
    final files = Services.of(context).filesControl;
    final compact = d.isCompact(context);
    // Frames edge to edge with a thin gap, as on a contact sheet.
    final edge = compact ? 0.0 : d.pageInsets.left;
    final sheet = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: compact ? 220 : (d.isTv ? 300 : 320),
      mainAxisSpacing: d.isTv ? 14 : 3,
      crossAxisSpacing: d.isTv ? 14 : 3,
      childAspectRatio: compact ? 4 / 3 : 16 / 10,
    );
    final List<Widget> content;
    if (videos == null) {
      content = [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: edge),
          sliver: WaitingSliver(
            label: l.commonLoading,
            child: GridView.builder(
              primary: false,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: sheet,
              itemBuilder: (_, _) => WaitingShape(radius: d.isTv ? null : 0),
            ),
          ),
        ),
      ];
    } else if (videos.isEmpty) {
      content = [
        SliverToBoxAdapter(
          child: WorkEmpty(
            icon: f.isEmpty
                ? Icons.videocam_outlined
                : Icons.filter_alt_off_outlined,
            title: f.isEmpty ? l.personalEmptyLibrary : l.personalNoMatches,
            action: f.isEmpty
                ? KButton(
                    lens: files == null,
                    autofocus: d.isTv,
                    focusNode: _first,
                    onPressed: () => _menu('folder'),
                    icon: Icons.create_new_folder_outlined,
                    label: l.personalAddFolder,
                  )
                : null,
          ),
        ),
      ];
    } else {
      final resume = f.isEmpty ? _continue : const <PersonalVideo>[];
      final width = d.isTv ? 280.0 : (compact ? 236.0 : 264.0);
      // By the time they came they are a line of time, month by month; in
      // another order there are no months.
      final months = <(String?, List<PersonalVideo>)>[];
      if (_sort == PersonalSort.added) {
        for (final v in videos) {
          final month = monthName(context, v.addedAt);
          if (months.isEmpty || months.last.$1 != month) {
            months.add((month, []));
          }
          months.last.$2.add(v);
        }
        // One month says nothing, and months of one video each would leave
        // the sheet full of holes.
        if (months.length == 1 || videos.length < months.length * 3) {
          months
            ..clear()
            ..add((null, videos));
        }
      } else {
        months.add((null, videos));
      }
      // The light of the focus does not touch the words over it.
      final air = d.isTv ? 18.0 : 10.0;
      content = [
        // UI-033: «Продолжить» of this library, above its videos.
        if (resume.isNotEmpty)
          SliverToBoxAdapter(
            child: Column(
              key: const ValueKey('personal-continue'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    d.pageInsets.left,
                    16,
                    d.pageInsets.right,
                    air,
                  ),
                  child: Text(
                    l.personalContinue,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                SizedBox(
                  height: width * 9 / 16,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    padding: d.pageSides,
                    itemCount: resume.length,
                    separatorBuilder: (_, _) => SizedBox(width: d.gap),
                    itemBuilder: (_, i) => SizedBox(
                      width: width,
                      child: _tile(
                        resume[i],
                        prefix: 'personal-continue',
                        first: d.isTv && i == 0,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    d.pageInsets.left,
                    26,
                    d.pageInsets.right,
                    air,
                  ),
                  child: Text(
                    l.personalAllVideos,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          ),
        for (final (i, (month, part)) in months.indexed) ...[
          if (month != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  i == 0 ? 4 : 22,
                  d.pageInsets.right,
                  air,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    month,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: edge),
            sliver: SliverGrid.builder(
              key: i == 0 ? const ValueKey('personal-videos') : null,
              gridDelegate: sheet,
              itemCount: part.length,
              itemBuilder: (_, j) => _tile(
                part[j],
                first: d.isTv && resume.isEmpty && i == 0 && j == 0,
              ),
            ),
          ),
        ],
      ];
    }
    Widget anchored(Widget Function(BuildContext at) build) =>
        Builder(builder: build);
    final side = d.pageSides;
    return PersonalSecureScope(
      child: Scaffold(
        key: ValueKey('personal-library-page-${_library.id}'),
        body: SafeArea(
          // UI-080: the sides are in pageInsets.
          left: false,
          right: false,
          bottom: false,
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  d.pageInsets.left,
                  d.isTv ? d.pageInsets.top : 8,
                  d.pageInsets.right,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      if (!d.isTv)
                        Transform.translate(
                          offset: const Offset(-10, 0),
                          child: RowButton(
                            icon: paBackIcon,
                            label: l.commonBack,
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                        ),
                      Expanded(
                        child: compact
                            ? const SizedBox.shrink()
                            : Semantics(
                                header: true,
                                child: Text(
                                  l.placeName(_library.name),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineLarge,
                                ),
                              ),
                      ),
                      if (!_bare)
                        anchored(
                          (at) => RowButton(
                            key: const ValueKey('personal-sort'),
                            icon: Icons.swap_vert_rounded,
                            label: l.personalSort,
                            onPressed: () => _chooseSort(at),
                          ),
                        ),
                      if (_library.lock != PersonalLock.none)
                        RowButton(
                          key: const ValueKey('personal-lock-now'),
                          icon: Icons.lock_outline_rounded,
                          label: l.personalLockNow,
                          onPressed: () => _menu('lock'),
                        ),
                      anchored(
                        (at) => RowButton(
                          key: const ValueKey('personal-menu'),
                          icon: Icons.more_horiz_rounded,
                          label: l.commonMore,
                          onPressed: () => _more(at),
                        ),
                      ),
                      if (files != null && !compact) ...[
                        const SizedBox(width: 12),
                        KButton(
                          key: const ValueKey('personal-upload'),
                          icon: Icons.upload_rounded,
                          label: l.filesUpload,
                          onPressed: _choosing ? null : _upload,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (compact)
                SliverPadding(
                  padding: side.copyWith(top: 6, bottom: 12),
                  sliver: SliverToBoxAdapter(
                    child: Semantics(
                      header: true,
                      child: WholeWords(
                        l.placeName(_library.name),
                        style: Theme.of(context).textTheme.headlineLarge,
                      ),
                    ),
                  ),
                ),
              if (!_bare) ...[
                SliverPadding(
                  padding: side.copyWith(top: compact ? 0 : 14),
                  sliver: SliverToBoxAdapter(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: NamedField(
                          name: l.personalSearch,
                          controller: _search,
                          child: TextField(
                            autocorrect: false,
                            key: const ValueKey('personal-search'),
                            controller: _search,
                            decoration: searchDecoration(
                              prefixIcon: const Icon(Icons.search_rounded),
                              hintText: l.personalSearch,
                              isDense: true,
                            ),
                            onChanged: (t) => _setFilter(_filterWith(text: t)),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: SingleChildScrollView(
                    key: const ValueKey('personal-filters'),
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    padding: side.copyWith(top: 12, bottom: 14),
                    child: Row(spacing: 8, children: _chips(l)),
                  ),
                ),
              ],
              ...content,
              SliverToBoxAdapter(
                child: SizedBox(height: d.bottomOf(context) + 110),
              ),
            ],
          ),
        ),
        extendBody: true,
        bottomNavigationBar: AboveTabBar(
          child: files == null
              ? null
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // One thumb away; on a wide page it stands in the header.
                    // BUG-224: gone while its window is open.
                    if (compact && !_choosing)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: KButton(
                          key: const ValueKey('personal-upload'),
                          lens: true,
                          icon: Icons.upload_rounded,
                          label: l.filesUpload,
                          onPressed: _upload,
                        ),
                      ),
                    UploadsPanel(controller: files),
                  ],
                ),
        ),
      ),
    );
  }

  /// UI-035: gallery or files (any file on desktop) into this library;
  /// UI-039: on a phone or a tablet also from a computer's browser.
  Future<void> _upload() async {
    final l = context.l10n;
    // The white button would shine through the glass of the sheet.
    setState(() => _choosing = true);
    final from = FormFactorScope.of(context) == FormFactor.desktop
        ? 'files'
        : await showKForm<String>(
            context: context,
            maxWidth: 440,
            builder: (c) => FormWindow(
              title: l.filesUpload,
              padded: false,
              children: [
                ThingRow(
                  key: const ValueKey('personal-upload-gallery'),
                  picture: const ThingPicture(
                    icon: Icons.photo_library_outlined,
                  ),
                  title: l.filesFromGallery,
                  onTap: () => Navigator.pop(c, 'gallery'),
                ),
                ThingRow(
                  key: const ValueKey('personal-upload-files'),
                  picture: const ThingPicture(icon: Icons.folder_open_outlined),
                  title: l.filesFromFiles,
                  onTap: () => Navigator.pop(c, 'files'),
                ),
                ThingRow(
                  key: const ValueKey('personal-upload-web'),
                  picture: const ThingPicture(icon: Icons.computer_rounded),
                  title: l.webUploadMenu,
                  detail: l.webUploadMenuHint,
                  onTap: () => Navigator.pop(c, 'web'),
                ),
              ],
            ),
          );
    if (!mounted) return;
    setState(() => _choosing = false);
    if (from == null) return;
    if (from == 'web') {
      await openWebUpload(context, _library);
      return;
    }
    await pickAndUploadToLibrary(context, _library, media: from == 'gallery');
  }

  /// BUG-267: the sheet names the video, so it closes with the library.
  Future<String?> _videoActions({required WidgetBuilder builder}) {
    final id = _library.id;
    return showKForm<String>(
      context: context,
      maxWidth: 440,
      builder: (c) => PersonalLockGuard(libraryId: id, child: builder(c)),
    );
  }

  Future<void> _videoSheet(PersonalVideo v) async {
    final personal = _personal!;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final labelId = v.labelId;
    final action = await _videoActions(
      builder: (c) {
        Widget row(
          Key key,
          IconData icon,
          String title,
          String action, [
          String? detail,
        ]) => ThingRow(
          key: key,
          picture: ThingPicture(icon: icon, size: 40),
          title: title,
          detail: detail,
          onTap: () => Navigator.pop(c, action),
        );
        return FormWindow(
          title: v.title,
          padded: false,
          children: [
            row(
              const ValueKey('personal-video-play'),
              Icons.play_arrow_rounded,
              l.commonPlay,
              'play',
            ),
            if (labelId != null) ...[
              _StarsControl(
                stars: v.stars ?? 0,
                // The same star again takes the rating away.
                onRate: (s) => Navigator.pop(c, 'rate:${s == v.stars ? 0 : s}'),
              ),
              row(
                const ValueKey('personal-video-tags'),
                Icons.sell_outlined,
                l.personalTags,
                'tags',
                v.tags.isEmpty ? null : v.tags.map((t) => '#$t').join('  '),
              ),
              row(
                const ValueKey('personal-video-categories'),
                Icons.category_outlined,
                l.personalCategories,
                'categories',
              ),
            ],
            if (v.progress != null)
              row(
                const ValueKey('personal-video-clear-progress'),
                Icons.restart_alt_rounded,
                l.personalClearProgress,
                'clear-progress',
              ),
            if (v.moved)
              row(
                const ValueKey('personal-video-move-back'),
                Icons.undo_rounded,
                l.personalMoveBack,
                'back',
              ),
          ],
        );
      },
    );
    if (action == null || !mounted) return;
    final id = _library.id;
    if (action == 'play') return _play(v);
    if (action == 'clear-progress') return personal.clearProgress(id, v);
    if (action.startsWith('rate:') && labelId != null) {
      final s = int.parse(action.substring(5));
      return personal.setRating(id, labelId, s == 0 ? null : s);
    }
    if (action == 'tags' && labelId != null) {
      final text = await _askText(
        context,
        title: l.personalTags,
        label: l.personalTagsHint,
        initial: v.tags.join(', '),
        libraryId: id,
      );
      if (text == null) return;
      final tags = [
        for (final t in text.split(','))
          if (t.trim().isNotEmpty) t.trim(),
      ];
      return personal.setTags(id, labelId, tags);
    }
    if (action == 'categories' && labelId != null) {
      if (!mounted) return;
      return showKForm<void>(
        context: context,
        maxWidth: 440,
        builder: (_) => PersonalLockGuard(
          libraryId: id,
          child: _CategoriesDialog(personal: personal, libraryId: id, video: v),
        ),
      );
    }
    if (action == 'back') {
      await personal.moveToMain(id, v.fileId);
      messenger?.showSnackBar(SnackBar(content: Text(l.personalMovedBack)));
    }
  }
}

/// The player over a personal library: it closes with the library (BUG-267).
class _PersonalVideoRoute extends MaterialPageRoute<void> {
  _PersonalVideoRoute({
    required this.libraryId,
    required super.builder,
    super.fullscreenDialog,
  });

  final int libraryId;

  @override
  Widget buildContent(BuildContext context) => PersonalLockGuard(
    libraryId: libraryId,
    // A computer plays on in a hidden window, and no frame comes there to
    // take the player away.
    onLocked: () => SystemMediaSession.instance.send(MediaSessionCommand.pause),
    child: super.buildContent(context),
  );
}

/// Where the player starts [v]: where it was left, unless it was watched
/// to the end (UI-033).
int personalResumeMs(PersonalVideo v) {
  final p = v.progress;
  if (p == null || p.watched) return 0;
  final f = p.fraction;
  if (f != null && f > 0.95) return 0;
  return p.positionMs;
}

String _sortLabel(AppLocalizations l, PersonalSort s) => switch (s) {
  PersonalSort.added => l.personalSortAdded,
  PersonalSort.title => l.personalSortTitle,
  PersonalSort.rating => l.personalSortRating,
  PersonalSort.duration => l.personalSortDuration,
  PersonalSort.size => l.personalSortSize,
};

/// The rating as one control: five stars in one line.
class _StarsControl extends StatelessWidget {
  const _StarsControl({required this.stars, required this.onRate});

  final int stars;
  final ValueChanged<int> onRate;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          const ThingPicture(icon: Icons.star_outline_rounded, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Row(
                children: [
                  for (var s = 1; s <= 5; s++)
                    RowButton(
                      key: ValueKey('personal-rate-$s'),
                      icon: s <= stars
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      label: s == stars
                          ? l.personalClearRating
                          : l.personalStars(s),
                      onPressed: () => onRate(s),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A video: its frame, the name and the length on it. What can be done with
/// it is in the menu: a long press, a right click, a held OK, and a button
/// under the pointer.
class _VideoTile extends StatelessWidget {
  const _VideoTile({
    required this.video,
    required this.frame,
    required this.onPlay,
    required this.onMore,
    this.keyPrefix = 'personal-video',
    this.loose = false,
    this.autofocus = false,
    this.focusNode,
  });

  final PersonalVideo video;

  /// UI-032: its preview frame from the core (only while the library is
  /// open); the tint stays until it comes or when there is none.
  final Future<Uint8List?> Function() frame;
  final VoidCallback onPlay;
  final VoidCallback onMore;

  /// Keys of the tile (`<prefix>-<file id>`): the «Продолжить» row shows
  /// the same video as the grid.
  final String keyPrefix;

  /// A card of its own with round corners, not a piece of the sheet.
  final bool loose;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    final id = video.fileId;
    final ms = video.durationMs;
    final stars = video.stars ?? 0;
    final progress = video.progress;
    final radius = loose || d.isTv ? d.cardRadius : 0.0;
    final small = theme.labelMedium?.copyWith(
      color: KColors.onArt,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return KFocusable(
      key: ValueKey('$keyPrefix-$id'),
      autofocus: autofocus,
      focusNode: focusNode,
      onActivate: onPlay,
      onContextMenu: (_) => onMore(),
      radius: radius,
      focusScale: loose || d.isTv ? null : 1,
      semanticLabel: [
        video.title,
        if (ms != null && ms > 0) formatClock(ms),
        if (stars > 0) l.personalStars(stars),
        // BUG-312: and where it was left.
        if (progress != null && progress.watched)
          l.watchedDone
        else if (progress?.fraction case final f? when f >= .005)
          l.watchedPercent((f * 100).round()),
      ].join(', '),
      builder: (context, active) => ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _FrameArt(
              seed: id,
              child: VideoFrameImage(
                key: ValueKey('$keyPrefix-frame-box-$id'),
                load: frame,
                imageKey: ValueKey('$keyPrefix-frame-$id'),
                fallback: const SizedBox.expand(),
              ),
            ),
            // Only as much shade as the words need.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    for (final a in const [.0, .0, .34, .74])
                      KColors.sunken.withValues(alpha: a),
                  ],
                  stops: const [0, .45, .72, 1],
                ),
              ),
            ),
            Positioned(
              left: 10,
              right: 10,
              bottom: 9,
              child: ExcludeSemantics(
                child: Builder(
                  builder: (context) {
                    final name = Text(
                      video.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.titleSmall?.copyWith(color: KColors.onArt),
                    );
                    final facts = [
                      if (stars > 0) ...[
                        Icon(
                          Icons.star_rounded,
                          size: 14,
                          color: KColors.onArt,
                        ),
                        Text('$stars', style: small),
                      ],
                      if (stars > 0 && ms != null && ms > 0)
                        const SizedBox(width: 8),
                      if (ms != null && ms > 0)
                        Text(formatClock(ms), style: small),
                    ];
                    // Large text: the name has the line to itself.
                    if (MediaQuery.textScalerOf(context).scale(10) > 14) {
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          name,
                          Row(children: facts),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(child: name),
                        if (facts.isNotEmpty) const SizedBox(width: 8),
                        ...facts,
                      ],
                    );
                  },
                ),
              ),
            ),
            if (video.moved)
              const Positioned(
                left: 10,
                top: 10,
                child: Icon(
                  Icons.movie_outlined,
                  size: 18,
                  color: KColors.onArt,
                ),
              ),
            // UI-033: where it was left, or watched.
            if (progress != null && progress.watched)
              Positioned(
                left: video.moved ? 36 : 10,
                top: 10,
                child: Icon(
                  Icons.check_circle_rounded,
                  key: ValueKey('$keyPrefix-watched-$id'),
                  size: 18,
                  color: KColors.onArt,
                ),
              )
            else if (progress?.fraction case final f?)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: KProgressBar(
                  key: ValueKey('$keyPrefix-progress-$id'),
                  value: f,
                ),
              ),
            // Not a stop of the remote or the keyboard: they have the menu
            // key.
            if (active && !d.isTv && !d.isPhone)
              Positioned(
                right: 6,
                top: 6,
                child: ExcludeFocus(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: KColors.lens.withValues(alpha: .72),
                    ),
                    child: RowButton(
                      key: ValueKey('$keyPrefix-more-$id'),
                      icon: Icons.more_horiz_rounded,
                      label: l.commonMore,
                      onPressed: onMore,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CategoriesDialog extends StatefulWidget {
  const _CategoriesDialog({
    required this.personal,
    required this.libraryId,
    required this.video,
  });

  final PersonalMedia personal;
  final int libraryId;
  final PersonalVideo video;

  @override
  State<_CategoriesDialog> createState() => _CategoriesDialogState();
}

class _CategoriesDialogState extends State<_CategoriesDialog> {
  List<MediaCategory> _all = const [];
  late final Set<int> _in = {...widget.video.categories};
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final all = await widget.personal.categories(widget.libraryId);
    if (mounted) setState(() => _all = all);
  }

  Future<void> _toggle(int id, bool on) async {
    final label = widget.video.labelId!;
    await widget.personal.setInCategory(widget.libraryId, id, label, on);
    setState(() => on ? _in.add(id) : _in.remove(id));
  }

  Future<void> _add() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final c = await widget.personal.createCategory(widget.libraryId, name);
    _name.clear();
    await _toggle(int.parse(c.id), true);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FormWindow(
      title: l.personalCategories,
      cancelLabel: l.newDeviceSendClose,
      children: [
        for (final c in _all)
          FormOutset(
            child: ThingRow(
              key: ValueKey('personal-in-category-${c.id}'),
              title: c.name,
              toggled: _in.contains(int.parse(c.id)),
              trailing: RowTick(on: _in.contains(int.parse(c.id))),
              onTap: () =>
                  _toggle(int.parse(c.id), !_in.contains(int.parse(c.id))),
            ),
          ),
        const SizedBox(height: 12),
        KField(
          fieldKey: const ValueKey('personal-new-category'),
          label: l.personalNewCategory,
          controller: _name,
          gap: 8,
          onSubmitted: (_) => _add(),
          trailing: RowButton(
            icon: Icons.add_rounded,
            label: l.personalCategoryAdd,
            filled: true,
            onPressed: _add,
          ),
        ),
      ],
    );
  }
}

Future<String?> _askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  // The text is of this personal library: the dialog closes with it.
  int? libraryId,
}) {
  final controller = TextEditingController(text: initial);
  return showKForm<String>(
    context: context,
    maxWidth: 440,
    builder: (c) => PersonalLockGuard.around(
      libraryId,
      FormWindow(
        title: title,
        main: FormAction(
          key: const ValueKey('personal-text-ok'),
          icon: Icons.check_rounded,
          label: context.l10n.commonSave,
          onPressed: () => Navigator.pop(c, controller.text),
        ),
        children: [
          KField(
            fieldKey: const ValueKey('personal-text'),
            label: label,
            controller: controller,
            autofocus: true,
            gap: 4,
            onSubmitted: (t) => Navigator.pop(c, t),
          ),
        ],
      ),
    ),
    // The window still shows it while it goes away.
  ).whenComplete(
    () => Future<void>.delayed(
      const Duration(milliseconds: 400),
      controller.dispose,
    ),
  );
}

/// Adds a folder of one of the sources to [library]: the user browses the
/// source's folders (UI-034) instead of typing a path. Without a source it
/// asks for one first.
Future<void> showAddPersonalFolderDialog(
  BuildContext context,
  PersonalMedia personal,
  PersonalLibrary library,
) async {
  final services = Services.read(context);
  List<ManagedSource> sources() => [
    for (final s in services.managedSources)
      if (int.tryParse(s.id) != null) s,
  ];
  MediaSource? added;
  if (sources().isEmpty) {
    // Nothing to choose from yet: first where the files are (BUG-659). Not
    // scanned before the folder is chosen: a personal one is not looked up
    // on the internet.
    added = await showAddSourceDialog(context, scanAfter: false);
    if (added == null) return;
  }
  try {
    if (!context.mounted || sources().isEmpty) return;
    final result = await showKForm<(int, String)>(
      context: context,
      maxWidth: 520,
      builder: (_) => PersonalFolderPicker(sources: sources()),
    );
    if (result == null) return;
    await personal.addFolder(library.id, result.$1, result.$2);
  } finally {
    if (added != null) unawaited(services.scan(sourceId: added.id));
  }
}

/// Picks a source, then a folder in it, by browsing (UI-034): the source's
/// folders as the file browser reads them (live, else what the library
/// knows). Pops `(source id, folder)`; `''` is the whole source.
class PersonalFolderPicker extends StatefulWidget {
  const PersonalFolderPicker({super.key, required this.sources});

  final List<ManagedSource> sources;

  @override
  State<PersonalFolderPicker> createState() => _PersonalFolderPickerState();
}

class _PersonalFolderPickerState extends State<PersonalFolderPicker> {
  ManagedSource? _source;
  String _dir = '';
  List<BrowseEntry>? _entries;
  Object? _error;
  SourceBrowser? _browser;

  @override
  void initState() {
    super.initState();
    // One source: straight into it.
    if (widget.sources.length == 1) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _open(widget.sources.single, ''),
      );
    }
  }

  Future<void> _open(ManagedSource source, String dir) async {
    if (!mounted) return;
    final services = Services.read(context);
    final browser = _browser ??= SourceBrowser.of(
      services.library,
      services.sourceManager,
    );
    setState(() {
      _source = source;
      _dir = dir;
      _entries = null;
      _error = null;
    });
    try {
      await for (final listing in browser.listings(source, dir)) {
        if (!mounted || _source != source || _dir != dir) return;
        final folders = [
          for (final e in listing.entries)
            if (e.isFolder && !isHiddenName(e.name)) e,
        ]..sort((a, b) => naturalKey(a.name).compareTo(naturalKey(b.name)));
        setState(() {
          _entries = folders;
          // Out of reach is not «no folders inside».
          _error = folders.isEmpty ? listing.liveError : null;
        });
      }
    } catch (e) {
      if (mounted && _source == source && _dir == dir) {
        setState(() => _error = e);
      }
    }
  }

  void _up() {
    final source = _source;
    if (source == null) return;
    if (_dir.isEmpty) {
      if (widget.sources.length > 1) setState(() => _source = null);
      return;
    }
    final i = _dir.lastIndexOf('/');
    unawaited(_open(source, i < 0 ? '' : _dir.substring(0, i)));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final source = _source;
    final entries = _entries;
    Widget row(
      Key key,
      IconData icon,
      String title,
      VoidCallback onTap, {
      String? detail,
    }) => ThingRow(
      key: key,
      picture: ThingPicture(icon: icon, size: 40),
      title: title,
      detail: detail,
      trailing: const RowChevron(),
      onTap: onTap,
    );
    final List<Widget> rows;
    if (source == null) {
      rows = [
        for (final s in widget.sources)
          row(
            ValueKey('personal-folder-source-${s.id}'),
            Icons.storage_rounded,
            l.placeName(s.name),
            () => _open(s, ''),
            detail: sourceTwinPlace(l, s, widget.sources),
          ),
      ];
    } else if (_error != null) {
      rows = [
        WorkNotice(
          icon: Icons.cloud_off_outlined,
          text: l.personalFolderListFailed,
          textKey: const ValueKey('personal-folder-error'),
        ),
      ];
    } else if (entries == null) {
      rows = const [WorkWaiting(rows: 4)];
    } else if (entries.isEmpty) {
      rows = [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            l.personalFolderNoSubfolders,
            style: rowDetailStyle(context),
          ),
        ),
      ];
    } else {
      rows = [
        for (final e in entries)
          row(
            ValueKey('personal-folder-entry-${e.relPath}'),
            Icons.folder_outlined,
            e.name,
            () => _open(source, e.relPath),
          ),
      ];
    }
    final canGoUp =
        source != null && (_dir.isNotEmpty || widget.sources.length > 1);
    return FormWindow(
      key: const ValueKey('personal-folder-picker'),
      place: (source?.id, _dir),
      padded: false,
      title: source == null
          ? l.personalAddFolder
          : (_dir.isEmpty
                ? l.placeName(source.name)
                : '${l.placeName(source.name)} / $_dir'),
      lead: source == null
          ? l.personalFolderPickSource
          : (_dir.isEmpty
                ? l.personalFolderWholeSource
                : l.personalFolderPickHint),
      onUp: canGoUp ? _up : null,
      onBack: canGoUp ? _up : null,
      main: source == null
          ? null
          : FormAction(
              key: const ValueKey('personal-folder-ok'),
              icon: Icons.check_rounded,
              label: l.personalFolderChoose,
              onPressed: () =>
                  Navigator.pop(context, (int.parse(source.id), _dir)),
            ),
      children: rows,
    );
  }
}

// ------------------------------------------------------------- main library

/// Asks which personal library (unlocking it if needed) receives an item
/// or a folder; null if there is none or the user cancelled.
Future<PersonalLibrary?> pickPersonalLibrary(BuildContext context) async {
  final personal = Services.read(context).personal;
  if (personal == null) return null;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final libraries = await personal.libraries();
  if (!context.mounted) return null;
  if (libraries.isEmpty) {
    messenger?.showSnackBar(SnackBar(content: Text(l.personalNoOpenLibrary)));
    return null;
  }
  final target = libraries.length == 1
      ? libraries.single
      : await showKForm<PersonalLibrary>(
          context: context,
          maxWidth: 420,
          builder: (c) => FormWindow(
            title: l.personalChooseLibrary,
            padded: false,
            children: [
              for (final lib in libraries)
                ThingRow(
                  key: ValueKey('personal-target-${lib.id}'),
                  picture: ThingPicture(icon: _lockIcon(lib), size: 40),
                  title: l.placeName(lib.name),
                  onTap: () => Navigator.pop(c, lib),
                ),
            ],
          ),
        );
  if (target == null || !context.mounted) return null;
  if (target.locked && !await unlockPersonalLibrary(context, target)) {
    return null;
  }
  return target;
}

/// «Перенести в личные медиа» for an item of the main library: picks an
/// open library (or unlocks one) and moves the item there.
Future<void> moveItemToPersonal(BuildContext context, LibraryItem item) async {
  final personal = Services.read(context).personal;
  if (personal == null) return;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final target = await pickPersonalLibrary(context);
  if (target == null) return;
  await personal.moveToPersonal(item.id, target.id);
  messenger?.showSnackBar(
    SnackBar(content: Text(l.personalMovedTo(l.placeName(target.name)))),
  );
}

/// «Перенести в Личное» for a folder of a source in its file browser
/// (UI-034, ADR-0099): [folder] relative to the source root, `''` for the
/// whole source. The folder leaves the main library at once; its files are
/// never recognized unless they already were. False if nothing moved.
Future<bool> moveFolderToPersonal(
  BuildContext context,
  String sourceId,
  String folder,
) async {
  final services = Services.read(context);
  final personal = services.personal;
  final id = int.tryParse(sourceId);
  if (personal == null || id == null) return false;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final target = await pickPersonalLibrary(context);
  if (target == null) return false;
  if (folder.isEmpty) {
    // The whole source: marked personal, so it also leaves other devices.
    await personal.setSourceContent(
      id,
      SourceContent.personal,
      libraryId: target.id,
    );
  } else {
    await personal.addFolder(target.id, id, folder);
  }
  messenger?.showSnackBar(
    SnackBar(content: Text(l.personalMovedTo(l.placeName(target.name)))),
  );
  return true;
}

/// «Вернуть в медиатеку» for a folder (or, with `''`, the whole source)
/// of an open personal library: its files return to the main library and
/// the source is scanned so they are recognized.
Future<void> returnFolderToLibrary(
  BuildContext context,
  String sourceId,
  String folder, {
  int? libraryId,
}) async {
  final services = Services.read(context);
  final personal = services.personal;
  final id = int.tryParse(sourceId);
  if (personal == null || id == null) return;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (folder.isEmpty) {
    await personal.setSourceContent(id, SourceContent.video);
  } else if (libraryId != null) {
    await personal.removeFolder(libraryId, id, folder);
  } else {
    return;
  }
  unawaited(services.scan(sourceId: sourceId));
  messenger?.showSnackBar(SnackBar(content: Text(l.personalMovedBack)));
}

// ------------------------------------------------------------------ privacy

/// Locks every personal library when the app leaves the foreground and
/// covers the app while it is not in front, so the app switcher shows no
/// preview of a personal library (UI-025) or of what App Lock hides
/// (BUG-267). Wraps the whole app.
class PersonalPrivacy extends StatefulWidget {
  const PersonalPrivacy({super.key, required this.child});

  final Widget child;

  @override
  State<PersonalPrivacy> createState() => _PersonalPrivacyState();
}

class _PersonalPrivacyState extends State<PersonalPrivacy>
    with WidgetsBindingObserver {
  bool _covered = false;

  /// Whether a personal library is open on screen.
  static final active = ValueNotifier<bool>(false);

  /// What is on screen is not for the app switcher: a personal library, or
  /// anything under App Lock (BUG-267). The second only on iOS: a computer
  /// says `inactive` when another window is clicked, and covering Android's
  /// Recents (FLAG_SECURE) forbids screenshots too.
  bool get _private {
    if (active.value) return true;
    if (defaultTargetPlatform != TargetPlatform.iOS) return false;
    // Also while a film is in the system's window: it shows only the film,
    // and the app behind it is as open as ever (PLAY-APL-014).
    return Services.read(context).profileControl.locksOnLeave;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final personal = Services.read(context).personal;
    switch (state) {
      case AppLifecycleState.resumed:
        if (_covered) setState(() => _covered = false);
      case AppLifecycleState.inactive:
        if (_private && !_covered) setState(() => _covered = true);
      case AppLifecycleState.hidden ||
          AppLifecycleState.paused ||
          AppLifecycleState.detached:
        if (_private && !_covered) setState(() => _covered = true);
        personal?.lockAll();
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    textDirection: TextDirection.ltr,
    children: [
      widget.child,
      if (_covered)
        Positioned.fill(
          child: ColoredBox(
            key: const ValueKey('personal-privacy-cover'),
            color: KColors.bgBase,
            child: Center(
              child: Icon(
                Icons.lock_outline,
                size: 64,
                color: KColors.textTertiary,
              ),
            ),
          ),
        ),
    ],
  );
}

/// A page, a sheet or the player opened from a personal library (BUG-267):
/// goes away when the library locks or is deleted, and stays out of the app
/// switcher until then.
class PersonalLockGuard extends StatefulWidget {
  const PersonalLockGuard({
    super.key,
    required this.libraryId,
    this.onLocked,
    required this.child,
  });

  final int libraryId;

  /// Runs just before the route goes.
  final VoidCallback? onLocked;
  final Widget child;

  /// [child] closes with personal library [libraryId]; null: as it is.
  static Widget around(int? libraryId, Widget child) => libraryId == null
      ? child
      : PersonalLockGuard(libraryId: libraryId, child: child);

  /// The personal library the page of [context] closes with; null: none.
  static int? libraryOf(BuildContext context) =>
      context.findAncestorWidgetOfExactType<PersonalLockGuard>()?.libraryId;

  static final _held = ValueNotifier<int>(0);

  /// Keeps guarded pages while [action] runs: Android's file picker is
  /// another app, so asking for a file locks the libraries, and the page
  /// must still be there to take the answer.
  static Future<T> hold<T>(Future<T> Function() action) async {
    _held.value++;
    try {
      return await action();
    } finally {
      _held.value--;
    }
  }

  @override
  State<PersonalLockGuard> createState() => _PersonalLockGuardState();
}

class _PersonalLockGuardState extends State<PersonalLockGuard> {
  PersonalMedia? _personal;
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    PersonalLockGuard._held.addListener(_check);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final personal = Services.of(context).personal;
    if (identical(personal, _personal)) return;
    _sub?.cancel();
    _personal = personal;
    _sub = personal?.changes.listen((_) => _check());
    _check();
  }

  @override
  void dispose() {
    PersonalLockGuard._held.removeListener(_check);
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    final personal = _personal;
    if (personal == null || PersonalLockGuard._held.value > 0) return;
    final bool open;
    try {
      open = (await personal.libraries()).any(
        (l) => l.id == widget.libraryId && !l.locked,
      );
    } catch (e) {
      debugPrint('Personal lock not read: $e');
      return;
    }
    if (open || !mounted || PersonalLockGuard._held.value > 0) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    widget.onLocked?.call();
    Navigator.of(context).removeRoute(route);
  }

  @override
  Widget build(BuildContext context) =>
      PersonalSecureScope(child: widget.child);
}

/// Marks a personal library as open on screen while [child] is shown, and
/// asks the platform to keep it out of screenshots and the app switcher
/// (Android FLAG_SECURE). Behind another section it is not on screen, and
/// the rest of the app is no secret (BUG-462).
class PersonalSecureScope extends StatefulWidget {
  const PersonalSecureScope({super.key, required this.child});

  final Widget child;

  @override
  State<PersonalSecureScope> createState() => _PersonalSecureScopeState();
}

const _deviceChannel = MethodChannel('app.kinolune/device');

int _secureScopes = 0;

Future<void> _setSecure(bool on) async {
  _PersonalPrivacyState.active.value = on;
  try {
    await _deviceChannel.invokeMethod<void>('secureWindow', on);
  } on MissingPluginException {
    // Not Android, or an older shell: the cover alone.
  } on PlatformException {
    // Same.
  }
}

class _PersonalSecureScopeState extends State<PersonalSecureScope> {
  bool _counted = false;

  void _count(bool on) {
    if (on == _counted) return;
    _counted = on;
    if (on) {
      if (_secureScopes++ == 0) unawaited(_setSecure(true));
    } else {
      if (--_secureScopes == 0) unawaited(_setSecure(false));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _count(SectionActive.of(context));
  }

  @override
  void dispose() {
    _count(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
