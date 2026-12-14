// SPDX-License-Identifier: MPL-2.0
//
// META-020: the opt-in LLM fallback of recognition. A work no database
// recognised asks the user's own model (a local OpenAI-compatible endpoint
// or an API with the user's key) to pick among the candidates the search
// found. Off by default; nothing is sent without the consent to send file
// names, and then only the file name with at most two folders.

/// Which model the fallback asks.
enum AiFallbackMode {
  /// Nothing is sent (the default).
  off,

  /// A model on this computer or the home network (llama.cpp, Ollama,
  /// LM Studio) behind an OpenAI-compatible endpoint.
  local,

  /// An OpenAI-compatible API with the user's own key (https only).
  ownKey;

  /// The name the core reads (`off`, `local`, `own_key`).
  String get coreName => switch (this) {
    AiFallbackMode.off => 'off',
    AiFallbackMode.local => 'local',
    AiFallbackMode.ownKey => 'own_key',
  };

  /// The mode stored as [name]; anything else is [off].
  static AiFallbackMode fromName(String? name) => AiFallbackMode.values
      .firstWhere((m) => m.name == name, orElse: () => AiFallbackMode.off);
}

/// The user's choice for the fallback.
class AiFallbackSettings {
  const AiFallbackSettings({
    this.mode = AiFallbackMode.off,
    this.endpoint = '',
    this.model = '',
    this.apiKey,
    this.shareNames = false,
  });

  /// Off, no consent: the default.
  static const off = AiFallbackSettings();

  final AiFallbackMode mode;

  /// Base URL up to the API version (`http://localhost:11434/v1`).
  final String endpoint;

  /// Model name as the endpoint knows it.
  final String model;

  /// The user's key (`ownKey`; optional for `local`). Kept in the secure
  /// store, never in preferences.
  final String? apiKey;

  /// The user agreed that file names (with at most two folders) go to the
  /// model.
  final bool shareNames;

  /// True when the fallback may send a request: a model with an address
  /// and a name, and the consent.
  bool get active =>
      mode != AiFallbackMode.off &&
      shareNames &&
      endpoint.trim().isNotEmpty &&
      model.trim().isNotEmpty;

  AiFallbackSettings copyWith({
    AiFallbackMode? mode,
    String? endpoint,
    String? model,
    String? apiKey,
    bool? shareNames,
  }) => AiFallbackSettings(
    mode: mode ?? this.mode,
    endpoint: endpoint ?? this.endpoint,
    model: model ?? this.model,
    apiKey: apiKey ?? this.apiKey,
    shareNames: shareNames ?? this.shareNames,
  );

  @override
  bool operator ==(Object other) =>
      other is AiFallbackSettings &&
      other.mode == mode &&
      other.endpoint == endpoint &&
      other.model == model &&
      other.apiKey == apiKey &&
      other.shareNames == shareNames;

  @override
  int get hashCode => Object.hash(mode, endpoint, model, apiKey, shareNames);

  /// Never prints the key.
  @override
  String toString() =>
      'AiFallbackSettings(${mode.name}, model: $model, '
      'key: ${apiKey == null ? 'none' : 'set'}, names: $shareNames)';
}

/// A library whose metadata run can ask the fallback model.
abstract interface class LibraryAiFallback {
  /// The settings the next metadata run uses.
  AiFallbackSettings get aiFallback;

  /// Applies [settings]; turning the fallback on asks again for the works
  /// nothing recognised.
  Future<void> setAiFallback(AiFallbackSettings settings);
}
