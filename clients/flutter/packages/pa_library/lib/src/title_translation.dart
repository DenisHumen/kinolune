// SPDX-License-Identifier: MPL-2.0
//
// Titles translated for the search (META-041, ADR-0238): a Russian or
// Ukrainian title no database knows is translated to English on the device
// and searched again. The title is not sent to a translation service.

/// The translation models on the device.
class TitleModels {
  const TitleModels({required this.bytes, required this.downloadBytes});

  /// Bytes they take; 0: none downloaded.
  final int bytes;

  /// Bytes a download of one language takes at most.
  final int downloadBytes;
}

/// A library whose metadata run translates titles for the search.
abstract interface class LibraryTitleTranslation {
  /// Titles nobody knows are translated; a user option, on by default.
  bool get titleTranslation;
  set titleTranslation(bool value);

  /// Whether a missing model may be downloaded now (not on mobile data);
  /// asked before every metadata run.
  bool Function() get mayDownloadTitleModels;
  set mayDownloadTitleModels(bool Function() value);

  /// The models on the device.
  Future<TitleModels> titleModels();

  /// Deletes the models. While [titleTranslation] is on, the next title
  /// that needs one downloads it again.
  Future<void> deleteTitleModels();
}
