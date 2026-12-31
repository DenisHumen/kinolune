// SPDX-License-Identifier: MPL-2.0

import 'dart:async';
import 'dart:io';

import 'package:flutter_zxing/flutter_zxing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../services/external_links.dart';
import '../theme/kinolune_theme.dart';
import '../widgets/focusable.dart';
import '../widgets/thing_row.dart' show RowButton;
import '../widgets/work_page.dart';

/// Whether this device can scan a pairing QR code with its camera: phones
/// and tablets on Android and iOS. Desktops and TVs type the code (UI-019).
bool canScanQr(FormFactor formFactor) =>
    formFactor == FormFactor.phone && (Platform.isAndroid || Platform.isIOS);

/// Scans one QR code with the camera (ZXing C++ through flutter_zxing, no
/// Google services) and pops with its text.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key, @visibleForTesting this.refused = false});

  /// Starts as if the camera had been refused.
  final bool refused;

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  bool _done = false;

  /// The camera did not open: most often its use is not allowed. The page
  /// was black then, with the advice to point the camera (BUG-480).
  late bool _refused = widget.refused;

  void _onScan(Code code) {
    final text = code.text;
    if (_done || !code.isValid || text == null || text.isEmpty) return;
    _done = true;
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Scaffold(
      backgroundColor: KColors.sunken,
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: KColors.onArt,
        centerTitle: true,
        // A drop of glass over the camera, as on the page of a film.
        leading: Padding(
          padding: const EdgeInsets.all(6),
          child: PaGlass(
            borderRadius: BorderRadius.circular(22),
            child: RowButton(
              icon: Icons.close_rounded,
              label: l.commonCancel,
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          ),
        ),
        title: Text(l.devicesScanTitle),
      ),
      body: _refused
          ? Center(
              child: WorkEmpty(
                key: const ValueKey('devices-scan-refused'),
                icon: Icons.no_photography_outlined,
                title: l.devicesScanRefused,
                message: l.devicesScanRefusedHint,
                action: Platform.isIOS
                    ? KButton(
                        key: const ValueKey('devices-scan-settings'),
                        primary: true,
                        label: l.tvOpenSettings,
                        onPressed: () => unawaited(
                          openExternalLink(Uri.parse('app-settings:')),
                        ),
                      )
                    : null,
              ),
            )
          : Stack(
              children: [
                ReaderWidget(
                  onScan: _onScan,
                  codeFormat: Format.qrCode,
                  showGallery: false,
                  showToggleCamera: false,
                  cropPercent: 0.7,
                  tryInverted: true,
                  scannerOverlay: ScannerOverlayBorder(
                    cutOutSize: .7,
                    borderColor: KColors.onArt,
                    borderWidth: 5,
                    borderRadius: 26,
                    borderLength: 40,
                  ),
                  // The torch: a round button above the hint.
                  actionButtonsAlignment: Alignment.bottomCenter,
                  actionButtonsPadding: const EdgeInsets.only(bottom: 112),
                  actionButtonsBackgroundColor: KColors.onArt.withValues(
                    alpha: .16,
                  ),
                  actionButtonsBackgroundBorderRadius: BorderRadius.circular(
                    24,
                  ),
                  onControllerCreated: (controller, error) {
                    // CameraAccessDenied, …DeniedWithoutPrompt, …Restricted; a torch
                    // that failed comes here too and changes nothing.
                    if (mounted && '$error'.contains('CameraAccess')) {
                      setState(() => _refused = true);
                    }
                  },
                ),
                Positioned(
                  left: 24,
                  right: 24,
                  // Above the home indicator.
                  bottom: 32 + MediaQuery.viewPaddingOf(context).bottom,
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: PaGlass(
                        level: PaGlassLevel.thick,
                        borderRadius: BorderRadius.circular(26),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 14,
                        ),
                        child: Text(
                          l.devicesScanHint,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
