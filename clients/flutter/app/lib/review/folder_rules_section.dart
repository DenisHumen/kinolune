// SPDX-License-Identifier: MPL-2.0
//
// META-035: «Тип и нумерация» on the «Исправить распознавание» page. The
// type of the work (фильм / сериал / аниме), the numbering of a series
// («Серия в имени + N = серия сезона S», or a running count) and the
// folder rule its fixes taught (META-017, ADR-0112) with «Забыть правило
// папки». Everything applies to the whole folder, new files too. Kept as
// simple as possible: the numbering is folded into one line and has
// nothing to touch unless the episodes land in the wrong place.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../errors/friendly_errors.dart';
import '../integration/library.dart';
import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/calm_error.dart';
import '../widgets/form_window.dart';
import '../widgets/thing_row.dart';

/// `+ 12`, `− 28`, `+ 0`.
String signedOffset(int n) => n < 0 ? '− ${-n}' : '+ $n';

/// The current numbering in words.
String numberingSummary(AppLocalizations l, FolderRule? r) {
  if (r == null || (!r.absolute && r.season == null && r.offset == 0)) {
    return l.reviewNumberingAsNamed;
  }
  final o = signedOffset(r.offset);
  if (r.absolute) return l.reviewNumberingRuleAbsolute(o);
  final s = r.season;
  return s == null
      ? l.reviewNumberingRuleSameSeason(o)
      : l.reviewNumberingRule(o, s);
}

/// The section; nothing for music, unknown items or a library without
/// folder rules. [onKindChanged] runs after the type changed (the work is
/// looked up anew, the page should close).
class FolderRulesSection extends StatefulWidget {
  const FolderRulesSection({
    super.key,
    required this.inbox,
    required this.itemId,
    this.onKindChanged,
  });

  final ReviewInbox inbox;

  /// The work's item id (`m<work>`, `s<work>`).
  final String itemId;
  final VoidCallback? onKindChanged;

  @override
  State<FolderRulesSection> createState() => _FolderRulesSectionState();
}

class _FolderRulesSectionState extends State<FolderRulesSection> {
  FolderRules? _rules;
  bool _editing = false;
  bool _busy = false;
  String? _error;

  // The numbering being edited.
  final _offset = TextEditingController(text: '0');
  final _season = TextEditingController();
  bool _absolute = false;

  @override
  void initState() {
    super.initState();
    _offset.addListener(_changed);
    _season.addListener(_changed);
    _load();
  }

  @override
  void dispose() {
    _offset.dispose();
    _season.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    FolderRules? r;
    try {
      r = await widget.inbox.folderRules(widget.itemId);
    } catch (_) {
      r = null;
    }
    if (!mounted) return;
    setState(() => _rules = r);
    _reset();
  }

  /// The editor starts on the numbering the work follows now.
  void _reset() {
    final n = _rules?.numbering;
    _offset.text = '${n?.offset ?? 0}';
    _season.text = n?.season?.toString() ?? '';
    setState(() => _absolute = n?.absolute ?? false);
  }

  int get _offsetValue => int.tryParse(_offset.text.trim()) ?? 0;
  int? get _seasonValue => int.tryParse(_season.text.trim());

