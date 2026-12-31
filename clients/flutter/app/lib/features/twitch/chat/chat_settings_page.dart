// SPDX-License-Identifier: MPL-2.0
//
// Chat settings of the active profile (TWI-024): hide bots, highlight my
// name, highlight words, blocked users, word filter (plain or regex; hide
// or mask). Every change is saved at once through [onChanged].

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../platform/form_factor.dart';
import '../../../l10n/l10n.dart';
import '../../../theme/kinolune_theme.dart';
import 'chat_settings.dart';
import '../../../screens/twitch/stream_parts.dart';
import '../../../widgets/glass_pill.dart' show FilterPill;
import '../../../widgets/k_panel.dart';
import '../../../widgets/named_field.dart';
import '../../../widgets/thing_row.dart';
import '../../../widgets/undo_snack.dart';
import '../../../widgets/settings_tiles.dart';

/// Checks a rule; returns why it is invalid or null. The app passes the
/// core's check (the same regex engine that filters the chat).
typedef ChatRuleCheck = String? Function(ChatWordRule rule);

class TwitchChatSettingsPage extends StatefulWidget {
  const TwitchChatSettingsPage({
    super.key,
    required this.settings,
    required this.onChanged,
    this.checkRule,
    this.skippedRules = 0,
    this.onHistory,
  });

  final ChatSettings settings;
  final ValueChanged<ChatSettings> onChanged;
  final ChatRuleCheck? checkRule;

  /// Rules the running chat skipped as invalid.
  final int skippedRules;

  /// Opens the settings of the chat history (TWI-053); null: none.
  final VoidCallback? onHistory;

  @override
  State<TwitchChatSettingsPage> createState() => _TwitchChatSettingsPageState();
}

class _TwitchChatSettingsPageState extends State<TwitchChatSettingsPage> {
  late ChatSettings _s = widget.settings;

  void _set(ChatSettings s) {
    setState(() => _s = s);
    widget.onChanged(s);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamPage(
      title: l.twitchChatSettings,
      measure: 760,
      children: [
        if (widget.skippedRules > 0)
          StreamNote(
            icon: Icons.warning_amber_rounded,
            text: l.twitchChatSkippedRules(widget.skippedRules),
            bottom: 20,
          ),
        _Group(
          title: l.twitchChatUxView,
          children: [
            SettingsSwitchTile(
              key: const ValueKey('chat-hide-bots'),
              icon: Icons.smart_toy_outlined,
              title: l.twitchChatHideBots,
              subtitle: l.twitchChatHideBotsHint,
              value: _s.hideBots,
              onChanged: (v) => _set(_s.copyWith(hideBots: v)),
            ),
            SettingsSwitchTile(
              key: const ValueKey('chat-highlight-own'),
              icon: Icons.alternate_email_rounded,
              title: l.twitchChatHighlightOwn,
              value: _s.highlightOwnName,
              onChanged: (v) => _set(_s.copyWith(highlightOwnName: v)),
            ),
            SettingsSwitchTile(
              key: const ValueKey('chat-show-timestamps'),
              icon: Icons.schedule_rounded,
              title: l.twitchChatUxShowTimestamps,
              value: _s.showTimestamps,
              onChanged: (v) => _set(_s.copyWith(showTimestamps: v)),
            ),
            if (FormFactorScope.of(context) != FormFactor.phone)
              SettingsSwitchTile(
                key: const ValueKey('chat-pause-on-hover'),
                icon: Icons.pause_circle_outline_rounded,
                title: l.twitchChatUxPauseOnHover,
                subtitle: l.twitchChatUxPauseOnHoverHint,
                value: _s.pauseOnHover,
                onChanged: (v) => _set(_s.copyWith(pauseOnHover: v)),
              ),
            if (widget.onHistory case final open?)
              SettingsTile(
                key: const ValueKey('chat-history'),
                icon: Icons.history_rounded,
                title: l.twitchHistorySettings,
                subtitle: l.twitchHistorySettingsHint,
                subtitleLines: 2,
                onTap: open,
              ),
            SettingsSwitchTile(
              key: const ValueKey('chat-third-party-emotes'),
              icon: Icons.emoji_emotions_outlined,
              title: l.twitchChatThirdPartyEmotes,
              subtitle: l.twitchChatThirdPartyEmotesHint,
              value: _s.thirdPartyEmotes,
              onChanged: (v) => _set(_s.copyWith(thirdPartyEmotes: v)),
            ),
          ],
        ),
        _StringList(
          key: const ValueKey('chat-keywords'),
          title: l.twitchChatKeywords,
          empty: l.twitchChatKeywordsHint,
          hint: l.twitchChatWordHint,
          items: _s.highlightKeywords,
          onChanged: (v) => _set(_s.copyWith(highlightKeywords: v)),
        ),
        _WordRules(
          rules: _s.words,
          check: widget.checkRule,
          onChanged: (v) => _set(_s.copyWith(words: v)),
        ),
        _StringList(
          key: const ValueKey('chat-blocked'),
          title: l.twitchChatBlocked,
          empty: l.twitchChatBlockedHint,
          hint: l.twitchChatLoginHint,
          items: _s.blocked,
          normalise: chatLoginKey,
          onChanged: (v) => _set(_s.copyWith(blocked: v)),
        ),
        if (_s.hideBots)
          _StringList(
            key: const ValueKey('chat-extra-bots'),
            title: l.twitchChatExtraBots,
            empty: l.twitchChatExtraBotsHint,
            hint: l.twitchChatLoginHint,
            items: _s.extraBots,
            normalise: chatLoginKey,
            onChanged: (v) => _set(_s.copyWith(extraBots: v)),
          ),
      ],
    );
  }
}

