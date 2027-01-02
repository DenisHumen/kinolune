// SPDX-License-Identifier: MPL-2.0
//
// Opening a link outside the app (TWI-005, owner decision on ADR-0049):
// the Twitch app or the browser on phones and desktops. TVs have nothing
// to open links with and keep the QR code.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens [url] in the app that handles it (the Twitch app for twitch.tv
/// links when installed) or the browser. False when nothing could.
typedef ExternalLinkOpener = Future<bool> Function(Uri url);

Future<bool> _launch(Uri url) async {
  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// The opener the app uses; tests replace it.
ExternalLinkOpener openExternalLink = _launch;

/// Opens the sign-in page of an account (BUG-676). On Android it is a tab of
/// the browser inside the app's own task, so that [returnFromBrowser] can
/// close it. Without a browser that has such tabs it opens as any link:
/// never in a web view, where Google lets nobody sign in.
Future<bool> openSignInLink(Uri url) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    try {
      if (await supportsLaunchMode(LaunchMode.inAppBrowserView) &&
          await launchUrl(url, mode: LaunchMode.inAppBrowserView)) {
        return true;
      }
    } catch (_) {
      // As any link, below.
    }
  }
  return openExternalLink(url);
}

/// Puts the app back in front of the page it opened (Android): the person is
/// done there. Android refuses when the browser runs as an app of its own;
/// its page says to go back.
Future<void> returnFromBrowser() async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await const MethodChannel('app.kinolune/device')
        .invokeMethod<void>('returnToApp');
  } on PlatformException catch (_) {
    // The page stays; it says what to do.
  } on MissingPluginException catch (_) {
    // No Android host (tests).
  }
}
