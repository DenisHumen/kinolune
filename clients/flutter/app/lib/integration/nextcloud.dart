// SPDX-License-Identifier: MPL-2.0
//
// Single import point for the Nextcloud bridge (`CoreNextcloud`, NET-025)
// from pa_core. Only lib/sources/nextcloud_link.dart uses it.

export 'package:pa_core/pa_core.dart'
    show CoreLibrary, CoreNextcloud, CoreNextcloudAccount, SourcesError;
