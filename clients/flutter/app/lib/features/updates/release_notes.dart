// SPDX-License-Identifier: MPL-2.0
//
// Release notes as the app shows them (DSN-034): the Markdown of a GitHub
// release, cut to what the user needs — no version title (the banner says
// it already), only the section in the app language when the notes carry
// several («Что нового» + «What's new (EN)»), no stray punctuation lines —
// and rendered as headings, bullets and paragraphs with bold and code, not
// as raw text with «- » and «**».

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/kinolune_theme.dart';
import 'releases.dart';

/// One block of rendered release notes.
sealed class NoteBlock {
  const NoteBlock(this.text);

  /// The text with inline Markdown left in (`**bold**`, `` `code` ``).
  final String text;
}

/// A heading: `## …`, or a short line right before a list («Что нового»).
final class NoteHeading extends NoteBlock {
  const NoteHeading(super.text);
}

/// A heading that only repeats the version («Kinolune 0.1.0-alpha.23
/// (English):»): it starts a language section but is never shown.
final class _VersionHeading extends NoteHeading {
  const _VersionHeading(super.text);
}

/// A list item (`- `, `* `, `+ `, `1. `); [depth] 0 is the top level.
final class NoteBullet extends NoteBlock {
  const NoteBullet(super.text, {this.depth = 0});

  final int depth;
}

/// A paragraph (lines joined with spaces).
final class NoteParagraph extends NoteBlock {
  const NoteParagraph(super.text);
}

final _heading = RegExp(r'^\s{0,3}#{1,6}\s+(.*?)\s*#*\s*$');
final _bullet = RegExp(r'^(\s*)(?:[-*+•]|\d{1,3}[.)])\s+(.*)$');
final _html = RegExp(r'^\s*</?(details|summary|br|p|div)\b[^>]*>.*$');
final _rule = RegExp(r'^\s*([-*_])(\s*\1){2,}\s*$');
// Lines with no letters or digits: «. .», «—», a lone «-».
final _noise = RegExp(r'^[^\p{L}\p{N}]*$', unicode: true);
final _langMark = RegExp(
  r'\((EN|RU|UK|UA|English|Russian|Ukrainian|Русский|Українська)\)',
  caseSensitive: false,
  unicode: true,
);
// «RU · EN» in one line: the halves are tried one by one.
const _halves = ' · ';
final _latin = RegExp('[A-Za-z]');
final _cyrillic = RegExp('[Ѐ-ӿ]');
final _ukOnly = RegExp('[іїєґІЇЄҐ]');
final _ruOnly = RegExp('[ыэъёЫЭЪЁ]');

/// The language of [text] by its letters: `en`, `ru`, `uk` or null.
String? noteLanguage(String text) {
  final mark = _langMark.firstMatch(text)?.group(1)?.toLowerCase();
  if (mark != null) {
    return switch (mark) {
      'en' || 'english' => 'en',
      'ru' || 'russian' || 'русский' => 'ru',
      _ => 'uk',
    };
  }
  final latin = _latin.allMatches(text).length;
  final cyrillic = _cyrillic.allMatches(text).length;
  if (latin + cyrillic < 3) return null;
  if (latin > cyrillic) return 'en';
  final uk = _ukOnly.allMatches(text).length;
  final ru = _ruOnly.allMatches(text).length;
  return uk > ru ? 'uk' : 'ru';
}

/// Which language to show for an app in [language], in order of choice.
List<String> _preference(String language) => switch (language) {
  'ru' => const ['ru', 'en', 'uk'],
  // A Ukrainian product: English before Russian when there is no Ukrainian.
  'uk' => const ['uk', 'en', 'ru'],
  _ => const ['en', 'uk', 'ru'],
};

