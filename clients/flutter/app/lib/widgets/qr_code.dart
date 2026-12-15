// SPDX-License-Identifier: MPL-2.0

import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../l10n/l10n.dart';

/// A QR code of [data], dark modules on white with a quiet zone (UI-019).
class QrCodeView extends StatelessWidget {
  const QrCodeView({super.key, required this.data, this.size = 220});

  final String data;
  final double size;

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
    return Semantics(
      image: true,
      label: context.l10n.commonQrCode,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Colors.white, // color-ignore: QR quiet zone
          borderRadius: BorderRadius.circular(12),
        ),
        padding: EdgeInsets.all(size / 14),
        child: CustomPaint(painter: _QrPainter(image)),
      ),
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
