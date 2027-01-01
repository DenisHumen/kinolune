// SPDX-License-Identifier: MPL-2.0
//
// Readable ru/en texts for sources (UI-005): kinds, error codes, form
// errors, speeds and relative times.

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugPrint, defaultTargetPlatform;
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_design/pa_design.dart';

import '../l10n/l10n.dart';
import '../platform/local_path.dart';
import 'relay_refusal.dart';
import 'source_address.dart';
import 'source_manager.dart';

String sourceTypeLabel(AppLocalizations l, SourceType t) => switch (t) {
  SourceType.local => l.sourcesTypeLocal,
  SourceType.smb => l.sourcesTypeSmb,
  SourceType.webdav => l.sourcesTypeWebdav,
  SourceType.nextcloud => 'Nextcloud', // l10n-ignore
  SourceType.nfs => l.sourcesTypeNfs,
  SourceType.sftp => l.sourcesTypeSftp,
  SourceType.ftp => l.sourcesTypeFtp,
  SourceType.plex => l.sourcesTypePlex,
  SourceType.jellyfin => l.sourcesTypeJellyfin,
  SourceType.emby => l.sourcesTypeEmby,
  SourceType.subsonic => l.sourcesTypeSubsonic,
  SourceType.dlna => l.sourcesTypeDlna,
  SourceType.playlist => l.sourcesTypePlaylist,
  SourceType.kinolune => l.sourcesTypeKinolune,
  // Product names (NET-017), the same in every language.
  SourceType.mega => 'MEGA', // l10n-ignore
  SourceType.gdrive => 'Google Drive', // l10n-ignore
  SourceType.onedrive => 'OneDrive', // l10n-ignore
  SourceType.dropbox => 'Dropbox', // l10n-ignore
};

/// An address in the place of a name: an IP, `nas.local`, `https://…`.
final _addressName = RegExp(
  r'^\w+://|' // l10n-ignore
  r'^\d{1,3}(\.\d{1,3}){3}(:\d+)?$|'
  r'^\[?[0-9a-f]*(:[0-9a-f]*){2,}\]?(:\d+)?$|'
  r'^\S+\.(local|lan|internal)(:\d+)?$', // l10n-ignore
  caseSensitive: false,
);

/// How a source that does not answer is called: its name in the list of
/// sources, or what it is when the name is only an address.
String sourceSpokenName(AppLocalizations l, String name, SourceType? type) {
  final shown = l.placeName(name).trim();
  if (type == null || (shown.isNotEmpty && !_addressName.hasMatch(shown))) {
    return shown;
  }
  return switch (type) {
    SourceType.smb ||
    SourceType.nfs ||
    SourceType.webdav ||
    SourceType.sftp ||
    SourceType.ftp => l.sourcesNetworkFolder,
    _ => sourceTypeLabel(l, type),
  };
}

/// The server of a source in a few letters (`sftp://nas:2222`), to tell two
/// of one name apart (BUG-616). Null: it has none, as a folder here.
String? sourcePlace(ManagedSource s) {
  final uri = Uri.tryParse(s.address.trim());
  if (uri == null || uri.host.isEmpty) return null;
  return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
}

/// What tells [s] apart from another of [all] with its name (BUG-623): the
/// server, else the kind. Null: no other has the name.
String? sourceTwinPlace(
  AppLocalizations l,
  ManagedSource s,
  Iterable<ManagedSource> all,
) => all.any((o) => o.id != s.id && l.placeName(o.name) == l.placeName(s.name))
    ? sourcePlace(s) ?? sourceTypeLabel(l, s.type)
    : null;

/// Where a source is, for a row of the lists that show all of them: a folder
/// here, a computer or a server of the home network, a cloud (BUG-452).
IconData sourcePlaceIcon(SourceType t) => switch (t) {
  SourceType.local => Icons.folder_outlined,
  SourceType.smb ||
  SourceType.nfs ||
  SourceType.webdav ||
  SourceType.sftp ||
  SourceType.ftp => Icons.lan_outlined,
  SourceType.plex ||
  SourceType.jellyfin ||
  SourceType.emby ||
  SourceType.subsonic ||
  SourceType.dlna ||
  SourceType.kinolune => Icons.dns_outlined,
  SourceType.playlist => Icons.playlist_play_rounded,
  SourceType.nextcloud ||
  SourceType.mega ||
  SourceType.gdrive ||
  SourceType.onedrive ||
  SourceType.dropbox => Icons.cloud_outlined,
};

