// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: the engines of a request, in the order of the core.

import AlphaPlayerKit
import Foundation
import PACore

extension PlayerRequest {
    /// What this plugin has a picture and picture in picture for
    /// (`PlayerSurface`). AVPlayer is not among them: our own engine shows
    /// the same HDR and Dolby Vision here.
    static let hosted: [EngineKind] = [.videoToolbox, .mpv]

    /// Engines to try, best first, and why. One engine plays the whole
    /// playlist, so the parts of a split film anywhere in it decide for all
    /// of it.
    var choice: AppleEngineChoice {
        var media = facts
        media.split = media.split || open.items.contains { $0.uri.hasPrefix("edl://") }
        return AppleEngines.choose(media, hosted: Self.hosted, ownEngine: ownEngine)
    }

    /// The probe's facts of the first file to play; JSON object `facts` of a
    /// playlist item, the names of `pa_playback::AppleMediaFacts`.
    static func facts(of item: [String: Any]) -> AppleMediaFacts {
        guard let facts = item["facts"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: facts),
              let json = String(data: data, encoding: .utf8)
        else { return AppleMediaFacts() }
        return appleMediaFactsFromJson(json: json)
    }
}
