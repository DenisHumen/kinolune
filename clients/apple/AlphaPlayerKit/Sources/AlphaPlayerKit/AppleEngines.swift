// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: Auto on Apple — the choice of the core with what this device
// can do.

import Foundation
import PACore
#if canImport(VideoToolbox)
import CoreMedia
import VideoToolbox
#endif

/// Which engines to try for a file, best first. The rules are in the core
/// (`pa_playback::apple`), one place for the tvOS app and the Flutter plugin.
public enum AppleEngines {
    /// The chip decodes AV1. It does not change while the app runs.
    public static let hardwareAV1: Bool = {
        #if canImport(VideoToolbox)
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
        #else
        return false
        #endif
    }()

    /// The facts of a file from a message of the Flutter app: the names of
    /// `pa_playback::AppleMediaFacts`, all optional. The parts of a split film
    /// come as one `edl://` address.
    public static func facts(_ map: Any?, uri: String) -> AppleMediaFacts {
        var facts = AppleMediaFacts()
        if let map = map as? [String: Any], JSONSerialization.isValidJSONObject(map),
           let data = try? JSONSerialization.data(withJSONObject: map) {
            facts = appleMediaFactsFromJson(json: String(decoding: data, as: UTF8.self))
        }
        facts.split = facts.split || uri.hasPrefix("edl://")
        return facts
    }

    /// `hosted`: the engines the player has a picture for. `ownEngine`: the
    /// user's setting «Kinolune engine (beta)».
    public static func choose(_ media: AppleMediaFacts, hosted: [EngineKind], ownEngine: Bool) -> AppleEngineChoice {
        selectAppleEngines(
            media: media,
            device: AppleDevice(engines: hosted, hardwareAv1: hardwareAV1),
            ownEngine: ownEngine
        )
    }
}