/// A named group of the page: its title on the page, its rows on one matte
/// panel; [note] is what it is for.
class _Group extends StatelessWidget {
  const _Group({
    super.key,
    required this.title,
    this.note,
    required this.children,
  });
  final String title;
  final String? note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        d.pageInsets.left,
        0,
        d.pageInsets.right,
        d.isTv ? 20 : 28,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text(title, style: theme.titleLarge)),
          if (note case final n?) ...[
            const SizedBox(height: 4),
            Text(
              n,
              style: theme.bodyMedium?.copyWith(color: KColors.textSecondary),
            ),
          ],
          SizedBox(height: d.isTv ? 8 : 12),
          KPanel(
            borderRadius: BorderRadius.circular(d.panelRadius),
            padding: const EdgeInsets.all(6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

/// The words of a list as chips (a press takes one away, with «Undo») and the
/// field for the next one.
class _Words extends StatelessWidget {
  const _Words({required this.chips, required this.field});

  final List<Widget> chips;
  final Widget field;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (chips.isNotEmpty) ...[
          Wrap(spacing: 8, runSpacing: 8, children: chips),
          const SizedBox(height: 12),
        ],
        field,
      ],
    ),
  );
}

/// The field and the round «Add» at its end.
class _AddField extends StatelessWidget {
  const _AddField({
    this.fieldKey,
    this.addKey,
    required this.controller,
    required this.hint,
    required this.onAdd,
    this.error,
    this.onChanged,
  });

  final Key? fieldKey;
  final Key? addKey;
  final TextEditingController controller;
  final String hint;
  final VoidCallback onAdd;
  final String? error;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: NamedField(
          name: hint,
          controller: controller,
          child: TextField(
            key: fieldKey,
            controller: controller,
            decoration: matteField(
              context,
              hint: hint,
            ).copyWith(errorText: error),
            onChanged: onChanged,
            onSubmitted: (_) => onAdd(),
          ),
        ),
      ),
      const SizedBox(width: 8),
      RowButton(
        key: addKey,
        icon: Icons.add_rounded,
        label: context.l10n.twitchChatAdd,
        filled: true,
        onPressed: onAdd,
      ),
    ],
  );
}

/// Says that [item] is gone, with «Undo».
Future<bool> _takenAway(BuildContext context, String item) => showUndoSnack(
  ScaffoldMessenger.maybeOf(context),
  message: context.l10n.twitchChatRemoved(item),
  undoLabel: context.l10n.commonUndo,
);

/// A list of strings with an "add" field.
class _StringList extends StatefulWidget {
  const _StringList({
    super.key,
    required this.title,
    required this.empty,
    required this.hint,
    required this.items,
    required this.onChanged,
    this.normalise,
  });

  final String title;

  /// What the list is for.
  final String empty;
  final String hint;
  final List<String> items;
  final ValueChanged<List<String>> onChanged;
  final String Function(String)? normalise;

