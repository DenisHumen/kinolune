// SPDX-License-Identifier: MPL-2.0
//
// SUB-046: the system window of Sign in with Apple on an iPhone, an iPad and
// a Mac, on the channel `app.kinolune/apple_sign_in`
// (darwin/AppleSignIn/AppleSignInBridge.swift). A build without Apple's right
// to it (signed by somebody else, or a Mac build outside the App Store) has
// no window: the browser does the same there.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the window gave.
sealed class AppleSheetAnswer {
  const AppleSheetAnswer();
}

/// The person signed in: the identity token for the backend.
class AppleSheetToken extends AppleSheetAnswer {
  const AppleSheetToken(this.idToken);

  final String idToken;
}

/// The person closed the window.
class AppleSheetCancelled extends AppleSheetAnswer {
  const AppleSheetCancelled();
}

/// There is no window here, or it failed: the browser is next.
class AppleSheetUnavailable extends AppleSheetAnswer {
  const AppleSheetUnavailable();
}

/// Asks for a sign-in with the raw nonce that the backend gets as well.
typedef AskAppleSheet = Future<AppleSheetAnswer> Function(String nonce);

/// The window of this device; null where Apple has none.
AskAppleSheet? appleSheetHere() =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS)
    ? askAppleSheet
    : null;

/// The system sign-in windows of this device: Apple's own and the one for a
/// page (sign_in_window.dart).
const appleSheetChannel = MethodChannel('app.kinolune/apple_sign_in');

/// Whether the system draws the button «Sign in with Apple» itself
/// (BUG-447; AppleSignInButtonFactory).
Future<bool> appleDrawsButton() async {
  if (appleSheetHere() == null) return false;
  try {
    return await appleSheetChannel.invokeMethod<bool>('button') ?? false;
  } on PlatformException catch (e) {
    debugPrint('Sign in with Apple button: ${e.code}');
  } on MissingPluginException {
    // An older native part.
  }
  return false;
}

/// A picture (PNG) of that button, [size] at [scale]; null when there is none.
/// A window over the page blurs what Flutter draws, not a view of the system
/// (BUG-499).
Future<Uint8List?> pictureOfAppleButton({
  required Size size,
  required double radius,
  required double scale,
}) async {
  try {
    return await appleSheetChannel.invokeMethod<Uint8List>('draw', {
      'width': size.width,
      'height': size.height,
      'radius': radius,
      'scale': scale,
    });
  } on PlatformException catch (e) {
    debugPrint('Sign in with Apple picture: ${e.code}');
  } on MissingPluginException {
    // An older native part.
  }
  return null;
}

Future<AppleSheetAnswer> askAppleSheet(String nonce) async {
  try {
    return switch (await appleSheetChannel.invokeMapMethod<String, Object?>(
      'ask',
      nonce,
    )) {
      {'token': final String token} when token.isNotEmpty => AppleSheetToken(
        token,
      ),
      {'cancelled': true} => const AppleSheetCancelled(),
      _ => const AppleSheetUnavailable(),
    };
  } on PlatformException catch (e) {
    debugPrint('Sign in with Apple window: ${e.code}');
  } on MissingPluginException {
    // An older native part.
  }
  return const AppleSheetUnavailable();
}
