// SPDX-License-Identifier: MPL-2.0
//
// A folder of the server's computer that the server has no rights to read
// (SRV-028): one sentence why nothing is found in it, and the ready command
// that opens it. The picker, the scan and "Settings → Server" show the same.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'thing_row.dart';

class ClosedFolderHelp extends StatelessWidget {
  const ClosedFolderHelp({
    super.key,
    required this.path,
    this.command,
    this.disk = false,
  });

  final String path;

  /// Null: the server cannot tell one (not on Linux).
  final String? command;

  /// No command helps, the disk has to be mounted another way.
  final bool disk;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final quiet = rowDetailStyle(context);
    // Said aloud when it appears: it takes the place of the list.
    return Semantics(
      liveRegion: true,
      container: true,
      explicitChildNodes: true,
      label: l.serverFolderClosedBody(path),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Text(
              l.serverFolderClosedBody(path),
              key: const ValueKey('server-folder-closed'),
              style: quiet?.copyWith(color: KColors.textPrimary),
            ),
          ),
          if (disk) ...[
            const SizedBox(height: 6),
            Text(
              l.serverFolderDisk,
              key: const ValueKey('server-folder-disk'),
              style: quiet,
            ),
          ] else if (command case final command?) ...[
            const SizedBox(height: 6),
            TerminalCommand(
              name: 'server-folder-open-command',
              words: l.serverFolderClosedCommand,
              command: command,
            ),
          ],
        ],
      ),
    );
  }
}

/// A command for a terminal of the server's computer, with a button that
/// copies it.
class TerminalCommand extends StatelessWidget {
  const TerminalCommand({
    super.key,
    required this.name,
    required this.words,
    required this.command,
  });

  /// Key of the text of the command.
  final String name;
  final String words;
  final String command;

  Future<void> _copy(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final said = context.l10n.serverFolderCommandCopied;
    await Clipboard.setData(ClipboardData(text: text));
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final quiet = rowDetailStyle(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(words, style: quiet),
        Row(
          children: [
            Expanded(
              child: Text(
                command,
                key: ValueKey(name),
                textDirection: TextDirection.ltr,
                style: quiet?.copyWith(
                  color: KColors.textPrimary,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            // A TV has no terminal to paste into: the command is read off.
            if (!KDensity.of(context).isTv)
              RowButton(
                key: ValueKey('$name-copy'),
                icon: Icons.copy_rounded,
                label: l.serverFolderCommandCopy,
                onPressed: () => unawaited(_copy(context, command)),
              ),
          ],
        ),
      ],
    );
  }
}
