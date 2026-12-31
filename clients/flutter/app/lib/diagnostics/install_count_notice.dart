// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../services/app_services.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/notice_card.dart';

/// SUB-030: the Home card about the anonymous count of installs, until it
/// is answered. Nothing is sent in the run that shows it first unless the
/// user says «Понятно».
class InstallCountNoticeBanner extends StatefulWidget {
  const InstallCountNoticeBanner({super.key, this.padTop = false});

  /// The card is the top of the page (an empty library).
  final bool padTop;

  @override
  State<InstallCountNoticeBanner> createState() =>
      _InstallCountNoticeBannerState();
}

class _InstallCountNoticeBannerState extends State<InstallCountNoticeBanner> {
  bool _told = false;

  @override
  Widget build(BuildContext context) {
    final count = Services.of(context).installCount;
    if (count == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: count,
      builder: (context, _) {
        if (!count.noticeDue) return const SizedBox.shrink();
        if (!_told) {
          _told = true;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => unawaited(count.noticeShown()),
          );
        }
        final d = KDensity.of(context);
        final l = context.l10n;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            d.pageInsets.left,
            widget.padTop ? d.safeTop(context) + (d.isPhone ? 48 : 0) : 8,
            d.pageInsets.right,
            8,
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: NoticeCard(
              key: const ValueKey('home-install-count-notice'),
              icon: Icons.bar_chart_rounded,
              title: l.installCountNoticeTitle,
              short: l.installCountNoticeShort,
              moreKey: const ValueKey('install-count-notice-more'),
              body: l.installCountNoticeBody,
              where: l.installCountNoticeWhere,
              okKey: const ValueKey('install-count-notice-ok'),
              onOk: () => unawaited(count.acknowledge()),
              offKey: const ValueKey('install-count-notice-off'),
              onTurnOff: () => unawaited(count.setOn(false)),
            ),
          ),
        );
      },
    );
  }
}