  @override
  State<_StringList> createState() => _StringListState();
}

class _StringListState extends State<_StringList> {
  final _field = TextEditingController();

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _add() {
    final raw = _field.text.trim();
    final v = widget.normalise?.call(raw) ?? raw;
    if (v.isEmpty) return;
    _field.clear();
    if (widget.items.contains(v)) return;
    widget.onChanged([...widget.items, v]);
  }

  Future<void> _remove(String item) async {
    widget.onChanged([...widget.items.where((i) => i != item)]);
    final undone = await _takenAway(context, item);
    if (undone && mounted && !widget.items.contains(item)) {
      widget.onChanged([...widget.items, item]);
    }
  }

  @override
  Widget build(BuildContext context) => _Group(
    title: widget.title,
    note: widget.empty,
    children: [
      _Words(
        chips: [
          for (final item in widget.items)
            FilterPill(
              label: item,
              icon: Icons.close_rounded,
              semanticLabel: context.l10n.twitchChatRemove(item),
              selected: false,
              onTap: () => unawaited(_remove(item)),
            ),
        ],
        field: _AddField(controller: _field, hint: widget.hint, onAdd: _add),
      ),
    ],
  );
}

/// Word-filter rules: each with regex and hide/mask; the add field checks
/// the pattern before adding it.
class _WordRules extends StatefulWidget {
  const _WordRules({required this.rules, required this.onChanged, this.check});

  final List<ChatWordRule> rules;
  final ValueChanged<List<ChatWordRule>> onChanged;
  final ChatRuleCheck? check;

  @override
  State<_WordRules> createState() => _WordRulesState();
}

class _WordRulesState extends State<_WordRules> {
  final _field = TextEditingController();
  var _regex = false;
  var _hide = false;
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _add() {
    final p = _field.text.trim();
    if (p.isEmpty) return;
    final rule = ChatWordRule(p, regex: _regex, hide: _hide);
    final problem = widget.check?.call(rule);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    _field.clear();
    setState(() => _error = null);
    if (widget.rules.contains(rule)) return;
    widget.onChanged([...widget.rules, rule]);
  }

  void _replace(int i, ChatWordRule r) {
    final next = [...widget.rules];
    next[i] = r;
    widget.onChanged(next);
  }

  Future<void> _remove(ChatWordRule rule) async {
    widget.onChanged([
      for (final r in widget.rules)
        if (r != rule) r,
    ]);
    final undone = await _takenAway(context, rule.pattern);
    if (undone && mounted && !widget.rules.contains(rule)) {
      widget.onChanged([...widget.rules, rule]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final error = _error;
    return _Group(
      key: const ValueKey('chat-words'),
      title: l.twitchChatWords,
      note: l.twitchChatWordsHint,
      children: [
        for (final (i, r) in widget.rules.indexed)
          ThingRow(
            title: r.pattern,
            titleStyle: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontFamily: r.regex ? 'monospace' : null),
            detail: [
              if (r.regex) l.twitchChatWordRegex,
              r.hide ? l.twitchChatWordHide : l.twitchChatWordMask,
            ].join(' · '),
            // A press turns what the rule does.
            onTap: () => _replace(
              i,
              ChatWordRule(r.pattern, regex: r.regex, hide: !r.hide),
            ),
            actions: [
              RowButton(
                icon: Icons.close_rounded,
                label: l.twitchChatRemove(r.pattern),
                onPressed: () => unawaited(_remove(r)),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.all(10),
          child: _AddField(
            fieldKey: const ValueKey('chat-word-field'),
            addKey: const ValueKey('chat-word-add'),
            controller: _field,
            hint: l.twitchChatWordHint,
            error: error == null ? null : l.twitchChatInvalidRule(error),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onAdd: _add,
          ),
        ),
        SettingsSwitchTile(
          key: const ValueKey('chat-word-regex'),
          icon: Icons.code_rounded,
          title: l.twitchChatWordRegex,
          value: _regex,
          onChanged: (v) => setState(() => _regex = v),
        ),
        SettingsSwitchTile(
          key: const ValueKey('chat-word-hide'),
          icon: Icons.visibility_off_outlined,
          title: l.twitchChatWordHide,
          value: _hide,
          onChanged: (v) => setState(() => _hide = v),
        ),
      ],
    );
  }
}
