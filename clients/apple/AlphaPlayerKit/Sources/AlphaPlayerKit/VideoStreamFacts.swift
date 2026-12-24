// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: names and numbers of a video stream for the statistics, the
// same in every engine. No Apple frameworks: tested on Linux too.

import PACore

/// Profile, bit depth and light levels as the container headers tell them.
enum VideoStreamFacts {
    /// Name of a codec profile in FFmpeg's spelling, as libmpv and the probe
    /// of the library give it ("Main 10"). `profile`: FFmpeg's number, which
    /// is the `profile_idc` of the stream, plus its flags for H.264.
    static func profileName(codec: String?, profile: Int) -> String? {
        switch codec {
        case "h264":
            // 512 is FFmpeg's flag for constrained, 2048 the one for intra.
            switch profile {
            case 66: return "Baseline"
            case 66 + 512: return "Constrained Baseline"
            case 77: return "Main"
            case 88: return "Extended"
            case 100: return "High"
            case 110: return "High 10"
            case 110 + 2048: return "High 10 Intra"
            case 122: return "High 4:2:2"
            case 122 + 2048: return "High 4:2:2 Intra"
            case 144: return "High 4:4:4"
            case 244: return "High 4:4:4 Predictive"
            case 244 + 2048: return "High 4:4:4 Intra"
            default: return nil
            }
        case "hevc":
            return [1: "Main", 2: "Main 10", 3: "Main Still Picture", 4: "Rext", 9: "Scc"][profile]
        case "av1":
            return [0: "Main", 1: "High", 2: "Professional"][profile]
        case "vp9":
            return (0 ... 3).contains(profile) ? "Profile \(profile)" : nil
        default:
            return nil
        }
    }

    /// Profile and bits per component of an `avcC` or `hvcC` box.
    static func configuration(codec: String?, record: [UInt8]) -> (profile: String?, bitDepth: UInt8?) {
        switch codec {
        case "h264" where record.count >= 4:
            var profile = Int(record[1])
            // constraint_set1_flag: a Baseline stream any Main decoder plays.
            if profile == 66, record[2] & 0x40 != 0 { profile |= 1 << 9 }
            // The profiles below High have 8 bits; above, the box may say more.
            return (profileName(codec: codec, profile: profile), [66, 77, 88, 100].contains(Int(record[1])) ? 8 : nil)
        case "hevc" where record.count >= 18:
            return (profileName(codec: codec, profile: Int(record[1] & 0x1F)), 8 + (record[17] & 0x07))
        default:
            return (nil, nil)
        }
    }

    /// MaxCLL and MaxFALL of a `clli` box body, cd/m²; zero is unknown.
    static func lightLevel(_ box: [UInt8]) -> (maxCLL: UInt32?, maxFALL: UInt32?) {
        guard box.count >= 4 else { return (nil, nil) }
        let value = { (i: Int) -> UInt32? in
            let v = UInt32(box[i]) << 8 | UInt32(box[i + 1])
            return v > 0 ? v : nil
        }
        return (value(0), value(2))
    }

    /// HDR on a display that shows none is tone-mapped by the system. On one
    /// that does, the mode it is in is not known: nil.
    static func systemOutput(_ range: DynamicRange?, displayShowsHDR: Bool) -> DynamicRange? {
        guard let range else { return nil }
        return range == .sdr || displayShowsHDR ? nil : .sdr
    }
}
