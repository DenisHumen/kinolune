// SPDX-License-Identifier: MPL-2.0

import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoDatePicker,
        CupertinoDatePickerMode,
        CupertinoTextThemeData,
        CupertinoTheme,
        CupertinoThemeData;
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../platform/form_factor.dart';
import '../theme/kinolune_theme.dart';
import 'focusable.dart';
import 'k_overlays.dart';
import 'k_window.dart';

/// Asks for a time of day; null when the user changed their mind.
///
/// Phones and tablets get the two wheels a thumb knows, in our window
/// (BUG-480: the clock face of Android stood there). With a keyboard or a
/// remote the clock stays: it takes digits and focus.
Future<TimeOfDay?> pickTime(
  BuildContext context, {
  required String title,
  required TimeOfDay initial,
}) {
  if (FormFactorScope.of(context) != FormFactor.phone) {
    return showTimePicker(context: context, initialTime: initial);
  }
  var chosen = initial;
  return showKDialog<TimeOfDay>(
    context: context,
    builder: (context) => KWindow(
      key: const ValueKey('time-window'),
      title: title,
      actions: [
        KButton(
          key: const ValueKey('time-window-cancel'),
          label: context.l10n.commonCancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        KButton(
          key: const ValueKey('time-window-done'),
          primary: true,
          label: context.l10n.commonDone,
          onPressed: () => Navigator.of(context).pop(chosen),
        ),
      ],
      child: SizedBox(
        height: 190,
        child: CupertinoTheme(
          data: CupertinoThemeData(
            brightness: Theme.of(context).brightness,
            textTheme: CupertinoTextThemeData(
              dateTimePickerTextStyle: Theme.of(context).textTheme.titleLarge
                  ?.copyWith(color: KColors.textPrimary),
            ),
          ),
          child: CupertinoDatePicker(
            key: const ValueKey('time-window-wheels'),
            mode: CupertinoDatePickerMode.time,
            use24hFormat: MediaQuery.alwaysUse24HourFormatOf(context),
            initialDateTime: DateTime(2000, 1, 1, initial.hour, initial.minute),
            onDateTimeChanged: (t) => chosen = TimeOfDay.fromDateTime(t),
          ),
        ),
      ),
    ),
  );
}