/// The source and service icon of a kind (DSN-007, design/icons/sources.json):
/// neutral glyphs; third-party products are named in text only, their logos
/// are not used (design/LICENSES.md).
PaSourceIcon sourceTypeGlyph(SourceType t) => switch (t) {
  SourceType.local => PaSourceIcon.local,
  SourceType.smb => PaSourceIcon.smb,
  SourceType.nfs => PaSourceIcon.nfs,
  SourceType.webdav => PaSourceIcon.webdav,
  SourceType.nextcloud => PaSourceIcon.nextcloud,
  SourceType.sftp => PaSourceIcon.sftp,
  SourceType.ftp => PaSourceIcon.ftp,
  SourceType.plex => PaSourceIcon.plex,
  SourceType.jellyfin => PaSourceIcon.jellyfin,
  SourceType.emby => PaSourceIcon.emby,
  SourceType.subsonic => PaSourceIcon.subsonic,
  SourceType.dlna => PaSourceIcon.dlna,
  SourceType.playlist => PaSourceIcon.playlist,
  SourceType.kinolune => PaSourceIcon.kinolune,
  SourceType.mega => PaSourceIcon.mega,
  SourceType.gdrive => PaSourceIcon.googleDrive,
  SourceType.onedrive => PaSourceIcon.onedrive,
  SourceType.dropbox => PaSourceIcon.dropbox,
};

/// [sourceTypeGlyph] drawn like an `Icon`: size and colour default to the
/// ambient [IconTheme].
class SourceTypeIcon extends StatelessWidget {
  const SourceTypeIcon(this.type, {super.key, this.size, this.color});

  final SourceType type;
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      PaIconView(sourceTypeGlyph(type).icon, size: size, color: color);
}

