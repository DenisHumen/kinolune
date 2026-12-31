// SPDX-License-Identifier: MPL-2.0
//
// UI-035: the upload queue at the bottom of the file view and of a personal
// library — each file with its progress, «Отменить» and «Повторить».

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../theme/kinolune_theme.dart';
import 'file_list.dart';
import 'file_size.dart';
import 'files_controller.dart';
import 'files_dialogs.dart';
import '../widgets/thing_row.dart';
import '../widgets/focusable.dart';

import 'package:pa_library/pa_library.dart' show FilesError, FilesException;
import 'package:pa_design/pa_design.dart'
    show PaAnimatedSize, PaGlass, PaGlassLevel, PaMotion;

/// The uploads of [sourceId] (all of them when null); nothing while there
/// are none.
class UploadsPanel extends StatefulWidget {
  const UploadsPanel({super.key, required this.controller, this.sourceId});

  final FilesController controller;
  final int? sourceId;

  @override
  State<UploadsPanel> createState() => _UploadsPanelState();
}

class _UploadsPanelState extends State<UploadsPanel> {
  /// The user opened or closed it; until then it opens by itself when
  /// something went wrong.
  bool? _open;

  /// Everything arrived and nobody looks at the list: it leaves by itself
  /// (BUG-454), so a notice does not lie over it.
  Timer? _leave;

  void _leaveSoon(bool finished) {
    if (!finished) {
      _leave?.cancel();
      _leave = null;
      return;
    }
    _leave ??= Timer(const Duration(seconds: 4), () {
      _leave = null;
      if (mounted) widget.controller.clearFinished();
    });
  }