  bool get _dirty {
    final n = _rules?.numbering;
    return _offsetValue != (n?.offset ?? 0) ||
        _absolute != (n?.absolute ?? false) ||
        (!_absolute && _seasonValue != n?.season);
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    try {
      await action();
      messenger?.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      if (mounted) {
        setState(() => _error = l.reviewFolderFailed(errorTextOf(l, e)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setKind(String kind, String label) async {
    var ok = false;
    await _run(() async {
      await widget.inbox.setKind(widget.itemId, kind);
      ok = true;
    }, context.l10n.reviewKindDone(label));
    if (!mounted || !ok) return;
    final changed = widget.onKindChanged;
    if (changed != null) {
      changed();
    } else {
      await _load();
    }
  }

  Future<void> _apply() async {
    await _run(
      () => widget.inbox.setNumbering(
        widget.itemId,
        season: _absolute ? null : _seasonValue,
        offset: _offsetValue,
        absolute: _absolute,
      ),
      context.l10n.reviewNumberingDone,
    );
    if (!mounted || _error != null) return;
    setState(() => _editing = false);
    await _load();
  }

  Future<void> _forget() async {
    await _run(
      () => widget.inbox.forgetFolderRules(widget.itemId),
      context.l10n.reviewFolderForgotten,
    );
    if (mounted) await _load();
  }

  void _stepOffset(int by) {
    _offset.text = '${(_offsetValue + by).clamp(-10000, 10000)}';
  }

  void _stepSeason(int by) {
    final s = _seasonValue;
    final next = switch ((s, by > 0)) {
      (null, true) => 1,
      (null, false) => null,
      (0, false) => null,
      (final v?, _) => (v + by).clamp(0, 1000),
    };
    _season.text = next?.toString() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    final r = _rules;
    if (r == null) return const SizedBox.shrink();
    final l = context.l10n;
    final theme = Theme.of(context);
    final kinds = [
      ('movie', l.reviewKindMovie),
      ('show', l.reviewKindShow),
      ('anime', l.reviewKindAnime),
    ];
    final series = r.kind != 'movie';
    final kindName = kinds.where((k) => k.$1 == r.kind).firstOrNull?.$2 ?? '';
    // Closed, and the row says how it stands (DSN-054): nothing to touch
    // here unless the episodes land in the wrong place.
    return FocusTraversalGroup(
      child: FormMore(
        key: const ValueKey('folder-rules'),
        rowKey: const ValueKey('folder-rules-open'),
        title: l.reviewFolderSection,
        detail: [
          kindName,
          if (series) numberingSummary(l, r.numbering),
        ].join(' · '),
        children: [
          FormChoices<String>(
            label: l.reviewKindLabel,
            value: r.kind,
            options: {for (final (kind, label) in kinds) kind: label},
            keyOf: (kind) => ValueKey('folder-kind-$kind'),
            onChanged: (kind) {
              if (_busy || kind == r.kind) return;
              _setKind(kind, kinds.firstWhere((k) => k.$1 == kind).$2);
            },
          ),
          if (series) ...[
            Text(l.reviewNumberingLabel, style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            if (!_editing)
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      numberingSummary(l, r.numbering),
                      key: const ValueKey('folder-numbering-summary'),
                      style: theme.textTheme.bodyLarge,
                    ),
                    KButton(
                      key: const ValueKey('folder-numbering-edit'),
                      label: l.reviewNumberingEdit,
                      icon: Icons.tune_rounded,
                      onPressed: _busy
                          ? null
                          : () {
                              _reset();
                              setState(() => _editing = true);
                            },
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: _editor(l, theme),
              ),
          ],
          if (r.rules.isNotEmpty) ...[
            for (final rule in r.rules)
              FormNote(
                key: ValueKey('folder-rule-${rule.id}'),
                rule.folder.isEmpty
                    ? l.reviewFolderRuleSource
                    : l.reviewFolderRule(rule.folder),
                icon: Icons.folder_outlined,
                gap: 8,
              ),
            const SizedBox(height: 4),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: KButton(
                key: const ValueKey('folder-forget'),
                label: l.reviewFolderForget,
                icon: Icons.link_off_rounded,
                onPressed: _busy ? null : _forget,
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: CalmErrorText(
                _error!,
                textKey: const ValueKey('folder-error'),
                style: rowDetailStyle(context),
              ),
            ),
        ],
      ),
    );
  }

  Widget _editor(AppLocalizations l, ThemeData theme) {
    final offset = _offsetValue;
    final season = _seasonValue;
    final inName = offset < 0 ? 1 - offset : 1;
    final example = _absolute
        ? l.reviewNumberingExampleAbsolute(inName, inName + offset)
        : season == null
        ? l.reviewNumberingExampleSameSeason(inName, inName + offset)
        : l.reviewNumberingExample(inName, season, inName + offset);
    return Column(
      key: const ValueKey('folder-numbering-editor'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            _Beside(l.reviewNumberingInName),
            _NumberField(
              fieldKey: const ValueKey('folder-offset'),
              lessKey: const ValueKey('folder-offset-less'),
              moreKey: const ValueKey('folder-offset-more'),
              controller: _offset,
              label: l.reviewNumberingOffsetField,
              signed: true,
              onLess: () => _stepOffset(-1),
              onMore: () => _stepOffset(1),
            ),
            _Beside(
              _absolute
                  ? l.reviewNumberingIsAbsolute
                  : l.reviewNumberingIsSeason,
            ),
            if (!_absolute)
              _NumberField(
                fieldKey: const ValueKey('folder-season'),
                lessKey: const ValueKey('folder-season-less'),
                moreKey: const ValueKey('folder-season-more'),
                controller: _season,
                label: l.reviewNumberingSeasonField,
                hint: l.reviewNumberingSeasonHint,
                onLess: () => _stepSeason(-1),
                onMore: () => _stepSeason(1),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          example,
          key: const ValueKey('folder-numbering-example'),
          style: rowDetailStyle(context)?.copyWith(color: KColors.textPrimary),
        ),
        const SizedBox(height: 6),
        FormSwitch(
          key: const ValueKey('folder-absolute'),
          title: l.reviewNumberingAbsolute,
          detail: l.reviewNumberingAbsoluteHint,
          value: _absolute,
          onChanged: (v) => setState(() => _absolute = v),
        ),
        const SizedBox(height: 6),
        Text(l.reviewNumberingHint, style: rowDetailStyle(context)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            Opacity(
              opacity: _busy || !_dirty ? .4 : 1,
              child: KButton(
                key: const ValueKey('folder-numbering-apply'),
                label: l.reviewNumberingApply,
                icon: Icons.check_rounded,
                onPressed: _busy || !_dirty ? null : _apply,
              ),
            ),
            KButton(
              key: const ValueKey('folder-numbering-cancel'),
              label: l.commonCancel,
              onPressed: _busy
                  ? null
                  : () {
                      _reset();
                      setState(() => _editing = false);
                    },
            ),
          ],
        ),
      ],
    );
  }
}

/// A short number field between «−» and «+». On a TV remote the buttons
/// do the work; up and down leave the field (no focus trap), left and
/// right still move the cursor.
class _NumberField extends StatelessWidget {
  const _NumberField({
    required this.fieldKey,
    required this.lessKey,
    required this.moreKey,
    required this.controller,
    required this.label,
    required this.onLess,
    required this.onMore,
    this.hint,
    this.signed = false,
  });

  /// Key of the field.
  final Key fieldKey;

  /// Keys of the «−» and «+» buttons.
  final Key lessKey;
  final Key moreKey;
  final TextEditingController controller;
  final String label;
  final String? hint;
  final bool signed;
  final VoidCallback onLess;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        ExcludeSemantics(child: Text(label, style: rowDetailStyle(context))),
        const SizedBox(height: 4),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            RowButton(
              key: lessKey,
              icon: Icons.remove_rounded,
              label: '${l.reviewNumberingLess}: $label',
              filled: true,
              onPressed: onLess,
            ),
            const SizedBox(width: 6),
            SizedBox(
              // Room for «as in the name».
              width: hint == null ? 84 : 132,
              child: Shortcuts(
                shortcuts: const {
                  SingleActivator(
                    LogicalKeyboardKey.arrowUp,
                  ): DirectionalFocusIntent(
                    TraversalDirection.up,
                    ignoreTextFields: false,
                  ),
                  SingleActivator(
                    LogicalKeyboardKey.arrowDown,
                  ): DirectionalFocusIntent(
                    TraversalDirection.down,
                    ignoreTextFields: false,
                  ),
                },
                child: Semantics(
                  label: label,
                  child: TextField(
                    key: fieldKey,
                    controller: controller,
                    textAlign: TextAlign.center,
                    keyboardType: TextInputType.numberWithOptions(
                      signed: signed,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(signed ? r'^-?\d{0,5}' : r'^\d{0,4}'),
                      ),
                    ],
                    decoration: InputDecoration(hintText: hint, isDense: true),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            RowButton(
              key: moreKey,
              icon: Icons.add_rounded,
              label: '${l.reviewNumberingMore}: $label',
              filled: true,
              onPressed: onMore,
            ),
          ],
        ),
      ],
    );
  }
}

/// Words of the sentence, on the line of the fields and not of their names.
class _Beside extends StatelessWidget {
  const _Beside(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Center(
      widthFactor: 1,
      heightFactor: 1,
      child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
    ),
  );
}