/// [notes] (a release changelog in Markdown; a downloads section left in
/// is cut off, see [releaseChangelog]) as blocks for an app in
/// [language] (`ru`, `uk`, `en`). [version] (e.g. `0.1.0-alpha.27`) drops
/// a title line that only repeats it.
List<NoteBlock> releaseNoteBlocks(
  String notes, {
  required String language,
  String? version,
}) {
  final blocks = <NoteBlock>[];
  final para = <String>[];
  void flush() {
    if (para.isEmpty) return;
    blocks.add(NoteParagraph(para.join(' ')));
    para.clear();
  }

  final lines = releaseChangelog(notes).split('\n');
  var titleChecked = false;
  // The list item that a following line without a marker continues
  // (a wrapped line in Markdown and in git tag messages).
  var inItem = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trimRight();
    if (line.trim().isEmpty) {
      flush();
      // After an empty line only an indented line still continues it.
      final next = lines
          .skip(i + 1)
          .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      if (!next.startsWith('  ')) inItem = false;
      continue;
    }
    if (_html.hasMatch(line) || _rule.hasMatch(line)) {
      flush();
      inItem = false;
      continue;
    }
    final bare = _heading.firstMatch(line)?.group(1) ?? line;
    final repeatsVersion =
        version != null &&
        !_bullet.hasMatch(line) &&
        bare.contains(version) &&
        bare.length <= 80 &&
        !bare.endsWith('.');
    if (!titleChecked) {
      titleChecked = true;
      // «Kinolune 0.1.0-alpha.27 — redesign v2»: the banner says it.
      if (repeatsVersion) continue;
    }
    if (repeatsVersion) {
      // «Kinolune 0.1.0-alpha.23 (English):» further down: a section of
      // its own, without the title.
      flush();
      inItem = false;
      blocks.add(_VersionHeading(bare.trim()));
      continue;
    }
    final h = _heading.firstMatch(line);
    if (h != null) {
      flush();
      inItem = false;
      if (!_noise.hasMatch(h.group(1)!)) blocks.add(NoteHeading(h.group(1)!));
      continue;
    }
    final b = _bullet.firstMatch(line);
    if (b != null) {
      flush();
      final text = b.group(2)!.trim();
      if (_noise.hasMatch(text)) {
        inItem = false;
        continue;
      }
      final depth = (b.group(1)!.replaceAll('\t', '  ').length / 2).floor();
      blocks.add(NoteBullet(text, depth: depth.clamp(0, 2)));
      inItem = true;
      continue;
    }
    if (_noise.hasMatch(line)) {
      flush();
      inItem = false;
      continue;
    }
    if (inItem && blocks.last is NoteBullet) {
      final item = blocks.removeLast() as NoteBullet;
      blocks.add(NoteBullet('${item.text} ${line.trim()}', depth: item.depth));
      continue;
    }
    // A short line right before a list is its heading («Что нового»).
    final next = lines
        .skip(i + 1)
        .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    if (para.isEmpty &&
        line.length <= 60 &&
        _bullet.hasMatch(next) &&
        !line.trimRight().endsWith('.')) {
      blocks.add(NoteHeading(line.trim()));
      continue;
    }
    para.add(line.trim());
  }
  flush();
  return _onlyLanguage([
    for (final b in blocks) _oneHalf(b, language),
  ], language);
}

/// [b] with only the half in the app language when its line carries two
/// languages joined by « · » («Новое. · New.»).
NoteBlock _oneHalf(NoteBlock b, String language) {
  if (b is _VersionHeading || !b.text.contains(_halves)) return b;
  final halves = b.text.split(_halves);
  final langs = [for (final h in halves) noteLanguage(h)];
  final present = langs.whereType<String>().toSet();
  if (present.length < 2) return b;
  final pick = _preference(language).firstWhere(present.contains);
  final text = [
    for (var i = 0; i < halves.length; i++)
      if (langs[i] == pick) halves[i].trim(),
  ].join(_halves);
  return switch (b) {
    NoteBullet(:final depth) => NoteBullet(text, depth: depth),
    NoteHeading() => NoteHeading(text),
    NoteParagraph() => NoteParagraph(text),
  };
}

/// Keeps the sections in the app language when the notes have sections in
/// several languages; a section runs from one heading to the next.
List<NoteBlock> _onlyLanguage(List<NoteBlock> blocks, String language) {
  final sections = <List<NoteBlock>>[];
  for (final b in blocks) {
    if (b is NoteHeading || sections.isEmpty) sections.add(<NoteBlock>[]);
    sections.last.add(b);
  }
  final langs = [
    for (final s in sections) noteLanguage(s.map((b) => b.text).join(' ')),
  ];
  final present = langs.whereType<String>().toSet();
  final pick = present.length < 2
      ? null
      : _preference(language)
            .firstWhere(present.contains, orElse: () => present.first);
  return [
    for (var i = 0; i < sections.length; i++)
      if (pick == null || langs[i] == null || langs[i] == pick)
        for (final b in sections[i])
          if (b is! _VersionHeading) b,
  ];
}

