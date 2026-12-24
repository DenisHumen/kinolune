// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-007: Dolby Vision profile 7 (Blu-ray: a base and an enhancement
// layer) as profile 8.1, which Apple's decoder takes: the enhancement layer
// goes, and the RPU of every picture is rewritten by libdovi.

#if canImport(AVFoundation)
import Foundation
import PAFFmpeg

/// What becomes of a Dolby Vision profile 7 film.
public enum DolbyVisionPicture: Equatable, Sendable {
    /// Shown in Dolby Vision, as profile 8.1. `enhancementLost`: the film had
    /// a full enhancement layer (FEL) whose picture details are gone; without
    /// it (MEL) nothing is lost.
    case converted(enhancementLost: Bool)
    /// The dynamic metadata is not usable: shown as HDR10.
    case baseLayer
}

/// Rewrites the access units of one track. Used on the feeder's queue; what
/// it found out can be read on any thread.
///
/// A picture with a damaged RPU, or without one, gets the RPU of the picture
/// before it. After `patience` such pictures in a row, or when the film
/// begins with one, the film goes on as HDR10 from the next key frame, where
/// a decoder can start anew. It stays there: a TV that changes its mode back
/// and forth is worse than HDR10.
final class DolbyVisionConverter: @unchecked Sendable {
    struct Output: Equatable {
        var data: Data
        /// The access unit carries a profile 8.1 RPU; otherwise it is HDR10.
        var dolbyVision: Bool
        /// The film went over to HDR10 with this access unit.
        var gaveUp: Bool
    }

    static let patience = 24

    private let lengthSize: Int
    private var last: Data?
    private var missed = 0

    private let lock = NSLock()
    private var enhancementValue = PAFF_EL_NONE
    private var activeValue = true

    /// `lengthSize`: bytes before every NAL unit, from the `hvcC`.
    init(lengthSize: Int) {
        self.lengthSize = lengthSize
    }

    /// The enhancement layer of the film as its RPUs tell it.
    var enhancement: PAFFEnhancement { lock.withLock { enhancementValue } }
    var picture: DolbyVisionPicture {
        lock.withLock { activeValue ? .converted(enhancementLost: enhancementValue == PAFF_EL_FEL) : .baseLayer }
    }

    /// `rpu`: the RPU NAL unit of this picture from a separate enhancement
    /// track, if there is one.
    func convert(_ data: Data, rpu: Data? = nil, keyframe: Bool) -> Output {
        let (base, own, whole) = Self.baseLayer(data, lengthSize: lengthSize)
        guard lock.withLock({ activeValue }) else { return Output(data: base, dolbyVision: false, gaveUp: false) }
        if let converted = (own ?? rpu).flatMap(rewrite) {
            last = converted
            missed = 0
        } else {
            missed += 1
            if keyframe, last == nil || missed >= Self.patience {
                lock.withLock { activeValue = false }
                return Output(data: base, dolbyVision: false, gaveUp: true)
            }
        }
        // Nothing can be put after a NAL unit that is cut off.
        guard whole, let last else { return Output(data: base, dolbyVision: true, gaveUp: false) }
        return Output(data: base + lengthPrefix(last.count) + last, dolbyVision: true, gaveUp: false)
    }

    private func rewrite(_ rpu: Data) -> Data? {
        guard let (converted, layer) = Self.toProfile81(rpu) else { return nil }
        // Longer than the lengths of this file can say.
        guard lengthSize >= 4 || converted.count < 1 << (8 * lengthSize) else { return nil }
        // One picture with a FEL makes it a FEL film.
        lock.withLock { if layer.rawValue > enhancementValue.rawValue { enhancementValue = layer } }
        return converted
    }

    private func lengthPrefix(_ count: Int) -> Data {
        Data((0 ..< lengthSize).reversed().map { UInt8(truncatingIfNeeded: count >> (8 * $0)) })
    }

    // MARK: NAL units

    /// The access unit without enhancement layer and RPU, the RPU NAL unit,
    /// and whether the lengths added up.
    static func baseLayer(_ data: Data, lengthSize: Int) -> (data: Data, rpu: Data?, whole: Bool) {
        guard !data.isEmpty else { return (data, nil, true) }
        var out = Data(count: data.count)
        var size: Int32 = 0, rpuOffset: Int32 = 0, rpuSize: Int32 = 0
        let whole = data.withUnsafeBytes { input in
            out.withUnsafeMutableBytes { output in
                paff_dovi_base_layer(input.bindMemory(to: UInt8.self).baseAddress, Int32(input.count), Int32(lengthSize),
                                     output.bindMemory(to: UInt8.self).baseAddress, &size, &rpuOffset, &rpuSize)
            }
        }
        out.count = Int(size)
        let start = data.startIndex + Int(rpuOffset)
        return (out, rpuSize > 0 ? data.subdata(in: start ..< start + Int(rpuSize)) : nil, whole)
    }

    /// An RPU NAL unit for profile 8.1; `nil` if it is damaged.
    static func toProfile81(_ rpu: Data) -> (Data, PAFFEnhancement)? {
        var size: Int32 = 0
        var layer = PAFF_EL_NONE
        let converted = rpu.withUnsafeBytes {
            paff_dovi_rpu_to_p81($0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count), &size, &layer)
        }
        guard let converted else { return nil }
        defer { paff_free(converted) }
        return (Data(bytes: converted, count: Int(size)), layer)
    }

    /// Bytes before every NAL unit of a stream: `lengthSizeMinusOne` of its
    /// `hvcC`; Annex B is rewritten with 4 bytes (`VideoFeeder`).
    static func lengthSize(_ stream: PAFFStream) -> Int {
        guard let extradata = stream.extradata, stream.extradata_size > 22,
              !paff_is_annexb(extradata, stream.extradata_size)
        else { return 4 }
        return Int(extradata[21] & 3) + 1
    }
}

extension DolbyVisionConfiguration {
    /// The record of the converted stream: profile 8, compatibility 1
    /// (HDR10), the level of the film.
    static func profile81(_ stream: PAFFStream) -> Data {
        let source = DolbyVisionConfiguration(record: withUnsafeBytes(of: stream.dovi) { Array($0) })
        var level = Int(source?.level ?? 0)
        if level == 0 { level = Self.level(width: stream.width, height: stream.height, fps: stream.fps) }
        var out = Data(count: 24)
        out[0] = 1
        // dv_profile (7) | dv_level (6) | rpu (1) | el (1) | bl (1)
        let bits = 8 << 9 | (level & 0x3F) << 3 | 0b101
        out[2] = UInt8(bits >> 8)
        out[3] = UInt8(bits & 0xFF)
        out[4] = 1 << 4
        return out
    }

    /// The level of a film without a record (Blu-ray), by pixels a second.
    static func level(width: Int32, height: Int32, fps: Double) -> Int {
        let rate = Double(width) * Double(height) * (fps > 0 ? fps : 24)
        // 720p24, 720p30, 1080p24, 1080p30, 1080p60, 2160p24, 30, 48, 60, 120.
        let limits: [Double] = [22_118_400, 27_648_000, 49_766_400, 62_208_000, 124_416_000,
                                199_065_600, 248_832_000, 398_131_200, 497_664_000, 995_328_000]
        return (limits.firstIndex { rate <= $0 } ?? limits.count - 1) + 1
    }
}
#endif
