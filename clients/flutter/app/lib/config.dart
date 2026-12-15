// SPDX-License-Identifier: MPL-2.0

import 'platform/form_factor.dart';

/// Compile-time switches (`--dart-define=NAME=value`).
abstract final class AppConfig {
  /// Start with the built-in demo library (fictional titles, art drawn in
  /// code). Useful for screenshots and for trying the UI without media.
  static const demo = bool.fromEnvironment('KINOLUNE_DEMO');

  /// Run the library on the Rust core (`pa_core`, UI-024; the default). With
  /// `false` the app uses the Dart v0 implementation, which is also the
  /// fallback when the native core is missing (`openAppLibrary`).
  static const rustCore = bool.fromEnvironment(
    'KINOLUNE_RUST_CORE',
    defaultValue: true,
  );

  /// Base URL of our account backend (SUB-010, SUB-024); at the Kinolune+
  /// launch (M13) release builds pass `KinoluneEndpoints.api`
  /// (`lib/endpoints.dart`, ADR-0226). Empty (every build until then) = no
  /// cloud accounts and no request to our backend at all; HTTPS only, plain
  /// HTTP only on loopback for a local test backend.
  static const accountBackendUrl = String.fromEnvironment(
    'KINOLUNE_ACCOUNT_URL',
  );

  /// SUB-013: the Firebase project of FCM pushes (Android with Google
  /// services); all four or none. Public identifiers, not secrets. Empty =
  /// no FCM (UnifiedPush and APNs still work).
  static const _fcmApiKey = String.fromEnvironment('KINOLUNE_FCM_API_KEY');
  static const _fcmAppId = String.fromEnvironment('KINOLUNE_FCM_APP_ID');
  static const _fcmProjectId = String.fromEnvironment(
    'KINOLUNE_FCM_PROJECT_ID',
  );
  static const _fcmSenderId = String.fromEnvironment('KINOLUNE_FCM_SENDER_ID');

  /// The FCM options for the Android push bridge, or null.
  static Map<String, String>? get fcmOptions =>
      _fcmApiKey.isEmpty ||
          _fcmAppId.isEmpty ||
          _fcmProjectId.isEmpty ||
          _fcmSenderId.isEmpty
      ? null
      : {
          'apiKey': _fcmApiKey,
          'appId': _fcmAppId,
          'projectId': _fcmProjectId,
          'senderId': _fcmSenderId,
        };

  /// OAuth client id of the native Google sign-in (SUB-010): the web
  /// client id the sheet asks the ID token for (`serverClientId`, it ends
  /// up in `aud`). Every client id of ours (web, Android, iOS) must be in
  /// the backend's `GOOGLE_AUDIENCES`, or the sign-in is refused (ADR-0222
  /// §8). Empty = no native Google sheet; the browser sign-in still works.
  static const googleClientId = String.fromEnvironment(
    'KINOLUNE_GOOGLE_CLIENT_ID',
  );

  /// Public Twitch client id for Helix and Device Code Flow sign-in
  /// (TWI-013). Release builds get the owner's registered app from the
  /// `KINOLUNE_TWITCH_CLIENT_ID` secret; empty (local and contributor
  /// builds) = the Streams section works on local favourites only (DEC-006).
  static const twitchClientId = String.fromEnvironment(
    'KINOLUNE_TWITCH_CLIENT_ID',
  );

  /// The player lab of the manual checks (TWI-014): base URL of the
  /// `pa-twitch` example `player_lab`, which stands in for usher with
  /// local media. Honoured only in full debug and profile builds and only
  /// for a loopback URL (`twitchLabOrigin`); a release build ignores it and
  /// keeps the remote config's permission.
  static const twitchLab = String.fromEnvironment('KINOLUNE_TWITCH_LAB');

  /// Whether the app may ask Android 13+ for notifications at start
  /// (BUG-062). `--dart-define=KINOLUNE_NO_NOTIFICATION_PROMPT=true` turns
  /// the prompt off; integration tests also set it to `false` before
  /// `app.main`: the system dialog stays over the app and holds back the
  /// result of activities opened on top of it (Media3 `PlayerActivity`).
  static bool askNotifications = !bool.fromEnvironment(
    'KINOLUNE_NO_NOTIFICATION_PROMPT',
  );

  /// `tv`, `phone` or `desktop`; empty = auto-detect.
  static const _formFactor = String.fromEnvironment('KINOLUNE_FORM_FACTOR');

  static FormFactor? get forcedFormFactor => switch (_formFactor) {
    'tv' => FormFactor.tv,
    'phone' => FormFactor.phone,
    'desktop' => FormFactor.desktop,
    _ => null,
  };
}
