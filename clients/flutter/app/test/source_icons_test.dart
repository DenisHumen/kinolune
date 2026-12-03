// SPDX-License-Identifier: MPL-2.0
//
// DSN-007: every source kind has its own neutral glyph from the design
// system; third-party products carry their brand guidelines and are never
// drawn with their logos.

import 'package:flutter_test/flutter_test.dart';
import 'package:kinolune/sources/source_manager.dart';
import 'package:kinolune/sources/source_text.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

void main() {
  test('every source kind maps to a glyph of the source set', () {
    for (final t in SourceType.values) {
      final g = sourceTypeGlyph(t);
      expect(g.icon.svg, startsWith('<svg'), reason: t.name);
    }
    // Media servers and clouds share neutral glyphs, the name tells them apart.
    expect(sourceTypeGlyph(SourceType.plex).icon, PaIcon.sourceMediaServer);
    expect(sourceTypeGlyph(SourceType.jellyfin).icon, PaIcon.sourceMediaServer);
    expect(sourceTypeGlyph(SourceType.dropbox).icon, PaIcon.sourceCloud);
    expect(sourceTypeGlyph(SourceType.kinolune).icon, PaIcon.sourceKinolune);
    expect(sourceTypeGlyph(SourceType.gdrive), PaSourceIcon.googleDrive);
  });

  test('third-party products have guidelines, protocols do not', () {
    const brands = {
      SourceType.plex,
      SourceType.jellyfin,
      SourceType.emby,
      SourceType.nextcloud,
      SourceType.mega,
      SourceType.gdrive,
      SourceType.onedrive,
      SourceType.dropbox,
    };
    for (final t in SourceType.values) {
      final g = sourceTypeGlyph(t);
      expect(g.kind == PaSourceKind.brand, brands.contains(t), reason: t.name);
      expect(g.guidelines != null, brands.contains(t), reason: t.name);
    }
  });

  testWidgets('SourceTypeIcon draws the glyph with the ambient icon theme', (
    t,
  ) async {
    await t.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: IconTheme(
          data: IconThemeData(size: 30, color: Color(0xFF808080)),
          child: Center(child: SourceTypeIcon(SourceType.smb)),
        ),
      ),
    );
    final view = t.widget<PaIconView>(find.byType(PaIconView));
    expect(view.icon, PaIcon.networkShare);
    expect(t.getSize(find.byType(PaIconView)), const Size(30, 30));
  });
}
