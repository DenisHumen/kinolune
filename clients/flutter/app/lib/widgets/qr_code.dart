// SPDX-License-Identifier: MPL-2.0

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../l10n/l10n.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';

/// A QR code of [data], dark modules on white with a quiet zone (UI-019): a
/// soft plate of light in the dark room (DSN-054), the corners as round as
/// its quiet zone allows.
class QrCodeView extends StatelessWidget {
  const QrCodeView({
    super.key,
    required this.data,
    this.size = 220,
    this.opens = false,
  });

  final String data;
  final double size;

  /// [data] is a page this device can open itself: a tap does it (BUG-943),
  /// nobody can scan the screen they hold. Never on a TV.
  final bool opens;

  @override
  Widget build(BuildContext context) {
    final image = QrImage(
      QrCode(
        payload: QrPayload.fromString(data),
        errorCorrectLevel: QrErrorCorrectLevel.medium,
      ),
    );
    // Named for screen readers (QA-009); the code it carries is shown as
    // text or a link next to it wherever it is used.
    final code = Semantics(
      image: true,
      label: context.l10n.commonQrCode,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.white, // color-ignore: QR quiet zone
          borderRadius: BorderRadius.circular(size * .1),
          boxShadow: [
            BoxShadow(
              color: KColors.onArt.withValues(alpha: .12),
              blurRadius: size * .2,
            ),
          ],
        ),
        padding: EdgeInsets.all(size / 12),
        child: CustomPaint(painter: _QrPainter(image)),
      ),
    );
    if (!opens || KDensity.of(context).isTv) return code;
    return KFocusable(
      key: const ValueKey('qr-open'),
      radius: size * .1,
      shadow: false,
      ownNode: true,
      semanticLabel: context.l10n.serverTwitchOpenPage,
      onActivate: () => unawaited(openExternalLink(Uri.parse(data))),
      builder: (_, _) => code,
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);

  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.shortestSide / n;
    final paint = Paint()..color = Colors.black; // color-ignore: QR modules
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) {
          // A hair of overlap avoids seams between modules.
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + .3, cell + .3),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}
