// SPDX-License-Identifier: MPL-2.0

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// The sign of «Back» (BUG-454): one on every page of the app, the one of
/// the system on Apple devices.
IconData get paBackIcon => switch (defaultTargetPlatform) {
      TargetPlatform.iOS ||
      TargetPlatform.macOS =>
        Icons.arrow_back_ios_new_rounded,
      _ => Icons.arrow_back_rounded,
    };
