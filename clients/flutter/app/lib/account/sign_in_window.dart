// SPDX-License-Identifier: MPL-2.0
//
// SUB-050: the sign-in window of the system on an iPhone, an iPad and a Mac
// (ASWebAuthenticationSession, darwin/AppleSignIn/AppleSignInBridge.swift).
// It shows the page of Google inside the app's own sign-in and gives the
// answer back to the app that asked, so nobody copies a code.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'apple_sheet.dart';

/// The scheme the backend answers to. Only the window that was opened for it
/// gets the answer; the app itself does not take such links.
const signInScheme = 'kinolune-signin';

/// What the window gave.
sealed class SignInWindowAnswer {
  const SignInWindowAnswer();
}

/// The page is done: the address it went to.
class SignInWindowDone extends SignInWindowAnswer {
  const SignInWindowDone(this.link);

  final Uri link;
}

/// The person closed the window.
class SignInWindowClosed extends SignInWindowAnswer {
  const SignInWindowClosed();
}

/// There is no window here, or it did not open: the page in the browser.
class SignInWindowUnavailable extends SignInWindowAnswer {
  const SignInWindowUnavailable();
}

/// Opens [page] and waits for its answer.
typedef AskSignInWindow = Future<SignInWindowAnswer> Function(Uri page);

/// The window of this device; null where the system has none.
AskSignInWindow? signInWindowHere() =>
    appleSheetHere() == null ? null : askSignInWindow;

Future<SignInWindowAnswer> askSignInWindow(Uri page) async {
  try {
    final answer = await appleSheetChannel.invokeMapMethod<String, Object?>(
      'web',
      {'url': '$page', 'scheme': signInScheme},
    );
    if (answer case {'link': final String text}) {
      final link = Uri.tryParse(text);
      if (link != null && link.isScheme(signInScheme)) {
        return SignInWindowDone(link);
      }
    }
    if (answer case {'cancelled': true}) return const SignInWindowClosed();
  } on PlatformException catch (e) {
    debugPrint('Sign-in window: ${e.code}');
  } on MissingPluginException {
    // An older native part.
  }
  return const SignInWindowUnavailable();
}
