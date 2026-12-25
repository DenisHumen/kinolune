// SPDX-License-Identifier: MPL-2.0
//
// Taps on the app's own notifications (QA-015). The notification plugin
// is one per process and keeps one tap callback, the one of its last
// `initialize`: every place that initializes it passes [NotificationTaps.
// handle], and the app listens here. A tap that started the app arrives
// before anyone listens and waits for the listener.
//
// Payloads: `twitch/channel/<login>` (TWI-009 "X is live") opens the
// channel; `kinolune://setup?server=<id>` (SRV-023) the setup of a new
// server found on the LAN; `kinolune://twitch/live/<login>` (TWI-050) the
// stream, `?a=mute` its "Mute channel" button, `kinolune://twitch/live?c=…`
// a group of them; `kinolune://item/<id>?s=<scope>` and
// `kinolune://downloads` (EXT-003) the page of a title and «Downloads»;
// others are ignored.

/// The router of notification taps.
class NotificationTaps {
  NotificationTaps._();

  static final instance = NotificationTaps._();

  void Function(String payload)? _listener;
  String? _pending;

  /// A tap with [payload] (the plugin's callback, or its launch details).
  void handle(String? payload) {
    if (payload == null || payload.isEmpty) return;
    final listener = _listener;
    if (listener == null) {
      _pending = payload;
    } else {
      listener(payload);
    }
  }

  /// A tap on a notification or on one of its buttons ([actionId], e.g.
  /// "Mute channel" of TWI-050): the button travels in the link as
  /// [kNotificationActionParam].
  void handleResponse(String? payload, String? actionId) =>
      handle(withNotificationAction(payload, actionId));

  /// Sets the one listener; a tap that came before it is delivered now.
  void listen(void Function(String payload) listener) {
    _listener = listener;
    final pending = _pending;
    _pending = null;
    if (pending != null) listener(pending);
  }

  /// Removes [listener] if it is the current one.
  void unlisten(void Function(String payload) listener) {
    if (_listener == listener) _listener = null;
  }
}

/// The Twitch login of a "X is live" payload `twitch/channel/<login>`.
String? twitchChannelOfPayload(String payload) {
  const prefix = 'twitch/channel/';
  if (!payload.startsWith(prefix)) return null;
  final login = payload.substring(prefix.length).trim().toLowerCase();
  return RegExp(r'^[a-z0-9_]{1,25}$').hasMatch(login) ? login : null;
}

/// Query parameter carrying the button of a notification tap.
const kNotificationActionParam = 'a';

/// [payload] with the button [actionId] (none: as it is). Only
/// `kinolune://` links carry buttons.
String? withNotificationAction(String? payload, String? actionId) {
  if (payload == null || actionId == null || actionId.isEmpty) return payload;
  final u = Uri.tryParse(payload);
  if (u == null || u.scheme != 'kinolune') return payload; // l10n-ignore
  return u
      .replace(
        queryParameters: {
          ...u.queryParameters,
          kNotificationActionParam: actionId,
        },
      )
      .toString();
}