  @override
  void dispose() {
    _leave?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final jobs = [
        for (final j in widget.controller.uploads)
          if (widget.sourceId == null || j.sourceId == widget.sourceId) j,
      ];
      final motion = PaMotion.of(context);
      _leaveSoon(
        jobs.isNotEmpty &&
            _open != true &&
            jobs.every((j) => j.state == UploadState.done),
      );
      return PaAnimatedSize(
        duration: motion.normal,
        curve: motion.emphasized,
        alignment: Alignment.bottomCenter,
        child: jobs.isEmpty ? const SizedBox.shrink() : _panel(context, jobs),
      );
    },
  );

  Widget _panel(BuildContext context, List<UploadJob> jobs) {
    final l = context.l10n;
    final d = KDensity.of(context);
    final theme = Theme.of(context).textTheme;
    bool moving(UploadJob j) =>
        j.state == UploadState.waiting || j.state == UploadState.running;
    final left = jobs.where(moving).length;
    final failed = jobs.where((j) => j.state == UploadState.failed).length;
    final open = _open ?? failed > 0;
    // Of all bytes, so that one big file weighs what it weighs.
    final size = jobs.fold<int>(0, (n, j) => n + j.size);
    final done = jobs.fold<int>(
      0,
      (n, j) => n + (j.state == UploadState.done ? j.size : j.done),
    );
    final head = KFocusable(
      key: const ValueKey('files-uploads'),
      onActivate: () => setState(() => _open = !open),
      radius: 999,
      light: false,
      focusScale: 1,
      shadow: false,
      semanticLabel:
          '${left > 0 ? l.filesUploadsLeft(left) : l.filesUploadsDone}, '
          '${open ? l.commonHide : l.commonShow}',
      builder: (context, active) => Container(
        padding: const EdgeInsets.fromLTRB(8, 8, 14, 8),
        decoration: BoxDecoration(
          color: KColors.overlay(active ? .1 : 0),
          borderRadius: BorderRadius.circular(999),
        ),
        child: ExcludeSemantics(
          child: Row(
            mainAxisSize: open ? MainAxisSize.max : MainAxisSize.min,
            children: [
              ThingPicture(
                size: 36,
                icon: failed > 0 && left == 0
                    ? Icons.priority_high_rounded
                    : left > 0
                    ? Icons.arrow_upward_rounded
                    : Icons.check_rounded,
                busy: left > 0 && size == 0,
                progress: left > 0 && size > 0
                    ? (done / size).clamp(0.0, 1.0)
                    : null,
              ),
              const SizedBox(width: 12),
              Flexible(
                fit: open ? FlexFit.tight : FlexFit.loose,
                child: Text(
                  left > 0
                      ? l.filesUploadsLeft(left)
                      : failed > 0
                      ? l.filesUploadsFailed(failed)
                      : l.filesUploadsDone,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.titleSmall,
                ),
              ),
              const SizedBox(width: 8),
              AnimatedRotation(
                turns: open ? .5 : 0,
                duration: PaMotion.of(context).fast,
                child: Icon(
                  Icons.expand_less_rounded,
                  color: KColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final clear = RowButton(
      key: const ValueKey('files-uploads-clear'),
      icon: Icons.done_all_rounded,
      label: l.filesClearDone,
      onPressed: widget.controller.clearFinished,
    );
    return Padding(
      padding: const EdgeInsets.all(8),
      child: PaGlass(
        level: PaGlassLevel.thick,
        borderRadius: BorderRadius.circular(open ? d.panelRadius : 30),
        child: Material(
          type: MaterialType.transparency,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                // Closed it is as wide as its words.
                crossAxisAlignment: open
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: open ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      Flexible(
                        fit: open ? FlexFit.tight : FlexFit.loose,
                        child: head,
                      ),
                      if (left < jobs.length) ...[
                        const SizedBox(width: 2),
                        clear,
                        const SizedBox(width: 4),
                      ],
                    ],
                  ),
                  if (open)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * .36,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 4),
                        children: [
                          for (final j in jobs)
                            UploadRow(
                              job: j,
                              rowKey: ValueKey('files-upload-${j.name}'),
                              retryKey: ValueKey(
                                'files-upload-retry-${j.name}',
                              ),
                              cancelKey: ValueKey(
                                'files-upload-cancel-${j.name}',
                              ),
                              doneText: l.filesUploadDone,
                              onRetry: () => widget.controller.retry(j),
                              onCancel: () =>
                                  unawaited(widget.controller.cancelUpload(j)),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A file on its way up: the ring says how far, the words how much is left,
/// what went wrong and what happens next.
class UploadRow extends StatelessWidget {
  const UploadRow({
    super.key,
    required this.job,
    required this.rowKey,
    required this.retryKey,
    required this.cancelKey,
    this.stateKey,
    required this.doneText,
    required this.onRetry,
    required this.onCancel,
    this.failedText,
  });

  final UploadJob job;

  final Key rowKey;
  final Key retryKey;
  final Key cancelKey;

  /// Key of the words of its state.
  final Key? stateKey;
  final String doneText;

  /// Why it stands still, in the words of the place; null: the common ones.
  final String? failedText;
  final VoidCallback onRetry;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final locale = Localizations.localeOf(context);
    final j = job;
    final running = j.state == UploadState.running;
    final failed = j.state == UploadState.failed;
    // It goes on by itself: nothing to be alarmed about.
    final waits = failed && j.retryAt != null;
    final status = switch (j.state) {
      UploadState.waiting => l.filesUploadWaiting,
      UploadState.running =>
        j.size > 0
            ? '${fileSize(l, locale, j.done)} / ${fileSize(l, locale, j.size)}'
            : l.filesUploadWaiting,
      UploadState.done => doneText,
      UploadState.failed =>
        failedText ??
            l.filesUploadFailed(
              filesErrorText(l, FilesException(j.error ?? FilesError.other)),
            ),
    };
    return ThingRow(
      key: rowKey,
      picture: ThingPicture(
        icon: switch (j.state) {
          UploadState.done => Icons.check_rounded,
          UploadState.failed =>
            waits ? Icons.wifi_off_rounded : Icons.priority_high_rounded,
          _ => fileIcon(j.name),
        },
        tone: failed && !waits ? KColors.statusProblem : null,
        busy: running,
        progress: running ? j.fraction : null,
      ),
      title: j.name,
      titleStyle: Theme.of(context).textTheme.titleSmall,
      detail: status,
      detailKey: stateKey,
      actions: [
        if (failed)
          RowButton(
            key: retryKey,
            label: l.filesRetry,
            icon: Icons.refresh_rounded,
            onPressed: onRetry,
          ),
        if (j.state != UploadState.done)
          RowButton(
            key: cancelKey,
            label: l.commonCancel,
            icon: Icons.close_rounded,
            onPressed: onCancel,
          ),
      ],
    );
  }
}