final _inline = RegExp(
  r'\*\*(.+?)\*\*|__(.+?)__|`([^`]+)`|\[([^\]]+)\]\([^)]*\)',
);

/// [text] with `**bold**`, `` `code` `` and `[links](…)` as spans.
TextSpan noteSpan(String text, TextStyle? style) {
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in _inline.allMatches(text)) {
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    final bold = m.group(1) ?? m.group(2);
    if (bold != null) {
      spans.add(
        TextSpan(
          text: bold,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      );
    } else if (m.group(3) != null) {
      spans.add(
        TextSpan(
          text: m.group(3),
          style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
        ),
      );
    } else {
      spans.add(TextSpan(text: m.group(4)));
    }
    at = m.end;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return TextSpan(style: style, children: spans);
}

/// Release notes rendered from Markdown in a box of at most [maxHeight]
/// that scrolls; arrow keys scroll it once it has focus (TV remote).
class ReleaseNotesView extends StatefulWidget {
  const ReleaseNotesView({
    super.key,
    required this.notes,
    this.version,
    this.maxHeight = 240,
    this.emptyText,
    this.autofocus = false,
  });

  /// In a window of its own on a TV: the arrows scroll it at once.
  final bool autofocus;

  final String notes;

  /// The release version, to drop a title line that repeats it.
  final String? version;
  final double maxHeight;

  /// Shown when nothing is left of [notes].
  final String? emptyText;

  @override
  State<ReleaseNotesView> createState() => _ReleaseNotesViewState();
}

class _ReleaseNotesViewState extends State<ReleaseNotesView> {
  final _scroll = ScrollController();
  bool _focused = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent || !_scroll.hasClients) return KeyEventResult.ignored;
    final p = _scroll.position;
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => 48.0,
      LogicalKeyboardKey.arrowUp => -48.0,
      _ => 0.0,
    };
    if (step == 0) return KeyEventResult.ignored;
    final to = (p.pixels + step).clamp(p.minScrollExtent, p.maxScrollExtent);
    // At the end the arrow moves the focus on, as anywhere else.
    if (to == p.pixels) return KeyEventResult.ignored;
    _scroll.jumpTo(to);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocks = releaseNoteBlocks(
      widget.notes,
      language: Localizations.localeOf(context).languageCode,
      version: widget.version,
    );
    final body = theme.textTheme.bodyMedium;
    // Headings as large as the text, only bolder: a calm list, not a page.
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontSize: body?.fontSize,
      height: body?.height,
    );
    final children = <Widget>[];
    for (final b in blocks) {
      switch (b) {
        case NoteHeading():
          children.add(
            Padding(
              padding: EdgeInsets.only(
                top: children.isEmpty ? 0 : 12,
                bottom: 4,
              ),
              child: Text.rich(noteSpan(b.text, heading)),
            ),
          );
        case NoteBullet(:final depth):
          children.add(
            Padding(
              padding: EdgeInsets.only(left: 4 + depth * 16.0, bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Text(
                      depth == 0 ? '•' : '◦', // l10n-ignore
                      style: body,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text.rich(noteSpan(b.text, body))),
                ],
              ),
            ),
          );
        case NoteParagraph():
          children.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text.rich(noteSpan(b.text, body)),
            ),
          );
      }
    }
    if (children.isEmpty && widget.emptyText != null) {
      children.add(Text(widget.emptyText!, style: body));
    }
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
    // Keyboard or remote focus shows the ring: the arrows then scroll.
    // Alone in a window there is nothing to tell it from.
    final ring =
        _focused &&
        !widget.autofocus &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Focus(
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      onFocusChange: (v) => setState(() => _focused = v),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: ring ? KColors.focusRing : Colors.transparent,
            width: 2,
          ),
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: widget.maxHeight),
          child: Scrollbar(
            controller: _scroll,
            child: SingleChildScrollView(
              controller: _scroll,
              padding: const EdgeInsets.only(right: 12),
              // Selectable where there is an overlay for the handles (the
              // banner above the navigator has none) and labels for its menu.
              child:
                  Overlay.maybeOf(context) == null ||
                      Localizations.of<MaterialLocalizations>(
                            context,
                            MaterialLocalizations,
                          ) ==
                          null
                  ? column
                  : SelectionArea(child: column),
            ),
          ),
        ),
      ),
    );
  }
}