/// The source the file at [path] belongs to; null when none holds it.
ManagedSource? sourceOfFile(Iterable<ManagedSource> sources, String path) {
  String plain(String s) {
    final t = displayLocalPath(s).replaceAll(r'\', '/');
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  final file = plain(path);
  ManagedSource? found;
  for (final s in sources) {
    final root = plain(s.address);
    // A folder inside another source is the closer one.
    if (root.isNotEmpty &&
        file.startsWith('$root/') &&
        root.length > (found == null ? 0 : plain(found.address).length)) {
      found = s;
    }
  }
  return found;
}

/// A sentence that says what happened and what to try.
String sourceErrorText(AppLocalizations l, SourceErrorCode code) =>
    switch (code) {
      SourceErrorCode.sourceMissing => l.sourcesErrorSourceMissing,
      SourceErrorCode.invalidSettings => l.sourcesErrorInvalid,
      SourceErrorCode.secretStore => l.sourcesErrorSecretStore,
      SourceErrorCode.secretStoreLocked => l.sourcesErrorSecretLocked,
      SourceErrorCode.secretStoreTimeout => l.sourcesErrorSecretTimeout,
      SourceErrorCode.authFailed => l.sourcesErrorAuth,
      SourceErrorCode.hostKeyChanged => l.sourcesErrorHostKeyChanged,
      SourceErrorCode.certificateChanged => l.sourcesErrorCertificateChanged,
      SourceErrorCode.certificateUnknown => l.sourcesErrorCertificateUnknown,
      SourceErrorCode.notEncrypted => l.sourcesErrorNotEncrypted,
      SourceErrorCode.signedOut => l.sourcesErrorSignedOut,
      SourceErrorCode.serverOld => l.sourcesErrorServerOld,
      SourceErrorCode.rsaDisabled => l.sourcesErrorRsaDisabled,
      SourceErrorCode.permissionDenied => l.sourcesErrorPermission,
      SourceErrorCode.unreachable => l.sourcesErrorUnreachable,
      SourceErrorCode.relayLimitReached => relayReasonText(
        l,
        RelayRefusalReason.limitReached,
      ),
      SourceErrorCode.relayFull => relayReasonText(l, RelayRefusalReason.full),
      SourceErrorCode.timedOut => l.sourcesErrorTimedOut,
      SourceErrorCode.pathNotFound => l.sourcesErrorPathNotFound,
      SourceErrorCode.shareNotFound => l.sourcesErrorShareNotFound,
      SourceErrorCode.shareListRefused => l.sourcesSmbSetupSharesHidden,
      SourceErrorCode.notADirectory => l.sourcesErrorNotADirectory,
      SourceErrorCode.invalidPath => l.sourcesErrorInvalidPath,
      SourceErrorCode.alreadyAdded => l.sourcesErrorAlreadyAdded,
      SourceErrorCode.holdsAdded => l.sourcesErrorHoldsAdded,
      SourceErrorCode.unsupported => l.sourcesErrorUnsupported,
      SourceErrorCode.notIndexable => l.sourcesErrorNotIndexable,
      SourceErrorCode.other => l.sourcesErrorOther,
    };

final _toldToLog = <String>{};

/// What stands under «Details» of a source error. A library of the app that
/// did not load answers with the paths of the system loader: they are for the
/// log only, once.
String? sourceErrorDetail(String? raw) {
  final loader = RegExp(
    r'libsmb2 not found|cannot load \S*smb2|not a usable libsmb2|dlopen', // l10n-ignore
  );
  if (raw == null || !raw.contains(loader)) return raw;
  if (_toldToLog.add(raw)) debugPrint('Source library not loaded: $raw');
  return null;
}

/// BUG-212: a full path the way this system writes it.
String folderExample() => switch (defaultTargetPlatform) {
  TargetPlatform.macOS => '/Users/me/Movies',
  TargetPlatform.windows => r'C:\Users\me\Videos',
  TargetPlatform.android => '/storage/emulated/0/Movies',
  _ => '/home/me/Videos',
};

String sourceFormErrorText(AppLocalizations l, SourceFormError e) =>
    switch (e) {
      SourceFormError.folderEmpty => l.addSourceErrorNoFolder,
      SourceFormError.folderNotAbsolute => l.sourcesFormErrorFolderNotAbsolute(
        folderExample(),
      ),
      SourceFormError.hostEmpty => l.sourcesFormErrorHostEmpty,
      SourceFormError.shareEmpty => l.sourcesFormErrorShareEmpty,
      SourceFormError.urlEmpty => l.sourcesFormErrorUrlEmpty,
      SourceFormError.urlScheme => l.sourcesFormErrorUrlScheme,
      SourceFormError.serverScheme => l.sourcesFormErrorServerScheme,
      SourceFormError.credentialsInAddress => l.sourcesFormErrorCredentials,
      SourceFormError.tlsPin => l.sourcesFormErrorTlsPin,
      SourceFormError.playlistAddress => l.sourcesFormErrorPlaylist,
      SourceFormError.nfsUser => l.sourcesFormErrorNfsUser,
    };

/// `12.3 MB/s` or `850 KB/s` in the UI language's number format.
String formatSpeed(AppLocalizations l, int bytesPerSec) {
  final f = NumberFormat.decimalPatternDigits(
    locale: l.localeName,
    // Tenths of hundreds tell nothing.
    decimalDigits: bytesPerSec >= 100 * 1000 * 1000 ? 0 : 1,
  );
  if (bytesPerSec >= 1000 * 1000) {
    return l.sourcesSpeedMBps(f.format(bytesPerSec / 1e6));
  }
  return l.sourcesSpeedKBps(f.format(bytesPerSec / 1e3));
}

/// "just now", "5 minutes ago", "2 days ago".
String formatAgo(AppLocalizations l, DateTime at, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(at);
  if (d.inMinutes < 1) return l.sourcesAgoJustNow;
  if (d.inHours < 1) return l.sourcesAgoMinutes(d.inMinutes);
  if (d.inDays < 1) return l.sourcesAgoHours(d.inHours);
  return l.sourcesAgoDays(d.inDays);
}

/// Speed below which 4K remuxes may stutter (~100 Mbit/s).
const slowFor4kBytesPerSec = 12 * 1000 * 1000;
