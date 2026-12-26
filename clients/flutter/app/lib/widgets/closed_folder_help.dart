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
  const ClosedFolderHelp({super.key, required this.path, this.command});

  final String path;

  /// Null: the server cannot tell one (not on Linux).
  final String? command;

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
        Text(
          l.serverFolderClosedBody(path),
          key: const ValueKey('server-folder-closed'),
          style: quiet?.copyWith(color: KColors.textPrimary),
        ),
        if (command case final command?) ...[
          const SizedBox(height: 6),
          Text(l.serverFolderClosedCommand, style: quiet),
          Row(
            children: [
              Expanded(
                child: Text(
                  command,
                  key: const ValueKey('server-folder-open-command'),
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
                  key: const ValueKey('server-folder-copy-command'),
                  icon: Icons.copy_rounded,
                  label: l.serverFolderCommandCopy,
                  onPressed: () => unawaited(_copy(context, command)),
                ),
            ],
          ),
        ],
      ],
    );
  }
}
